struct OccluderRecord {
    float4 centerAndSquaredReach;
    uint firstCapsule, capsuleCount;
    float reach, skin;
};

inline float openness(float3 p, float3 n, constant Frame& f, constant float4* sh, constant OccluderRecord* bodies,
                      constant float4* capsules, uint count) {
    float4 glow = float4(0.f, 0.f, 0.f, 1.f);
    if (f.environment.w > 1.5f) {
        float3 luminance = float3(0.2126f, 0.7152f, 0.0722f);
        glow = float4(0.488602512f * float3(dot(sh[1].rgb, luminance), dot(sh[2].rgb, luminance),
                                            dot(sh[3].rgb, luminance)),
                      0.2820947918f * dot(sh[0].rgb, luminance));
    }
    float level = max(1.e-4f, dot(glow, float4(panoramaLocal(n, f), 1.f)));
    float open = 1.f;
    for (uint i = 0; i < count; ++i) {
        OccluderRecord body = bodies[i];
        float3 away = p - body.centerAndSquaredReach.xyz;
        if (dot(away, away) >= body.centerAndSquaredReach.w) continue;
        float blocked = 0.f, own = 0.f;
        for (uint j = body.firstCapsule; j < body.firstCapsule + body.capsuleCount; ++j) {
            float4 start = capsules[2 * j], axis = capsules[2 * j + 1];
            float2 shape = float2(as_type<half2>(axis.w));
            float3 q = p - start.xyz;
            float t = saturate(dot(q, axis.xyz) * shape.y);
            float3 d = t * axis.xyz - q;
            float radius = start.w + shape.x * t, gap2 = dot(d, d);
            float fade = 1.f - gap2 / square(radius * body.reach);
            if (fade <= 0.f) continue;
            float inverse = rsqrt(max(gap2, 1.e-8f)), facing = dot(d, n) * inverse;
            if (facing <= 0.f) {
                float gap = gap2 * inverse - radius;
                own = max(own, saturate(2.f - gap / body.skin) * saturate(-2.5f * facing - 0.5f));
                continue;
            }
            float extent = rsqrt(shape.y), share = facing * min(1.f, square(radius * inverse)) * fade;
            share *= 1.f + 1.3f * extent * inverse / (extent * inverse + 1.f);
            float light = dot(glow, float4(panoramaLocal(d * inverse, f), 1.f)) / level;
            blocked += min(0.95f, share * clamp(light, 0.f, 3.f));
        }
        open *= exp(-blocked * (1.f - own));
    }
    return open;
}
