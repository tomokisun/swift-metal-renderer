constant float furTag = -4.f;

struct SurfaceAxes {
    float3 across, upward;
};

inline SurfaceAxes surfaceAxes(const device Vertex* vertices, const device uint* neighbors, uint id, Instance inst,
                               constant Draw& d) {
    Vertex p = vertices[id];
    float2 scale = d.maps.xy * float2(1.f, -1.f);
    float3 across = 0.f, upward = 0.f;
    float mass = 0.f;
    for (uint i = neighbors[id]; i < neighbors[id + 1]; i += 2) {
        Vertex q = vertices[neighbors[i]], r = vertices[neighbors[i + 1]];
        float2 a = (q.uv - p.uv) * scale, b = (r.uv - p.uv) * scale;
        float3 e = q.position - p.position, g = r.position - p.position;
        float area = a.x * b.y - a.y * b.x;
        across += sign(area) * (e * b.y - g * a.y);
        upward += sign(area) * (g * a.x - e * b.x);
        mass += abs(area);
    }
    if (mass < 1.e-12f) return {float3(0.f), float3(0.f)};
    across = rotateBy((across / mass) * inst.scale, inst.rotation);
    upward = rotateBy((upward / mass) * inst.scale, inst.rotation);
    return {rotateBy(across * d.transform.scale, d.transform.rotation),
            rotateBy(upward * d.transform.scale, d.transform.rotation)};
}

template <typename Tint> struct CombedVertex {
    float4 clip [[position]];
    float3 world;
    float3 normal;
    Tint tint;
    float2 uv;
    float4 tangent;
    float3 across, upward;
    float beyond [[clip_distance]][1];
};

template <typename Tint> struct CombedVarying {
    float4 clip [[position]];
    float3 world;
    float3 normal;
    Tint tint;
    float2 uv;
    float4 tangent;
    float3 across, upward;
};

template <typename Tint, bool isColored>
vertex CombedVertex<Tint> combedMeshVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                                           const device Vertex* vertices [[buffer(2)]],
                                           const device Instance* instances [[buffer(3)]],
                                           const device uint* colors [[buffer(4)]],
                                           constant float& nearest [[buffer(5)]],
                                           const device uint* neighbors [[buffer(6)]], uint index [[vertex_id]],
                                           uint instance [[instance_id]]) {
    Tint color = Tint(1.f);
    if constexpr (isColored) color = vertexColor<Tint>(colors[index]);
    TrimmedVarying<Tint> v = trimmed(vertices[index], instances[instance], color, nearest, d, f);
    SurfaceAxes axes = surfaceAxes(vertices, neighbors, index, instances[instance], d);
    return {v.clip, v.world, v.normal, v.tint, v.uv, v.tangent, axes.across, axes.upward, {v.beyond[0]}};
}

template [[host_name("combedMeshVertex")]] vertex decltype(combedMeshVertex<float3, false>)
    combedMeshVertex<float3, false>;
template [[host_name("combedColoredMeshVertex")]] vertex decltype(combedMeshVertex<float3, true>)
    combedMeshVertex<float3, true>;
template [[host_name("combedSkyMeshVertex")]] vertex decltype(combedMeshVertex<float4, true>)
    combedMeshVertex<float4, true>;

struct Combing {
    float3 fiber;
    float spread, coverage;
};

template <typename Tint>
inline Combing combing(CombedVarying<Tint> v, float3 n, constant Draw& d, texture2d<half> normalMap,
                       texture2d<half> flow) {
    float2 uv = v.uv * d.maps.xy;
    float3 mark = float3(flow.sample(materialSampler, uv).rgb);
    float2 direction = 2.f * mark.xy - 1.f;
    float3 skin = normalize(v.normal), fiber = v.across * direction.x + v.upward * direction.y;
    if (dot(skin, n) < 0.f) skin = -skin;
    fiber -= skin * dot(fiber, skin);
    fiber -= (n + skin) * (dot(n, fiber) / (1.f + dot(n, skin)));
    float kept = 1.f;
    if (d.maps.z != 0.f) kept = saturate(length(2.f * float3(normalMap.sample(materialSampler, uv).rgb) - 1.f));
    float3 dx = dfdx(n), dy = dfdy(n);
    float spread = square(d.maps.z) * (1.f - kept) / max(kept, 1.e-5f) + (dot(dx, dx) + dot(dy, dy)) / 12.f;
    float coverage = saturate(mark.b), order = saturate(length(direction) / max(coverage, 1.e-5f));
    fiber = dot(fiber, fiber) > 1.e-32f ? normalize(fiber) * order : float3(0.f);
    return {fiber, saturate(spread), coverage};
}

template <typename Tint>
fragment SpecializedSurface furFragment(CombedVarying<Tint> v [[stage_in]], constant Frame& f [[buffer(0)]],
                                        constant Draw& d [[buffer(1)]],
                                        constant uint& sheen [[buffer(3)]], constant float2& mark [[buffer(4)]],
                                        texture2d<half> map [[texture(0)]],
                                        texture2d<half> paint [[texture(1)]], texture2d<half> slopes [[texture(2)]],
                                        texture2d<half> normalMap [[texture(3)]],
                                        texture2d<half> surfaceMap [[texture(4)]],
                                        texture2d<half> flow [[texture(5)]], bool front [[front_facing]]) {
    Varying point = {v.clip, v.world, v.normal, v.tint.rgb, v.uv, v.tangent};
    Surface skin = seenSurface<SpecializedRaster>(point, f, d, map, paint, slopes, normalMap, surfaceMap, front);
    Combing hair = combing(v, normalize(float3(skin.normal.xyz)), d, normalMap, flow);
    half roughness = skin.normal.w;
    SpecializedSurface result = recordedSurface<SpecializedRaster>(skin, v.tint, d, sheen, mark);
    if (hair.coverage < 2.f / 255.f) return result;
    result.surface.normal.w = roughness;
    result.surface.color.w = half(furTag - float(sheen) - 0.5f * hair.coverage);
    result.surface.effects = half4(half3(hair.fiber), half(hair.spread));
    return result;
}

template [[host_name("furFragment")]] fragment decltype(furFragment<float3>) furFragment<float3>;
template [[host_name("skyFurFragment")]] fragment decltype(furFragment<float4>) furFragment<float4>;
