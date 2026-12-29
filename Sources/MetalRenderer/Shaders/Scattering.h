// All directions point away from the scattering event. Values are scene-linear.
struct BSDF {
    float3 color, f0;
    float metal, alpha, glossyProbability;
};

struct Response {
    float3 weighted; // BSDF times incident cosine
    float pdf;       // mixture probability density in solid angle
};

inline BSDF materialBSDF(float3 color, float metallic, float roughness, float specular) {
    float m = saturate(metallic);
    float3 f0 = mix(float3(0.04f * specular), color, m);
    float weight = dot(f0, float3(0.2126f, 0.7152f, 0.0722f));
    float diffuse = (1.f - m) * dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    float p = weight <= 0.f ? 0.f : (diffuse < 1.e-6f ? 1.f : clamp(weight / (weight + diffuse), 0.09f, 0.94f));
    return {color, f0, m, max(0.006f, roughness * roughness), p};
}

inline float3x3 tangentFrame(float3 n) {
    float3 tangent = normalize(cross(abs(n.y) > 0.85f ? float3(1, 0, 0) : float3(0, 1, 0), n));
    return float3x3(tangent, cross(n, tangent), n);
}

inline float2 diskSample(float2 xi) {
    // Map the four wedges of a square to equal-area circular sectors.
    float2 u = 2.f * xi - 1.f;
    if (u.x == 0.f && u.y == 0.f) return 0.f;
    bool horizontal = abs(u.x) >= abs(u.y);
    float r = horizontal ? u.x : u.y;
    float a = (pi * 0.25f) * (horizontal ? u.y / r : 2.f - u.x / r);
    return r * float2(cos(a), sin(a));
}

// Visible-normal GGX sampling in a stretched hemisphere (Heitz, JCGT 2018).
inline float3 sampleVisibleNormal(float3 v, float alpha, float2 xi) {
    float3 view = normalize(float3(alpha * v.xy, max(0.00001f, v.z)));
    float3 x = view.z < 0.99999f ? normalize(float3(-view.y, view.x, 0.f)) : float3(1, 0, 0);
    float3 y = cross(view, x);
    float2 u = diskSample(xi);
    u.y = mix(sqrt(max(0.f, 1.f - u.x * u.x)), u.y, 0.5f + 0.5f * view.z);
    float3 nh = x * u.x + y * u.y + view * sqrt(max(0.f, 1.f - dot(u, u)));
    return normalize(float3(nh.xy * alpha, max(0.f, nh.z)));
}

inline float3 scatter(BSDF m, float3 n, float3 view, float selectLobe, float2 xi) {
    float3x3 basis = tangentFrame(n);
    if (selectLobe < m.glossyProbability) {
        float3 h = sampleVisibleNormal(transpose(basis) * view, m.alpha, xi);
        return reflect(-view, basis * h);
    }
    float2 disk = diskSample(xi);
    return basis * float3(disk, sqrt(max(0.f, 1.f - dot(disk, disk))));
}

inline Response evaluateBSDF(BSDF m, float3 n, float3 view, float3 l) {
    float nv = max(1.e-6f, dot(n, view)), nl = saturate(dot(n, l));
    float3 h = safeNormalize(l + view);
    float nh = saturate(dot(n, h)), vh = saturate(dot(view, h));
    float alpha2 = m.alpha * m.alpha;
    float D = alpha2 / (pi * square(1.f - (1.f - alpha2) * nh * nh));
    float maskV = sqrt(alpha2 + (1.f - alpha2) * nv * nv);
    float maskL = sqrt(alpha2 + (1.f - alpha2) * nl * nl);
    float G = 0.5f / max(1.e-8f, nl * maskV + nv * maskL);
    float3 F = m.glossyProbability > 0.f ? m.f0 + (1.f - m.f0) * pow5(1.f - vh) : float3(0.f);
    float3 diffuse = (1.f - F) * (1.f - m.metal) * m.color / pi;
    float specPDF = D * 0.5f / (nv + maskV);
    return {(diffuse + F * (D * G)) * nl, mix(nl / pi, specPDF, m.glossyProbability)};
}

inline float dielectricFresnel(float cosine, float eta) {
    float sin2 = eta * eta * max(0.f, 1.f - cosine * cosine);
    if (sin2 >= 1.f) return 1.f;
    float transmitted = sqrt(1.f - sin2);
    float parallel = (cosine - eta * transmitted) / (cosine + eta * transmitted);
    float perpendicular = (eta * cosine - transmitted) / (eta * cosine + transmitted);
    return 0.5f * (parallel * parallel + perpendicular * perpendicular);
}

inline float powerWeight(float p, float q) {
    float scale = max(max(p, q), 1.e-20f);
    return square(p / scale) / max(1.e-20f, square(p / scale) + square(q / scale));
}

// A per-pixel scrambled two-dimensional Sobol sequence. Independent dimension
// seeds prevent the lens, light and BSDF samples from following one another.
inline uint mixBits(uint x) {
    x = (x ^ (x >> 16)) * 0x7feb352du;
    x = (x ^ (x >> 15)) * 0x846ca68bu;
    return x ^ (x >> 16);
}

inline uint scramble(uint value, uint seed) {
    uint x = reverse_bits(value);
    x ^= x * 0x3d20adeau;
    x += seed;
    x *= (seed >> 16) | 1u;
    x ^= x * 0x05526c56u;
    x ^= x * 0x53a22864u;
    return reverse_bits(x);
}

struct Sequence {
    uint sampleID;
    uint key;

    float2 next() thread {
        key += 0x9e3779b9u;
        // Scramble the sample index as well as each coordinate. Scrambling
        // coordinates alone would correlate successive bounces at each pixel.
        uint x = reverse_bits(scramble(sampleID, mixBits(key + 0x51633e2du)));
        uint y = x;
        y ^= (y & 0x55555555u) << 1u;
        y ^= (y & 0x33333333u) << 2u;
        y ^= (y & 0x0f0f0f0fu) << 4u;
        y ^= (y & 0x00ff00ffu) << 8u;
        y ^= (y & 0x0000ffffu) << 16u;
        uint2 u = uint2(scramble(x, mixBits(key)), scramble(y, mixBits(key + 0x32a5d9efu)));
        return (float2(u >> 9) + 0.5f) * (1.f / 8388608.f);
    }
};

inline Sequence sequenceFor(uint pixel, uint sampleID, uint seed) {
    return {sampleID, mixBits(pixel ^ seed)};
}
