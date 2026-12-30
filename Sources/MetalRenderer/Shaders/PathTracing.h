using namespace metal::raytracing;

// Low bits select material branches. Upper bits match TracePipelines.features.
constant uint traceFeatures [[function_constant(0)]];
inline bool pathUses(uint bit) {
    return (traceFeatures & (1u << bit)) != 0u;
}

struct TraceObject {
    const device Vertex* vertices;
    const device uint* indices;
    texture2d<half> paint, normalMap, surfaceMap;
    float translucency;
    float3x3 normal;
    float4 color, params, emission, optics, maps;
};

struct TraceOptions {
    uint4 frame;  // width, height, sample, maximum path length
    uint4 counts; // point light count, rectangle count, seed, reserved
    float4 lens;  // focus, aperture, radiance clamp, relative noise target
    float4 jitter;
    float4x4 previousViewProjection;
};

struct TraceLight {
    float4 center, power, u, v;
};

struct Guide {
    half4 normalDistance, albedo, motion;
};

struct Estimate {
    float4 radiance; // mean in RGB, running second central moment of luminance
    uint count;
};

inline float3 displaced(float3 p, float3 n, float3 direction) {
    float d = max(0.000013f, max(max(abs(p.x), abs(p.y)), abs(p.z)) * 0.0000012f);
    return p + copysign(d, dot(n, direction)) * n;
}

inline bool visible(instance_acceleration_structure scene, float3 p, float3 n, float3 dir, float limit) {
    intersector<triangle_data, instancing> tester;
    tester.assume_geometry_type(geometry_type::triangle);
    tester.accept_any_intersection(true);
    ray r(displaced(p, n, dir), dir, 0.f, max(0.f, limit - 0.00003f));
    return tester.intersect(r, scene, 2u).type == intersection_type::none;
}

inline float3 panelNormal(TraceLight light) {
    return normalize(cross(light.u.xyz, light.v.xyz));
}

// Integrating z / (x²+y²+z²)^(3/2) over a rectangular emitter gives a
// closed-form marginal CDF for X. Invert it first, then sample Y conditional
// on that X. Uniform solid angle avoids fireflies very close to large panels.
struct SphericalPanel {
    float3 u, v;
    float2 x, y;
    float z, first, omega;
};

inline float panelIntegral(float x, float2 y, float z) {
    float2 value = atan2(x * y, z * sqrt(x * x + y * y + z * z));
    return value.y - value.x;
}

inline SphericalPanel sphericalPanel(TraceLight light, float3 p) {
    float3 toCenter = light.center.xyz - p;
    float w = length(light.u.xyz), h = length(light.v.xyz);
    float3 u = light.u.xyz / w, v = light.v.xyz / h;
    float2 x = dot(toCenter, u) + float2(-w, w);
    float2 y = dot(toCenter, v) + float2(-h, h);
    float z = abs(dot(toCenter, cross(u, v)));
    float first = panelIntegral(x.x, y, z);
    float omega = panelIntegral(x.y, y, z) - first;
    return {u, v, x, y, z, first, omega > 0.002f && z > 1.e-6f ? omega : 0.f};
}

inline float3 samplePanel(TraceLight light, SphericalPanel panel, float2 xi) {
    if (panel.omega == 0.f) {
        float2 t = 2.f * xi - 1.f;
        return light.center.xyz + t.x * light.u.xyz + t.y * light.v.xyz;
    }
    float z = panel.z;
    float2 b = panel.y * rsqrt(panel.y * panel.y + z * z);
    float s = panel.first + xi.x * panel.omega;
    float t = sin(s) * rsqrt(max(1.e-20f, square(b.y - b.x * cos(s)) + square(b.x * sin(s))));
    float x = clamp(z * t * rsqrt(max(1.e-12f, 1.f - t * t)), panel.x.x, panel.x.y);
    float d = x * x + z * z;
    float2 bounds = panel.y * rsqrt(d + panel.y * panel.y);
    float h = mix(bounds.x, bounds.y, xi.y);
    float y = clamp(h * sqrt(d / max(1.e-12f, 1.f - h * h)), panel.y.x, panel.y.y);
    return light.center.xyz + (x - 0.5f * (panel.x.x + panel.x.y)) * panel.u +
           (y - 0.5f * (panel.y.x + panel.y.y)) * panel.v;
}

