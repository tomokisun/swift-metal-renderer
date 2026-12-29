// A call boundary keeps the path's temporary state independent of the
// running RGB estimator, including under Metal GPU validation.
__attribute__((noinline)) float3 pathLight(primitive_acceleration_structure scene, const device Vertex* vertices,
                                           const device uint* index, const device Substance* materials,
                                           const device Panel* lights, texture2d<half> foam, constant Exposure& f,
#if defined(LIGHT_PATHS)
                                           constant LightGrid& grid, const device float4* light,
#endif
#if defined(SPECTRAL_GLASS)
                                           float slope,
#endif
                                           ray r, thread Stream& seq, thread half4& firstColor,
                                           thread half4& firstNormal) {
    intersector<triangle_data> closest;
    closest.assume_geometry_type(geometry_type::triangle);
    float3 power = 1.f, incoming = 0.f, absorption = 0.f;
    float previous = 0.f;
    bool isDelta = true;
#if defined(LIGHT_PATHS)
    // First possible *direct* panel hit after leaving the receiver.
    // The photon estimate covers only paths strictly longer than this.
    uint coveredAfter = 0xffffffffu;
    bool indirect = false;
#if FULL_GLASS
    uint2 coverage[2];
#endif
#endif
    firstColor = half4(0, 0, 0, 1);
    firstNormal = half4(0, 0, 0, 65504.h);
    // Explicitly split the first front and back interface seen by the lens.
    // Continue the transmissive branch first. Rare multiple reflections after
    // this optical pair use compensated stochastic branching.
#if FULL_GLASS
    struct Secondary {
        float3 origin, direction, power, absorption;
        uint depth;
    };
    Secondary stack[2];
    uint pending = 0, splits = 0, begin = 0;
    for (;;) {
#else
    uint begin = 0;
#endif
        for (uint depth = begin; depth <= f.path.x; depth++) {
            auto hit = closest.intersect(r, scene);
            if (depth == 0u && (f.schedule.w & 1u) != 0u) {
                // Keep studio light flags in shadow and secondary rays. Advancing
                // a copy of the ray retains the true primary distance for the lens.
                ray masked = r;
                while (hit.type != intersection_type::none) {
                    uint material = vertices[index[hit.primitive_id * 3]].surface;
                    if (materials[material].flags.y == 0u) break;
                    masked.min_distance = hit.distance + max(0.0001f, hit.distance * 0.00000048f);
                    if (masked.min_distance >= masked.max_distance) break;
                    hit = closest.intersect(masked, scene);
                }
            }
            bool miss = hit.type == intersection_type::none;
            float travel = miss ? r.max_distance : hit.distance;
            int emitter = -1;
            float2 st = 0.f;
            for (uint i = 0; i < f.path.y; i++) {
                if (depth == 0 && lights[i].L.w == 0.f) continue;
                float t = panelDistance(lights[i], r, travel, st);
                if (t < travel) {
                    travel = t;
                    emitter = int(i);
                }
            }
            if (!mechanicalOnly && depth == 0u && f.flow.y > 0.f) {
                float4 medium = vapor(r, travel, f, lights, seq.sample());
                incoming += medium.rgb;
                power *= medium.a;
            }
            power *= exp(-travel * absorption);
            if (emitter >= 0) {
                const device Panel& l = lights[emitter];
                float mis = isDelta ? 1.f : powerMIS(previous, panelProbability(l, r.direction, travel * travel));
#if defined(LIGHT_PATHS)
                if (uint(emitter) == grid.view.w && depth > coveredAfter) mis = 0.f;
#endif
                incoming += power * panelEmission(l, st) * mis;
#if defined(LIGHT_PATHS)
                // NEE samples only the emitted component. A reflective diffuser
                // also returns incident light, estimated by a cosine bounce.
                float3 rho = as_type<float3>(l.visibility.yzw);
                if (peak(rho) > 0.f && depth < f.path.x) {
                    float3 n = normalize(cross(l.u.xyz, l.v.xyz));
                    float3 p = r.origin + travel * r.direction;
                    if (depth == 0u) {
                        firstColor = half4(half3(rho), 1.h);
                        firstNormal = half4(half3(n), half(min(travel, 65504.f)));
                    }
                    float2 xi = seq.sample();
                    float3 v = float3(sqrt(xi.x) * float2(cos(TAU * xi.y), sin(TAU * xi.y)), sqrt(1.f - xi.x));
                    power *= rho;
                    previous = 0.f;
                    isDelta = true; // No explicit panel sample at this vertex.
                    indirect = true;
                    coveredAfter = 0xffffffffu;
                    float bias = geometricError(p, l.u.xyz, l.v.xyz);
                    r = ray(p + bias * n, normalize(axes(n) * v), 0.f, 1.e7f);
                    continue;
                }
#endif
                break;
            }
            if (miss) {
                incoming += power * f.field.xyz;
                break;
            }
            if (depth == f.path.x && (f.schedule.w & 2u) == 0u) break;
            const device uint* ids = index + hit.primitive_id * 3;
            Vertex a = vertices[ids[0]], b = vertices[ids[1]], c = vertices[ids[2]];
            Substance m = materials[a.surface];
            float3 u = b.position - a.position, v = c.position - a.position;
            float3 raw = unitVector(cross(u, v));
            float2 w = hit.triangle_barycentric_coord;
            float3 p = a.position + (w.x * u + w.y * v);
            float bias = geometricError(p, u, v);
            float3 eye = -r.direction;
            bool front = dot(raw, eye) > 0.f;
            float3 face = front ? raw : -raw;
            if ((f.schedule.w & 2u) != 0u && m.flags.x == 26u) {
                if (front) incoming += power * m.base.rgb;
                if (depth == 0u) {
                    firstColor = half4(half3(saturate(m.base.rgb)), 1.h);
                    firstNormal = half4(half3(face), half(min(travel, 65504.f)));
                }
                break;
            }
            if (depth == f.path.x) break;
            float3 n = unitVector(a.normal + (b.normal - a.normal) * w.x + (c.normal - a.normal) * w.y);
            if (dot(n, face) < 0.f) n = -n;
            if (dot(n, eye) < 0.00001f) n = face;
            float2 ia = b.uv - a.uv, ib = c.uv - a.uv;
            float2 chart = a.uv + ia * w.x + ib * w.y;
            if (m.flags.x == 8) {
#if defined(LIGHT_PATHS)
#if !defined(SPECTRAL_GLASS)
                float slope = 0.f;
#endif
                Boundary wall = boundary(m, materials, front, slope);
                float na = wall.na, nb = wall.nb;
#else
            float etaInside = m.optical.z;
            float na = front ? 1.f : etaInside, nb = front ? etaInside : 1.f;
#endif
                float3 R = interfaceReflectance(saturate(dot(eye, n)), na, nb, m.optical.w);
                if (depth == 0) {
                    firstColor = half4(half3(R), half(m.base.a));
                    firstNormal = half4(half3(n), half(min(travel, 65504.f)));
                }
                float3 refraction = refract(r.direction, n, na / nb);
                bool tir = dot(refraction, refraction) < 0.01f;
                float3 refl = reflect(r.direction, n);
                if (dot(refl, face) < 0.f) refl = reflect(r.direction, face);
                float probability = tir ? 1.f : clamp(intensity(R) * 1.9f, 0.11f, 0.96f);
#if FULL_GLASS
                if (!tir && splits < 2 && depth <= 1u) {
#if defined(LIGHT_PATHS)
                    coverage[pending] = uint2(coveredAfter, uint(indirect));
#endif
                    stack[pending++] = Secondary{offsetOrigin(p, face, refl, bias), normalize(refl), power * R,
                                                 absorption, depth + 1u};
                    splits++;
                    probability = 0.f;
                }
#endif
                float3 dir;
                if (seq.sample().x < probability) {
                    dir = refl;
                    if (!tir) power *= R / probability;
                } else {
                    dir = refraction;
                    if (dot(dir, face) > 0.f) dir = refract(r.direction, face, na / nb);
                    if (dot(dir, dir) < 0.01f) break;
                    power *= (1.f - R) * (pow2(na / nb) / (1.f - probability));
#if defined(LIGHT_PATHS)
                    absorption = wall.nextAbsorption;
#else
                absorption = front ? -log(clamp(m.base.rgb, 0.001f, 1.f)) * 0.1f : float3(0);
#endif
                }
                isDelta = true;
                r = ray(offsetOrigin(p, face, dir, bias), normalize(dir), 0.f, 1.e7f);
                continue;
            }
            float determinant = ia.x * ib.y - ib.x * ia.y;
            float3 du = (u * ib.y - v * ia.y) * copysign(1.f, determinant);
            du -= dot(n, du) * n;
            float3 tx = dot(du, du) < 1.e-16f ? ortho(n) : normalize(du);
            float3 ty = cross(n, tx) * copysign(1.f, determinant) * (front ? 1.f : -1.f);
            float edge = a.edge + (b.edge - a.edge) * w.x + (c.edge - a.edge) * w.y;
            float fp = travel * length(f.start.u.xyz) * 2.f / float(f.gate.z);
            Surface s = surfaceAt(m, p, chart, n, tx, ty, edge, fp, foam);
            if (dot(s.normal, eye) < 0.001f || dot(s.normal, face) < 0.1f) {
                s.normal = n;
                s.x = tx;
                s.y = cross(n, tx);
            }
            if (depth == 0) {
                firstColor = half4(half3(s.reflectance), half(s.rough));
                firstNormal = half4(half3(s.normal), half(min(travel, 65504.f)));
            }
            if (!mechanicalOnly && m.scatter.y > 0.f && s.metal < 1.f) {
                scatterDiffuse(scene, vertices, index, a.surface, m.scatter.yz, seq, s, p, face, eye, bias, power);
            }
#if defined(LIGHT_PATHS)
            coveredAfter = 0xffffffffu;
            if (grid.view.x != 0u && a.surface == grid.view.z && dot(face, cross(grid.u.xyz, grid.v.xyz)) > 0.f) {
                float2 uv = addressOnPlane(grid, p);
                if (all(abs(uv) <= 1.f)) {
                    float3 E = gatherLight(grid.view.x, light, cell(grid.view.xy, uv));
                    incoming += power * s.reflectance * E / PI;
                    coveredAfter = depth + 1;
                } else if (indirect && grid.sample.w != 0u && all(abs(uv) <= 4.f)) {
                    uint2 dims = apronSize(grid);
                    float3 E = gatherLight(dims.x, light + grid.sample.w, cell(dims, uv * 0.25f));
                    incoming += power * s.reflectance * E / PI;
                    coveredAfter = depth + 1;
                }
            }
            indirect = true;
#endif
            bool last = depth + 1 == f.path.x;
            incoming += power * directLight(scene, lights, f.path.y, p, face, eye, s, bias, last, seq);
            float3 dir = bounceDirection(s, eye, seq);
            float geo = dot(dir, face);
            if (geo * dot(dir, s.normal) <= 0.f || (geo < 0.f && s.transmission <= 0.f)) break;
            Density fwd = response(s, eye, dir);
            if (fwd.pdf < 1.e-10f) break;
            power *= fwd.radianceCosine / fwd.pdf;
            previous = last ? 0.f : fwd.pdf;
            isDelta = false;
            if (depth >= 3) {
                float prob = clamp(peak(power), 0.07f, 0.98f);
                if (seq.sample().x > prob) break;
                power /= prob;
            }
            r = ray(offsetOrigin(p, face, dir, bias), unitVector(dir), 0.f, 1.e7f);
        }
#if FULL_GLASS
        if (pending == 0u) break;
        Secondary next = stack[--pending];
#if defined(LIGHT_PATHS)
        coveredAfter = coverage[pending].x;
        indirect = coverage[pending].y != 0u;
#endif
        r = ray(next.origin, next.direction, 0.f, 1.e7f);
        power = next.power;
        absorption = next.absorption;
        isDelta = true;
        begin = next.depth;
    }
#endif
    return incoming;
}

