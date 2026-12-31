inline half3 smoothedEdge(half3 own, float2 uv, float2 pixel, texture2d<half> hdr) {
    half a = luma(hdr.sample(pointEdge, uv - pixel).rgb);
    half b = luma(hdr.sample(pointEdge, uv + float2(pixel.x, -pixel.y)).rgb);
    half d = luma(hdr.sample(pointEdge, uv + float2(-pixel.x, pixel.y)).rgb);
    half e = luma(hdr.sample(pointEdge, uv + pixel).rgb);
    half hi = max(max(a, b), max(d, e)), lo = min(min(a, b), min(d, e));
    if (hi - lo <= max(0.032h, 0.18h * hi)) return own;
    half2 slope = half2(d + e - a - b, a + d - b - e);
    slope /= min(abs(slope.x), abs(slope.y)) + 0.042h * (a + b + d + e) + 0.004h;
    float2 step = float2(clamp(slope, -5.h, 5.h)) * pixel / 6.f;
    half3 along = 0.5h * (hdr.sample(linearEdge, uv - step).rgb + hdr.sample(linearEdge, uv + step).rgb);
    half level = luma(along);
    return level >= lo && level <= hi ? mix(own, along, 0.69h) : own;
}

inline half3 defocusedColor(half3 sharp, float2 uv, constant Defocus& lens, constant Frame& f,
                            texture2d<half> blurred, depth2d<float> depth) {
    float radius = abs(blurRadius(depth.sample(pointEdge, uv), lens, f));
    float2 step = (0.35f * radius * rsqrt(float(lens.taps)) + 0.5f) * float2(f.right.w, f.up.w);
    half4 soft = blurred.sample(linearEdge, uv - step) + blurred.sample(linearEdge, uv + step);
    soft += blurred.sample(linearEdge, uv + float2(step.x, -step.y));
    soft += blurred.sample(linearEdge, uv + float2(-step.x, step.y));
    soft *= 0.25h;
    return mix(sharp, soft.rgb, max(smoothstep(0.6h, 2.h, half(radius)), soft.a));
}

inline half3 printedFilm(half3 radiance, float2 uv, constant Frame& f, constant FilmResponse& film, half3 halo,
                         uint2 place) {
    if (film.lens.x > 0.f) radiance = mix(radiance, halo, half(film.lens.x));
    float2 p = (uv * 2.f - 1.f) * float2(length(f.right.xyz), length(f.up.xyz));
    half cos2 = 1.h / (1.h + half(dot(p, p)));
    float exposure = f.atmosphere.y * float(mix(1.h, cos2 * cos2, half(saturate(film.lens.z))));
    half3 c = half3(min(float3(max(0.h, radiance)) * exposure, 1024.f));
    c *= mix(half3(film.shadows.rgb), half3(film.highlights.rgb), smoothstep(0.03h, 0.9h, luma(c)));
    c = max(0.h, mix(half3(luma(c)), c, half(film.lens.w)));
    c = half3(min(powr(float3(c), film.shadows.w) * powr(0.18f, 1.f - film.shadows.w), 128.f));
    c = (c * (1.78h * c + 0.09h)) / (c * (1.78h * c + 0.78h) + 0.158h);
    if (film.lens.y > 0.f) {
        half level = luma(c), amplitude = 2.h * sqrt(saturate(level * (1.h - level)));
        half grain = half(filmGrain(place, film.highlights.a) * film.lens.y) * amplitude;
        c += grain * (sqrt(c) * 2.h + grain);
    }
    return saturate(c);
}

fragment half4 halfCompositeFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                     constant FilmResponse& film [[buffer(1)]],
                                     constant Defocus& lens [[buffer(2)]], texture2d<half> hdr [[texture(0)]],
                                     texture2d<half> halo [[texture(1)]], texture2d<half> blurred [[texture(2)]],
                                     depth2d<float> depth [[texture(3)]], texture2d<half> albedo [[texture(4)]],
                                     texture2d<half> normals [[texture(5)]], texture2d<half> effects [[texture(6)]],
                                     constant Fur* furs [[buffer(3)]]) {
    float2 uv = in.uv;
    half3 c = smoothedEdge(hdr.sample(pointEdge, uv).rgb, uv, float2(f.right.w, f.up.w), hdr);
    half4 glow = halo.sample(linearEdge, uv);
    if ((rasterFeatures & furFeature) && glow.a > 0.h)
        c = half3(furFringe<SpecializedRaster>(float3(c), uv, f, furs, hdr, depth, albedo, normals, effects));
    if (rasterFeatures & defocusFeature) c = defocusedColor(c, uv, lens, f, blurred, depth);
    return half4(printedFilm(c, uv, f, film, glow.rgb, uint2(in.position.xy)), 1.h);
}