inline float panelPDF(TraceLight light, float omega, float3 direction, float distanceSquared) {
    if (omega > 0.f) return 1.f / omega;
    float cosLight = abs(dot(-direction, panelNormal(light)));
    float area = 4.f * length(cross(light.u.xyz, light.v.xyz));
    return distanceSquared / max(area * cosLight, 1.e-12f);
}

inline float intersectPanel(TraceLight light, ray r, float limit) {
    float3 n = panelNormal(light);
    float denom = dot(r.direction, n);
    if (abs(denom) < 1.e-7f || (denom > 0.f && light.power.w == 0.f)) return limit;
    float t = dot(light.center.xyz - r.origin, n) / denom;
    if (t < r.min_distance || t >= limit) return limit;
    float3 v = r.origin + t * r.direction - light.center.xyz;
    if (abs(dot(v, light.u.xyz)) > dot(light.u.xyz, light.u.xyz) ||
        abs(dot(v, light.v.xyz)) > dot(light.v.xyz, light.v.xyz))
        return limit;
    return t;
}

inline bool receivesLight(float3 n, float3 face, float3 l, Transmission thin) {
    return (dot(n, l) > 0.f && dot(face, l) > 0.f) || thin.receives(n, l);
}

inline Response directResponse(BSDF m, float3 n, float3 view, float3 l, Transmission thin) {
    if (thin.receives(n, l)) return {thin.light(m.color, view, l) / pi, 0.f};
    return evaluateBSDF(m, n, view, l);
}

inline float3 backIrradiance(instance_acceleration_structure scene, float3 p, float3 n, float3 face,
                              constant Frame& f, texture2d<half> skyMap, const device float2* distribution,
                              float2 xi, float4 panorama) {
    float2 disk = diskSample(xi);
    float cosine = sqrt(max(0.f, 1.f - dot(disk, disk)));
    float3 l = tangentFrame(-n) * float3(disk, cosine);
    float3 sky = 0.f;
    if (visible(scene, p, face, l, 1.e8f)) {
        sky = scatteredLight(l, f, skyMap);
        if (pathUses(20) && f.environment.w > 1.5f)
            sky *= powerWeight(cosine / pi, environmentPDF(l, f, distribution));
    }
    float pdf = -dot(n, panorama.xyz) / pi;
    if (panorama.w > 0.f && pdf > 0.f && visible(scene, p, face, panorama.xyz, 1.e8f)) {
        float mis = powerWeight(panorama.w, pdf);
        sky += environmentRadiance(panorama.xyz, f, skyMap, 0.f) * (pdf * mis / panorama.w);
    }
    return sky;
}

