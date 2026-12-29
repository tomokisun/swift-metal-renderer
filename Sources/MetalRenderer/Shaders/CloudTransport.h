// Offline Monte Carlo teacher for the procedural cloud field. No reference
// images, external textures or third-party weights enter these samples.
struct CloudRecord {
    CloudFeatures input;
    float4 position;
    float4 direction;
    float4 target;
};

inline float cloudRand(thread uint& state) {
    state = state * 747796405u + 2891336453u;
    uint bits = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (float((bits ^ (bits >> 22u)) >> 9) + 0.5f) * (1.f / 8388608.f);
}

inline float3 scatterDirection(float3 axis, thread uint& rng) {
    float g = cloudRand(rng) < 0.88f ? 0.76f : -0.22f;
    float u = cloudRand(rng);
    float t = (1.f - g * g) / (1.f - g + 2.f * g * u);
    float mu = clamp((1.f + g * g - t * t) / (2.f * g), -1.f, 1.f);
    float phi = 2.f * pi * cloudRand(rng);
    float3 right = normalize(cross(axis, abs(axis.y) > 0.97f ? float3(1, 0, 0) : float3(0, 1, 0)));
    float3 tangent = right * cos(phi) + cross(axis, right) * sin(phi);
    return mu * axis + sqrt(max(0.f, 1.f - mu * mu)) * tangent;
}

kernel void sampleCloudPoints(constant Frame& f [[buffer(0)]], constant uint2& params [[buffer(1)]],
                              device CloudRecord* records [[buffer(2)]], texture3d<half> shape [[texture(0)]],
                              texture3d<half> noise [[texture(1)]], texture3d<half> probes [[texture(2)]],
                              uint i [[thread_position_in_grid]]) {
    uint rng = params.x ^ ((i + 1) * 27215737u);
    float span = f.volume.x;
    float3 p = 0.f;
    float vertical = 2.f * cloudRand(rng) - 1.f;
    float phi = 2.f * pi * cloudRand(rng);
    float r = sqrt(max(0.f, 1.f - vertical * vertical));
    float3 dir = float3(cos(phi) * r, vertical, sin(phi) * r);
    if ((i & 7u) == 0u) dir = scatterDirection(f.sun.xyz, rng);
    float d = 0.f;
    for (int trial = 0; trial < 256; ++trial) {
        float px = cloudRand(rng), py = cloudRand(rng), pz = cloudRand(rng);
        p = layerPosition(float3(px, py, pz), span);
        d = densityAt(p, f.volume.xy, shape, noise);
        if (d > 0.04f) break;
    }
    // Bias three quarters of points toward the visible rim. The remaining
    // samples include the dark interior so both dense and thin layers are seen.
    if ((i % 4u) != 3u && d > 0.04f) {
        for (int j = 0; j < 38; ++j) {
            float3 q = p - dir * 0.018f;
            if (densityAt(q, f.volume.xy, shape, noise) < 0.045f) break;
            p = q;
        }
        float3 q = p + dir * (0.004f - 0.027f * log(cloudRand(rng)));
        if (densityAt(q, f.volume.xy, shape, noise) > 0.02f) p = q;
    }
    d = densityAt(p, f.volume.xy, shape, noise);
    CloudRecord sample;
    sample.input = featuresAt(p, dir, d, boundaryAt(p, span, shape), f, probes);
    sample.position = float4(p, d);
    sample.direction = float4(dir, 0);
    sample.target = 0.f;
    records[i] = sample;
}

inline float2 cloudWalk(float3 p, float3 view, constant Frame& f, texture3d<half> shape, texture3d<half> noise,
                        texture3d<half> probes, thread uint& rng) {
    float3 dir = scatterDirection(view, rng);
    float2 energy = 0.f;
    float throughput = 1.f;
    uint bounces = 0;
    float extinction = max(f.volume.w, 0.1f);
    // Delta tracking samples exponentially distributed flights in a uniform
    // majorant. Null collisions do not count as a scattering event.
    for (uint step = 0; step < 640u && bounces < 320u; ++step) {
        p -= dir * (log(cloudRand(rng)) / extinction);
        if (p.y <= 0.f || p.y >= 1.f) {
            energy.y += throughput * (p.y > 0.f ? 0.58f + 0.42f * max(0.f, dir.y) : 0.115f);
            break;
        }
        if (cloudRand(rng) > densityAt(p, f.volume.xy, shape, noise)) continue;
        ++bounces;
        throughput *= 0.996f;
        float visible = probeAt(p, f.volume.x, probes, 0.f).x;
        energy.x += throughput * visible * dropletPhase(dot(dir, f.sun.xyz));
        if (bounces > 80u) {
            if (cloudRand(rng) >= 0.986f) break;
            throughput /= 0.986f;
        }
        dir = scatterDirection(dir, rng);
    }
    return energy;
}

kernel void traceCloudTransport(constant Frame& f [[buffer(0)]], constant uint2& params [[buffer(1)]],
                                device CloudRecord* records [[buffer(2)]], texture3d<half> shape [[texture(0)]],
                                texture3d<half> noise [[texture(1)]], texture3d<half> probes [[texture(2)]],
                                uint point [[threadgroup_position_in_grid]],
                                uint lane [[thread_index_in_threadgroup]], uint width [[threads_per_threadgroup]]) {
    uint rng = (point * 1734671u + lane * 43727113u) ^ (params.x + 277803737u);
    float3 p = records[point].position.xyz;
    float3 dir = records[point].direction.xyz;
    float2 sums = 0.f;
    float2 squareSum = 0.f;
    for (uint j = lane; j < params.y; j += width) {
        float2 estimate = cloudWalk(p, dir, f, shape, noise, probes, rng);
        sums += estimate;
        squareSum += estimate * estimate;
    }
    float2 mean = simd_sum(sums) / float(params.y);
    float2 second = simd_sum(squareSum) / float(params.y);
    if (lane == 0u) records[point].target = float4(mean, max(0.f, second - mean * mean) / float(params.y - 1));
}

kernel void evaluateCloudModel(const device CloudFeatures* features [[buffer(0)]],
                               constant half4* network [[buffer(1)]], device float2* predicted [[buffer(2)]],
                               uint id [[thread_position_in_grid]]) {
    predicted[id] = evaluateCloudNetwork(features[id], network);
}
