struct Surface {
    float3 reflectance, normal, x, y;
    float3 f0;
    float metal, rough, ax, ay, transmission;
};

// Segments are generated in a staggered grid, at three polishing scales.
// The first term is a shallow score. The second is the ridge of displaced metal.
inline float2 wornLine(float2 p, float width, float aspect) {
    float2 a = float2(p.x, p.y * aspect);
    int2 bin = int2(floor(a));
    uint bits = lattice(bin);
    float2 local = fract(a) - 0.5f;
    float tilt = (unorm(bits) - 0.5f) * 0.72f;
    float d = local.y - tilt * local.x - 0.39f * (unorm(hash32(bits)) - 0.5f);
    d += sin(local.x * 7.f + local.y * 0.32f) * 0.009f;
    float taper = 1.f - smoothstep(0.12f, 0.5f, abs(local.x));
    float amp = smoothstep(0.46f, 0.97f, unorm(hash32(bits ^ 0x8631cb5bu))) * taper;
    float v = d / (width + 0.00001f);
    return amp * float2(exp(-v * v), v * exp(-0.5f * v * v));
}
inline float2 abrasion(float2 p, float footprint) {
    float2 shortMark = wornLine(p * float2(0.21f, 0.21f), 0.018f + 0.71f * footprint, 4.5f);
    float2 longMark = wornLine(rotateField(p) * 0.037f, 0.0053f + 0.14f * footprint, 6.0f);
    float2 sideMark =
        wornLine(float2(p.x - 0.31f * p.y, p.y + 0.31f * p.x) * 0.116f, 0.012f + 0.3f * footprint, 6.7f);
    return (shortMark + longMark + sideMark) / (1.f + 24.f * footprint);
}

