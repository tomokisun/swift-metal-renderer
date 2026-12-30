inline float3 sunColor(float3 s) {
    float day = smoothstep(0.025f, 0.62f, s.y);
    float fade = smoothstep(-0.095f, 0.035f, s.y);
    return mix(float3(1.f, 0.415f, 0.145f), float3(1.f, 0.965f, 0.885f), sqrt(day)) * fade;
}

inline float3 solarTint(constant Frame& f) {
    return f.environment.w > 0.f ? sunColor(f.sun.xyz) : f.solar.rgb * smoothstep(-0.025f, 0.02f, f.sun.y);
}

inline float3 horizonColor(float3 ray, float3 s) {
    float facing = saturate(0.5f + 0.5f * dot(s, ray));
    float3 dawn = mix(float3(1.53f, 0.62f, 0.20f), float3(2.55f, 1.12f, 0.42f), facing * facing);
    float3 noon = mix(float3(0.54f, 0.68f, 0.86f), float3(1.13f, 1.28f, 1.42f), facing * facing);
    return mix(dawn, noon, smoothstep(0.04f, 0.38f, s.y));
}

inline float3 airlight(float3 ray, float haze, constant Frame& f) {
    if (f.hazeAwayAndPresence.w > 0.f) {
        float facing = saturate(0.5f + 0.5f * dot(f.sun.xyz, ray));
        return mix(f.hazeAwayAndPresence.rgb, f.hazeToward.rgb, facing * facing);
    }
    return mix(float3(0.238f, 0.308f, 0.452f), horizonColor(ray, f.sun.xyz), haze * haze);
}

inline float3 skyRadiance(float3 ray, constant Frame& f, texture2d<half> map, texture2d<half> sky) {
    float3 col = scatteredLight(ray, f, sky);
    float sunset = (1.f - smoothstep(0.014f, 0.20f, f.sun.y)) * smoothstep(-0.1f, 0.04f, f.sun.y);
    float low = exp(-max(ray.y, 0.f) * 9.5f);
    float facing = 0.5f + 0.5f * dot(f.sun.xyz, ray);
    float3 twilight = float3(1.12f, 0.36f, 0.102f) * low * (0.45f + 1.1f * facing);
    col += (twilight + float3(0.032f, 0.072f, 0.146f)) * sunset * f.illumination.x;
    float mu = dot(ray, f.sun.xyz);
    float disk =
        smoothstep(cos(max(0.0005f, f.illumination.y * 1.15f)), cos(max(0.0002f, f.illumination.y * 0.9f)), mu);
    col += solarTint(f) * (disk * 34.f + 0.0014f / max(0.00025f, 1.00019f - mu)) * f.illumination.x;
    if (ray.y > 0.007f) {
        float2 p = ray.xz / (ray.y + 0.037f) * float2(0.015f, 0.041f) + f.camera.xz * 0.000015f;
        float4 a = field(map, p - f.options.xy * 0.00003f);
        float2 warped = float2(p.x - 0.18f * p.y, p.y * 1.43f) + 0.029f * (a.gb - 0.5f);
        float4 b = field(map, warped * 2.38f - f.options.xy * 0.00011f);
        float wisps = a.g * 0.56f + b.g * 0.29f + 0.11f * a.r + 0.047f * b.b;
        float cirrus = smoothstep(0.552f, 0.839f, wisps);
        float3 light = mix(float3(0.32f, 0.31f, 0.29f), float3(0.42f, 0.17f, 0.087f), sunset);
        col += light * cirrus * smoothstep(0.045f, 0.14f, ray.y) * f.illumination.x;
    }
    return col;
}

inline float cloudShadow(float3 world, constant Frame& f, texture3d<half> probes) {
    if (f.clouds.z <= 0.f || f.clouds.w <= 0.f || world.y >= f.clouds.x + f.clouds.y || f.sun.y <= 0.f) return 1.f;
    float3 p = (world - float3(f.options.x, f.clouds.x, f.options.y)) / f.clouds.y;
    if (p.y < 0.f) p += f.sun.xyz * (-p.y / f.sun.y);
    return 0.16f + 0.84f * probeAt(weatherPosition(p, f), f.volume.x, probes, 0.45f).x;
}

