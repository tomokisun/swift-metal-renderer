struct Density {
    float3 radianceCosine;
    float pdf;
};

inline float powerMIS(float a, float b) {
    float r = a / max(max(a, b), 1e-20f), s = b / max(max(a, b), 1e-20f);
    return r * r / max(1e-25f, r * r + s * s);
}

inline float3 panelEmission(const device Panel& l, float2 st) {
    float value = 1.f;
    if (l.center.w > 0.f) {
        float2 fade = smoothstep(0.f, l.center.w, 1.f - abs(st));
        value *= fade.x * fade.y;
        value *= 1.f - 0.25f * l.center.w * dot(st, st);
    }
    if (l.u.w > 0.f && l.v.w > 0.f) {
        float2 p = fract((0.5f * st + 0.5f) * float2(l.u.w, l.v.w));
        float2 grid = smoothstep(0.009f, 0.013f, min(p, 1.f - p));
        float wash = smoothstep(-0.9f, 0.75f, st.y);
        float outside = 0.49f + 0.66f * wash + 0.18f * fbm(st * 1.71f);
        value *= mix(0.004f, 1.f, grid.x * grid.y) * outside;
    }
    return value * l.L.xyz;
}

inline float panelDistance(const device Panel& l, ray r, float end, thread float2& st) {
    float3 normal = cross(l.u.xyz, l.v.xyz);
    float den = dot(normal, r.direction);
    if (den >= -1e-10f) return end;
    float distance = dot(normal, l.center.xyz - r.origin) / den;
    if (distance >= end || distance < r.min_distance) return end;
    float3 p = r.origin + distance * r.direction - l.center.xyz;
    float2 coord = float2(dot(p, l.u.xyz) / dot(l.u.xyz, l.u.xyz), dot(p, l.v.xyz) / dot(l.v.xyz, l.v.xyz));
    if (any(abs(coord) > 1.f)) return end;
    st = coord;
    return distance;
}

// Density of a uniform emitter sample expressed in projected directions.
inline float panelProbability(const device Panel& l, float3 dir, float d2) {
    return d2 / max(1e-16f, -4.f * dot(cross(l.u.xyz, l.v.xyz), dir));
}

inline float3 fresnelSchlick(float3 f, float cosine) {
    return peak(f) > 0.f ? f + (1.f - f) * pow5(saturate(1.f - cosine)) : 0.f;
}
inline float selection(Surface s, float nv) {
    if (s.metal >= 0.999f) return 1.f;
    if (peak(s.f0) <= 0.f) return 0.f;
    float f = intensity(fresnelSchlick(s.f0, nv));
    float d = intensity(s.reflectance) * (1.f - f) * (1.f - s.metal);
    return clamp(f / max(1.e-7f, f + d), 0.09f, 0.965f);
}

inline Density response(Surface s, float3 eye, float3 l) {
    float nl = dot(l, s.normal), nv = dot(eye, s.normal);
    if (nv <= 0.f) return {float3(0), 0};
    if (nl <= 0.f) {
        float q = s.transmission * (-nl) / PI;
        float3 gate = (1.f - fresnelSchlick(s.f0, nv)) * (1.f - s.metal);
        return {s.reflectance * gate * q, (1.f - selection(s, nv)) * q};
    }
    float3x3 frame = transpose(float3x3(s.x, s.y, s.normal));
    float2 alpha = float2(s.ax, s.ay);
    float3 h = unitVector(eye + l);
    float3 v = frame * eye, u = frame * l, halfLocal = frame * h;
    float2 delta = halfLocal.xy / alpha;
    float D = 1.f / (PI * s.ax * s.ay * pow2(dot(delta, delta) + pow2(halfLocal.z)));
    float viewLen = length(float3(v.xy * alpha, nv));
    float lightLen = length(float3(u.xy * alpha, nl));
    float3 F = fresnelSchlick(s.f0, dot(eye, h));
    float3 specular = F * (0.5f * D / max(1.e-12f, nl * viewLen + nv * lightLen));
    float3 diffuse = (1.f - F) * s.reflectance * ((1.f - s.metal) * (1.f - s.transmission) / PI);
    float pdf = mix(nl * (1.f - s.transmission) / PI, 0.5f * D / (nv + viewLen), selection(s, nv));
    return {(diffuse + specular) * nl, pdf};
}

// Sample a visible microfacet by drawing the spherical cap of the stretched hemisphere.
inline float3 bounceDirection(Surface s, float3 eye, thread Stream& stream) {
    float3x3 frame = float3x3(s.x, s.y, s.normal);
    float3 v = transpose(frame) * eye;
    float2 xi = stream.sample();
    float angle = TAU * xi.x;
    float2 circle = float2(cos(angle), sin(angle));
    float2 lobe = stream.sample();
    if (lobe.x >= selection(s, v.z)) {
        float direction = lobe.y < s.transmission ? -1.f : 1.f;
        return frame * float3(circle * sqrt(xi.y), direction * sqrt(1.f - xi.y));
    }
    float2 alpha = float2(s.ax, s.ay);
    float3 stretched = normalize(float3(v.xy * alpha, max(1e-7f, v.z)));
    float z = mix(-stretched.z, 1.f, xi.y);
    float3 cap = float3(circle * sqrt(saturate(1.f - z * z)), z) + stretched;
    float3 h = unitVector(float3(alpha * cap.xy, max(1e-9f, cap.z)));
    return frame * reflect(-v, h);
}

inline float3 directLight(primitive_acceleration_structure scene, const device Panel* lights, uint count, float3 p,
                          float3 geometric, float3 eye, Surface s, float bias, bool last, thread Stream& seq) {
    float3 sum = 0.f;
    intersector<triangle_data> shadow;
    shadow.assume_geometry_type(geometry_type::triangle);
    shadow.accept_any_intersection(true);
    for (uint i = 0; i < count; ++i) {
        const device Panel& light = lights[i];
        float2 st = 2.f * seq.sample() - 1.f;
        float3 v = light.center.xyz + light.u.xyz * st.x + light.v.xyz * st.y - p;
        float d2 = dot(v, v);
        float3 l = v * rsqrt(max(1.e-16f, d2));
        float nl = dot(s.normal, l), gl = dot(geometric, l);
        if (nl * gl <= 0.f || (gl < 0.f && s.transmission <= 0.f)) continue;
        if (dot(cross(light.u.xyz, light.v.xyz), l) >= 0.f) continue;
        float3 start = offsetOrigin(p, geometric, l, bias);
        float3 end = v + (p - start);
        ray segment(start, unitVector(end), 0.f, max(0.00001f, length(end) - 0.0002f));
        if (shadow.intersect(segment, scene).type != intersection_type::none) continue;
        // Direct and BSDF samples must agree about the closest emissive panel.
        uint mask = light.visibility.x;
        bool blocked = false;
        while (mask != 0u) {
            uint j = ctz(mask);
            float2 uv = 0.f;
            if (panelDistance(lights[j], segment, segment.max_distance, uv) < segment.max_distance) {
                blocked = true;
                break;
            }
            mask &= mask - 1;
        }
        if (blocked) continue;
        Density f = response(s, eye, l);
        float pdf = panelProbability(light, l, d2);
        float weight = last ? 1.f : powerMIS(pdf, f.pdf);
        sum += f.radianceCosine * panelEmission(light, st) * (weight / max(1.e-14f, pdf));
    }
    return sum;
}