// Material charts are in mm. Attenuate only unresolved relief; the underlying
// reflectance and roughness are preserved even when the geometry is distant.
// Keep the large material switch in a separate call. Fusing it with the
// path and volume loops caused intermittent SIMD-wide accumulator dropouts.
__attribute__((noinline)) Surface surfaceAt(Substance m, float3 p, float2 uv, float3 n, float3 tx, float3 ty,
                                            float edge, float footprint, texture2d<half> foamMap) {
    float3 c = m.base.rgb;
    float rough = m.base.a, metal = m.detail.x;
    float2 q = uv * m.optical.x;
    float detail = 1.f / (1.f + 3.2f * footprint * m.optical.x);
    float grain = gradientNoise(q * 17.f);
    float region = fbm(rotateField(q) * 0.24f);
    float2 slope = 0.f;
    float fade = m.detail.w;
    float fine = detail * detail;
    uint finish = mechanicalOnly ? min(m.flags.x, 13u) : m.flags.x;
    switch (finish) {
    case 1: { // brushed metal, cylindrical machining marks and hairline scuffs
        float streaks = gradientNoise(q * float2(0.21f, 28.f) + 0.34f * region);
        float scratch = smoothstep(0.89f, 0.99f, gradientNoise(rotateField(q) * float2(0.25f, 9.f)));
        c *= 0.951f + 0.056f * streaks + 0.043f * region;
        rough += (streaks - 0.5f) * 0.14f * detail + (grain - 0.5f) * 0.114f * fine + (region - 0.5f) * 0.14f;
        rough += fade * (0.095f * scratch + 0.046f * grain - 0.10f * edge);
        slope = 0.013f * noiseSlope(q * 3.8f) + float2(0.f, (streaks - 0.5f) * 0.034f);
        break;
    }
    case 2:
    case 10: { // enamel or black oxide over a metal substrate
        float d = gradientNoise(q * 4.72f);
        float hair = smoothstep(0.89f, 0.992f, gradientNoise(rotateField(q) * float2(0.6f, 26.f)));
        float chip = fade * smoothstep(0.93f, 1.43f, edge * 0.68f + d * 0.7f + 0.24f * region + 0.15f * grain);
        float raw = saturate(chip + 0.12f * fade * hair);
        c *= 0.84f + 0.16f * region + 0.16f * d;
        c = mix(c, float3(0.49f, 0.4f, 0.29f), raw);
        metal = mix(metal, 0.88f, raw);
        rough += 0.14f * (region - 0.5f) + 0.092f * (d - 0.5f) + 0.105f * (grain - 0.5f) * detail;
        rough -= 0.072f * edge;
        slope = noiseSlope(q * 4.3f) * 0.021f + noiseSlope(q * 16.1f) * 0.036f * detail;
        break;
    }
    case 3: { // compressed, irregular leather grain
        float2 warp = float2(region, gradientNoise(q * 1.5f));
        float4 cell = hideCell(q * float2(1.56f, 1.83f) + warp * 0.58f);
        float rise = smoothstep(0.005f, 0.18f, cell.y);
        float trough = 1.f - rise;
        float variation = mix(1.f, 0.71f + 0.52f * cell.x + 0.16f * region, detail);
        c *= variation * mix(0.42f, 1.06f, rise);
        rough += 0.116f * (cell.x - 0.5f) + 0.14f * trough + 0.12f * (grain - 0.5f);
        slope = -cell.zw * (0.53f + 0.75f * trough) + noiseSlope(q * 6.f) * 0.15f;
        slope += noiseSlope(q * 23.f) * 0.106f * detail;
        break;
    }
    case 4: {
        rough += 0.095f * (grain - 0.5f) + 0.07f * (region - 0.5f);
        c *= 0.89f + 0.22f * region;
        slope = noiseSlope(q * 12.f) * 0.067f;
        break;
    }
    case 24:
    case 5: { // quarter-sawn walnut with tangential rays and open pores
        float2 board = q;
        if (m.flags.x == 24u) {
            float plank = floor((q.y + 6.1f) / 44.8f);
            float grainID = unorm(hash32(as_type<uint>(int(plank))));
            board += float2(grainID, 1.f - grainID) * 303.f;
            c *= 0.89f + 0.15f * grainID;
        }
        float growth = fbm(board * float2(0.0037f, 0.024f));
        float bend = fbm(board * float2(0.018f, 0.087f));
        float x = board.x + 6.f * growth;
        float y = board.y + 13.7f * growth + 1.67f * bend + 2.08f * sin(0.032f * x + board.y * 0.049f);
        // Intersect the rings of an offset log, leaving wandering pores in the earlywood.
        float radius = sqrt(8300.f + pow2(y + 128.f));
        float growthNoise = fbm(float2(x * 0.011f, radius * 0.447f));
        float phase = radius * (1.13f + 0.018f * growth) + growthNoise * 1.13f;
        float d = fract(phase);
        float ring = smoothstep(0.45f, 0.96f, d) * (1.f - smoothstep(0.925f, 0.999f, d));
        float strand = fbm(float2(x * 0.22f, y * 11.5f + growthNoise * 0.38f));
        float grainBand = gradientNoise(float2(x * 0.028f, y * 2.48f));
        float fiber = gradientNoise(float2(x * 0.8f, y * 16.f + grain * 0.16f));
        float pore = smoothstep(0.701f, 0.92f, gradientNoise(float2(x * 1.76f, y * 9.21f + growthNoise * 0.9f)));
        float waviness = 0.76f + 0.47f * growthNoise + 0.205f * (growth - 0.54f) + 0.17f * (grainBand - 0.46f);
        float tint = 0.91f + 0.19f * fbm(rotateField(board) * 0.021f);
        float density =
            waviness * waviness * tint *
            (1.f + detail * (0.46f * (strand - 0.52f) + 0.27f * (fiber - 0.5f) - 0.16f * ring - 0.51f * pore));
        c *= mix(float3(0.81f, 0.72f, 0.68f), float3(1.29f, 1.25f, 1.22f), growth) * density;
        float2 marks = abrasion(rotateField(q) * 0.47f, footprint * 0.6f);
        c += marks.x * float3(0.09f, 0.067f, 0.04f) * fade;
        rough += 0.086f * (growthNoise - 0.5f) + 0.15f * (strand - 0.5f) + 0.18f * pore + 0.12f * marks.x;
        slope = float2(0.022f * (grain - 0.5f) + marks.y * 0.18f,
                       0.124f * (fiber - 0.5f) + 0.083f * pore + 0.04f * (strand - 0.5f));
        if (m.flags.x == 24u) {
            // Short paring marks cross the grain. Each stroke tapers at
            // both ends and has a narrow strip of exposed lighter wood.
            float damage = 0.f, score = 0.f;
            float2 turn = q;
            for (int k = 0; k < 6; ++k) {
                float freq = 0.011f + 0.0031f * float(k);
                float2 cut = wornLine(turn * freq, 0.0064f + footprint * freq * 8.1f, 18.f);
                damage += cut.x;
                score += cut.y;
                turn = rotateField(turn) + float2(77.6f, 37.55f);
            }
            float strength = (0.17f + 0.77f * region) * fade / (1.f + 7.f * footprint);
            float2 spot = (q - float2(7.f, -36.f)) / float2(44.f, 27.f);
            float pool = 1.f - smoothstep(0.88f, 1.f,
                                          length(spot) + 0.67f * (region - 0.38f) + 0.22f * (growthNoise - 0.53f));
            c *= 1.f - 0.29f * pool;
            c += strength * damage * float3(0.139f, 0.127f, 0.095f);
            slope += float2(0.046f, 0.099f) * score * strength;
            rough += strength * damage * 0.22f - 0.193f * pool;
        }
        break;
    }
    case 6: { // uncoated stock
        float fiber = gradientNoise(q * float2(4.f, 27.f));
        c *= 0.938f + 0.065f * fiber + 0.056f * grain;
        slope = noiseSlope(q * 12.f) * 0.05f;
        break;
    }
    case 7: {
        float2 yarn = sin((q + 0.34f * region + 0.012f * grain) * float2(33.3f, 28.2f));
        float resolved = exp(-pow2(footprint * m.optical.x * 6.3f));
        float fleck = gradientNoise(q * float2(8.3f, 0.83f));
        c *= (0.93f + 0.26f * resolved * yarn.x * yarn.y + 0.21f * (grain - 0.32f) + 0.18f * (fleck - 0.5f)) *
             (0.88f + region * 0.23f);
        slope = yarn * (0.23f * resolved) + noiseSlope(q * 12.2f) * 0.104f;
        break;
    }
    case 9: {
        c *= 0.93f + 0.14f * grain;
        rough += 0.087f * (grain - 0.5f);
        break;
    }
    case 11: {
        c *= 0.75f + 0.48f * region;
        rough += 0.067f * (grain - 0.5f);
        break;
    }
    case 12: {
        float pores = smoothstep(0.73f, 0.91f, gradientNoise(q * 2.1f));
        c *= (0.51f + 0.59f * region + grain * 0.36f) * (1.f - 0.53f * pores);
        slope = noiseSlope(q * 6.6f) * 0.1f + noiseSlope(q * 0.59f) * 0.08f;
        break;
    }
    case 14: {
        // Fired stoneware. Fine mica, iron inclusions and glaze pooling over a thrown slip.
        float flow = fbm(q * float2(0.027f, 0.082f));
        float throwing = gradientNoise(q * float2(0.033f, 1.08f) + float2(0, 0.68f * flow));
        float4 grog = hideCell(0.44f * q + float2(0.52f * flow, 0.23f * region));
        float4 fineGrit = hideCell(q * 1.86f + flow * 0.2f);
        float pock = 1.f - smoothstep(0.003f, 0.018f, dot(grog.zw, grog.zw) + 0.008f * (grain - 0.45f));
        float fleck = 1.f - smoothstep(0.001f, 0.016f, dot(fineGrit.zw, fineGrit.zw));
        float iron = saturate(0.87f * pock * smoothstep(0.58f, 0.98f, grog.x) +
                              0.68f * fleck * smoothstep(0.33f, 0.91f, fineGrit.x));
        float cloudy = (0.08f + 0.33f * fade) * (flow - 0.57f) + 0.12f * (region - 0.43f);
        c *= float3(1.f) + cloudy * float3(0.78f, 0.98f, 1.31f) + 0.071f * (throwing - 0.5f);
        c = mix(c, float3(0.039f, 0.011f, 0.004f), iron);
        c = mix(c, c * float3(0.69f, 0.48f, 0.31f), edge * (0.64f + 0.29f * flow));
        rough += (0.53f - flow) * 0.114f + iron * 0.12f + 0.042f * (grain - 0.5f);
        slope = noiseSlope(q * 0.32f) * 0.018f + noiseSlope(q * 3.64f) * 0.013f;
        slope.y += (throwing - 0.5f) * 0.046f;
        slope += iron * grog.zw * 0.038f;
        break;
    }
    case 15:
    case 17: {
        // A slowly collapsing layer of foam. Vary the eddy size over the cup
        // and break the contact line with patches of fine and coarse bubbles.
        float r = length(q);
        float theta = 1.14f * exp(-0.0016f * r * r);
        float2 st = float2(q.x * cos(theta) - q.y * sin(theta), q.x * sin(theta) + q.y * cos(theta));
        float2 swirl = float2(fbm(st * 0.094f), fbm(0.071f * st + 41.2f)) - 0.5f;
        st += swirl * 7.3f;
        float n = fbm(st * 0.09f);
        float patch = fbm(0.25f * st + 8.1f);
        float granular = fbm(q * 1.96f);
        float rimBase = 34.84f + 3.1f * (patch - 0.55f) + 4.8f * (n - 0.52f) + 0.84f * granular;
        float foamEdge = smoothstep(rimBase - 2.2f, rimBase + 2.4f, r);
        float rim = foamEdge * smoothstep(0.f, 1.36f, 39.66f - r);
        float core = smoothstep(0.17f, 0.78f, 0.77f * n + 0.23f * patch + 0.16f * swirl.y);
        float stirred = fbm(st * float2(0.21f, 0.13f) + 0.12f * swirl + 1.6f);
        float crema = clamp(0.19f + 0.53f * core + 0.25f * rim + 0.12f * (stirred - 0.5f), 0.f, 1.f);
        float bare = smoothstep(0.667f, 0.818f, 0.67f * patch + 0.33f * n + 0.28f * (granular - 0.5f));
        float3 golden = mix(float3(0.105f, 0.027f, 0.0046f), float3(0.489f, 0.208f, 0.074f), crema);
        c = mix(golden, float3(0.017f, 0.0041f, 0.0018f), saturate(0.73f * bare + smoothstep(38.58f, 39.6f, r)));
        float4 bubble = hideCell(q * 2.47f + 0.28f * swirl);
        float seed = length(bubble.zw);
        float radius = (0.46f * pow2(bubble.x) + 0.02f) * (0.45f + rim);
        float air = 1.f - smoothstep(radius - 0.054f, radius + 0.037f, seed);
        air *= saturate(rim + 0.63f * smoothstep(0.48f, 0.81f, patch));
        float meniscus = exp(-45.f * pow2(seed - radius)) * air;
        c *= (0.75f + 0.24f * grain + 0.26f * granular) * (1.f - 0.65f * air);
        c += meniscus * float3(0.092f, 0.053f, 0.013f);
        rough = 0.167f + 0.146f * crema - 0.089f * bare - 0.096f * air;
        slope = 0.109f * crema * noiseSlope(q * 12.1f) + 0.051f * noiseSlope(q * 0.172f) - 1.85f * air * bubble.zw;
        if (m.flags.x == 17u) {
            constexpr sampler milk(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
            float2 uv = 0.5f + q / 80.f + 0.002f * float2(granular - 0.5f, grain - 0.5f);
            float lod = clamp(log2(max(0.01f, footprint * 11.f)), 0.68f, 4.f);
            float2 ratio = float2(foamMap.sample(milk, uv, level(lod)).rg);
            float2 wider = float2(foamMap.sample(milk, uv, level(lod + 1.9f)).rg);
            float density = saturate(ratio.x * 0.71f + wider.x * 0.32f);
            float froth = gradientNoise(q * 7.11f + 3.16f * granular);
            density *= 0.91f + 0.06f * patch + 0.095f * froth - 0.23f * air;
            float3 white = float3(0.855f, 0.806f, 0.675f) *
                           (0.776f + grain * 0.205f + 0.201f * granular + 0.094f * (froth - 0.5f));
            float cream = 0.046f + 0.15f * ratio.y;
            c = mix(c, white, cream * (1.f - foamEdge));
            c = mix(c, white, density);
            rough = mix(rough, 0.337f, density);
            slope *= 1.f - 0.28f * density;
            slope += density * 0.032f * noiseSlope(q * 6.75f + 0.21f * swirl);
        }
        break;
    }
    case 16: {
        float seam = fbm(q * float2(0.71f, 2.9f));
        c *= 0.77f + 0.64f * seam;
        c = mix(c, float3(0.24f, 0.096f, 0.024f), edge * 0.85f);
        rough += (region - 0.5f) * 0.24f;
        slope = 0.126f * noiseSlope(q * 4.2f) + 0.084f * noiseSlope(q * 15.9f);
        break;
    }
    case 18: {
        slope = peelSurface(p * m.optical.x, n, tx, ty, edge, detail, c, rough);
        break;
    }
    case 19: {
        float veins = gradientNoise(q * float2(0.55f, 9.16f));
        c *= (0.41f + 0.86f * veins + 0.36f * region);
        c = mix(c, float3(0.188f, 0.087f, 0.021f), 0.55f * smoothstep(0.48f, 0.86f, grain));
        slope = noiseSlope(q * 4.7f) * 0.32f;
        break;
    }
    case 20: {
        float lateral = abs(q.y);
        float branch = q.x * (0.217f + 0.00057f * q.x) - 0.238f * lateral + 0.16f * region;
        branch += sign(q.y) * 0.117f + 0.014f * lateral * lateral;
        float tertiary = gradientNoise(q * float2(3.6f, 0.62f) + 2.34f * region);
        float rib = exp(-168.f * pow2(fract(branch) - 0.5f));
        float middle = exp(-11.f * pow2(q.y));
        float web = exp(-156.f * pow2(tertiary - 0.34f));
        float veins = 0.32f * rib + 0.68f * middle + 0.143f * web;
        float aging = fbm(q * 0.106f + float2(0, 0.31f * region));
        float mark = smoothstep(0.824f, 0.945f, gradientNoise(1.29f * q) + 0.25f * (region - 0.35f));
        c *= float3(0.51f + aging, 0.61f + 0.83f * aging, 0.61f + 0.65f * aging) *
             (0.8f + 0.42f * region + 0.12f * (grain - 0.5f));
        c = mix(c, float3(0.336f, 0.365f, 0.051f), saturate(veins) * 0.67f);
        c = mix(c, float3(0.17f, 0.062f, 0.003f), mark * 0.61f);
        rough += (aging - 0.51f) * 0.136f + 0.07f * web;
        slope = float2(rib * (0.5f - fract(branch)), middle * q.y) * 0.49f;
        slope += 0.036f * noiseSlope(q * 1.25f) + 0.014f * noiseSlope(q * 13.f) * detail;
        break;
    }
    case 21: {
        float wisps = gradientNoise(q * float2(1.86f, 7.52f) + region * 5.38f);
        float broken = smoothstep(0.56f, 0.89f, gradientNoise(q * 5.35f));
        float pulp = gradientNoise(q * 0.728f);
        c *= 0.748f + 0.33f * wisps + 0.21f * pulp - 0.24f * broken;
        c = mix(c, float3(0.884f, 0.332f, 0.051f), 0.42f * edge);
        slope = noiseSlope(q * 6.63f) * 0.23f + noiseSlope(q * 1.33f) * 0.19f;
        break;
    }
    case 22: {
        float2 st = q * float2(0.49f, 1.083f);
        float4 packet = hideCell(st + 0.29f * region);
        float hull = 1.f - smoothstep(0.f, 0.123f, packet.y);
        float glisten = gradientNoise(q * float2(0.43f, 4.16f) + region);
        float fold = fbm(q * float2(0.47f, 1.55f));
        float pale = 0.06f * edge + 0.28f * hull * detail + 0.13f * pow2(glisten);
        c *= float3(0.85f + 0.21f * packet.x, 0.67f + 0.57f * packet.x, 0.53f + 0.51f * fold);
        float porous = fbm(q * float2(0.142f, 0.219f) + 0.093f * region);
        float diluted = smoothstep(0.53f, 0.85f, porous * 0.7f + 0.46f * fold);
        c *= 0.41f + 0.71f * fold + 0.26f * (glisten - 0.34f) + 0.39f * porous;
        c = mix(c, float3(0.98f, 0.592f, 0.203f), pale * 0.67f + diluted * 0.159f);
        rough += 0.139f * (fold - 0.45f) + 0.058f * hull;
        slope = packet.zw * float2(-0.23f, -0.43f) + 0.079f * noiseSlope(q * 4.31f) * detail;
        break;
    }
    case 23: {
        float seam = fbm(q * 0.018f);
        float2 p2 = rotateField(q);
        float split = fbm(p2 * float2(0.047f, 0.16f) + seam * 3.19f);
        float pores = gradientNoise(q * 5.69f);
        float silica = smoothstep(0.793f, 0.986f, pores + 0.24f * region - 0.066f);
        float flake = gradientNoise(p2 * float2(0.52f, 1.41f) + split);
        float layers = 0.43f * seam + 0.31f * split + 0.26f * flake;
        c *= 0.36f + 1.22f * layers + 0.21f * (pores - 0.5f);
        c += silica * float3(0.104f, 0.096f, 0.079f) * detail;
        slope = 0.095f * noiseSlope(q * 1.13f) + 0.156f * noiseSlope(q * 5.43f) * detail;
        slope += 0.062f * noiseSlope(p2 * 0.148f + 2.27f * seam);
        rough += 0.24f * (layers - 0.53f) + 0.14f * (pores - 0.51f) - 0.13f * silica;
        break;
    }
    case 25: {
        float slip = fbm(q * 0.073f);
        float imperfections = gradientNoise(q * float2(0.23f, 7.98f));
        float pit = smoothstep(0.916f, 0.976f, gradientNoise(q * 3.4f + slip * 3.6f));
        c *= 1.f + 0.052f * (slip - 0.52f) + 0.028f * (imperfections - 0.46f);
        c = mix(c, float3(0.329f, 0.199f, 0.089f), pit * 0.59f);
        rough += 0.044f * (slip - 0.31f) + 0.11f * pit + 0.016f * (grain - 0.5f);
        slope = noiseSlope(q * 1.04f) * 0.021f + noiseSlope(q * 7.13f) * 0.037f * detail;
        break;
    }
    case 13: {
        c *= 0.57f + grain * 0.82f;
        slope = noiseSlope(q * 8.6f) * 0.21f;
        break;
    }
    }
    if (fade > 0.f && (m.flags.x == 1 || m.flags.x == 2 || m.flags.x == 10)) {
        float2 marks = abrasion(q, footprint) * fade;
        rough += 0.21f * marks.x;
        c += marks.x * float3(0.082f, 0.076f, 0.062f);
        slope += float2(marks.y * 0.33f, marks.y * 0.22f);
        float oxidized = pow2(edge) * smoothstep(0.52f, 0.81f, region + 0.21f * grain) * fade;
        rough -= 0.1f * oxidized;
        c = mix(c, float3(0.54f, 0.411f, 0.205f), 0.26f * oxidized);
    }
    if (fade > 0.f) {
        float smears = fbm(q * 0.115f + 1.08f * region);
        float grit = smoothstep(0.868f, 0.992f, grain) * fade * detail;
        c = mix(c, float3(0.44f, 0.4f, 0.36f), 0.12f * grit);
        rough += (smears - 0.45f) * 0.16f * fade + 0.17f * grit;
    }
    rough = clamp(rough, 0.045f, 1.f);
    float aspect = sqrt(1.f - 0.91f * abs(m.detail.y));
    float alpha = max(0.0035f, rough * rough);
    float ax = m.detail.y >= 0.f ? alpha / aspect : alpha * aspect;
    float ay = alpha * alpha / ax;
    float3 normal = normalize(n - (tx * slope.x + ty * slope.y) * m.detail.z * detail);
    float3 tangent = unitVector(tx - normal * dot(normal, tx));
    float3 f0 = mix(float3(m.optical.y), saturate(c), metal);
    return {saturate(c), normal, tangent, cross(normal, tangent), f0, metal, rough, ax, ay, m.scatter.x};
}
