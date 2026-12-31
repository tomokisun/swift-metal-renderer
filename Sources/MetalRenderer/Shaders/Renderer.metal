#include <metal_stdlib>
using namespace metal;
#include "Shared.h"
#include "Noise.h"
#include "Materials.h"
#include "FurSurface.h"
#include "Environment.h"
#include "ScatteringSky.h"
#include "CloudField.h"
#include "Atmosphere.h"
#include "CloudTransport.h"
#include "Ocean.h"
#include "Occluders.h"
#include "Plate.h"
#include "Skylight.h"
#include "Lighting.h"
#include "Daylight.h"

vertex Screen fullscreen(uint i [[vertex_id]]) {
    float2 uv = float2((i << 1u) & 2u, i & 2u);
    return {float4(uv * float2(2, -2) + float2(-1, 1), 0.f, 1.f), uv};
}

inline float luma(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}
inline float3 tonemap(float3 x) {
    x *= 0.84f;
    return saturate(x * (2.51f * x + 0.03f) / (x * (2.43f * x + 0.59f) + 0.14f));
}
#include "Film.h"
#include "Upscaling.h"
#include "Defocus.h"
#include "HalfDefocus.h"

// Edge-directed antialiasing on the linear HDR image.
inline float3 smoothedEdge(float3 c, float2 uv, float2 pixel, texture2d<half> hdr) {
    float a = luma(float3(hdr.sample(linearEdge, uv - pixel).rgb));
    float b = luma(float3(hdr.sample(linearEdge, uv + float2(pixel.x, -pixel.y)).rgb));
    float d = luma(float3(hdr.sample(linearEdge, uv + float2(-pixel.x, pixel.y)).rgb));
    float e = luma(float3(hdr.sample(linearEdge, uv + pixel).rgb));
    float hi = max(max(a, b), max(d, e)), lo = min(min(a, b), min(d, e));
    if (hi - lo > max(0.032f, 0.18f * hi)) {
        float2 dir = float2(d + e - a - b, a + d - b - e);
        dir /= min(abs(dir.x), abs(dir.y)) + 0.042f * (a + b + d + e) + 0.004f;
        dir = clamp(dir, -5.f, 5.f) * pixel;
        float3 aa = 0.5f * (float3(hdr.sample(linearEdge, uv - dir / 6.f).rgb) +
                            float3(hdr.sample(linearEdge, uv + dir / 6.f).rgb));
        if (luma(aa) >= lo && luma(aa) <= hi) c = mix(c, aa, 0.69f);
    }
    return c;
}

template <typename Raster>
fragment half4 compositeFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                 constant FilmResponse& film [[buffer(1)]], constant Defocus& lens [[buffer(2)]],
                                 texture2d<half> hdr [[texture(0)]], texture2d<half> pyramid [[texture(1)]],
                                 texture2d<half> blurred [[texture(2)]], depth2d<float> depth [[texture(3)]],
                                 texture2d<half> albedo [[texture(4)]], texture2d<half> normals [[texture(5)]],
                                 texture2d<half> effects [[texture(6)]], constant Fur* furs [[buffer(3)]]) {
    float2 uv = in.uv, pixel = float2(f.right.w, f.up.w);
    float3 c = float3(hdr.sample(linearEdge, uv).rgb);
    if (f.atmosphere.w > 0.f) return half4(half3(c), 1.h);
    if (Raster::features() & gatheredFeature) {
        float4 light = float4(hdr.sample(pointEdge, uv));
        c = light.rgb / max(light.a, 1.e-3f);
    } else {
        c = smoothedEdge(c, uv, pixel, hdr);
    }
    float4 halo = Raster::features() & gatheredHaloFeature ? float4(pyramid.sample(linearEdge, uv)) : float4(1.f);
    if ((Raster::features() & furFeature) && halo.a > 0.f)
        c = furFringe<Raster>(c, uv, f, furs, hdr, depth, albedo, normals, effects);
    if (Raster::features() & defocusFeature) c = defocused(c, uv, lens, f, blurred, depth);
    if (Raster::features() & gatheredHaloFeature)
        return half4(half3(printFilm(c, uv, f, film, halo.rgb, 1.f / pixel)), 1.h);
    if (film.shadows.w > 0.f) return half4(half3(printFilm(c, uv, f, film, pyramid)), 1.h);
    float2 r = (uv - 0.5f);
    c *= f.atmosphere.y * (1.04f - 0.32f * dot(r, r));
    c = tonemap(c);
    c += (interleaved(in.position.xy) - 0.5f) * 0.004f;
    return half4(half3(saturate(c)), 1.h);
}

#include "HalfPrint.h"

using CompositeFragment = decltype(compositeFragment<PlainRaster>);
template [[host_name("compositeFragment")]] fragment CompositeFragment compositeFragment<PlainRaster>;
template [[host_name("specializedCompositeFragment")]] fragment CompositeFragment
    compositeFragment<SpecializedRaster>;

#if !defined(__APPLE_EMBEDDED_SIMULATOR__)
#include <metal_raytracing>
#include "Scattering.h"
#include "PathTracing.h"
#include "Temporal.h"
#endif
