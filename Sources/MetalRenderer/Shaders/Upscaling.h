struct Displacement {
    float4x4 before;
    float2 jitter;
    float2 size;
};

struct TemporalSample {
    float2 motion [[color(0)]];
    float reactive [[color(1)]];
};

struct Mover {
    float4 clip [[position]];
    float4 now, before;
};

inline float2 screenPlace(float4 clip) {
    return float2(0.5f, -0.5f) * clip.xy / clip.w + 0.5f;
}

inline float2 backward(float2 now, float4 before, constant Displacement& step) {
    return before.w > 0.f ? (screenPlace(before) - now) * step.size : float2(0.f);
}

fragment TemporalSample cameraMotionFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                             constant Displacement& step [[buffer(1)]],
                                             depth2d<float> depth [[texture(0)]]) {
    float z = depth.read(uint2(in.position.xy));
    float3 ray = viewRay(in.uv, f);
    float4 place = z > 0.f ? float4(f.camera.xyz + ray * viewDepth(z, f), 1.f) : float4(ray, 0.f);
    return {backward(in.uv - step.jitter, step.before * place, step), 0.f};
}

fragment float2 foremostMotionFragment(Screen in [[stage_in]], depth2d<float> depth [[texture(0)]],
                                       texture2d<float> motion [[texture(1)]]) {
    int2 at = int2(in.position.xy), last = int2(depth.get_width(), depth.get_height()) - 1;
    float nearest = -1.f;
    uint2 source = uint2(at);
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            uint2 place = uint2(clamp(at + int2(x, y), int2(0), last));
            float z = depth.read(place);
            if (z <= nearest) continue;
            nearest = z;
            source = place;
        }
    }
    return motion.read(source).xy;
}

vertex Mover moverVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                         const device Vertex* vertices [[buffer(2)]], const device Instance* instances [[buffer(3)]],
                         constant Displacement& step [[buffer(4)]], const device Vertex* earlier [[buffer(5)]],
                         constant Draw& earlierDraw [[buffer(6)]], uint index [[vertex_id]],
                         uint instance [[instance_id]]) {
    Instance inst = instances[instance];
    float4 clip = f.viewProjection * float4(vertexPosition(vertices[index].position, inst, d, f), 1.f);
    float4 now = clip - float4(float2(2.f, -2.f) * step.jitter * clip.w, 0.f, 0.f);
    return {clip, now, step.before * float4(vertexPosition(earlier[index].position, inst, earlierDraw, f), 1.f)};
}

inline bool isHidden(Mover in, depth2d<float> depth) {
    float z = depth.read(uint2(in.clip.xy));
    return abs(z - in.clip.z) > 4.e-4f * z + 1.e-7f;
}

fragment TemporalSample moverFragment(Mover in [[stage_in]], constant Displacement& step [[buffer(1)]],
                                      depth2d<float> depth [[texture(0)]]) {
    if (isHidden(in, depth)) discard_fragment();
    return {backward(screenPlace(in.now), in.before, step), 0.f};
}

fragment TemporalSample erraticFragment(Mover in [[stage_in]], constant Displacement& step [[buffer(1)]],
                                        depth2d<float> depth [[texture(0)]]) {
    if (isHidden(in, depth)) discard_fragment();
    return {backward(screenPlace(in.now), in.before, step), 1.f};
}
