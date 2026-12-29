// Single scattering in a spherical atmosphere. Units are kilometres. The small
// diffuse return term approximates energy from higher-order scattering.
constant float3 rayleighBeta = float3(0.005802f, 0.013558f, 0.0331f);
constant float3 ozoneBeta = float3(0.00065f, 0.00188f, 0.000085f);
constant float earthRadius = 6371.f;

inline float3 airProfile(float altitude, float3 profile) {
    float h = max(0.f, altitude);
    return profile * float3(exp(-h / 8.f), exp(-h / 1.2f), saturate(1.f - abs(h - 25.f) / 15.f));
}

inline float3 extinction(float3 density) {
    return rayleighBeta * density.x + 0.00444f * density.y + ozoneBeta * density.z;
}

inline float atmosphereExit(float h, float mu) {
    float b = (earthRadius + h) * mu;
    return sqrt(b * b + (90.f - h) * (2.f * earthRadius + 90.f + h)) - b;
}

inline float heightAlong(float h, float mu, float distance) {
    float radius = earthRadius + h;
    float change = distance * (distance + 2.f * radius * mu);
    return h + change / (radius + sqrt(radius * radius + change));
}

inline float3 toSun(float h, float mu, float3 profile) {
    if (mu < 0.f && square(earthRadius + h) * (1.f - square(mu)) < square(earthRadius)) return 0.f;
    float extent = atmosphereExit(h, mu);
    float3 optical = 0.f;
    for (uint j = 0; j < 10; ++j) {
        float t = (float(j) + 0.5f) * 0.1f;
        float height = heightAlong(h, mu, extent * t * t);
        optical += airProfile(height, profile) * (0.2f * t * extent);
    }
    return exp(-extinction(optical));
}

kernel void integrateAtmosphere(texture2d<half, access::write> target [[texture(0)]],
                                constant Frame& f [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    float2 uv = (float2(p) + 0.5f) / float2(target.get_width(), target.get_height());
    float vy = square(uv.y), sy = f.sun.y;
    float cosine = clamp(sy * vy + sqrt(max(0.f, (1.f - sy * sy) * (1.f - vy * vy))) * cos(pi * uv.x), -1.f, 1.f);
    float phaseR = (3.f / (16.f * pi)) * (1.f + cosine * cosine);
    const float g = 0.79f;
    float phaseM = (1.f - g * g) / (4.f * pi * pow(1.f + g * g - 2.f * g * cosine, 1.5f));
    float altitude = f.sky.w;
    float extent = atmosphereExit(altitude, vy);
    float3 trans = 1.f, radiance = 0.f;
    for (uint i = 0; i < 24; ++i) {
        float t = (float(i) + 0.5f) / 24.f;
        float distance = extent * t * t, step = t * extent / 12.f;
        float h = heightAlong(altitude, vy, distance);
        float mu = (sy * (earthRadius + altitude) + distance * cosine) / (earthRadius + h);
        float3 sun = toSun(h, mu, f.sky.xyz);
        float3 rho = airProfile(h, f.sky.xyz);
        float3 optical = extinction(rho);
        float3 inScatter = (rayleighBeta * (rho.x * phaseR) + 0.00399f * rho.y * phaseM) * sun;
        float3 multi = float3(0.016f, 0.022f, 0.034f) * smoothstep(-0.035f, 0.32f, mu);
        inScatter += (rayleighBeta * rho.x + 0.00399f * rho.y) * multi;
        float3 segment = exp(-optical * step);
        radiance += trans * inScatter * (1.f - segment) / max(optical, 1.e-9f);
        trans *= segment;
    }
    float3 color = radiance * float3(11.1f, 10.9f, 10.4f) * max(0.f, f.illumination.x);
    target.write(half4(half3(color), 1.h), p);
}

inline float3 scatteredLight(float3 ray, constant Frame& f, texture2d<half> sky) {
    if (f.environment.w > 1.5f) return environmentRadiance(ray, f, sky, 0.f);
    if (f.environment.w > 0.f) return f.environment.xyz;
    float len2 = dot(ray.xz, ray.xz) * dot(f.sun.xz, f.sun.xz);
    float cosine = clamp(dot(ray.xz, f.sun.xz) * rsqrt(max(len2, 1.e-12f)), -1.f, 1.f);
    float2 uv = float2(acos(cosine) / pi, sqrt(saturate(ray.y)));
    float3 radiance = float3(sky.sample(linearEdge, uv, level(0)).xyz);
    return radiance * exp(5.f * min(ray.y, 0.f));
}
