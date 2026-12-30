struct Plate {
    float4 rightAndHalfWidth, upAndHalfHeight, forwardAndReach;
    float4 gateCenterAndHalfWidth;
    float3 gateRight, gateUp, gridLow, gridSpan;
    uint3 gridCounts;
    float bounce, swayNearness, stance;
    uint usesBodies;
    float head, neck, leaning;
    float4 headStart, headEnd, neckStart, neckEnd;
};

struct PlateProjection {
    float2 uv;
    float depthScale;
};

inline PlateProjection projectToPlate(float3 v, constant Frame& f, constant Plate& plate) {
    float ahead = max(dot(v, plate.forwardAndReach.xyz), 1.e-6f);
    float x = dot(v, plate.rightAndHalfWidth.xyz) / (ahead * plate.rightAndHalfWidth.w);
    float y = dot(v, plate.upAndHalfHeight.xyz) / (ahead * plate.upAndHalfHeight.w);
    float3 forwardDelta = f.forward.xyz - plate.forwardAndReach.xyz;
    float depthScale = dot(forwardDelta, forwardDelta) <= 1.e-12f ? 1.f : ahead;
    return {float2(0.5f + 0.5f * x, 0.5f - 0.5f * y), depthScale};
}

inline float gateOpening(float3 p, constant Plate& plate, texture2d<half> gate) {
    if (plate.gateCenterAndHalfWidth.w == 0.f) return 1.f;
    float3 d = p - plate.gateCenterAndHalfWidth.xyz;
    float2 q = float2(dot(d, plate.gateRight), -dot(d, plate.gateUp)) / plate.gateCenterAndHalfWidth.w;
    if (any(abs(q) > 1.f)) return 0.f;
    return saturate(float(gate.sample(linearEdge, q * 0.5f + 0.5f).r));
}

inline float capsuleShade(float3 p, float4 start, float4 end, float3 sun, float leaning) {
    float3 axis = end.xyz - start.xyz, q = p - start.xyz;
    float along = saturate(dot(q, axis) / max(dot(axis, axis), 1.e-6f));
    float3 toward = along * axis - q;
    float gap = max(length(toward), 1.e-4f);
    return min(1.f, mix(start.w, end.w, along) / gap) * (1.f + leaning * dot(toward, sun) / gap);
}

inline float bakedShade(float3 p, float3 sun, float2 uv, constant Plate& plate, texture2d<half> shade) {
    float3 s = float3(shade.sample(linearEdge, uv).rgb);
    float kept = plate.stance < 0.f ? mix(s.g, s.r, -plate.stance) : mix(s.g, s.b, plate.stance);
    if (plate.head == 0.f) return kept;
    float3 level = safeNormalize(float3(sun.x, 0.f, sun.z));
    float head = capsuleShade(p, plate.headStart, plate.headEnd, level, plate.leaning);
    float neck = capsuleShade(p, plate.neckStart, plate.neckEnd, level, plate.leaning);
    return kept * exp(-plate.head * (plate.neck * neck + head));
}

inline float3 swayingRadiance(float3 still, float2 uv, float seconds, float swayNearness, texture2d<half> room,
                              texture2d<half> sunlit, texture2d<float> nearness, texture2d<half> leaves) {
    float leaf = float(leaves.sample(linearEdge, uv).r);
    if (leaf == 0.f) return still;
    float2 pixel = 1.f / float2(room.get_width(), room.get_height());
    float2 q = uv * float2(41.f, 33.f);
    float gust = 0.6f + 0.4f * sin(0.37f * seconds + 2.1f * uv.x);
    float2 sway = float2(sin(1.7f * seconds + q.x + 1.3f * sin(q.y + 0.6f * seconds)),
                         0.5f * sin(2.3f * seconds + q.y + 1.7f * sin(q.x)));
    float2 at = uv + sway * pixel * (2.2f * gust * leaf);
    if (nearness.sample(linearEdge, at).r > swayNearness) return still;
    return float3(room.sample(linearEdge, at).rgb) + float3(sunlit.sample(linearEdge, at).rgb);
}

inline float3 gridIrradiance(float3 n, const thread float3* sh) {
    float3 sum = sh[0] * 0.2820947918f;
    sum += 0.488602512f * (sh[1] * n.x + sh[2] * n.y + sh[3] * n.z);
    sum += 1.09254843f * (sh[4] * n.x * n.y + sh[5] * n.y * n.z + sh[7] * n.x * n.z);
    sum += 0.315391565f * sh[6] * (3.f * n.z * n.z - 1.f);
    sum += 0.546274215f * sh[8] * (n.x * n.x - n.y * n.y);
    return max(sum, 0.f);
}

struct PlateLight {
    float3 diffuse, reflected;
};

inline PlateLight plateLight(float3 p, float3 n, float3 r, constant Plate& plate, constant float4* coefficients,
                             float3 transmission) {
    uint3 counts = plate.gridCounts;
    uint stride = counts.x * counts.y * counts.z;
    float3 cell = saturate((p - plate.gridLow) / plate.gridSpan) * float3(counts - 1u);
    uint3 low = uint3(cell);
    float3 share = cell - float3(low);
    float3 sh[9] = {};
    for (uint corner = 0; corner < 8; ++corner) {
        uint3 step = uint3(corner & 1u, (corner >> 1u) & 1u, corner >> 2u);
        uint3 at = min(low + step, counts - 1u);
        uint index = (at.z * counts.y + at.y) * counts.x + at.x;
        float3 weight = mix(1.f - share, share, float3(step));
        for (uint band = 0; band < 9; ++band)
            sh[band] += coefficients[band * stride + index].rgb * (weight.x * weight.y * weight.z);
    }
    float3 diffuse = gridIrradiance(n, sh);
    if (any(transmission > 0.f)) diffuse += gridIrradiance(-n, sh) * transmission;
    return {diffuse, gridIrradiance(r, sh)};
}

inline float reflectionScale(float3 local, float3 around) {
    float3 luminance = float3(0.2126f, 0.7152f, 0.0722f);
    return saturate(dot(local, luminance) / max(1.e-6f, dot(around, luminance)));
}
