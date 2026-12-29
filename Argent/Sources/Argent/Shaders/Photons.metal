struct LightGrid {
    float4 center, u, v, ball;
    uint4 view, sample;
};

inline uint2 apronSize(constant LightGrid& a) {
    return (a.view.xy - 3u) / 2u + 4u;
}
inline float2 addressOnPlane(constant LightGrid& a, float3 p) {
    float3 d = p - a.center.xyz;
    return float2(dot(d, a.u.xyz), dot(d, a.v.xyz));
}
inline float2 cell(uint2 extent, float2 relative) {
    return (1.f + relative) * (float2(extent) - 4.f) * 0.5f + 1.5f;
}
inline float3 gatherLight(uint w, const device float4* field, float2 pixel) {
    uint2 i = uint2(pixel);
    uint slot = i.x + w * i.y;
    float2 t = fract(pixel);
    float3 row0 = mix(field[slot].rgb, field[slot + 1].rgb, t.x);
    float3 row1 = mix(field[slot + w].rgb, field[slot + w + 1].rgb, t.x);
    return mix(row0, row1, t.y);
}

inline void addPower(device atomic_float* energy, uint i, float3 flux) {
    atomic_fetch_add_explicit(energy + 4 * i, flux.x, memory_order_relaxed);
    atomic_fetch_add_explicit(energy + 4 * i + 1, flux.y, memory_order_relaxed);
    atomic_fetch_add_explicit(energy + 4 * i + 2, flux.z, memory_order_relaxed);
}

inline void deposit(uint2 extent, float2 uv, device atomic_float* energy, float3 flux) {
    float2 pixel = cell(extent, uv);
    if (any(pixel < 0.f) || any(pixel >= float2(extent - 1u)) || !all(isfinite(flux))) return;
    uint2 i = uint2(pixel);
    uint w = extent.x;
    uint slot = i.x + w * i.y;
    float2 t = fract(pixel);
    addPower(energy, slot, flux * (1.f - t.x) * (1.f - t.y));
    addPower(energy, slot + 1, flux * t.x * (1.f - t.y));
    addPower(energy, slot + w, flux * (1.f - t.x) * t.y);
    addPower(energy, slot + w + 1, flux * t.x * t.y);
}

inline void land(constant LightGrid& a, device atomic_float* energy, float3 p, float3 flux) {
    float2 uv = addressOnPlane(a, p);
    deposit(a.view.xy, uv, energy, flux);
    if (a.sample.w == 0u) return;
    // An indirect path can return from outside the photographic field.
    // Accumulate a coarse patch covering four times the linear extent.
    // Retain only cells that may contribute to the outer region's filter.
    uint2 dims = apronSize(a);
    float2 bins = float2(dims - 4u);
    if (all((1.f - abs(uv)) * bins > 16.01f)) return;
    float areaRatio = bins.x * bins.y / (64.f * a.u.w * a.v.w);
    deposit(dims, uv * 0.25f, energy + 4u * a.sample.w, flux * areaRatio);
}

#if defined(SPECTRAL_GLASS)
inline float indexSlope(float nm) {
    return (1.f / pow2(nm) - 1.f / pow2(587.56f)) / (1.f / pow2(486.13f) - 1.f / pow2(656.27f));
}
// Integrals of these overlapping triangular bands with respect to a
// uniform 380-740 nm sample are one. This is a sensor model, not CIE XYZ.
inline float3 spectralBands(float nm) {
    float3 peakNM = float3(610.f, 543.f, 455.f);
    float3 radius = float3(106.f, 85.f, 75.f);
    return max(0.f, 1.f - abs(nm - peakNM) / radius) * (360.f / radius);
}
#endif

struct Boundary {
    float na, nb;
    float3 nextAbsorption;
};

// The normal points towards the exterior medium. A shared glass/liquid
// boundary must refract once rather than crossing a fictitious sliver of air.
inline Boundary boundary(Substance m, const device Substance* materials, bool front, float chroma) {
    float inside = m.optical.z + chroma * m.scatter.w;
    float outside = 1.f;
    float3 transmission = front ? m.base.rgb : float3(1);
    if (m.flags.z != 0u) {
        Substance external = materials[m.flags.z - 1u];
        outside = external.optical.z + chroma * external.scatter.w;
        if (!front) transmission = external.base.rgb;
    }
    return {front ? outside : inside, front ? inside : outside, -log(clamp(transmission, 0.001f, 1.f)) * 0.1f};
}