inline float3 sampleLights(instance_acceleration_structure scene, const device TraceLight* lights,
                           constant Frame& f, constant TraceOptions& opt, float3 p, float3 n, float3 face,
                           float3 view, BSDF m, thread Sequence& random, bool lastBounce, texture3d<half> probes,
                           Transmission thin = {float3(1.f), 0.f, true}) {
    float3 sum = 0.f;
    if (f.illumination.x > 0.f && f.sun.y > 0.f) {
        float3 s = f.sun.xyz;
        float2 disk = diskSample(random.next()) * tan(f.illumination.y);
        float3 dir = normalize(tangentFrame(s) * float3(disk, 1.f));
        if (receivesLight(n, face, dir, thin) && visible(scene, p, face, dir, 1.e9f)) {
            float3 light = solarTint(f) * solarElevationFactor(s.y) * pi * f.illumination.x;
            sum += (pathUses(17) ? cloudShadow(p, f, probes) : 1.f) * light *
                   directResponse(m, n, view, dir, thin).weighted;
        }
    }
    if (!pathUses(19)) return sum;
    for (uint i = 0; i < opt.counts.x + opt.counts.y; ++i) {
        TraceLight source = lights[i];
        float3 point = source.center.xyz;
        bool area = i >= opt.counts.x;
        float omega = 0.f;
        if (area) {
            SphericalPanel panel = sphericalPanel(source, p);
            omega = panel.omega;
            point = samplePanel(source, panel, random.next());
        }
        float3 toLight = point - p;
        float d2 = dot(toLight, toLight);
        float distance = sqrt(max(d2, 1.e-12f));
        float3 l = toLight / distance;
        if (!receivesLight(n, face, l, thin)) continue;
        if (area && source.power.w == 0.f && dot(l, panelNormal(source)) >= 0.f) continue;
        if (!area && distance >= source.center.w) continue;
        if (!visible(scene, p, face, l, distance)) continue;
        Response bsdf = directResponse(m, n, view, l, thin);
        float3 lighting = bsdf.weighted * source.power.rgb;
        if (area) {
            float density = panelPDF(source, omega, l, d2);
            float weight = lastBounce ? 1.f : powerWeight(density, bsdf.pdf);
            sum += lighting * (weight / density);
        } else {
            float cutoff = square(1.f - square(d2 / square(source.center.w)));
            sum += lighting * (pi * cutoff / max(d2, 0.001f));
        }
    }
    return sum;
}

inline ray primaryRay(uint2 pixel, constant Frame& f, constant TraceOptions& opt, thread Sequence& rng) {
    float2 jitter = rng.next();
    if (opt.counts.w > 0u) jitter = 0.5f + opt.jitter.xy;
    float2 uv = (float2(pixel) + jitter) / float2(opt.frame.xy);
    float3 v = viewRay(uv, f);
    float2 aperture = diskSample(rng.next()) * opt.lens.y;
    float3 shift = normalize(f.right.xyz) * aperture.x + normalize(f.up.xyz) * aperture.y;
    float3 dir = normalize(v * opt.lens.x - shift);
    float scale = 1.f / max(0.001f, dot(dir, f.forward.xyz));
    return ray(f.camera.xyz + shift, dir, f.illumination.z * scale, f.options.w * scale);
}

inline half2 historyMotion(float4 previous, float4 current, constant Frame& f, constant TraceOptions& opt) {
    if (opt.counts.w == 0u) return 0.h;
    float4 a = opt.previousViewProjection * previous;
    float4 b = f.viewProjection * current;
    if (a.w <= 0.f || b.w <= 0.f) return 0.h;
    float2 delta = (a.xy / a.w - b.xy / b.w) * float2(0.5f, -0.5f);
    return half2(clamp(delta * float2(opt.frame.xy), -16384.f, 16384.f));
}

