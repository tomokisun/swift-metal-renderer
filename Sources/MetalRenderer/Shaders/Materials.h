inline float3 vertexPosition(float3 position, Instance inst, constant Draw& d, constant Frame& f) {
    float3 p = rotateBy(position * inst.scale, inst.rotation) + inst.position;
    p = rotateBy(p * d.transform.scale, d.transform.rotation) + d.transform.position;
    if (d.params.y == 7.f) {
        float t = f.camera.w;
        float3 base = rotateBy(inst.position * d.transform.scale, d.transform.rotation) + d.transform.position;
        float gust = sin(dot(base.xz, float2(0.58f, 0.37f)) - t * 2.1f) +
                     0.4f * sin(dot(base.xz, float2(-1.7f, 2.6f)) + t * 3.5f);
        p.xz += float2(1.f, 0.46f) * (0.045f + 0.037f * gust) * position.y * inst.scale.y;
    }
    return p;
}

template <typename Point>
vertex float4 shadowVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                           const device Point* points [[buffer(2)]],
                           const device Instance* instances [[buffer(3)]], uint index [[vertex_id]],
                           uint instance [[instance_id]]) {
    return f.shadowMatrix * float4(vertexPosition(points[index].position, instances[instance], d, f), 1.f);
}

template [[host_name("shadowVertex")]] vertex decltype(shadowVertex<Vertex>) shadowVertex<Vertex>;
template [[host_name("silhouetteShadowVertex")]] vertex decltype(shadowVertex<SilhouettePoint>)
    shadowVertex<SilhouettePoint>;

vertex Varying meshVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                          const device Vertex* vertices [[buffer(2)]],
                          const device Instance* instances [[buffer(3)]], uint index [[vertex_id]],
                          uint instance [[instance_id]]) {
    Vertex v = vertices[index];
    Instance inst = instances[instance];
    float3 pos = vertexPosition(v.position, inst, d, f);
    float3 n = rotateBy(v.normal / inst.scale, inst.rotation);
    n = normalize(rotateBy(n / d.transform.scale, d.transform.rotation));
    float3 t = rotateBy(float3(v.tangent.xyz) * inst.scale, inst.rotation);
    t = rotateBy(t * d.transform.scale, d.transform.rotation);
    return {f.viewProjection * float4(pos, 1.f), pos,  n,
            d.transform.tint * inst.tint,        v.uv, float4(t, v.tangent.w)};
}

template <typename Tint> inline Tint vertexColor(uint packed) {
    float4 color = unpack_unorm4x8_srgb_to_float(packed);
    if constexpr (is_same<Tint, float4>::value)
        return color;
    else
        return color.rgb;
}

template <typename Tint> inline Tint vertexTint(float3 tint, Tint color) {
    if constexpr (is_same<Tint, float4>::value)
        return float4(tint * color.rgb, color.a);
    else
        return tint * color;
}

template <typename Tint>
vertex MeshVarying<Tint> coloredMeshVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                                 const device Vertex* vertices [[buffer(2)]],
                                 const device Instance* instances [[buffer(3)]],
                                 const device uint* colors [[buffer(4)]], uint index [[vertex_id]],
                                 uint instance [[instance_id]]) {
    Vertex v = vertices[index];
    Instance inst = instances[instance];
    float3 pos = vertexPosition(v.position, inst, d, f);
    float3 n = rotateBy(v.normal / inst.scale, inst.rotation);
    n = normalize(rotateBy(n / d.transform.scale, d.transform.rotation));
    float3 t = rotateBy(float3(v.tangent.xyz) * inst.scale, inst.rotation);
    t = rotateBy(t * d.transform.scale, d.transform.rotation);
    Tint color = vertexColor<Tint>(colors[index]);
    return {f.viewProjection * float4(pos, 1.f), pos,  n,
            vertexTint(d.transform.tint * inst.tint, color), v.uv, float4(t, v.tangent.w)};
}