inline float opticalDepth(float3 p, float3 sun, constant Frame& f, texture3d<half> shape, texture3d<half> noise,
                          texture3d<half> probes) {
    // Resolve sharp shadows near the sample, then use the preintegrated tail.
    float tail = probeAt(p + sun * 0.115f, f.volume.x, probes, 0.f).y;
    if (tail > 8.f) return tail;
    float previous = 0.f;
    float tau = 0.f;
    for (int k = 1; k <= 4; ++k) {
        float end = 0.115f * square(float(k) * 0.25f);
        float3 q = p + sun * ((end + previous) * 0.5f);
        tau += densityAt(q, f.volume.xy, shape, noise) * (end - previous);
        if (tau * f.volume.w > 7.f) break;
        previous = end;
    }
    return tau * f.volume.w + tail;
}

inline half4 integrateClouds(float3 origin, float3 ray, float distance, float offset, constant Frame& f,
                             texture3d<half> noise, texture2d<half> sky, texture3d<half> shape,
                             texture3d<half> probes, constant half4* network) {
    if (f.clouds.z <= 0.f || f.clouds.w <= 0.f) return 0.h;
    float3 sun = f.sun.xyz;
    float3 eye = (origin - float3(f.options.x, f.clouds.x, f.options.y)) / f.clouds.y;
    float dy = abs(ray.y) > 1.e-6f ? ray.y : 1.e-6f;
    float first = -eye.y / dy, last = (1.f - eye.y) / dy;
    float start = max(0.f, min(first, last));
    float stop = min(min(max(first, last), distance / f.clouds.y), 29.f);
    if (start >= stop) return 0.h;

    float mu = clamp(dot(ray, sun), -1.f, 1.f);
    float phase = dropletPhase(mu);
    float3 warm = solarTint(f) * (0.268f * f.illumination.x);
    float sunset = 1.f - smoothstep(0.01f, 0.36f, sun.y);
    float3 ambient = mix(float3(0.41f, 0.56f, 0.86f), float3(0.173f, 0.25f, 0.485f), sunset);
    ambient *= f.illumination.x;
    float3 fog = mix(scatteredLight(ray, f, sky), ambient * 0.65f, smoothstep(0.f, 0.22f, -ray.y));
    float3 accumulated = 0.f;
    float transmission = 1.f;
    float t = start;
    int limit = int(f.options.z) * 2;
    for (int i = 0; i < limit && transmission > 0.006f && t < stop; ++i) {
        float spacing = (0.285f + 0.075f * t + 0.009f * t * t) / f.options.z;
        float ds = min(stop - t, spacing);
        float3 p = weatherPosition(eye + (t + ds * offset) * ray, f);
        float sd = boundaryAt(p, f.volume.x, shape);
        if (sd <= -0.055f) {
            t += max(ds, min(0.20f, (-sd - 0.031f) * 0.55f));
            continue;
        }
        float d = boundaryDensity(p, sd, f.volume.xy, noise);
        if (d > 0.001f) {
            if (sd > 0.05f) ds = min(stop - t, max(ds, min(0.038f, 0.52f * sd)));
            float tau = opticalDepth(p, sun, f, shape, noise, probes);
            float direct = exp(-tau) * phase;
            float2 indirect = 0.f;
            if (f.volume.z == 1.f) {
                CloudFeatures features = featuresAt(p, ray, d, sd, f, probes);
                indirect = evaluateCloudNetwork(features, network);
            } else if (f.volume.z == 2.f) {
                indirect = float2(0.8f * exp(-0.15f * tau) + 0.18f, 0.23f + 0.4f * p.y);
            }
            float3 source = warm * (1.26f * direct + indirect.x) + ambient * (0.058f + 1.08f * indirect.y);
            float haze = 1.f - exp(-max(0.f, t - 0.28f) * (f.volume.y > 0.f ? 0.062f : 0.109f));
            source = mix(source, fog, haze);
            float opacity = 1.f - exp(-ds * d * f.volume.w);
            accumulated += source * (transmission * opacity);
            transmission *= 1.f - opacity;
        }
        t += ds;
    }
    return half4(half3(accumulated), half(1.f - transmission));
}

fragment half4 cloudFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                             constant half4* network [[buffer(1)]], texture3d<half> shape [[texture(0)]],
                             texture3d<half> noise [[texture(1)]], depth2d<float> depth [[texture(2)]],
                             texture2d<half> sky [[texture(3)]], texture3d<half> probes [[texture(4)]]) {
    float3 v = viewRay(in.uv, f);
    float3 ray = normalize(v);
    float depthZ = depth.sample(pointEdge, in.uv);
    float distance = depthZ > 0.f ? viewDepth(depthZ, f) * length(v) : 1.e7f;
    return integrateClouds(f.camera.xyz, ray, distance, interleaved(in.position.xy), f, noise, sky, shape, probes,
                           network);
}
