struct Defocus {
    float inverseDistance, pixelsPerInverseMeter, largestRadius;
    uint taps;
    float tapsPerArea;

    uint tapsWithin(float radius) constant {
        return tapsPerArea > 0.f ? min(taps, uint(square(radius) * tapsPerArea) + 7u) : taps;
    }
};

constant uint defocusTile = 16u;

inline float blurRadius(float raw, constant Defocus& lens, constant Frame& f) {
    float radius = (lens.inverseDistance - (raw + f.sun.w) / f.forward.w) * lens.pixelsPerInverseMeter;
    return clamp(radius, -lens.largestRadius, lens.largestRadius);
}

fragment half4 defocusSourceFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                     constant Defocus& lens [[buffer(1)]], texture2d<half> hdr [[texture(0)]],
                                     depth2d<float> depth [[texture(1)]]) {
    float2 pixel = 1.f / float2(hdr.get_width(), hdr.get_height());
    float3 colors[4];
    float radii[4], nearest = lens.largestRadius;
    for (uint i = 0; i < 4; ++i) {
        float2 uv = in.uv + (float2(i & 1u, i >> 1u) - 0.5f) * pixel;
        colors[i] = float3(hdr.sample(pointEdge, uv).rgb);
        radii[i] = blurRadius(depth.sample(pointEdge, uv), lens, f);
        nearest = min(nearest, radii[i]);
    }
    float4 sum = 0.f;
    for (uint i = 0; i < 4; ++i) {
        float weight = saturate(1.f - abs(radii[i] - nearest)) / (1.f + luma(colors[i]) * f.atmosphere.y);
        sum += float4(colors[i], 1.f) * weight;
    }
    return half4(half3(sum.rgb / sum.w), half(nearest * 0.5f));
}

kernel void measureNearDefocus(texture2d<half> source [[texture(0)]],
                               texture2d<half, access::write> tiles [[texture(1)]],
                               uint2 p [[thread_position_in_grid]]) {
    uint2 size = uint2(source.get_width(), source.get_height()), corner = p * defocusTile;
    half reach = 0.h;
    for (uint y = 0; y < defocusTile; ++y)
        for (uint x = 0; x < defocusTile; ++x)
            reach = max(reach, -source.read(min(corner + uint2(x, y), size - 1u)).a);
    tiles.write(half4(reach), p);
}

inline float3 blurredNeighbors(float3 sharp, float2 uv, float2 pixel, texture2d<half> source) {
    float4 sum = 0.f;
    for (uint i = 0; i < 4; ++i) {
        float2 corner = float2(i & 1u ? 2.f : -2.f, i & 2u ? 2.f : -2.f);
        float4 tap = float4(source.sample(pointEdge, uv + corner * pixel));
        sum += float4(tap.rgb, 1.f) * saturate(tap.a - 0.5f);
    }
    return sum.w > 0.f ? sum.rgb / sum.w : sharp;
}

fragment half4 defocusFragment(Screen in [[stage_in]], constant Defocus& lens [[buffer(1)]],
                               texture2d<half> source [[texture(0)]], texture2d<half> tiles [[texture(1)]]) {
    float2 pixel = 1.f / float2(source.get_width(), source.get_height());
    float4 center = float4(source.sample(pointEdge, in.uv));
    int2 tile = int2(in.position.xy) / int(defocusTile), last = int2(tiles.get_width(), tiles.get_height()) - 1;
    float near = 0.f;
    for (int y = -1; y <= 1; ++y)
        for (int x = -1; x <= 1; ++x)
            near = max(near, float(tiles.read(uint2(clamp(tile + int2(x, y), int2(0), last))).r));
    float reach = max(center.a, near);
    bool isNear = center.a < -0.5f;
    if (reach < 0.5f) return half4(half3(blurredNeighbors(center.rgb, in.uv, pixel, source)), 0.h);
    float4 back = float4(center.rgb, 1.f) * (isNear ? 1.e-3f : 1.f), front = 0.f;
    uint taps = lens.tapsWithin(reach);
    for (uint i = 0; i < taps; ++i) {
        float share = (float(i) + 0.5f) / float(taps), away = reach * sqrt(share), angle = float(i) * 2.39996f;
        float4 tap = float4(source.sample(pointEdge, in.uv + float2(cos(angle), sin(angle)) * away * pixel));
        float spread = saturate(min(tap.a, center.a) - away + 1.f) * saturate(2.f * tap.a - 0.5f);
        back += float4(tap.rgb, 1.f) * (isNear ? saturate(tap.a - center.a - 0.5f) : spread);
        front += float4(tap.rgb, 1.f) * saturate(-tap.a - away + 1.f) / max(1.f, square(tap.a));
    }
    float cover = saturate(front.w * square(reach) / float(taps));
    float3 color = mix(back.rgb / back.w, front.rgb / max(front.w, 1.e-4f), cover);
    return half4(half3(color), half(cover));
}

inline float3 defocused(float3 sharp, float2 uv, constant Defocus& lens, constant Frame& f, texture2d<half> blurred,
                        depth2d<float> depth) {
    float radius = abs(blurRadius(depth.sample(pointEdge, uv), lens, f));
    float2 step = (0.35f * radius / sqrt(float(lens.taps)) + 0.5f) * float2(f.right.w, f.up.w);
    float4 soft = 0.f;
    for (uint i = 0; i < 4; ++i) {
        float2 corner = float2(i & 1u ? 1.f : -1.f, i & 2u ? 1.f : -1.f);
        soft += 0.25f * float4(blurred.sample(linearEdge, uv + step * corner));
    }
    return mix(sharp, soft.rgb, max(smoothstep(0.6f, 2.f, radius), soft.a));
}

fragment half4 focusedFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                               constant Defocus& lens [[buffer(1)]], texture2d<half> hdr [[texture(0)]],
                               texture2d<half> blurred [[texture(1)]], depth2d<float> depth [[texture(2)]]) {
    float3 sharp = float3(hdr.read(uint2(in.position.xy)).rgb);
    return half4(half3(defocused(sharp, in.uv, lens, f, blurred, depth)), 1.h);
}
