// Parallel combination of RGB means and Welford's luminance M2. Keep
// the central slice's guides for spatial reconstruction at the end.
kernel void combineExposures(constant Exposure& f [[buffer(0)]], device Estimate* base [[buffer(1)]],
                             const device Estimate* sample [[buffer(2)]], uint2 xy [[thread_position_in_grid]]) {
    uint pixel = xy.x + xy.y * f.size.x;
    float4 old = base[pixel].mean;
    float4 src = sample[pixel].mean;
    float ratio = float(f.size.w) / float(f.size.w + f.size.z);
    float3 delta = src.rgb - old.rgb;
    float m2 = old.w + src.w + pow2(intensity(delta)) * (float(f.size.z) * ratio);
    base[pixel].mean = float4(old.rgb + delta * ratio, m2);
}

kernel void resolveImage(constant Exposure& f [[buffer(0)]], const device Estimate* rec [[buffer(1)]],
                         const device uint* totals [[buffer(2)]],
                         texture2d<half, access::write> output [[texture(0)]],
                         uint2 xy [[thread_position_in_grid]]) {
    Estimate e = rec[xy.x + xy.y * f.size.x];
    float3 c = e.mean.rgb;
    if (f.path.w == 1) c = float3(e.albedo.rgb);
    if (f.path.w == 2) c = 0.5f + 0.5f * float3(e.normal.xyz);
    if (f.path.w == 3) c = float3(1.f / (1.f + pow2(float(e.normal.w) / f.start.eye.w)));
    if (f.path.w == 4) c = float3(e.albedo.a);
    float samples =
        f.schedule.y == 0u ? max(1.f, float(f.size.z)) : float(totals[(xy.y / 8) * f.schedule.y + xy.x / 8]);
    float noise = max(0.f, e.mean.a) / (samples * max(samples - 1.f, 1.f));
    if (samples < 2.f) noise = 0.03f + pow2(intensity(c));
    output.write(half4(half3(clamp(c, 0.f, 65000.f)), half(min(noise, 65000.f))), xy);
}

