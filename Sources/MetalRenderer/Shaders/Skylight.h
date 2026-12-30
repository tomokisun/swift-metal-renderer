kernel void projectSkylight(texture2d<half> sky [[texture(0)]], constant Frame& f [[buffer(0)]],
                             device float4* coefficients [[buffer(1)]], uint band [[threadgroup_position_in_grid]],
                             uint lane [[thread_index_in_simdgroup]], uint width [[threads_per_simdgroup]]) {
    constexpr uint columns = 128, rows = 64;
    float3 sum = 0.f;
    for (uint i = lane; i < columns * rows; i += width) {
        float a = (float(i % columns) + 0.5f) * (2.f * pi / columns);
        float y = (float(i / columns) + 0.5f) / rows;
        float radius = sqrt(1.f - y * y);
        float x = radius * sin(a), z = -radius * cos(a);
        float basis[] = {0.2820947918f, 0.325735008f * x, 0.325735008f * y, 0.325735008f * z,
                         0.273137107f * x * y, 0.273137107f * y * z, 0.07884789f * (3.f * z * z - 1.f),
                         0.273137107f * x * z, 0.136568554f * (x * x - y * y)};
        sum += scatteredLight(float3(x, y, z), f, sky) * basis[band];
    }
    sum = simd_sum(sum);
    if (lane == 0) coefficients[band] = float4(sum * (2.f * pi / (columns * rows)), 0.f);
}

struct SkylightGrid {
    float2 low;
    float spacing;
    uint levelCount;
};

struct SkylightLocation {
    float3 position;
    float weight;
};

inline float terrainHeight(texture2d<float> ground, float2 cell, uint2 last) {
    uint2 a = uint2(cell), b = min(a + 1u, last);
    float2 f = cell - float2(a);
    float near = mix(ground.read(a).r, ground.read(uint2(b.x, a.y)).r, f.x);
    float far = mix(ground.read(uint2(a.x, b.y)).r, ground.read(b).r, f.x);
    return mix(near, far, f.y);
}

inline SkylightLocation skylightLocation(float3 p, constant SkylightGrid& grid, constant float* heights,
                                          texture2d<float> ground) {
    float2 size = float2(ground.get_width(), ground.get_height());
    float2 xz = (p.xz - grid.low) / grid.spacing;
    float2 cell = clamp(xz, 0.f, size - 1.f);
    float2 outside = abs(xz - cell);
    float2 cover = 1.f - smoothstep(0.f, 1.f, outside);
    float y = p.y - terrainHeight(ground, cell, uint2(size) - 1u);
    uint last = grid.levelCount - 1u;
    float below = last > 0 ? heights[1] - heights[0] : grid.spacing;
    float above = last > 0 ? heights[last] - heights[last - 1] : grid.spacing;
    float excess = max((min(0.f, heights[0]) - y) / below, (y - heights[last]) / above);
    float weight = cover.x * cover.y * (1.f - smoothstep(0.f, 1.f, excess));
    uint lo = 0, hi = last;
    while (lo + 1u < hi) {
        uint mid = (lo + hi) / 2u;
        if (heights[mid] < y) lo = mid;
        else hi = mid;
    }
    float level = last == 0u ? 0.f : float(lo) + saturate((y - heights[lo]) / (heights[hi] - heights[lo]));
    return {float3((cell + 0.5f) / size, (level + 0.5f) / float(grid.levelCount)), weight};
}

inline float3 upperSky(float3 n, constant Frame& f, constant float4* upper) {
    if (n.y <= -1.f) return 0.f;
    if (f.environment.w > 1.5f) return diffuseEnvironment(n, f, upper);
    if (f.environment.w > 0.f) return f.environment.rgb * (0.5f + 0.5f * n.y);
    return gridIrradiance(n, upper).rgb;
}

struct SkylightProbe {
    float4 sky[9];
    float3 sun[9];
    float3 zenith, solar;
    float vertexVisibility;

    float3 irradiance(float3 n, constant Frame& f, constant float4* upper) const {
        float4 incident = gridIrradiance(n, sky);
        float open = 0.5f + 0.5f * n.y;
        float share = vertexVisibility >= 0.f ? vertexVisibility : saturate(incident.a / max(1.e-5f, open));
        return upperSky(n, f, upper) * share + incident.rgb * zenith + gridIrradiance(n, sun) * solar;
    }
};

inline LocalLight fieldLight(float3 at, float3 n, float3 r, float3 transmission, float vertexVisibility,
                             float3 sunlight, constant Frame& f, constant float4* upper,
                             texture3d<half> sky, texture3d<half> sun) {
    SkylightProbe probe;
    for (uint i = 0; i < 9; ++i) {
        float3 uv = float3(at.xy, (float(i) + at.z) / 9.f);
        probe.sky[i] = float4(sky.sample(linearEdge, uv, level(0)));
        probe.sun[i] = float3(sun.sample(linearEdge, uv, level(0)).rgb);
    }
    probe.zenith = upperSky(float3(0, 1, 0), f, upper);
    probe.solar = pi * sunlight;
    probe.vertexVisibility = vertexVisibility;
    float3 diffuse = probe.irradiance(n, f, upper);
    if (any(transmission > 0.f)) diffuse += probe.irradiance(-n, f, upper) * transmission;
    return {diffuse, probe.irradiance(r, f, upper)};
}
