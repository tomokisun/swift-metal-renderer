// The oil glands in citrus have no preferred direction. Sample three planes
// in millimeters with smooth directional weights to avoid a seam at either pole.
struct Gland {
    float2 slope;
    float mottling;
    float oil;
};
inline Gland oilGlands(float2 q, float fine) {
    float2 warp = 0.31f * float2(gradientNoise(q * 0.72f), gradientNoise(q * 0.86f + 7.31f));
    float4 cells = hideCell(q * 0.868f + warp);
    float distance2 = dot(cells.zw, cells.zw);
    float spread = 0.0071f + 0.045f * cells.x;
    float hole = exp(-distance2 / spread);
    float lip = exp(-distance2 / (2.24f * spread));
    float2 slope = (1.36f * hole - 0.294f * lip) * cells.zw * rsqrt(spread);
    float2 ridge = noiseSlope(q * 2.68f) * 0.076f;
    float mottling = 0.17f * (cells.x - 0.55f) + 0.32f * lip - 0.63f * hole;
    return {(slope + ridge) * fine, mottling * (0.51f + 0.63f * fine), hole};
}

inline float2 peelSurface(float3 p, float3 n, float3 tx, float3 ty, float edge, float detail, thread float3& color,
                          thread float& roughness) {
    float3 blend = n * n;
    blend *= blend;
    blend /= max(1.e-8f, blend.x + blend.y + blend.z);
    Gland a = oilGlands(p.yz, detail), b = oilGlands(p.xz, detail), c = oilGlands(p.xy, detail);
    float3 g =
        blend.x * float3(0, a.slope) + blend.y * float3(b.slope.x, 0, b.slope.y) + blend.z * float3(c.slope, 0);
    float texture = dot(blend, float3(a.mottling, b.mottling, c.mottling));
    float pore = dot(blend, float3(a.oil, b.oil, c.oil));
    float2 q = float2(p.x * 0.67f + p.z * 0.79f, p.y + 0.56f * p.z);
    float blotch = fbm(q * 0.151f);
    float ripening = fbm(0.059f * float2(p.z - p.y * 0.57f, p.x + p.y * 0.44f));
    float scab = gradientNoise(p.xy * 1.19f + 3.7f * blotch) * 0.44f + gradientNoise(p.xz * 1.39f) * 0.27f +
                 gradientNoise(p.yz * 1.32f) * 0.29f;
    float speck = smoothstep(0.77f, 0.936f, scab + 0.096f * blotch);
    float green = smoothstep(0.86f, 1.073f, edge * edge * 0.58f + ripening * 0.55f + 0.11f * blotch);
    color *= float3(0.93f + 0.135f * blotch, 0.65f + 0.51f * ripening + 0.27f * blotch, 0.62f + 0.78f * blotch);
    color *= 1.f + texture;
    color = mix(color, float3(0.177f, 0.241f, 0.016f), green);
    color = mix(color, float3(0.212f, 0.042f, 0.006f), speck * saturate(blotch - 0.12f));
    roughness += 0.091f * (ripening - 0.4f) + 0.13f * (blotch - 0.5f) + 0.063f * pore;
    return float2(dot(g, tx), dot(g, ty)) + 0.053f * noiseSlope(q * 0.747f);
}