kernel void reconstruct(constant Exposure& f [[buffer(0)]], const device Estimate* rec [[buffer(1)]],
                        constant uint& stride [[buffer(2)]], texture2d<half, access::read> input [[texture(0)]],
                        texture2d<half, access::write> output [[texture(1)]],
                        uint2 xy [[thread_position_in_grid]]) {
    const Estimate center = rec[xy.y * f.size.x + xy.x];
    bool adaptive = (f.schedule.w & 8u) != 0u && f.schedule.z == 0u;
    const float4 mid = float4(input.read(xy));
    const float3 n = float3(center.normal.xyz);
    const float z = float(center.normal.w);
    float3 result = mid.rgb;
    float variance = mid.a;
    float sum = 1.f;
    float3 soft = mid.rgb;
    float weight = 1.f, softVariance = mid.a;
    float2 gradient = 0.f;
    float gradVariance = 0.f, edges = 0.f;
    float3 neighborhood = 0.f;
    float localWeight = 0.f, localSecond = 0.f;
    for (int j = -1; j <= 1; j++)
        for (int i = -1; i <= 1; i++) {
            if (i == 0 && j == 0) continue;
            int2 p = int2(xy) + int(stride) * int2(i, j);
            if (any(p < 0) || any(uint2(p) >= f.size.xy)) continue;
            Estimate neighbor = rec[p.y * f.size.x + p.x];
            float4 value = float4(input.read(uint2(p)));
            float dz = abs(float(neighbor.normal.w) - z) / (max(0.01f, z) * float(stride));
            float3 dn = float3(neighbor.normal.xyz) - n;
            float3 dc = float3(neighbor.albedo.rgb - center.albedo.rgb);
            float deviation = abs(intensity(value.rgb - mid.rgb));
            float sigma = sqrt(max(0.0000001f, mid.a + value.a));
            float geometry = (f.schedule.z != 0) ? exp(-10.f * dot(dn, dn) - 21.f * dot(dc, dc) - 96.f * dz)
                                                 : exp(-38.f * dot(dn, dn) - 70.f * dot(dc, dc) - 220.f * dz);
            if (stride == 1u) {
                neighborhood += value.rgb * geometry;
                localSecond += pow2(intensity(value.rgb)) * geometry;
                localWeight += geometry;
            }
            float decay = (f.schedule.z != 0 ? 1.52f : 0.94f) * deviation / sigma;
            if (adaptive) {
                // Same-color differences below the estimated uncertainty have
                // very little edge information. Keep isoluminant color edges.
                float residual = intensity(abs(value.rgb - mid.rgb)) / sigma;
                float distance2 = float(i * i + j * j);
                float a = geometry * exp(-0.55f * distance2 - 0.52f * pow2(max(0.f, residual - 0.82f)));
                weight += a;
                soft += a * value.rgb;
                softVariance += a * a * value.a;
                float2 offset = float2(i, j) * rsqrt(distance2);
                gradient += offset * intensity(value.rgb - mid.rgb);
                gradVariance += value.a;
                edges += smoothstep(1.4f, 3.4f, residual);
            }
            float w = geometry * exp(-0.55f * float(i * i + j * j) - decay);
            sum += w;
            result += w * value.rgb;
            variance += w * w * value.a;
        }
    float strength = min(1.f, 10.f / sqrt(float(f.size.z)));
    float3 filtered = mix(mid.rgb, result / sum, strength);
    variance /= sum * sum;
    if (adaptive) {
        float relative = sqrt(mid.a) / (0.024f + intensity(mid.rgb));
        // Detect an oriented change independently of the center sample.
        // Very directional gradients and silhouettes retain the regular estimate.
        float significance = length(gradient) / sqrt(0.0000001f + gradVariance);
        float edge = max(smoothstep(1.11f, 2.21f, significance), smoothstep(0.84f, 2.76f, edges));
        float shift = (1.f - edge) * smoothstep(0.005f, 0.082f, relative);
        filtered = mix(filtered, soft / weight, shift);
        variance = mix(variance, softVariance / (weight * weight), shift);
    }
    // A single bright secondary path is easily visible against a dark, smooth
    // surface. Only suppress it when the estimated uncertainty is large and
    // the adjacent geometry supports a much lower value. Stable glints remain.
    if (stride == 1u && localWeight > 2.4f && f.size.z >= 8u) {
        float3 mean = neighborhood / localWeight;
        float luma = intensity(mean);
        float spread = sqrt(max(0.f, localSecond / localWeight - luma * luma));
        float threshold = 0.0019f + 0.037f * luma + 2.37f * spread;
        float delta = intensity(mid.rgb) - luma;
        float impulse = smoothstep(threshold, 1.41f * threshold, delta);
        float uneasy = smoothstep(0.23f, 0.55f, sqrt(mid.a) / max(0.000001f, delta));
        float weight = impulse * uneasy;
        filtered = mix(filtered, mean, weight);
        variance = mix(variance, min(variance, spread * spread), weight);
    }
    output.write(half4(half3(filtered), half(variance)), xy);
}

struct Screen {
    float4 position [[position]];
    float2 uv;
};
vertex Screen coverFrame(uint v [[vertex_id]]) {
    float2 p = float2(v == 1u ? 2.f : 0.f, v == 2u ? 2.f : 0.f);
    return {float4(p * float2(2, -2) + float2(-1, 1), 0, 1), p};
}
fragment half4 printImage(Screen px [[stage_in]], constant Exposure& f [[buffer(0)]],
                          texture2d<half> hdr [[texture(0)]]) {
    constexpr sampler sensor(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    if (f.detector.w > 0.f) return hdr.sample(sensor, px.uv, level(0));
    if (f.detector.x > 0.f) {
        uint2 p = min(uint2(saturate(px.uv) * float2(f.size.xy)), f.size.xy - 1);
        return half4(half3(suppressFalseColor(hdr, p, f.size.xy)), 1.h);
    }
    float3 L = float3(hdr.sample(sensor, px.uv, level(0)).rgb);
    if (f.path.w != 0u) return half4(half3(saturate(L)), 1.h);
    float3 x = whiteBalance(gateLight(hdr, px.uv, L, f), f);
    float3 c = x * (2.22f * x + 0.07f) / (x * (2.18f * x + 0.89f) + 0.197f);
    if (f.film.y > 0.f) {
        uint seed = hash32(uint(px.position.x) + uint(px.position.y) * f.size.x + uint(f.film.w) * 125463u);
        float noise = unorm(seed) + unorm(hash32(seed + 23u)) - 1.f;
        float3 illuminated = sqrt(saturate(c));
        float strength = sqrt(f.film.y / 100.f) * 0.0108f * noise;
        illuminated += strength * (0.32f + sqrt(saturate(intensity(c) * (1.f - intensity(c)))));
        c = illuminated * illuminated;
    }
    return half4(half3(saturate(c)), 1.h);
}