inline float3 traceRadiance(instance_acceleration_structure scene, const device TraceObject* objects,
                            const device TraceLight* lights, constant Frame& f, constant TraceOptions& opt,
                            texture2d<half> map, texture2d<half> slopes, texture3d<half> volume,
                            texture2d<half> skyMap,
                            const device MTLAccelerationStructureInstanceDescriptor* previous,
                            const device float2* distribution, texture3d<half> shape, texture3d<half> probes,
                            constant half4* network, texture2d<half> flux, ray r, thread Sequence& random,
                            thread Guide& guide) {
    intersector<triangle_data, instancing> tester;
    tester.assume_geometry_type(geometry_type::triangle);
    float3 result = 0.f;
    float3 weight = 1.f;
    float previousPDF = 0.f;
    bool specular = true, inWater = pathUses(18) && f.water.w > 0.f && r.origin.y < f.water.x;
    guide = {half4(half3(-r.direction), 65504.h), half4(1.h),
             half4(historyMotion(float4(r.direction, 0), float4(r.direction, 0), f, opt), 0.h, 0.2h)};
    for (uint bounce = 0; bounce <= opt.frame.w; ++bounce) {
        // The closest point on the dielectric plane bounds this traversal.
        // Do not visit geometry on the other side until refraction is resolved.
        ray segment = r;
        if (pathUses(18) && f.water.w > 0.f && abs(r.direction.y) > 1.e-6f) {
            float t = (f.water.x - r.origin.y) / r.direction.y;
            if (t > r.min_distance && t < segment.max_distance) segment.max_distance = t;
        }
        auto hit = tester.intersect(segment, scene, 1u);
        bool miss = hit.type == intersection_type::none;
        float distance = miss ? segment.max_distance : hit.distance;
        int panel = -1;
        for (uint j = opt.counts.x; pathUses(19) && j < opt.counts.x + opt.counts.y; ++j) {
            if (bounce == 0 && lights[j].center.w == 0.f) continue;
            float t = intersectPanel(lights[j], r, distance);
            if (t < distance) {
                panel = int(j);
                distance = t;
            }
        }
        bool water = pathUses(18) && miss && panel < 0 && segment.max_distance < r.max_distance;
        if (pathUses(17) && (bounce == 0 || (specular && !inWater)) && f.clouds.w > 0.f) {
            float4 c = float4(integrateClouds(r.origin, r.direction, distance, random.next().x, f, volume, skyMap,
                                              shape, probes, network));
            result += weight * c.rgb;
            weight *= 1.f - c.a;
            if (c.a > 0.999f) break;
        }
        if (pathUses(18) && inWater) {
            float3 absorption = exp(-float3(0.98f, 0.228f, 0.158f) * distance * f.water.z);
            result += weight * (1.f - absorption) * float3(0.006f, 0.078f, 0.118f);
            weight *= absorption;
        }
        // At the last scattering vertex an ideal dielectric has no finite
        // density for next-event estimation. Follow its delta ray once to test
        // for an emitter, without allowing another scattering event.
        if (water && bounce == opt.frame.w) break;
        if (water) {
            float3 p = r.origin + distance * r.direction;
            if (!inWater) {
                // A far water surface remains behind the aerial column. Account
                // for that column before following reflected sky or seabed rays.
                float horizonSlope = 0.07f * smoothstep(0.f, 0.095f, -r.direction.y);
                float3 air = scatteredLight(float3(r.direction.x, horizonSlope, r.direction.z), f, skyMap);
                float transmit = exp(-distance * f.atmosphere.x);
                result += weight * air * (1.f - transmit);
                weight *= transmit;
            }
            float footprint = distance * (2.f * f.up.w * length(f.up.xyz)) / max(abs(r.direction.y), 0.05f);
            float3 n = waveNormal(p.xz, f.camera.w, f.water.y, footprint, map);
            if (footprint > 0.04f) {
                // Distant capillary waves span multiple cycles in a pixel. Sample
                // their unresolved slope variance instead of reflecting a flat sky.
                float2 microSlope =
                    diskSample(random.next()) * (f.water.y * 0.088f * smoothstep(0.04f, 0.8f, footprint));
                n = normalize(n + float3(microSlope.x, 0.f, microSlope.y));
            }
            float2 longSwell = field(map, p.xz * 0.00049f + float2(0.f, f.camera.w * 0.00085f)).gb - 0.44f;
            n = normalize(n + float3(longSwell.x, 0, longSwell.y) * f.water.y * smoothstep(60.f, 1200.f, distance) *
                                  0.07f);
            if (bounce == 0) {
                guide.normalDistance = half4(half3(n), half(min(65504.f, distance)));
                guide.motion = half4(historyMotion(float4(p, 1), float4(p, 1), f, opt), 0.h, 0.7h);
                guide.albedo = half4(0.08h, 0.36h, 0.42h, 0.1h);
            }
            if (dot(r.direction, n) > 0.f) n = -n;
            float eta = inWater ? 1.333f : 1.f / 1.333f;
            float fresnel = dielectricFresnel(saturate(-dot(n, r.direction)), eta);
            bool reflectRay = random.next().x < fresnel;
            float3 dir = reflectRay ? reflect(r.direction, n) : refract(r.direction, n, eta);
            if (!reflectRay) inWater = !inWater;
            dir.y = (inWater ? -1.f : 1.f) * max(abs(dir.y), 0.0001f);
            r = ray(displaced(p, float3(0, 1, 0), dir), normalize(dir), 0.f, 1.e8f);
            specular = true;
            continue;
        }
        if (panel >= 0) {
            TraceLight light = lights[panel];
            float pdf = panelPDF(light, sphericalPanel(light, r.origin).omega, r.direction, distance * distance);
            result += weight * light.power.rgb * (specular ? 1.f : powerWeight(previousPDF, pdf));
            break;
        }
        if (miss) {
            float3 sky = f.environment.w > 0.f ? scatteredLight(r.direction, f, skyMap)
                                               : skyRadiance(r.direction, f, map, skyMap);
            if (pathUses(20) && f.environment.w > 1.5f && !specular) {
                sky *= powerWeight(previousPDF, environmentPDF(r.direction, f, distribution));
            }
            // The directly sampled sun is already included at non-delta bounces.
            if (!specular && f.environment.w == 0.f) sky = min(sky, float3(3.f));
            result += weight * sky;
            break;
        }
        float3 p = r.origin + distance * r.direction;
        if (bounce == 0 && f.atmosphere.x > 0.f) {
            float t = exp(-distance * f.atmosphere.x);
            result += weight * (1.f - t) * airlight(r.direction, 1.f - t, f);
            weight *= t;
        }
        const device TraceObject& object = objects[hit.instance_id];
        if (bounce == opt.frame.w) {
            result += weight * object.emission.rgb;
            break;
        }
        const device uint* indices = object.indices + 3 * hit.primitive_id;
        Vertex a = object.vertices[indices[0]], b = object.vertices[indices[1]], c = object.vertices[indices[2]];
        float2 st = hit.triangle_barycentric_coord;
        float3 bary = float3(1.f - st.x - st.y, st);
        float2 uv = a.uv * bary.x + b.uv * bary.y + c.uv * bary.z;
        float3 shading = object.normal * (a.normal * bary.x + b.normal * bary.y + c.normal * bary.z);
        float3 g = safeNormalize(object.normal * cross(b.position - a.position, c.position - a.position));
        bool front = dot(g, r.direction) < 0.f;
        float3 face = front ? g : -g;
        float4 tangent = 0.f;
        if (object.maps.z != 0.f || (pathUses(8) && object.params.y == 8.f)) {
            float3x3 m = object.normal;
            float3x3 toWorld = float3x3(cross(m[1], m[2]), cross(m[2], m[0]), cross(m[0], m[1]));
            tangent = float4(a.tangent) * bary.x + float4(b.tangent) * bary.y + float4(c.tangent) * bary.z;
            tangent.xyz = safeNormalize(toWorld * tangent.xyz);
        }
        Varying surfacePoint = {float4(0), p, shading, float3(1), uv, tangent};
        Surface surface = evaluateSurface(surfacePoint, object.color, object.params, object.maps, map, object.paint,
                                          slopes, object.normalMap, object.surfaceMap, front, traceFeatures);
        float3 n = normalize(float3(surface.normal.xyz));
        if (dot(n, -r.direction) < 1.e-5f || dot(n, face) <= 0.f) n = face;
        float3 base = max(float3(surface.color.rgb), float3(0.f));
        if (bounce == 0) {
            guide.normalDistance = half4(half3(n), half(min(65504.f, distance)));
            guide.albedo = half4(half3(base), surface.normal.w);
            if (opt.counts.w > 0u) {
                float3 local = a.position * bary.x + b.position * bary.y + c.position * bary.z;
                const device packed_float3* t = previous[hit.instance_id].transformationMatrix;
                float3 old =
                    float3(t[0]) * local.x + float3(t[1]) * local.y + float3(t[2]) * local.z + float3(t[3]);
                half reactive = object.emission.w > 1.f ? 0.45h : 0.h;
                guide.motion =
                    half4(historyMotion(float4(old, 1), float4(p, 1), f, opt), saturate(surface.color.a), reactive);
            }
        }
        result += weight * object.emission.rgb;
        float ior = object.emission.w;
        if (pathUses(16) && ior > 1.f) {
            float eta = front ? 1.f / ior : ior;
            if (!front) weight *= pow(clamp(base, 0.0001f, 1.f), float3(distance));
            float fresnel = dielectricFresnel(saturate(-dot(n, r.direction)), eta);
            bool reflectRay = random.next().x < fresnel;
            float3 dir = reflectRay ? reflect(r.direction, n) : refract(r.direction, n, eta);
            if (!reflectRay) weight *= eta * eta;
            r = ray(displaced(p, face, dir), normalize(dir), 0.f, 1.e8f);
            specular = true;
            continue;
        }
        BSDF m = materialBSDF(base, float(surface.color.a), float(surface.normal.w), object.optics.w);
        Transmission thin = {float3(1.f), 0.f, true};
        if (pathUses(21)) thin = {object.optics.rgb, object.translucency, true};
        float3 view = -r.direction;
        bool last = bounce + 1 == opt.frame.w;
        bool skin = pathUses(8) && object.params.y == 8.f && bounce == 0;
        BSDF local = m;
        if (skin) local.color *= 0.27f;
        float3 direct = sampleLights(scene, lights, f, opt, p, n, face, view, local, random, last, probes, thin);
        if (skin) {
            // Normalized diffusion. Pick one RGB channel and one of two exponential
            // free paths; evaluate all channels with the mixture density. The
            // projected point must belong to the original instance and side.
            float3 d = float3(0.00145f, 0.00061f, 0.00032f);
            float2 xi = random.next();
            float choice = xi.x * 3.f;
            float fraction = fract(choice);
            float u = fraction < 0.25f ? fraction * 4.f : (fraction - 0.25f) * (4.f / 3.f);
            float radius = -d[min(uint(choice), 2u)] * (fraction < 0.25f ? 1.f : 3.f) * log(max(1.e-7f, 1.f - u));
            float3 density = (exp(-radius / d) + exp(-radius / (3.f * d))) / (4.f * d);
            float3 ratio = 3.f * density / max(1.e-9f, density.x + density.y + density.z);
            float angle = 2.f * pi * xi.y;
            float3 shift = tangentFrame(face) * float3(radius * cos(angle), radius * sin(angle), 0);
            float3 entry = p, entryNormal = n, geo = face;
            float reach = min(0.014f, radius + 0.001f);
            ray probe(p + shift + reach * face, -face, 0.f, 2.f * reach);
            auto site = tester.intersect(probe, scene, 1u);
            if (site.type != intersection_type::none && site.instance_id == hit.instance_id) {
                const device uint* ids = object.indices + 3 * site.primitive_id;
                Vertex i = object.vertices[ids[0]], j = object.vertices[ids[1]], k = object.vertices[ids[2]];
                float3 axis =
                    safeNormalize(object.normal * cross(j.position - i.position, k.position - i.position));
                if (!front) axis = -axis;
                if (dot(axis, face) > 0.3f) {
                    float2 b = site.triangle_barycentric_coord;
                    float3 v = i.normal * (1.f - b.x - b.y) + j.normal * b.x + k.normal * b.y;
                    entry = probe.origin + site.distance * probe.direction;
                    entryNormal = safeNormalize(object.normal * v) * (front ? 1.f : -1.f);
                    geo = axis;
                }
            }
            BSDF scattered = materialBSDF(base * (1.f - m.f0), 0.f, 1.f, 0.f);
            direct += 0.73f * ratio *
                      sampleLights(scene, lights, f, opt, entry, entryNormal, geo, entryNormal, scattered, random,
                                   true, probes);
        }
        // Thin leaves also transmit light when backlit; sample on the geometric
        // side of the sun so the surface does not shadow itself.
        if ((pathUses(6) || pathUses(7)) && thin.amount == 0.f && surface.color.a < 0.h && surface.color.a > -1.h &&
            f.sun.y > 0.f && visible(scene, p, face, f.sun.xyz, 1.e9f)) {
            float transmission = transmissionWeight(-float(surface.color.a), f.sun.xyz, view);
            float3 irradiance = solarTint(f) * f.illumination.x * (1.42f + 0.45f * (1.f - f.sun.y));
            direct += base * irradiance * transmission * cloudShadow(p, f, probes) * thin.tint;
        }
        float4 sample = 0.f;
        if (pathUses(20) && f.environment.w > 1.5f) {
            sample = sampleEnvironment(random.next(), f, distribution);
            if (sample.w > 0.f && dot(n, sample.xyz) > 0.f && dot(face, sample.xyz) > 0.f &&
                visible(scene, p, face, sample.xyz, 1.e8f)) {
                Response b = evaluateBSDF(m, n, view, sample.xyz);
                float mis = last ? 1.f : powerWeight(sample.w, b.pdf);
                direct += b.weighted * environmentRadiance(sample.xyz, f, skyMap, 0.f) * (mis / sample.w);
            }
        }
        if (pathUses(21) && thin.amount > 0.f) {
            float3 back = backIrradiance(scene, p, n, face, f, skyMap, distribution, random.next(), sample);
            direct += base * back * thin.amount * thin.tint;
        }
        if (pathUses(18) && inWater) {
            float h = max(0.f, f.water.x - p.y);
            float focuses = focusedSun(p.xz, h, f, flux);
            float path = h / max(0.05f, -refract(-f.sun.xyz, float3(0, 1, 0), 1.f / 1.333f).y);
            direct *= exp(-float3(0.98f, 0.228f, 0.158f) * path * f.water.z) * mix(1.f, focuses, exp(-h * 0.19f));
        }
        result += weight * direct;
        if (last) break;
        float select = random.next().x;
        float3 next = scatter(m, n, view, select, random.next());
        if (dot(next, n) <= 0.f || dot(next, face) <= 0.f) break;
        Response bounceValue = evaluateBSDF(m, n, view, next);
        if (bounceValue.pdf < 1.e-10f) break;
        previousPDF = bounceValue.pdf;
        specular = false;
        weight *= bounceValue.weighted / previousPDF;
        if (opt.counts.w > 0u && bounce >= 1u && bounce < 5u) {
            // Retain high-throughput paths. Terminate dim continuations
            // stochastically, compensating the surviving rays for their PDF.
            float importance = max(weight.x, max(weight.y, weight.z));
            float survive = clamp(importance * 2.3f, 0.4f, 1.f);
            if (survive < 1.f) {
                if (random.next().x >= survive) break;
                weight /= survive;
            }
        } else if (bounce >= 5) {
            float survive = clamp(max(weight.x, max(weight.y, weight.z)), 0.08f, 0.97f);
            if (random.next().x >= survive) break;
            weight /= survive;
        }
        r = ray(displaced(p, face, next), normalize(next), 0.f, 1.e8f);
    }
    if (!all(isfinite(result))) return 0.f;
    float peak = max(result.x, max(result.y, result.z));
    if (opt.lens.z > 0.f && peak > opt.lens.z) result *= opt.lens.z / peak;
    return max(result, 0.f);
}

