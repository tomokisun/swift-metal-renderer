// Analytic derivatives of a spectrum of traveling waves, attenuated below pixel size.
inline float3 waveNormal(float2 p, float time, float amplitude, float footprint, texture2d<half> map) {
    float2 slope = 0.f;
    float2 dir = float2(0.885f, 0.465f);
    float k = 1.6f;
    float strength = 0.023f;
    float2 swell = field(map, p * 0.065f + float2(time * 0.004f, 0)).rg - 0.5f;
    float2 ripples = field(map, rotate2(p) * 0.125f - time * float2(0.01f, 0.028f)).gr - 0.5f;
    p += 1.38f * swell + ripples * 0.23f;
    for (int i = 0; i < 11; ++i) {
        float phase = k * dot(dir, p) - sqrt(9.81f * k) * time + float(i) * 7.32f;
        float cs = cos(phase + 4.f * dot(swell, dir) + 1.65f * dot(ripples, dir.yx));
        slope += dir * (strength * cs * (1.f + 0.36f * sin(phase)) / (1.f + square(footprint * k * 0.45f)));
        dir = float2(-0.671f * dir.x + 0.741f * dir.y, -0.741f * dir.x - 0.671f * dir.y);
        k *= 1.48f;
        strength *= 1.021f;
    }
    slope += 0.127f * (field(map, p * 0.47f - time * 0.019f).rg - 0.5f) / (1.f + footprint * 18.f);
    slope += (0.121f * ripples - 0.059f * swell) / (1.f + footprint * 3.5f);
    return normalize(float3(-slope.x * amplitude, 1.f, -slope.y * amplitude));
}

// Trace refracted sunlight from the actual traveling surface. The three
// channels represent 0.65, 1.35 and 2.7 m below the surface. Displacing the
// receiver planes by the flat-water direction keeps their grids registered.
constant float waterPatch = 14.f;
constant float3 receiverDepths = float3(0.65f, 1.35f, 2.7f);

// Snap in world texels. A camera dolly translates the outgoing window across a
// stationary photon lattice instead of sliding the highlights over the seabed.
inline float2 waterCenter(constant Frame& f, uint resolution) {
    float pitch = waterPatch / float(resolution);
    float2 position = f.camera.xz + f.forward.xz * min(abs(f.camera.y - f.water.x), 3.8f);
    return floor(position / pitch) * pitch;
}

inline float2 waterPath(float3 dir) {
    return dir.xz / max(0.05f, -dir.y);
}

kernel void scatterSun(device atomic_uint* flux [[buffer(0)]], constant uint2& grid [[buffer(1)]],
                       constant Frame& f [[buffer(2)]], texture2d<half> map [[texture(0)]],
                       uint2 id [[thread_position_in_grid]]) {
    uint side = grid.x;
    float2 uv = (float2(id) + 0.5f) / float(side * grid.y);
    float2 center = waterCenter(f, side);
    float2 p = (uv - 0.5f) * waterPatch + center;
    float3 n = waveNormal(p, f.camera.w, f.water.y, 0.004f, map);
    float3 s = f.sun.xyz;
    float3 flat = refract(-s, float3(0, 1, 0), 1.f / 1.333f);
    uint2 cell = id + uint2(int2(round(center * (float(side * grid.y) / waterPatch))));
    float phi = float((cell.x + cell.y * 17u) & 31u) * 2.399963f;
    float radius = sqrt((float((cell.x * 5u + cell.y * 3u) & 15u) + 0.5f) / 16.f) * f.illumination.y;
    float3 u = safeNormalize(cross(abs(s.y) > 0.99f ? float3(1, 0, 0) : float3(0, 1, 0), s));
    float3 incident = normalize(s + radius * (cos(phi) * u + sin(phi) * cross(s, u)));
    if (dot(incident, n) <= 0.f) return;
    float3 bent = refract(-incident, n, 1.f / 1.333f);
    float2 delta = (waterPath(bent) - waterPath(flat)) / waterPatch;
    for (uint layer = 0; layer < 3; ++layer) {
        float2 hit = (uv + delta * receiverDepths[layer]) * float(side) - 0.5f;
        int2 pixel = int2(floor(hit));
        float2 t = fract(hit);
        for (int k = 0; k < 4; ++k) {
            int2 offset = int2(k & 1, k >> 1);
            uint2 q = uint2(pixel + offset);
            if (any(q >= side)) continue;
            float2 w = mix(1.f - t, t, float2(offset));
            uint weight = uint(round(1024.f * w.x * w.y));
            atomic_fetch_add_explicit(flux + layer * side * side + q.y * side + q.x, weight, memory_order_relaxed);
        }
    }
}