template [[host_name("coloredMeshVertex")]] vertex decltype(coloredMeshVertex<float3>) coloredMeshVertex<float3>;
template [[host_name("skyMeshVertex")]] vertex decltype(coloredMeshVertex<float4>) coloredMeshVertex<float4>;

template <typename Tint> struct TrimmedVarying {
    float4 clip [[position]];
    float3 world;
    float3 normal;
    Tint tint;
    float2 uv;
    float4 tangent;
    float beyond [[clip_distance]][1];
};

template <typename Tint>
inline TrimmedVarying<Tint> trimmed(Vertex v, Instance inst, Tint color, float nearest, constant Draw& d,
                              constant Frame& f) {
    float3 pos = vertexPosition(v.position, inst, d, f);
    float3 n = rotateBy(v.normal / inst.scale, inst.rotation);
    n = normalize(rotateBy(n / d.transform.scale, d.transform.rotation));
    float3 t = rotateBy(float3(v.tangent.xyz) * inst.scale, inst.rotation);
    t = rotateBy(t * d.transform.scale, d.transform.rotation);
    return {f.viewProjection * float4(pos, 1.f), pos,  n,
            vertexTint(d.transform.tint * inst.tint, color), v.uv, float4(t, v.tangent.w),
            {dot(pos - f.camera.xyz, f.forward.xyz) - nearest}};
}

vertex TrimmedVarying<float3> trimmedMeshVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                                        const device Vertex* vertices [[buffer(2)]],
                                        const device Instance* instances [[buffer(3)]],
                                        constant float& nearest [[buffer(5)]], uint index [[vertex_id]],
                                        uint instance [[instance_id]]) {
    return trimmed(vertices[index], instances[instance], float3(1.f), nearest, d, f);
}

template <typename Tint>
vertex TrimmedVarying<Tint> trimmedColoredMeshVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                                               const device Vertex* vertices [[buffer(2)]],
                                               const device Instance* instances [[buffer(3)]],
                                               const device uint* colors [[buffer(4)]],
                                               constant float& nearest [[buffer(5)]], uint index [[vertex_id]],
                                               uint instance [[instance_id]]) {
    Tint color = vertexColor<Tint>(colors[index]);
    return trimmed(vertices[index], instances[instance], color, nearest, d, f);
}

template [[host_name("trimmedColoredMeshVertex")]] vertex decltype(trimmedColoredMeshVertex<float3>)
    trimmedColoredMeshVertex<float3>;
template [[host_name("trimmedSkyMeshVertex")]] vertex decltype(trimmedColoredMeshVertex<float4>)
    trimmedColoredMeshVertex<float4>;

inline float3 perturb(float3 n, float2 slopes, float2 skew = float2(0.f)) {
    float3 grad = float3(slopes.x, dot(slopes, skew), slopes.y);
    return normalize(n - grad + n * dot(grad, n));
}

inline float4 gradientMap(texture2d<half> map, float2 uv) {
    return float4(map.sample(linearRepeat, uv)) * 2.f - 1.f;
}

inline float4 detail(texture2d<half> map, float2 uv) {
    return float4(map.sample(linearRepeat, uv));
}

// World-space projection keeps bedding planes continuous across steep cliffs.
inline float4 triplanar(texture2d<half> tex, float3 p, float3 weights) {
    return detail(tex, p.zy) * weights.x + detail(tex, p.xz) * weights.y + detail(tex, p.xy) * weights.z;
}

inline float3 strataNormal(texture2d<half> slopes, float3 n, float3 p, float3 weights) {
    float2 zy = gradientMap(slopes, p.zy).xy;
    float2 xz = gradientMap(slopes, p.xz).xy;
    float2 xy = gradientMap(slopes, p.xy).xy;
    float3 grad = float3(0, zy.y, zy.x) * weights.x + float3(xz.x, 0, xz.y) * weights.y + float3(xy, 0) * weights.z;
    return grad - n * dot(grad, n);
}