kernel void tracePaths(constant Frame& f [[buffer(0)]], constant TraceOptions& opt [[buffer(1)]],
                       instance_acceleration_structure scene [[buffer(2)]],
                       const device TraceObject* objects [[buffer(3)]],
                       const device TraceLight* lights [[buffer(4)]], device Estimate* estimates [[buffer(5)]],
                       device Guide* guides [[buffer(6)]],
                       const device MTLAccelerationStructureInstanceDescriptor* previous [[buffer(7)]],
                       const device float2* distribution [[buffer(8)]], constant half4* network [[buffer(9)]],
                       texture2d<half> flux [[texture(6)]], texture3d<half> shape [[texture(4)]],
                       texture3d<half> probes [[texture(5)]], texture2d<half> map [[texture(0)]],
                       texture2d<half> slopes [[texture(1)]], texture3d<half> volume [[texture(2)]],
                       texture2d<half> skyMap [[texture(3)]], uint2 p [[thread_position_in_grid]]) {
    if (any(p >= opt.frame.xy)) return;
    uint i = p.x + opt.frame.x * p.y;
    Estimate e = {float4(0.f), 0u};
    if (opt.frame.z > 0 && opt.counts.w == 0u) e = estimates[i];
    if (opt.lens.w > 0 && e.count >= 32) {
        float varMean = max(0.f, e.radiance.a) / (float(e.count) * float(e.count - 1));
        if (varMean < square(opt.lens.w * max(0.03f, luma(e.radiance.rgb)))) return;
    }
    Sequence random = sequenceFor(i, opt.counts.w > 0u ? opt.frame.z : e.count, opt.counts.z);
    ray camera = primaryRay(p, f, opt, random);
    Guide guide;
    float3 sample = traceRadiance(scene, objects, lights, f, opt, map, slopes, volume, skyMap, previous,
                                  distribution, shape, probes, network, flux, camera, random, guide);
    if (e.count == 0) guides[i] = guide;
    // Welford's recurrence is stable even on bright surfaces with little variance.
    float3 difference = sample - e.radiance.rgb;
    e.count++;
    e.radiance.rgb += difference / float(e.count);
    e.radiance.a += luma(difference) * luma(sample - e.radiance.rgb);
    estimates[i] = e;
}

