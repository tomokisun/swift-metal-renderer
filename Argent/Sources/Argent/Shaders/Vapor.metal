// Analytic buoyant plumes. The field occupies a world-space box and is
// integrated only until the first visible surface. This is a prescribed
// velocity field, not an incompressible gas solver.
inline float vaporDensity(float3 relative, float time) {
    float h = relative.y;
    float2 p = relative.xz;
    float rising = h * 4.7f - time * 1.63f;
    float swirl = sin(3.1f * rising + 0.6f * time);
    p.x += h * (0.16f - 0.19f * swirl) + 0.09f * sin(9.8f * h + 0.85f * time);
    p.y += h * (0.075f * cos(4.6f * rising) - 0.23f);
    float3 q = float3(p.x, rising * 0.23f, p.y);
    float perturb = gradientNoise(q.xy * 5.66f) + gradientNoise(q.zy * 7.2f) - 1.f;
    float eddy = gradientNoise(q.xy * 17.4f + 0.27f * perturb) + gradientNoise(q.zy * 16.2f) - 1.f;
    p += float2(0.173f, -0.118f) * perturb + float2(0.071f, 0.044f) * eddy;
    float mixHeight = 0.037f + 0.043f * h;
    float2 a = p - float2(-0.27f, 0.17f);
    float2 b = p - float2(0.31f, -0.23f);
    float d = exp(-dot(a, a) / mixHeight) + 0.73f * exp(-dot(b, b) / mixHeight);
    d += 0.42f * exp(-dot(p, p) / 0.38f);
    float strands = smoothstep(0.026f, 0.85f, 0.35f + perturb * 0.81f + eddy * 0.46f);
    return d * strands * smoothstep(0.023f, 0.165f, h) * (1.f - smoothstep(0.24f, 0.976f, h));
}

inline float4 vapor(ray r, float hit, constant Exposure& f, const device Panel* lights, float2 offset) {
    float radius = f.mist.w;
    float height = f.flow.x;
    float3 center = f.mist.xyz;
    float3 relative = r.origin - center;
    float3 box = float3(1.5f * radius, height, 1.5f * radius);
    float3 reciprocal = copysign(1.f / max(abs(r.direction), 1.e-9f), r.direction);
    float3 a = (box * float3(-1, 0, -1) - relative) * reciprocal, b = (box - relative) * reciprocal;
    float3 lo = min(a, b), hi = max(a, b);
    float enter = max(0.f, peak(lo)), leave = min(hit, min(hi.x, min(hi.y, hi.z)));
    if (leave <= enter) return float4(0, 0, 0, 1);
    float step = (leave - enter) / 18.f;
    float tau = 0.f;
    float time = f.flow.z + f.flow.w * (offset.y - 0.5f);
    for (int i = 0; i < 18; ++i) {
        float d = enter + (float(i) + offset.x) * step;
        float3 pos = (relative + d * r.direction) / float3(radius, height, radius);
        tau += vaporDensity(pos, time);
    }
    float attenuation = exp(-tau * step * f.flow.y);
    float3 source = f.field.xyz;
    float3 mid = center + float3(0, 0.28f * height, 0);
    for (uint i = 0; i < f.path.y; i++) {
        float3 l = lights[i].center.xyz - mid;
        float d2 = max(1.f, dot(l, l));
        l *= rsqrt(d2);
        float cosineArea = 4.f * max(0.f, dot(cross(lights[i].u.xyz, lights[i].v.xyz), -l));
        float g = 0.54f;
        float phase = (1.f - g * g) * pow(1.f + g * g - 2.f * g * dot(r.direction, l), -1.5f) / (4.f * PI);
        source += lights[i].L.xyz * (cosineArea * phase / d2);
    }
    return float4(source * (1.f - attenuation), attenuation);
}
