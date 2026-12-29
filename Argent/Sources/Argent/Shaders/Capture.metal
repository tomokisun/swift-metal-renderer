// Flare and vignetting precede sensor sampling in either display process.
inline float3 gateLight(texture2d<half> hdr, float2 uv, float3 radiance, constant Exposure& f) {
    constexpr sampler optical(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    if (f.film.z > 0.f) {
        float3 glow = 0.f;
        float radius = log2(max(0.25f, float(f.size.x) / 1500.f));
        for (int i = 0; i < 6; i++) {
            float theta = (float(i) + 0.22f) * PI / 3.f;
            float2 axis = float2(cos(theta), sin(theta)) / float2(f.size.xy);
            glow += 0.52f * float3(hdr.sample(optical, uv + axis * 3.f, level(2.05f + radius)).rgb);
            glow += 0.3f * float3(hdr.sample(optical, uv + axis * 12.f, level(4.2f + radius)).rgb);
            glow += 0.18f * float3(hdr.sample(optical, uv + axis * 39.f, level(5.8f + radius)).rgb);
        }
        radiance = mix(radiance, glow / 6.f, f.film.z);
    }
    float2 film = (2.f * uv - 1.f) * float2(length(f.start.u.xyz), length(f.start.v.xyz));
    float falloff = 1.f / pow2(1.f + dot(film, film));
    return radiance * f.film.x * mix(1.f, falloff, f.lens.z);
}

inline float3 whiteBalance(float3 color, constant Exposure& f) {
    color *= exp2(f.lens.y * float3(0.39f, 0.02f, -0.48f));
    return max(0.f, mix(float3(intensity(color)), color, f.lens.w));
}

inline uint mosaicIndex(uint2 p) {
    return (p.x & 1u) + (p.y & 1u); // RGGB
}

// A single photosite sees one broad color band. Its electrons carry photon
// noise and independent read noise. The full well is a tunable approximation,
// not the calibration of a particular commercial sensor.
kernel void sampleMosaic(constant Exposure& f [[buffer(0)]], texture2d<half, access::sample> hdr [[texture(0)]],
                         texture2d<half, access::write> raw [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    constexpr sampler optical(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float2 spacing = 1.f / float2(f.size.xy);
    float2 uv = (float2(p) + 0.5f) * spacing;
    uint band = mosaicIndex(p);
    float wavelength = band == 0 ? 0.000617f : (band == 1 ? 0.000543f : 0.000465f);
    float sigma = 0.437f * wavelength * f.detector.z / f.detector.y;
    // Approximate the Airy core with a Gaussian of matching half-maximum
    // width, followed by the optical low-pass filter.
    float width = min(12.f, sqrt(sigma * sigma + 0.086f));
    float levelOfDetail = max(0.f, log2(max(1.f, 1.56f * width)));
    float2 offset = spacing * min(3.f, 1.06f * width);
    float3 light = float3(hdr.sample(optical, uv, level(levelOfDetail)).rgb) * 0.42f;
    for (int y = -1; y <= 1; y += 2)
        for (int x = -1; x <= 1; x += 2) {
            float2 tap = uv + offset * float2(x, y);
            light += float3(hdr.sample(optical, tap, level(levelOfDetail)).rgb) * 0.145f;
        }
    light = gateLight(hdr, uv, light, f);
    float signal = max(0.f, mix(light[band], intensity(light), 0.19f));
    float well = clamp(18500.f * pow2(f.detector.y / 0.006f), 5500.f, 63000.f);
    float iso = f.film.y;
    if (iso > 0.f) {
        float effective = well * 100.f / max(1.f, iso);
        uint coordinate = p.y * f.size.x + p.x;
        uint seed = hash32(coordinate + uint(f.film.w) * 125463u + 191u);
        float noise = sqrt(-2.f * log(max(1.e-8f, unorm(seed)))) * cos(TAU * unorm(hash32(seed + 217u)));
        float readElectrons = 2.f;
        float deviation = sqrt(signal * effective + readElectrons * readElectrons);
        signal += noise * deviation / effective;
    }
    // Store the 14-bit readout as two integer parts. This avoids quantizing
    // the highlights to half precision when the shared scratch is RGBA16F.
    uint code = uint(round(saturate(signal / 1.25f) * 16383.f));
    raw.write(half4(half(code >> 7), half(code & 127u), 0.h, 1.h), p);
}

inline float photosite(texture2d<half> raw, int2 p, int2 limit) {
    int2 pos = abs(p);
    pos = min(pos, 2 * (limit - 1) - pos);
    half2 pair = raw.read(uint2(max(pos, int2(0)))).rg;
    return (128.f * float(pair.x) + float(pair.y)) * (1.25f / 16383.f);
}

// Directional color differences. Estimate green along the smoother axis.
// Use curvature of the measured band to preserve narrow details in the
// missing channels. Reflect boundaries without changing Bayer parity.
inline float3 recoverColor(texture2d<half> raw, uint2 location, constant Exposure& f) {
    int2 p = int2(location), size = int2(f.size.xy);
    int2 u = int2(1, 0), v = int2(0, 1);
    float c = photosite(raw, p, size);
    float l = photosite(raw, p - u, size), r = photosite(raw, p + u, size);
    float t = photosite(raw, p - v, size), b = photosite(raw, p + v, size);
    float x = 0.5f * (l + r), y = 0.5f * (t + b);
    float xx = 0.5f * (photosite(raw, p - u * 2, size) + photosite(raw, p + u * 2, size));
    float yy = 0.5f * (photosite(raw, p - v * 2, size) + photosite(raw, p + v * 2, size));
    float3 rgb;
    uint band = mosaicIndex(location);
    float gx = 0.006f + abs(l - r) + abs(c - xx);
    float gy = 0.006f + abs(t - b) + abs(c - yy);
    float anisotropy = (gx - gy) / (gx + gy);
    float diagonal = (photosite(raw, p - u - v, size) + photosite(raw, p + u - v, size) +
                      photosite(raw, p - u + v, size) + photosite(raw, p + u + v, size)) *
                     0.25f;
    float vertical = smoothstep(0.22f, 0.81f, anisotropy);
    float horizontal = smoothstep(0.22f, 0.81f, -anisotropy);
    if (band == 1u) {
        float a = x + mix(0.43f * (c - xx), c - diagonal, vertical);
        float d = y + mix(0.43f * (c - yy), c - diagonal, horizontal);
        rgb = (location.y & 1u) == 0u ? float3(a, c, d) : float3(d, c, a);
    } else {
        float green = mix(y + 0.43f * (c - yy), x + 0.43f * (c - xx), (gy * gy) / (gx * gx + gy * gy));
        float correction = 0.62f * (c - 0.5f * (xx + yy));
        correction = mix(correction, green - x, vertical);
        correction = mix(correction, green - y, horizontal);
        float other = diagonal + correction;
        rgb = band == 0u ? float3(c, green, other) : float3(other, green, c);
    }
    float3 light = whiteBalance((rgb - 0.19f * intensity(rgb)) / 0.81f, f);
    float3 corrected = max(0.f, 1.008f * light - 0.0013f);
    float3 excess = max(0.f, corrected - 0.71f);
    float3 shoulder = 0.71f + 0.29f * (1.f - exp(-excess / 0.271f));
    return saturate(select(corrected, shoulder, corrected > 0.71f));
}

kernel void decodeMosaic(constant Exposure& f [[buffer(0)]], texture2d<half, access::sample> raw [[texture(0)]],
                         texture2d<half, access::write> out [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    float3 rgb = recoverColor(raw, p, f);
    out.write(half4(half3(rgb), half(intensity(rgb))), p);
}

// Opposite chroma errors alternate across the Bayer lattice. Average color
// differences, leaving luminance at the original spatial resolution. A real
// colored boundary contributes a consistent hue; a neutral edge does not.
inline float3 suppressFalseColor(texture2d<half> image, uint2 location, uint2 size) {
    int2 p = int2(location), last = int2(size) - 1;
    float4 center = float4(image.read(location));
    float3 base = (center.rgb - center.a) / (center.a + 0.063f);
    float3 sum = 0.f;
    float magnitude = 0.f, weight = 0.f;
    float low = center.a, high = low;
    for (int j = -2; j <= 2; ++j)
        for (int i = -2; i <= 2; ++i) {
            if (i * i + j * j > 4) continue;
            int2 point = clamp(p + int2(i, j), int2(0), last);
            float4 sample = float4(image.read(uint2(point)));
            float3 chroma = (sample.rgb - sample.a) / (sample.a + 0.063f);
            float w = 1.f / (1.f + float(i * i + j * j) * 0.47f);
            float variation = abs(sample.a - center.a);
            float similarity = 1.f / (1.f + 3.15f * variation);
            low = min(low, sample.a);
            high = max(high, sample.a);
            sum += chroma * w * similarity;
            weight += w * similarity;
            magnitude += length(chroma) * w * similarity;
        }
    float consistency = saturate(length(sum) / max(1.e-7f, magnitude));
    float edge = smoothstep(0.051f, 0.34f, high - low);
    float3 filtered = mix(base, sum / weight, 0.38f + 0.58f * edge);
    float protect = smoothstep(0.35f, 0.965f, consistency);
    filtered *= 1.f - edge * (1.f - protect);
    return saturate(center.a + (center.a + 0.063f) * filtered);
}

kernel void cleanMosaic(constant Exposure& f [[buffer(0)]], texture2d<half> input [[texture(0)]],
                        texture2d<half, access::write> output [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    output.write(half4(half3(suppressFalseColor(input, p, f.size.xy)), 1.h), p);
}