struct FootprintSampling {
    float4 operator()(texture2d<half> map, float2 uv) const thread {
        return float4(map.sample(materialSampler, uv));
    }
};

struct SharpenedSampling {
    float levels;

    float4 operator()(texture2d<half> map, float2 uv) const thread {
        return float4(map.sample(materialSampler, uv, bias(levels)));
    }
};

template <typename Sampling = FootprintSampling>
inline Surface evaluateSurface(Varying v, float4 color, float4 params, float4 maps, texture2d<half> map,
                               texture2d<half> paint, texture2d<half> slopes, texture2d<half> normalMap,
                               texture2d<half> surfaceMap, bool front, uint features = 0xffffffffu,
                               Sampling sampled = Sampling()) {
    float3 p = v.world * params.z;
    float3 n = normalize(v.normal) * (front ? 1.f : -1.f);
    float3 albedo = color.xyz * v.tint;
    float metallic = saturate(params.x), roughness = clamp(color.w, 0.045f, 1.f);
    float2 uv = v.uv * maps.xy;
    if (params.w > 0.5f) albedo *= sampled(paint, uv).rgb;
    switch (uint(params.y)) {
    case 1: { // strata, fractures, wind-blown snow
        if ((features & (1u << 1)) == 0u) break;
        float3 w = n * n;
        w = (w * w) / max(1.e-5f, dot(w, w));
        float4 wide = detail(map, rotate2(p.xz) * 0.00021f);
        float3 strata = p;
        strata.y += 0.39f * p.x - 0.27f * p.z + 108.f * (wide.g - 0.5f);
        float4 seams = triplanar(map, strata * float3(0.00048f, 0.0021f, 0.00068f), w);
        float3 fractured = p * float3(0.0027f, 0.0037f, 0.0021f) + seams.gbr * 0.04f;
        float4 grain = triplanar(map, fractured, w);
        float4 grit = triplanar(map, strata * 0.014f, w);
        float3 grad = strataNormal(slopes, n, strata * 0.00066f, w) * 1.7f +
                      strataNormal(slopes, n, fractured * 0.93f, w) * 2.1f;
        float3 rockNormal = normalize(n - grad);
        float band = 0.53f * seams.b + 0.29f * grain.b + 0.18f * grit.g;
        float snowline = 2160.f + 440.f * (wide.g - 0.5f) + 245.f * (seams.r - 0.5f);
        float cold = saturate((p.y - snowline) * 0.00106f);
        float slope = mix(n.y, rockNormal.y, 0.46f);
        float retention = slope + 0.38f * (band - 0.41f) + 0.24f * (grain.r - 0.5f) + 0.16f * (grit.r - 0.5f) +
                          0.07f * seams.g - 0.065f * n.x;
        float snow = smoothstep(0.756f, 0.857f, retention + 0.373f * cold) *
                     smoothstep(-260.f, 115.f, p.y - snowline + 340.f * (band - 0.4f));
        float striation = 0.38f + 0.71f * seams.g + 0.51f * grain.b;
        float3 stone = mix(float3(0.028f, 0.025f, 0.026f), float3(0.19f, 0.174f, 0.154f),
                           saturate((band - 0.23f) * 1.96f + 0.43f * (wide.g - 0.46f)));
        stone *= striation * (0.67f + 0.5f * grit.g + 0.22f * grain.a);
        float3 ice = float3(0.81f, 0.87f, 0.94f) * (0.81f + 0.31f * grain.g);
        albedo *= mix(stone, ice, snow);
        n = normalize(mix(rockNormal, n, snow * 0.76f));
        roughness = mix(0.86f, 0.63f, snow);
        break;
    }
    case 2: { // ground cover
        if ((features & (1u << 2)) == 0u) break;
        float4 patches = detail(map, p.xz * 0.0033f);
        float4 clumps = detail(map, rotate2(p.xz) * 0.028f);
        float4 blades = detail(map, p.xz * float2(1.4f, 2.9f));
        float dry = smoothstep(0.35f, 0.76f, patches.g * 0.58f + clumps.g * 0.27f + patches.r * 0.15f);
        if (params.w > 0.5f) {
            albedo *= mix(float3(0.39f, 1.14f, 0.38f), float3(1.65f, 1.73f, 0.86f), dry);
        } else {
            albedo *= mix(float3(0.09f, 0.165f, 0.025f), float3(0.36f, 0.31f, 0.077f), dry);
        }
        albedo *= (0.69f + 0.34f * clumps.g + 0.25f * blades.r);
        float2 grain = p.xz * float2(0.23f, 0.12f);
        float4 fieldDetail = detail(map, grain + 0.034f * clumps.gb);
        albedo *= (0.71f + 0.4f * fieldDetail.r + 0.21f * fieldDetail.g);
        metallic = 0.f;
        n = perturb(n, 0.38f * gradientMap(slopes, grain).xy);
        break;
    }
    case 3: { // sand and reefs
        if ((features & (1u << 3)) == 0u) break;
        float4 a = detail(map, p.xz * 0.024f);
        float4 b = detail(map, rotate2(p.xz) * 0.075f);
        float4 sand = detail(map, p.xz * 0.54f);
        float reef = smoothstep(0.50f, 0.64f, a.r * 0.44f + b.g * 0.32f + sand.g * 0.24f);
        float ripple = sin(18.f * p.z + 6.f * b.r + 5.f * sand.g);
        float3 sandColor = float3(0.84f, 0.77f, 0.60f) * (0.9f + ripple * 0.053f + sand.g * 0.17f);
        albedo *= mix(sandColor, float3(0.14f, 0.18f, 0.13f) * (0.32f + 1.3f * sand.b), reef);
        n = perturb(n, reef * gradientMap(slopes, p.xz * 0.12f).xy + float2(0.f, 0.09f * ripple));
        break;
    }
    case 4:
    case 5: { // gravel and soil
        if ((features & 48u) == 0u) break;
        float2 q = p.xz + float2(0.71f, -0.82f) * p.y;
        float4 a = detail(map, q * 0.18f);
        float4 b = detail(map, rotate2(q) * 1.3f + a.gb * 0.053f);
        float4 c = detail(map, q * 6.7f);
        float4 dust = detail(map, rotate2(q) * 29.f);
        float grit = b.b * 0.31f + c.b * 0.34f + dust.g * 0.35f;
        float4 ridges = gradientMap(slopes, q * 0.35f + a.gr * 0.021f);
        float4 gritSlope = gradientMap(slopes, q * 1.76f);
        float2 micro = gradientMap(slopes, q * 5.41f).xy;
        float crevice = smoothstep(0.01f, 0.22f, c.a);
        bool ground = params.y == 4.f;
        albedo *= (0.31f + grit * 1.32f + 0.21f * a.g) * (0.75f + 0.25f * crevice);
        albedo *= mix(float3(0.86f, 0.8f, 0.7f), float3(1.12f, 1.14f, 1.20f), a.r);
        if (ground) {
            albedo *= 0.65f + 0.62f * b.r;
        }
        float2 slope = ridges.xy * 0.38f + gritSlope.xy * 0.73f + micro * 1.26f;
        slope += (ground ? 0.54f : 0.13f) * gritSlope.zw;
        n = perturb(n, slope * (ground ? 0.93f : 0.62f), float2(0.71f, -0.82f));
        break;
    }
    case 6: {
        if ((features & (1u << 6)) == 0u) break;
        float4 leaves = detail(map, (p.xz + p.y * 0.64f) * 0.48f);
        albedo *= 0.22f + leaves.g * 1.75f;
        n = normalize(n + (leaves.rgb - 0.5f) * 1.15f);
        metallic = -0.39f;
        break;
    }
    case 7: {
        if ((features & (1u << 7)) == 0u) break;
        albedo *= 0.19f + 0.73f * saturate(v.uv.y);
        n = normalize(n * 0.54f + float3(0, 0.76f, 0));
        metallic = -0.72f;
        break;
    }
    case 8: { // Epidermal detail attached to the UV chart, not to the camera.
        if ((features & (1u << 8)) == 0u) break;
        float2 q = uv * params.z;
        float4 pigment = detail(map, q * float2(3.8f, 1.9f));
        float4 oil = detail(map, rotate2(q) * 13.f + pigment.gb * 0.12f);
        float4 pores = detail(map, q * float2(83.f, 41.f) + oil.bg * 0.18f);
        float4 creases = detail(map, q * float2(7.f, 39.f) + pigment.gr * 0.29f);
        float pore = smoothstep(0.66f, 0.94f, pores.x);
        float2 grid = q * float2(338.f, 169.f) + 0.35f * oil.gb;
        int2 cell = int2(floor(grid));
        float2 center = float2(randomCell(int3(cell, 21), 1024), randomCell(int3(cell, 28), 1024));
        float2 poreOffset = (fract(grid) - 0.19f - 0.62f * center) * float2(9.f, 12.f);
        float hollow = exp(-dot(poreOffset, poreOffset)) * (0.38f + 0.85f * pores.g);
        float wrinkle = smoothstep(0.65f, 0.83f, creases.z);
        albedo *= 1.f + 0.14f * (pigment.y - 0.5f) + 0.092f * (oil.y - 0.5f) - 0.072f * pore - 0.09f * wrinkle -
                  0.16f * hollow;
        albedo *= 1.f + (pigment.x - 0.5f) * float3(0.062f, -0.105f, -0.123f);
        float3 t = v.tangent.xyz - n * dot(n, v.tangent.xyz);
        if (dot(t, t) < 1.e-10f) t = cross(abs(n.y) > 0.9f ? float3(1, 0, 0) : float3(0, 1, 0), n);
        t = normalize(t);
        float3 b = cross(n, t) * (v.tangent.w < 0.f ? -1.f : 1.f);
        float2 grain = gradientMap(slopes, q * float2(7.2f, 3.6f) + 0.14f * oil.gr).xy;
        float2 fine = gradientMap(slopes, q * float2(2.6f, 1.3f)).zw;
        float2 k = grain * (0.125f + 0.22f * pore) + fine * (0.061f + 0.22f * wrinkle);
        k += 0.66f * hollow * poreOffset;
        n = normalize(n - k.x * t - k.y * b);
        roughness = clamp(roughness + 0.25f * (0.5f - oil.x) + 0.08f * pore, 0.24f, 0.79f);
        metallic = -2.f;
        break;
    }
    case 9: {
        if ((features & (1u << 9)) == 0u) break;
        float2 q = uv * params.z;
        float4 finish = detail(map, q * float2(0.24f, 6.4f));
        float4 scuff = detail(map, q * float2(6.5f, 0.7f) + finish.bg * 0.05f);
        albedo *= 0.95f + 0.062f * finish.g + 0.042f * scuff.r;
        roughness = clamp(roughness + 0.095f * (finish.r - 0.5f) + 0.06f * (scuff.g - 0.5f), 0.06f, 1.f);
        break;
    }
    }
    if (maps.z != 0.f) {
        float3 t = v.tangent.xyz - n * dot(n, v.tangent.xyz);
        if (dot(t, t) < 1.e-12f) t = cross(abs(n.y) > 0.96f ? float3(1, 0, 0) : float3(0, 1, 0), n);
        t = normalize(t);
        float3 b = cross(n, t) * (v.tangent.w < 0.f ? -1.f : 1.f);
        float3 m = 2.f * sampled(normalMap, uv).rgb - 1.f;
        n = normalize(t * (m.x * maps.z) + b * (m.y * maps.z) + n * max(0.0001f, m.z));
    }
    float occlusion = 1.f;
    if (maps.w > 0.f) {
        float3 orm = sampled(surfaceMap, uv).rgb;
        occlusion = saturate(orm.r);
        roughness = clamp(roughness * orm.g, 0.045f, 1.f);
        metallic *= saturate(orm.b);
    }
    // The path tracer evaluates visibility itself. AO only attenuates the
    // raster preview's indirect illumination, never the diffuse reflectance.
    return {half4(half3(albedo), half(metallic)), half4(half(occlusion)), half4(half3(n), half(roughness))};
}