kernel void traceCamera(constant Exposure& f [[buffer(0)]], constant GlassFace* optics [[buffer(8)]],
#if defined(LIGHT_PATHS)
                        constant LightGrid& grid [[buffer(9)]], const device float4* light [[buffer(10)]],
#endif
                        device Estimate* records [[buffer(1)]],
                        primitive_acceleration_structure scene [[buffer(2)]],
                        const device Vertex* vertices [[buffer(3)]], const device uint* index [[buffer(4)]],
                        const device Substance* materials [[buffer(5)]], const device Panel* lights [[buffer(6)]],
                        const device uint2* jobs [[buffer(7)]], texture2d<half> foam [[texture(0)]],
                        uint2 position [[thread_position_in_grid]], uint2 group [[threadgroup_position_in_grid]]) {
    uint2 xy = position;
    uint count = f.size.w;
    if (f.schedule.x > 0u) {
        uint2 job = jobs[group.x];
        uint2 tile = uint2(job.x % f.schedule.y, job.x / f.schedule.y);
        xy = tile * 8u + uint2(position.x & 7u, position.y & 7u);
        if (any(xy >= f.size.xy) || f.size.z >= job.y) return;
        count = min(count, job.y - f.size.z);
    }
    uint offset = xy.x + f.size.x * xy.y;
    Estimate rec = {float4(0), half4(0), half4(0)};
    if (f.size.z > 0) rec = records[offset];
    uint globalID = xy.x + f.gate.x + f.gate.z * (xy.y + f.gate.y);
    uint key = hash32(globalID ^ hash32(f.path.z));
    for (uint i = 0; i < count; i++) {
        uint k = f.size.z + i;
        Stream stream = {k, key};
#if defined(SPECTRAL_GLASS)
        // Use the same wavelength at the camera and every dispersive interface.
        Stream spectrum = stream;
        spectrum.sample();
        float wavelength = 380.f + 360.f * spectrum.sample().y;
#endif
        float3 response;
        ray primary;
        bool open = true;
        if (traceGlassObjective) {
            float2 uv = (float2(xy + f.gate.xy) + stream.sample()) / float2(f.gate.zw);
            float2 point = (uv * 2.f - 1.f) * float2(1, -1);
            float2 time = stream.sample();
            float2 pupil = aperture(stream.sample(), f.lens.x);
            open = throughObjective(optics, f, point, pupil, time, primary, response);
        } else {
            primary = cameraRay(xy, f, stream, response);
        }
        half4 albedo = half4(0), normal = half4(0, 0, 0, 65504.h);
        float3 value = 0.f;
        if (open) {
#if defined(SPECTRAL_GLASS)
            bool dispersive = (f.schedule.w & 4u) == 0u;
            if (dispersive) response = spectralBands(wavelength) * (traceGlassObjective ? response : float3(1.f));
#endif
            value = pathLight(scene, vertices, index, materials, lights, foam, f,
#if defined(LIGHT_PATHS)
                              grid, light,
#endif
#if defined(SPECTRAL_GLASS)
                              dispersive ? indexSlope(wavelength) : 0.f,
#endif
                              primary, stream, albedo, normal) *
                    response;
            if (traceGlassObjective && normal.w < 65504.h) {
                float3 surface = primary.origin + float(normal.w) * primary.direction;
                normal.w = half(clamp(dot(surface - f.start.eye.xyz, f.start.axis.xyz), 0.f, 65504.f));
            }
        }
        if (any(!isfinite(value))) value = 0.f;
        if (f.field.w > 0.f) value *= min(1.f, f.field.w / max(1.e-7f, intensity(value)));
        if (k == 0 || (traceGlassObjective && rec.normal.w >= 65504.h && open)) {
            rec.albedo = albedo;
            rec.normal = normal;
        }
        float3 delta = value - rec.mean.rgb;
        rec.mean.rgb += delta / float(k + 1);
        rec.mean.w += intensity(delta) * intensity(value - rec.mean.rgb);
    }
    records[offset] = rec;
}