kernel void prepareFilter(const device Estimate* estimates [[buffer(0)]],
                          texture2d<half, access::write> dst [[texture(0)]], uint2 p [[thread_position_in_grid]]) {
    if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
    Estimate e = estimates[p.x + dst.get_width() * p.y];
    float varMean = max(0.f, e.radiance.a) / (float(e.count) * max(1.f, float(e.count) - 1.f));
    dst.write(half4(min(float4(e.radiance.rgb, varMean), 65504.f)), p);
}

// Edge-avoiding à trous wavelets. Variance is propagated separately from radiance.
kernel void filterRadiance(const device Guide* guides [[buffer(0)]], constant uint& step [[buffer(1)]],
                           texture2d<half, access::read> src [[texture(0)]],
                           texture2d<half, access::write> dst [[texture(1)]], uint2 p [[thread_position_in_grid]]) {
    uint2 size = uint2(src.get_width(), src.get_height());
    if (any(p >= size)) return;
    Guide guide = guides[p.x + size.x * p.y];
    float3 n = float3(guide.normalDistance.xyz);
    float depth = float(guide.normalDistance.w);
    float4 center = float4(src.read(p));
    float sigma = max(0.011f, 3.25f * sqrt(center.a) + 0.032f * luma(center.rgb));
    float3 sum = 0.f;
    float variance = 0.f, total = 0.f;
    const float kernelWeights[3] = {6.f, 4.f, 1.f};
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            int2 q = int2(p) + int2(x, y) * int(step);
            if (any(q < 0) || any(q >= int2(size))) continue;
            Guide other = guides[q.x + size.x * q.y];
            float3 dn = float3(other.normalDistance.xyz) - n;
            float3 dc = float3(other.albedo.rgb - guide.albedo.rgb);
            float dz = abs(float(other.normalDistance.w) - depth) / max(0.00001f, depth);
            float4 value = float4(src.read(uint2(q)));
            float dist = abs(luma(value.rgb - center.rgb)) / (sigma + 1.45f * sqrt(value.a));
            float exponent = -dist - 36.f * dot(dn, dn) - 18.f * dot(dc, dc) - dz * 93.f / float(step);
            float weight = kernelWeights[abs(x)] * kernelWeights[abs(y)] * exp(exponent);
            total += weight;
            sum += weight * value.rgb;
            variance += weight * weight * value.a;
        }
    }
    dst.write(half4(float4(sum / total, variance / (total * total))), p);
}

fragment half4 presentTrace(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                            constant FilmResponse& film [[buffer(1)]], texture2d<half> hdr [[texture(0)]],
                            texture2d<half> pyramid [[texture(1)]]) {
    float3 c = float3(hdr.sample(linearEdge, in.uv).rgb);
    if (film.shadows.w > 0.f) return half4(half3(printFilm(c, in.uv, f, film, pyramid)), 1.h);
    c = tonemap(c * f.atmosphere.y);
    return half4(half3(c), 1.h);
}