inline half roughnessCoveringNormals(half roughness, half3 normal) {
    float3 n = float3(normal), dx = dfdx(n), dy = dfdy(n);
    float spread = min(0.18f, 0.5f * (dot(dx, dx) + dot(dy, dy)));
    return half(pow(square(square(float(roughness))) + spread, 0.25f));
}

template <typename Raster>
inline Surface seenSurface(Varying v, constant Frame& f, constant Draw& d, texture2d<half> map, texture2d<half> paint,
                           texture2d<half> slopes, texture2d<half> normalMap, texture2d<half> surfaceMap, bool front) {
    uint procedures = Raster::features() & plainSurfaceFeature ? 0u : 0xffffffffu;
    if (Raster::features() & sharpenedTexturesFeature)
        return evaluateSurface(v, d.color, d.params, d.maps, map, paint, slopes, normalMap, surfaceMap, front,
                               procedures, SharpenedSampling{f.sampling.x});
    return evaluateSurface(v, d.color, d.params, d.maps, map, paint, slopes, normalMap, surfaceMap, front,
                           procedures);
}

constant half transmissionRecordTag = -3.h;

inline half3 encodeTransmissionIndex(uint index) {
    return half3(index & 2047u, (index >> 11) & 2047u, index >> 22);
}

inline uint decodeTransmissionIndex(float3 code) {
    uint3 parts = uint3(code);
    return parts.x | (parts.y << 11) | (parts.z << 22);
}

