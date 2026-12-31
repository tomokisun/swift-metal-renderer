inline half luma(half3 c) {
    return dot(c, half3(0.2126h, 0.7152h, 0.0722h));
}

fragment half4 halfDefocusSourceFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                         constant Defocus& lens [[buffer(1)]], texture2d<half> hdr [[texture(0)]],
                                         depth2d<float> depth [[texture(1)]]) {
    float2 pixel = 1.f / float2(hdr.get_width(), hdr.get_height());
    float4 raw = depth.gather(pointEdge, in.uv).wzxy;
    float atInfinity = (lens.inverseDistance - f.sun.w / f.forward.w) * lens.pixelsPerInverseMeter;
    half4 radii = half4(clamp(atInfinity - raw * (lens.pixelsPerInverseMeter / f.forward.w), -lens.largestRadius,
                              lens.largestRadius));
    half nearest = min(min(radii.x, radii.y), min(radii.z, radii.w)), exposure = half(f.atmosphere.y), total = 0.h;
    half4 shares = saturate(1.h - abs(radii - nearest));
    half3 sum = 0.h;
    for (uint i = 0; i < 4; ++i) {
        half3 color = hdr.sample(pointEdge, in.uv + (float2(i & 1u, i >> 1u) - 0.5f) * pixel).rgb;
        half weight = shares[i] / (1.h + luma(color) * exposure);
        sum += color * weight;
        total += weight;
    }
    return half4(sum / total, nearest * 0.5h);
}

constant float cosineOfGoldenAngle = -0.737366696f, sineOfGoldenAngle = 0.675492676f;

fragment half4 halfDefocusFragment(Screen in [[stage_in]], constant Defocus& lens [[buffer(1)]],
                                   texture2d<half> source [[texture(0)]], texture2d<half> tiles [[texture(1)]]) {
    float2 pixel = 1.f / float2(source.get_width(), source.get_height());
    half4 center = source.sample(pointEdge, in.uv);
    int2 tile = int2(in.position.xy) / int(defocusTile), last = int2(tiles.get_width(), tiles.get_height()) - 1;
    half near = 0.h;
    for (int y = -1; y <= 1; ++y)
        for (int x = -1; x <= 1; ++x)
            near = max(near, tiles.read(uint2(clamp(tile + int2(x, y), int2(0), last))).r);
    half reach = max(center.a, near);
    if (reach < 0.5h) return half4(half3(blurredNeighbors(float3(center.rgb), in.uv, pixel, source)), 0.h);
    bool isNear = center.a < -0.5h;
    float4 back = float4(float3(center.rgb), 1.f) * (isNear ? 1.e-3f : 1.f), front = 0.f;
    uint taps = lens.tapsWithin(float(reach));
    float2 toward = float2(1.f, 0.f), farthest = float(reach) * pixel;
    half perTap = 1.h / half(taps);
    for (uint i = 0; i < taps; ++i) {
        half share = sqrt((half(i) + 0.5h) * perTap), away = reach * share;
        half4 tap = source.sample(pointEdge, in.uv + toward * (farthest * float(share)));
        toward = float2(cosineOfGoldenAngle * toward.x - sineOfGoldenAngle * toward.y,
                        sineOfGoldenAngle * toward.x + cosineOfGoldenAngle * toward.y);
        half behind = isNear ? saturate(tap.a - center.a - 0.5h)
                             : saturate(min(tap.a, center.a) - away + 1.h) * saturate(2.h * tap.a - 0.5h);
        back += float4(half4(tap.rgb, 1.h) * behind);
        half ahead = saturate(-tap.a - away + 1.h) / max(1.h, square(tap.a));
        front += float4(half4(tap.rgb, 1.h) * ahead);
    }
    half cover = half(saturate(front.w * square(float(reach)) * float(perTap)));
    half3 color = mix(half3(back.rgb / back.w), half3(front.rgb / max(front.w, 1.e-4f)), cover);
    return half4(color, cover);
}
