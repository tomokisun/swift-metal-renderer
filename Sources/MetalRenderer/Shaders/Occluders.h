struct OccluderRecord {
    float4 centerAndSquaredReach;
    uint firstCapsule, capsuleCount;
    float reach, skin;
};

struct OccluderTiles {
    uint side, columns, rows, unused;
    uint masks[1];

    uint around(float2 position) constant {
        uint2 tile = min(uint2(position) / side, uint2(columns, rows) - 1u);
        return masks[tile.y * columns + tile.x];
    }
};

struct SurroundingBodies {
    uint left, next, count;
    bool isTiled;

    static SurroundingBodies every(uint count) { return {0u, 0u, count, false}; }

    static SurroundingBodies among(uint mask) { return {mask, 0u, 0u, true}; }

    bool isEmpty() const thread { return isTiled ? left == 0u : next >= count; }

    uint take() thread {
        if (!isTiled) return next++;
        uint index = ctz(left);
        left &= left - 1u;
        return index;
    }
};

inline float openness(float3 p, float3 n, constant Frame& f, constant float4* sh, constant OccluderRecord* bodies,
                      constant float4* capsules, SurroundingBodies near, uint features) {
    if (near.isEmpty()) return 1.f;
    float4 glow = float4(0.f, 0.f, 0.f, 1.f);
    if (f.environment.w > 1.5f) {
        float3 luminance = float3(0.2126f, 0.7152f, 0.0722f);
        glow = float4(0.488602512f * float3(dot(sh[1].rgb, luminance), dot(sh[2].rgb, luminance),
                                            dot(sh[3].rgb, luminance)),
                      0.2820947918f * dot(sh[0].rgb, luminance));
    }
    float level = max(1.e-4f, dot(glow, float4(panoramaLocal(n, f), 1.f)));
    bool even = features & shadedLampsFeature;
    float open = 1.f;
    while (!near.isEmpty()) {
        OccluderRecord body = bodies[near.take()];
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
            float light = even ? 1.f : dot(glow, float4(panoramaLocal(d * inverse, f), 1.f)) / level;
            blocked += min(0.95f, share * clamp(light, 0.f, 3.f));
        }
        open *= exp(-blocked * (1.f - own));
    }
    return open;
}

struct BakedLamp {
    float4 positionAndRange;
    float luminance, radius, unused0, unused1;
};

struct BakedLight {
    float fill, lampCount, unused0, unused1;
    BakedLamp lamps[8];
};

inline float lampShowing(float3 p, float3 l, float lampDistance, float lampRadius, constant OccluderRecord* bodies,
                         constant float4* capsules, uint count) {
    float showing = 1.f;
    for (uint i = 0; i < count; ++i) {
        OccluderRecord body = bodies[i];
        float3 toBody = body.centerAndSquaredReach.xyz - p;
        float3 aside = toBody - l * clamp(dot(toBody, l), 0.f, lampDistance);
        if (dot(aside, aside) >= body.centerAndSquaredReach.w) continue;
        for (uint j = body.firstCapsule; j < body.firstCapsule + body.capsuleCount; ++j) {
            float4 start = capsules[2 * j], axis = capsules[2 * j + 1];
            float2 shape = float2(as_type<half2>(axis.w));
            float3 q = start.xyz - p;
            float along = dot(axis.xyz, l), ahead = dot(q, l), sine2 = dot(axis.xyz, axis.xyz) - along * along;
            float s = saturate((ahead * along - dot(q, axis.xyz)) / max(sine2, 1.e-5f));
            float t = ahead + s * along, radius = start.w + shape.x * s;
            float clearance = saturate(1.25f * t / radius - 0.25f);
            if (clearance <= 0.f || t >= lampDistance) continue;
            float gap = length(q + s * axis.xyz - t * l);
            float penumbra = max(lampRadius * t / lampDistance, 0.1f * radius);
            if (gap >= radius + penumbra) continue;
            float covered = smoothstep(-penumbra, penumbra, radius - gap) -
                            smoothstep(-penumbra, penumbra, -radius - gap);
            showing *= 1.f - covered * clearance;
        }
    }
    return showing;
}

inline float bakedLightLeft(float3 p, float3 n, float open, constant BakedLight& light,
                            constant OccluderRecord* bodies, constant float4* capsules, uint count) {
    float whole = max(light.fill, 1.e-6f), left = whole * open;
    for (uint i = 0; i < uint(light.lampCount); ++i) {
        BakedLamp lamp = light.lamps[i];
        float3 delta = lamp.positionAndRange.xyz - p;
        float d2 = dot(delta, delta), range2 = square(lamp.positionAndRange.w), inverse = rsqrt(max(d2, 1.e-6f));
        float facing = dot(delta, n) * inverse;
        if (d2 >= range2 || facing <= 0.f) continue;
        float received = lamp.luminance * facing * square(1.f - square(d2 / range2)) / max(d2, 0.001f);
        whole += received;
        left += received *
                lampShowing(p, delta * inverse, d2 * inverse, lamp.radius, bodies, capsules, count);
    }
    return left / whole;
}