template <typename Raster, typename Tint>
inline typename Raster::Output recordedSurface(Surface s, Tint tint, constant Draw& d,
                                               constant uint& transmissionIndex, constant float2& mark) {
    half skyVisibility = -1.h;
    if constexpr (is_same<Tint, float4>::value) {
        if (Raster::features() & skylightFieldFeature)
            skyVisibility = half(saturate(tint.a));
        else
            s.effects.x = half(float(s.effects.x) * saturate(tint.a));
    }
    if (Raster::features() & filteredReflectionsFeature)
        s.normal.w = roughnessCoveringNormals(s.normal.w, s.normal.xyz);
    // Encode AO in the length of the normal, preserving precision and a
    // nonzero direction even for fully occluded texels.
    s.normal.xyz *= 0.5h + 0.5h * s.effects.x;
    if (Raster::features() & transmissionFeature) {
        s.effects = half4(encodeTransmissionIndex(transmissionIndex), s.color.a);
        s.color.a = transmissionRecordTag;
    } else {
        s.effects = half4(d.optics);
    }
    if constexpr (is_same<typename Raster::Output, Surface>::value)
        return s;
    else
        return {s, skyVisibility, half2(mark)};
}

template <typename Raster, typename Tint>
inline typename Raster::Output rasterSurface(MeshVarying<Tint> v, constant Frame& f, constant Draw& d,
                             constant uint& transmissionIndex,
                             constant float2& mark,
                             texture2d<half> map, texture2d<half> paint, texture2d<half> slopes,
                             texture2d<half> normalMap, texture2d<half> surfaceMap, bool front) {
    Varying point = {v.clip, v.world, v.normal, v.tint.rgb, v.uv, v.tangent};
    Surface s = seenSurface<Raster>(point, f, d, map, paint, slopes, normalMap, surfaceMap, front);
    return recordedSurface<Raster>(s, v.tint, d, transmissionIndex, mark);
}