// Emit paths of the form panel -> glass+ -> receiver. Sample source area and
// the entire solid angle of the bounding sphere, never a guessed focus point.
kernel void emitPhotons(constant LightGrid& a [[buffer(0)]], device atomic_float* energy [[buffer(1)]],
                        primitive_acceleration_structure scene [[buffer(2)]],
                        const device Vertex* vertices [[buffer(3)]], const device uint* index [[buffer(4)]],
                        const device Substance* materials [[buffer(5)]], const device Panel* lights [[buffer(6)]],
                        uint id [[thread_position_in_grid]]) {
    const device Panel& l = lights[a.view.w];
    uint number = id + a.sample.x;
    Stream sequence = {number, a.sample.y};
    float2 polar = sequence.sample();
    uint state = hash32(a.sample.y ^ number);
    float2 st = float2(unorm(state), unorm(hash32(state ^ 0xaa4ec307u))) * 2.f - 1.f;
    float3 start = l.center.xyz + l.u.xyz * st.x + l.v.xyz * st.y;
    float3 axis = a.ball.xyz - start;
    float3 normalArea = cross(l.u.xyz, l.v.xyz);
    float distance2 = dot(axis, axis);
    float cap = 2.f;
    if (distance2 > a.ball.w) {
        float s2 = a.ball.w / distance2;
        cap = s2 / (1.f + sqrt(saturate(1.f - s2)));
        axis = normalize(axis);
    } else {
        axis = normalize(normalArea);
    }
    float q = cap * polar.x;
    float angle = TAU * polar.y;
    float circle = sqrt(max(0.f, q * (2.f - q)));
    float3 direction = normalize(axes(axis) * float3(circle * cos(angle), circle * sin(angle), 1.f - q));
    float cosineArea = dot(normalArea, direction);
    if (cosineArea <= 0.f) return;
    float3 flux = panelEmission(l, st) * (4.f * cosineArea * (TAU * cap) * a.center.w);
#if defined(SPECTRAL_GLASS)
    float nm = 380.f + 360.f * unorm(hash32(state ^ 0x5b2c3a01u));
    flux *= spectralBands(nm);
    float slope = indexSlope(nm);
#else
    float slope = 0.f;
#endif
    ray r(start, direction, 0.0001f, 1.e7f);
    intersector<triangle_data> closest;
    closest.assume_geometry_type(geometry_type::triangle);
    float3 absorption = 0.f;
    for (uint depth = 0; depth <= 40; depth++) {
        auto hit = closest.intersect(r, scene);
        if (hit.type == intersection_type::none) return;
        const device uint* ids = index + 3u * hit.primitive_id;
        Vertex h = vertices[ids[0]], j = vertices[ids[1]], k = vertices[ids[2]];
        float3 u = j.position - h.position, v = k.position - h.position;
        float2 w = hit.triangle_barycentric_coord;
        float3 p = h.position + (u * w.x + v * w.y);
        // One-sided panels block rays travelling towards the source, i.e.
        // the reciprocal of the forward light segment.
        ray reverse(p, -r.direction, 0.0001f, max(0.0001f, hit.distance - 0.0002f));
        for (uint m = 0; m < a.sample.z; m++) {
            if (depth == 0u && m == a.view.w) continue;
            float2 xy = 0.f;
            if (panelDistance(lights[m], reverse, reverse.max_distance, xy) < reverse.max_distance) return;
        }
        flux *= exp(-hit.distance * absorption);
        if (h.surface == a.view.z) {
            if (depth != 0u && dot(cross(a.u.xyz, a.v.xyz), r.direction) < 0.f) land(a, energy, p, flux);
            return;
        }
        Substance m = materials[h.surface];
        if (m.flags.x != 8u) return;
        float3 raw = unitVector(cross(u, v));
        bool front = dot(r.direction, raw) < 0.f;
        float3 face = front ? raw : -raw;
        float3 n = unitVector(h.normal + (j.normal - h.normal) * w.x + (k.normal - h.normal) * w.y);
        if (dot(n, face) < 0.f) n = -n;
        if (dot(n, r.direction) > -0.00001f) n = face;
        Boundary wall = boundary(m, materials, front, slope);
        float na = wall.na, nb = wall.nb;
        float3 R = interfaceReflectance(saturate(-dot(n, r.direction)), na, nb, m.optical.w);
        float3 through = refract(r.direction, n, na / nb);
        bool tir = dot(through, through) < 0.01f;
        float probability = tir ? 1.f : clamp(intensity(R), 0.02f, 0.98f);
        state = hash32(state + 0x3f6a3547u);
        float3 out;
        if (unorm(state) < probability) {
            out = reflect(r.direction, n);
            if (dot(out, face) < 0.f) out = reflect(r.direction, face);
            if (!tir) flux *= R / probability;
        } else {
            out = through;
            if (dot(out, face) > 0.f) out = refract(r.direction, face, na / nb);
            if (dot(out, out) < 0.01f) return;
            // These are packets of power. The solid angle ratio used in
            // radiance transport on a camera path does not apply here.
            flux *= (1.f - R) / (1.f - probability);
            absorption = wall.nextAbsorption;
        }
        r = ray(offsetOrigin(p, face, out, geometricError(p, u, v)), normalize(out), 0.f, 1.e7f);
    }
}
