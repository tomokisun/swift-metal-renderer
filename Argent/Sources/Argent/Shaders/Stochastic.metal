// A different nested permutation for each pair of path dimensions.
inline uint hash32(uint v) {
    v ^= v >> 17u;
    v *= 0xed5ad4bbu;
    v ^= v >> 11u;
    v *= 0xac4c1b51u;
    v ^= v >> 15u;
    v *= 0x31848babu;
    return v ^ (v >> 14u);
}
inline uint permuteLow(uint v, uint seed) {
    v ^= v * 0x53a22864u;
    v += seed;
    v ^= v * 0x05526c56u;
    v *= (seed >> 5u) | 1u;
    v ^= v * 0x3d20adeau;
    return v;
}
inline float unorm(uint x) {
    return (float(x >> 9u) + 0.5f) / 8388608.f;
}
struct Stream {
    uint index, dimension;
    float2 sample() thread {
        dimension += 0x9e3779b9u;
        uint h = hash32(dimension);
        uint x = reverse_bits(permuteLow(reverse_bits(index), h));
        uint y = x;
        y ^= (y & 0xaaaaaaaau) >> 1u;
        y ^= (y & 0xccccccccu) >> 2u;
        y ^= (y & 0xf0f0f0f0u) >> 4u;
        y ^= (y & 0xff00ff00u) >> 8u;
        y ^= y >> 16u;
        return float2(unorm(reverse_bits(permuteLow(x, hash32(h ^ 0xa30d12cbu)))),
                      unorm(reverse_bits(permuteLow(y, hash32(h ^ 0xf15d142cu)))));
    }
};
inline uint lattice(int2 i) {
    return hash32(as_type<uint>(i.x) * 0xad85c0bdu ^ as_type<uint>(i.y) * 0xe3e1b669u);
}
inline float gradientNoise(float2 p) {
    int2 tile = int2(floor(p));
    float2 f = fract(p);
    float2 w = f * f * (3.f - 2.f * f);
    float lo = mix(unorm(lattice(tile)), unorm(lattice(tile + int2(1, 0))), w.x);
    float hi = mix(unorm(lattice(tile + int2(0, 1))), unorm(lattice(tile + 1)), w.x);
    return mix(lo, hi, w.y);
}
inline float2 rotateField(float2 p) {
    return float2(0.8f * p.x - 0.6f * p.y, 0.6f * p.x + 0.8f * p.y);
}
inline float fbm(float2 p) {
    float a = gradientNoise(p);
    p = rotateField(p * 2.17f) + 13.f;
    float b = gradientNoise(p);
    p = rotateField(p * 1.93f) + 27.f;
    return 0.55f * a + 0.29f * b + 0.16f * gradientNoise(p);
}
inline float2 noiseSlope(float2 p) {
    float2 d = float2(0.17f, 0.f);
    float center = gradientNoise(p);
    return (float2(gradientNoise(p + d.xy), gradientNoise(p + d.yx)) - center) * (1.f / 0.17f);
}
// Cell height, groove distance, center vector. All are tied to material coordinates.
inline float4 hideCell(float2 p) {
    int2 origin = int2(floor(p));
    float2 f = fract(p), best = 0.f;
    float a = 10.f, b = 10.f, color = 0.f;
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++) {
            int2 k = int2(x, y);
            uint bits = lattice(origin + k);
            float2 q = f - float2(k) - (0.084f + 0.832f * float2(unorm(bits), unorm(hash32(bits))));
            float d = dot(q, q);
            if (d < a) {
                b = a;
                a = d;
                color = unorm(hash32(bits ^ 0xb6c32edbu));
                best = q;
            } else if (d < b)
                b = d;
        }
    return float4(color, sqrt(b) - sqrt(a), best);
}