template <typename Raster, typename Tint = float3>
fragment typename Raster::Output geometryFragment(MeshVarying<Tint> v [[stage_in]], constant Frame& f [[buffer(0)]],
                                  constant Draw& d [[buffer(1)]],
                                  constant uint& transmissionIndex [[buffer(3)]], constant float2& mark [[buffer(4)]],
                                  texture2d<half> map [[texture(0)]], texture2d<half> paint [[texture(1)]],
                                  texture2d<half> slopes [[texture(2)]], texture2d<half> normalMap [[texture(3)]],
                                  texture2d<half> surfaceMap [[texture(4)]], bool front [[front_facing]]) {
    return rasterSurface<Raster>(v, f, d, transmissionIndex, mark, map, paint, slopes, normalMap, surfaceMap, front);
}

using GeometryFragment = decltype(geometryFragment<PlainRaster>);
template [[host_name("geometryFragment")]] fragment GeometryFragment geometryFragment<PlainRaster>;
template [[host_name("specializedGeometryFragment")]] fragment decltype(geometryFragment<SpecializedRaster>)
    geometryFragment<SpecializedRaster>;
template [[host_name("skyGeometryFragment")]] fragment decltype(geometryFragment<SpecializedRaster, float4>)
    geometryFragment<SpecializedRaster, float4>;

