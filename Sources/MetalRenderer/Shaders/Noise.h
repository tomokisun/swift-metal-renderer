// All lattice lookups wrap before hashing, including the neighbors used by the cellular fields.
inline float randomCell(int3 cell, int period) {
    uint3 p = uint3((cell + period) % period);
    uint x = (p.x * 1597334677u) ^ (p.y * 3812015801u) ^ (p.z * 2798796415u);
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return float(x >> 8) * (1.f / 16777216.f);
}

inline float lattice2(float2 uv, int period, int seed) {
    float2 p = uv * float(period);
    int3 c = int3(int2(floor(p)), seed);
    float2 t = fract(p);
    t = t * t * (3.f - 2.f * t);
    return mix(mix(randomCell(c, period), randomCell(c + int3(1, 0, 0), period), t.x),
               mix(randomCell(c + int3(0, 1, 0), period), randomCell(c + int3(1, 1, 0), period), t.x), t.y);
}

inline float lattice3(float3 uv, int period) {
    float3 p = uv * float(period);
    int3 c = int3(floor(p));
    float3 t = fract(p);
    t = t * t * (3.f - 2.f * t);
    float v[2];
    for (int z = 0; z < 2; ++z) {
        v[z] = mix(mix(randomCell(c + int3(0, 0, z), period), randomCell(c + int3(1, 0, z), period), t.x),
                   mix(randomCell(c + int3(0, 1, z), period), randomCell(c + int3(1, 1, z), period), t.x), t.y);
    }
    return mix(v[0], v[1], t.z);
}

inline float cellRidge(float2 uv) {
    const int n = 18;
    float2 p = uv * float(n);
    float nearest = 4.f, second = 4.f;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 c = int2(floor(p)) + int2(x, y);
            float2 offset = float2(randomCell(int3(c, 5), n), randomCell(int3(c, 7), n));
            float2 delta = float2(c) + 0.14f + 0.72f * offset - p;
            float d = dot(delta, delta);
            second = min(second, max(nearest, d));
            nearest = min(nearest, d);
        }
    }
    return saturate(2.f * (sqrt(second) - sqrt(nearest)));
}

kernel void generateMap(texture2d<half, access::write> result [[texture(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5f) / float(result.get_width());
    float b = 0.f, ridge = 0.f, amp = 0.5f;
    for (int i = 0; i < 6; ++i) {
        float v = lattice2(uv, 12 << i, i + 3);
        b += amp * v;
        ridge += amp * abs(2.f * lattice2(uv, 16 << i, i + 7) - 1.f);
        amp *= 0.52f;
    }
    result.write(half4(lattice2(uv, 8, 1), b, ridge, cellRidge(uv)), gid);
}

// Differentiate in texture space before mip generation. Averaging these gradients
// removes unresolved ridges without locking the normals to screen-space quads.
kernel void generateSlopes(texture2d<half, access::read> source [[texture(0)]],
                           texture2d<half, access::write> result [[texture(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    uint mask = source.get_width() - 1;
    float4 x = float4(source.read((gid + uint2(1, 0)) & mask) - source.read((gid - uint2(1, 0)) & mask));
    float4 y = float4(source.read((gid + uint2(0, 1)) & mask) - source.read((gid - uint2(0, 1)) & mask));
    float2 grain = float2(x.b, y.b) * 4.4f + float2(x.g, y.g) * 3.1f;
    float2 chips = float2(x.a, y.a) * 3.4f + grain * 0.4f;
    result.write(half4(0.5f + 0.5f * clamp(float4(grain, chips), -1.f, 1.f)), gid);
}

inline float cellular(float3 uv, int period) {
    float3 p = uv * float(period);
    int3 base = int3(floor(p));
    float d = 3.f;
    for (int z = -1; z <= 1; ++z)
        for (int y = -1; y <= 1; ++y)
            for (int x = -1; x <= 1; ++x) {
                int3 c = base + int3(x, y, z);
                float3 jitter = float3(randomCell(c, period), randomCell(c + int3(0, 2, 0), period),
                                       randomCell(c + int3(2, 0, 1), period));
                float3 delta = float3(c) + 0.1f + 0.8f * jitter - p;
                d = min(d, dot(delta, delta));
            }
    return saturate(1.f - sqrt(d));
}

kernel void generateVolume(texture3d<half, access::write> result [[texture(0)]],
                           uint3 gid [[thread_position_in_grid]]) {
    float3 p = (float3(gid) + 0.5f) / float(result.get_width());
    float a = lattice3(p, 4), b = lattice3(p, 8), c = lattice3(p, 16);
    float f = a * 0.52f + b * 0.265f + c * 0.135f + lattice3(p, 32) * 0.08f;
    float w = cellular(p, 6), w2 = cellular(p, 13);
    result.write(half4(f, mix(w, w2, 0.32f), c, w2), gid);
}

inline float4 field(texture2d<half> map, float2 uv) {
    return float4(map.sample(linearRepeat, uv, level(0.f)));
}
