constexpr sampler panoramaSampler(coord::normalized, s_address::repeat, t_address::clamp_to_edge, filter::linear,
                                  mip_filter::linear);

inline float3 panoramaLocal(float3 d, constant Frame& f) {
    return float3(d.x * f.environment.y - d.z * f.environment.x, d.y,
                  d.x * f.environment.x + d.z * f.environment.y);
}

inline float2 panoramaUV(float3 direction, constant Frame& f) {
    float3 v = panoramaLocal(direction, f);
    return float2(atan2(v.x, -v.z) * (0.5f / pi) + 0.5f, acos(clamp(v.y, -1.f, 1.f)) / pi);
}

inline float3 environmentRadiance(float3 direction, constant Frame& f, texture2d<half> map, float mip) {
    return float3(map.sample(panoramaSampler, panoramaUV(direction, f), level(mip)).rgb) * f.environment.z;
}

inline float3 diffuseEnvironment(float3 direction, constant Frame& f, constant float4* sh) {
    float3 n = panoramaLocal(direction, f);
    float3 diffuse = sh[0].rgb * 0.2820947918f;
    diffuse += 0.488602512f * (sh[1].rgb * n.x + sh[2].rgb * n.y + sh[3].rgb * n.z);
    diffuse += 1.09254843f * (sh[4].rgb * n.x * n.y + sh[5].rgb * n.y * n.z + sh[7].rgb * n.x * n.z);
    diffuse += 0.315391565f * sh[6].rgb * (3.f * n.z * n.z - 1.f);
    diffuse += 0.546274215f * sh[8].rgb * (n.x * n.x - n.y * n.y);
    return max(diffuse, 0.f) * f.environment.z;
}

inline uint pickInterval(const device float2* cdf, uint count, thread float& value) {
    uint low = 0u, high = count - 1u;
    while (low < high) {
        uint mid = (low + high) / 2u;
        if (cdf[mid].x <= value)
            low = mid + 1;
        else
            high = mid;
    }
    float origin = low == 0u ? 0.f : cdf[low - 1u].x;
    value = saturate((value - origin) / max(1.e-12f, cdf[low].x - origin));
    return low;
}

inline float environmentPDF(float3 direction, constant Frame& f, const device float2* distribution) {
    uint2 size = uint2(distribution[0]);
    float2 uv = panoramaUV(direction, f);
    uint2 cell = min(uint2(uv * float2(size)), size - 1u);
    return distribution[1u + size.y + cell.y * size.x + cell.x].y;
}

inline float4 sampleEnvironment(float2 xi, constant Frame& f, const device float2* distribution) {
    uint2 size = uint2(distribution[0]);
    float u = xi.x, v = xi.y;
    uint row = pickInterval(distribution + 1, size.y, v);
    const device float2* columns = distribution + 1 + size.y + row * size.x;
    uint col = pickInterval(columns, size.x, u);
    float phi = (float(col) + u) * (2.f * pi / float(size.x)) - pi;
    float theta = pi / float(size.y);
    float y = mix(cos(theta * float(row)), cos(theta * float(row + 1)), v);
    float r = sqrt(max(0.f, 1.f - y * y));
    float x = r * sin(phi), z = -r * cos(phi);
    float3 dir = float3(x * f.environment.y + z * f.environment.x, y, z * f.environment.y - x * f.environment.x);
    return float4(dir, columns[col].y);
}

template <typename Coefficients> inline auto gridIrradiance(float3 n, Coefficients sh) {
    auto sum = sh[0] * 0.2820947918f;
    sum += 0.488602512f * (sh[1] * n.x + sh[2] * n.y + sh[3] * n.z);
    sum += 1.09254843f * (sh[4] * n.x * n.y + sh[5] * n.y * n.z + sh[7] * n.x * n.z);
    sum += 0.315391565f * sh[6] * (3.f * n.z * n.z - 1.f);
    sum += 0.546274215f * sh[8] * (n.x * n.x - n.y * n.y);
    return max(sum, 0.f);
}

struct LocalLight {
    float3 diffuse, reflected;
};

inline float reflectionScale(float3 local, float3 around) {
    float3 luminance = float3(0.2126f, 0.7152f, 0.0722f);
    return saturate(dot(local, luminance) / max(1.e-6f, dot(around, luminance)));
}