template <typename Raster, typename Tint = float3>
fragment typename Raster::Output cutoutFragment(MeshVarying<Tint> v [[stage_in]], constant Frame& f [[buffer(0)]],
                                  constant Draw& d [[buffer(1)]],
                                constant uint& transmissionIndex [[buffer(3)]], constant float2& mark [[buffer(4)]],
                                constant float& cutoff [[buffer(2)]], texture2d<half> map [[texture(0)]],
                                texture2d<half> paint [[texture(1)]], texture2d<half> slopes [[texture(2)]],
                                texture2d<half> normalMap [[texture(3)]],
                                texture2d<half> surfaceMap [[texture(4)]], bool front [[front_facing]]) {
    if (paint.sample(materialSampler, v.uv * d.maps.xy).a < cutoff) discard_fragment();
    return rasterSurface<Raster>(v, f, d, transmissionIndex, mark, map, paint, slopes, normalMap, surfaceMap, front);
}

using CutoutFragment = decltype(cutoutFragment<PlainRaster>);
template [[host_name("cutoutFragment")]] fragment CutoutFragment cutoutFragment<PlainRaster>;
template [[host_name("specializedCutoutFragment")]] fragment decltype(cutoutFragment<SpecializedRaster>)
    cutoutFragment<SpecializedRaster>;
template [[host_name("skyCutoutFragment")]] fragment decltype(cutoutFragment<SpecializedRaster, float4>)
    cutoutFragment<SpecializedRaster, float4>;

struct CutoutShadow {
    float4 clip [[position]];
    float2 uv;
};

template <typename Point>
vertex CutoutShadow cutoutShadowVertex(constant Frame& f [[buffer(0)]], constant Draw& d [[buffer(1)]],
                                       const device Point* points [[buffer(2)]],
                                       const device Instance* instances [[buffer(3)]], uint index [[vertex_id]],
                                       uint instance [[instance_id]]) {
    Point p = points[index];
    return {f.shadowMatrix * float4(vertexPosition(p.position, instances[instance], d, f), 1.f),
            textureCoordinates(p) * d.maps.xy};
}

template [[host_name("cutoutShadowVertex")]] vertex decltype(cutoutShadowVertex<Vertex>) cutoutShadowVertex<Vertex>;
template [[host_name("silhouetteCutoutShadowVertex")]] vertex decltype(cutoutShadowVertex<SilhouettePoint>)
    cutoutShadowVertex<SilhouettePoint>;

fragment void cutoutShadowFragment(CutoutShadow v [[stage_in]], constant float& cutoff [[buffer(2)]],
                                   texture2d<half> paint [[texture(1)]]) {
    if (paint.sample(materialSampler, v.uv).a < cutoff) discard_fragment();
}