kernel void resolveSun(const device uint* flux [[buffer(0)]], constant uint2& grid [[buffer(1)]],
                       texture2d<half, access::write> atlas [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    uint i = p.y * grid.x + p.x, n = grid.x * grid.x;
    float3 value = float3(flux[i], flux[i + n], flux[i + 2 * n]) / float(grid.y * grid.y * 1024);
    atlas.write(half4(half3(value), 1.h), p);
}

inline float focusedSun(float2 bed, float depth, constant Frame& f, texture2d<half> atlas) {
    if (f.water.y <= 0.f || f.sun.y <= 0.f || abs(f.camera.y - f.water.x) >= 90.f || depth >= 5.f) return 1.f;
    float2 slope = waterPath(refract(-f.sun.xyz, float3(0, 1, 0), 1.f / 1.333f));
    float2 uv = (bed - slope * depth - waterCenter(f, atlas.get_width())) / waterPatch + 0.5f;
    float2 margin = min(uv, 1.f - uv);
    float fade = smoothstep(0.037f, 0.148f, min(margin.x, margin.y));
    float3 energy = float3(atlas.sample(linearEdge, uv, level(0)).rgb);
    float result = mix(1.f, energy.x, saturate(depth / receiverDepths.x));
    result = mix(result, energy.y, smoothstep(receiverDepths.x, receiverDepths.y, depth));
    result = mix(result, energy.z, smoothstep(receiverDepths.y, receiverDepths.z, depth));
    return mix(1.f, result, fade * (1.f - smoothstep(receiverDepths.z, 5.f, depth)));
}

inline float3 oceanRadiance(float2 uv, float3 ray, float waterDepth, float bottomDistance, constant Frame& f,
                            texture2d<half> map, texture2d<half> albedo, depth2d<float> depth,
                            texture2d<half> clouds, texture2d<half> sky, texture3d<half> probes,
                            texture2d<half> flux, thread float3& normal) {
    float3 p = f.camera.xyz + waterDepth * ray;
    float time = f.camera.w;
    float sunCover = cloudShadow(p, f, probes);
    float footprint = 2.f * waterDepth * f.up.w * length(f.up.xyz);
    float3 n = waveNormal(p.xz, time, f.water.y, footprint / max(-ray.y, 0.046f), map);
    float scale = smoothstep(50.f, 1000.f, waterDepth);
    float2 offshore = field(map, p.xz * 0.0017f + float2(time * 0.002f, 0)).gr - 0.5f;
    float2 longSwell = field(map, p.xz * 0.00049f + float2(0.f, time * 0.00085f)).gb - 0.44f;
    n = normalize(n + float3(offshore.x, 0, offshore.y) * scale * 0.024f +
                  float3(longSwell.x, 0, longSwell.y) * scale * 0.036f);
    normal = n;
    float3 reflected = reflect(ray, n);
    reflected.y = max(reflected.y, 0.01f);
    float3 refracted = refract(ray, n, 1.f / 1.333f);

    // Screen-space refraction fades at the image boundary and rejects samples in front of the water.
    float2 base = float2(dot(n, normalize(f.right.xyz)), -dot(n - float3(0, 1, 0), normalize(f.up.xyz)));
    float2 edge = min(uv, 1.f - uv);
    float strength = smoothstep(0.f, 0.068f, min(edge.x, edge.y)) * saturate(bottomDistance - waterDepth);
    float2 warped = uv - base * (0.14f * strength);
    float z = depth.sample(pointEdge, warped);
    float3 floorP = f.camera.xyz + viewRay(warped, f) * viewDepth(z, f);
    if (floorP.y > f.water.x) {
        warped = uv;
        z = depth.sample(pointEdge, warped);
        floorP = f.camera.xyz + viewRay(uv, f) * viewDepth(z, f);
    }
    float h = z > 0.f ? max(0.001f, f.water.x - floorP.y) : 150.f;
    float path = h / max(-refracted.y, 0.15f);
    float3 bottom = float3(albedo.sample(linearEdge, warped).rgb);
    float2 sand = (p + refracted * path).xz;
    float focus = focusedSun(sand, h, f, flux);
    float3 trans = exp(-float3(0.98f, 0.228f, 0.158f) * (path + h * 0.74f) * f.water.z);
    float3 ambient = float3(0.006f, 0.078f, 0.118f);
    float3 through = bottom * trans * (0.3f + 0.75f * mix(1.f, focus, exp(-0.34f * h - footprint * 10.f)));
    through *= mix(0.52f, 1.f, sunCover) * solarTint(f) * float3(0.64f, 1.06f, 1.01f);
    through += ambient * (1.f - trans) * (0.61f + 0.63f * f.sun.y);
    float fresnel = 0.021f + 0.979f * pow5(1.f - saturate(dot(-ray, n)));
    float3 reflectedSky = scatteredLight(reflected, f, sky);
    // Reproject reflected sky directions into the visible portion of the cloud layer.
    float w = dot(reflected, f.forward.xyz);
    if (f.clouds.w > 0.f && w > 0.f && f.atmosphere.w == 0.f) {
        float2 screen = float2(dot(reflected, f.right.xyz) / dot(f.right.xyz, f.right.xyz),
                               -dot(reflected, f.up.xyz) / dot(f.up.xyz, f.up.xyz));
        float2 cloudUV = 0.5f + 0.5f * screen / w;
        float2 edgeDistance = min(cloudUV, 1.f - cloudUV);
        float coverage = smoothstep(0.f, 0.049f, min(edgeDistance.x, edgeDistance.y)) * (1.f - 0.58f * scale);
        float4 volume = float4(clouds.sample(linearEdge, cloudUV)) * coverage;
        reflectedSky = reflectedSky * (1.f - volume.a) + volume.rgb;
    }
    reflectedSky *= float3(0.51f, 0.68f, 0.77f);
    float3 halfVector = safeNormalize(f.sun.xyz - ray);
    float glint = pow(saturate(dot(n, halfVector)), 1650.f);
    through *= mix(1.f, 0.38f + 0.62f * sunCover, scale);
    float3 water = mix(through, reflectedSky, fresnel) + solarTint(f) * glint * 4.f * sunCover;
    float horizonSlope = 0.07f * smoothstep(0.f, 0.095f, -ray.y);
    float3 air = scatteredLight(float3(ray.x, horizonSlope, ray.z), f, sky);
    return mix(water, air, 1.f - exp(-waterDepth * f.atmosphere.x));
}
