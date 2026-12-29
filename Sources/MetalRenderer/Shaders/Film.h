struct FilmResponse {
    float4 lens;       // diffusion, grain, optical falloff, saturation
    float4 shadows;    // shadow balance, contrast (zero bypasses the print)
    float4 highlights; // highlight balance, exposure time stamp
};

kernel void integrateGate(texture2d<half> source [[texture(0)]], texture2d<half, access::write> gate [[texture(1)]],
                          uint2 p [[thread_position_in_grid]]) {
    float2 uv = (float2(p) + 0.5f) / float2(gate.get_width(), gate.get_height());
    float3 c = float3(source.sample(linearEdge, uv, level(0)).rgb);
    gate.write(half4(half3(clamp(c, 0.f, 65504.f)), 1.h), p);
}

inline float filmGrain(uint2 p, float time) {
    // A triangular distribution gives zero mean. Use the same grain for all
    // color channels and for every refinement of a paused frame.
    uint t = as_type<uint>(time);
    uint2 seed = uint2(p.x * 0x9e3779b9u, p.y * 0x85ebca6bu) ^ uint2(t, t * 0x27d4eb2du);
    seed ^= seed.yx * uint2(0x7feb352du, 0x846ca68bu);
    seed ^= seed >> 16u;
    seed *= uint2(0x7feb352du, 0x846ca68bu);
    seed ^= seed >> 15u;
    return (float(seed.x >> 8u) + float(seed.y >> 8u)) / 16777216.f - 1.f;
}

inline float3 printFilm(float3 radiance, float2 uv, constant Frame& f, constant FilmResponse& film,
                        texture2d<half> pyramid) {
    if (film.lens.x > 0.f) {
        constexpr sampler lensSampler(coord::normalized, address::clamp_to_edge, filter::linear,
                                      mip_filter::linear);
        // A normalized sum of blur radii conserves a uniform field. Bright
        // sources spread in linear light before the shoulder compresses them.
        float scale = log2(max(0.25f, float(pyramid.get_height()) / 540.f));
        float3 halo = 0.f;
        for (uint axis = 0; axis < 4; ++axis) {
            float2 d = float2((axis & 1u) ? 1.f : -1.f, (axis & 2u) ? 1.f : -1.f);
            float2 offset = d * 0.00165f * float2(float(pyramid.get_height()) / pyramid.get_width(), 1.f);
            halo += float3(pyramid.sample(lensSampler, uv + offset, level(scale + 1.25f)).rgb) * 0.115f;
            halo += float3(pyramid.sample(lensSampler, uv + offset * 4.f, level(scale + 3.1f)).rgb) * 0.085f;
            halo += float3(pyramid.sample(lensSampler, uv + offset * 13.f, level(scale + 4.9f)).rgb) * 0.05f;
        }
        radiance = mix(radiance, halo, film.lens.x);
    }
    float2 p = (uv * 2.f - 1.f) * float2(length(f.right.xyz), length(f.up.xyz));
    float cos2 = 1.f / (1.f + dot(p, p));
    float3 c = max(0.f, radiance) * f.atmosphere.y * mix(1.f, cos2 * cos2, saturate(film.lens.z));
    float lum = luma(c);
    c *= mix(film.shadows.rgb, film.highlights.rgb, smoothstep(0.03f, 0.9f, lum));
    c = max(0.f, mix(float3(luma(c)), c, film.lens.w));
    // A linear toe and gentle per-channel shoulder, in the display's linear primaries.
    c = 0.18f * pow(c / 0.18f, float3(film.shadows.w));
    c = (c * (1.78f * c + 0.09f)) / (c * (1.78f * c + 0.78f) + 0.158f);
    if (film.lens.y > 0.f) {
        uint2 pixel =
            uint2(uv * float2(pyramid.get_width(), pyramid.get_height()) * (film.lens.x > 0.f ? 2.f : 1.f));
        float amplitude = 2.f * sqrt(saturate(luma(c) * (1.f - luma(c))));
        float grain = filmGrain(pixel, film.highlights.a) * (amplitude * film.lens.y);
        c += grain * (sqrt(c) * 2.f + grain);
    }
    return saturate(c);
}
