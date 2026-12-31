inline float visibility(float3 p, float3 normal, constant Frame& f, depth2d<float> shadow, uint features = 0u) {
    constexpr sampler compare(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float texel = 1.f / float(shadow.get_width());
    float3 offset = normal * (f.atmosphere.z * texel * (1.7f - 1.3f * saturate(dot(normal, f.sun.xyz))));
    float3 clip = (f.shadowMatrix * float4(p + offset, 1.f)).xyz;
    float2 uv = float2(0.5f, -0.5f) * clip.xy + 0.5f;
    float fade = 1.f - smoothstep(0.92f, 1.f, max(abs(clip.x), abs(clip.y)));
    if (fade <= 0.f || clip.z <= 0.f || clip.z >= 1.f) return 1.f;
    float value = 0.f;
    float bias = 0.13f * texel;
    if (features & decidedShadowsFeature) {
        for (uint i = 0u; i < 8u; ++i) {
            uint turn = (i + 5u) % 8u;
            if (i == 4u && (value == 0.f || value == 4.f)) return mix(1.f, value * 0.25f, fade);
            float a = float(turn) * 2.39996f;
            float2 delta = float2(cos(a), sin(a)) * (texel * 0.61f * sqrt(float(turn) + 0.25f));
            value += shadow.sample_compare(compare, uv + delta, clip.z - bias);
        }
        return mix(1.f, value * 0.125f, fade);
    }
    for (int i = 0; i < 8; ++i) {
        float a = float(i) * 2.39996f;
        float2 delta = float2(cos(a), sin(a)) * (texel * 0.61f * sqrt(float(i) + 0.25f));
        value += shadow.sample_compare(compare, uv + delta, clip.z - bias);
    }
    return mix(1.f, value * 0.125f, fade);
}

struct StillShadow {
    float4x4 matrix;
    float2 middle, reach, fades;
    float texel, bias;
};

struct StillLight {
    float visibility, coverage;
};

inline StillLight stillLight(float3 p, float3 normal, constant Frame& f, constant StillShadow& still,
                             depth2d<float> shadow) {
    constexpr sampler compare(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float3 offset = normal * (still.texel * (0.85f - 0.65f * saturate(dot(normal, f.sun.xyz))));
    float3 clip = (still.matrix * float4(p + offset, 1.f)).xyz;
    float2 inside = saturate((still.reach - abs(clip.xy - still.middle)) * still.fades);
    float coverage = smoothstep(0.f, 1.f, min(inside.x, inside.y));
    if (coverage <= 0.f || clip.z <= 0.f || clip.z >= 1.f || any(abs(clip.xy) >= 1.f)) return {1.f, 0.f};
    float2 uv = float2(0.5f, -0.5f) * clip.xy + 0.5f;
    float texel = 0.5f / float(shadow.get_width());
    float lit = shadow.sample_compare(compare, uv + float2(-0.25f, 0.75f) * texel, clip.z - still.bias) +
                shadow.sample_compare(compare, uv + float2(0.75f, 0.25f) * texel, clip.z - still.bias) +
                shadow.sample_compare(compare, uv + float2(0.25f, -0.75f) * texel, clip.z - still.bias) +
                shadow.sample_compare(compare, uv + float2(-0.75f, -0.25f) * texel, clip.z - still.bias);
    return {lit * 0.25f, coverage};
}

inline float beyondTheMap(float3 p, constant Frame& f) {
    float3 clip = (f.shadowMatrix * float4(p, 1.f)).xyz;
    if (clip.z <= 0.f || clip.z >= 1.f) return 1.f;
    return smoothstep(0.92f, 1.f, max(abs(clip.x), abs(clip.y)));
}

struct ShadowBlur {
    float metersPerMeterOfDrop, widestMeters;
};

inline float blurredVisibility(float3 p, float3 normal, float2 position, constant Frame& f,
                               constant ShadowBlur& blur, depth2d<float> shadow) {
    constexpr sampler compare(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::less_equal);
    float extent = f.atmosphere.z, texel = 1.f / float(shadow.get_width()), facing = dot(normal, f.sun.xyz);
    float3 offset = normal * (extent * texel * (1.7f - 1.3f * saturate(facing)));
    float3 clip = (f.shadowMatrix * float4(p + offset, 1.f)).xyz;
    float2 uv = float2(0.5f, -0.5f) * clip.xy + 0.5f;
    float fade = 1.f - smoothstep(0.92f, 1.f, max(abs(clip.x), abs(clip.y)));
    if (fade <= 0.f || clip.z <= 0.f || clip.z >= 1.f) return 1.f;
    float2 lean = (f.shadowMatrix * float4(normal, 0.f)).xy * (0.25f / max(0.2f, facing));
    float bias = 0.13f * texel, turn = interleaved(position) * 2.f * pi;
    float drop = 0.f, blockers = 0.f;
    for (int i = 0; i < 8; ++i) {
        float a = float(i) * 2.39996f + turn;
        float2 meters = float2(cos(a), sin(a)) * (blur.widestMeters * sqrt((float(i) + 0.5f) / 8.f));
        float surface = clip.z + dot(lean, meters);
        float above = surface - bias - shadow.sample(pointEdge, uv + float2(0.5f, -0.5f) * meters / extent);
        if (above <= 0.f) continue;
        drop += above * 4.f * extent;
        blockers += 1.f;
    }
    if (blockers == 0.f) return 1.f;
    float narrowest = 3.4f * texel * extent;
    float radius = clamp(drop / blockers * blur.metersPerMeterOfDrop, narrowest, max(narrowest, blur.widestMeters));
    float value = 0.f;
    for (int i = 0; i < 16; ++i) {
        float a = float(i) * 2.39996f + turn;
        float2 meters = float2(cos(a), sin(a)) * (radius * sqrt((float(i) + 0.5f) / 16.f));
        value += shadow.sample_compare(compare, uv + float2(0.5f, -0.5f) * meters / extent,
                                       clip.z + dot(lean, meters) - bias);
    }
    return mix(1.f, value / 16.f, fade);
}

inline float ambientOcclusion(float2 uv, float3 p, float3 n, float z, constant Frame& f, depth2d<float> depth,
                              uint features) {
    float2 pixel = float2(f.right.w, f.up.w);
    bool isParallel = features & parallelProjectionFeature;
    float radius = max(0.0001f, (isParallel ? 1.f : z) * length(f.up.xyz) * 0.069f);
    float angle = interleaved(uv / pixel) * 2.f * pi;
    if (features & gatheredFeature) angle += f.sampling.z;
    float occlusion = 0.f;
    int count = f.options.z > 60.f ? 16 : 8, first = 0, stride = 1;
    if (features & gatheredFeature) {
        first = int(f.sampling.w);
        stride = 2;
        angle += float(first) * 2.39996f;
    }
    for (int i = first; i < count; i += stride) {
        float distance = (float(i) + 0.5f) / float(count);
        float2 sampleUV =
            uv + pixel * (1.2f + 0.034f * square(distance) / pixel.y) * float2(cos(angle), sin(angle));
        float other = depth.sample(pointEdge, sampleUV);
        float3 v = (isParallel ? parallelOffset(sampleUV, other, f) : viewRay(sampleUV, f) * viewDepth(other, f)) - p;
        float dist = length(v);
        occlusion += max(0.f, dot(n, v) / max(dist, 0.00001f) - 0.075f) * saturate(1.f - dist / radius);
        angle += float(stride) * 2.39996f;
    }
    return clamp(1.f - occlusion * (2.45f * float(stride) / float(count)), 0.17f, 1.f);
}

template <typename Raster>
fragment float2 occlusionFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                  texture2d<half> normals [[texture(0)]], depth2d<float> depth [[texture(1)]]) {
    uint2 at = min(uint2(in.position.xy) * 2u, uint2(depth.get_width(), depth.get_height()) - 1u);
    float raw = depth.read(at);
    if (raw == 0.f) return float2(1.f, 0.f);
    bool isParallel = Raster::features() & parallelProjectionFeature;
    float2 uv = (float2(at) + 0.5f) * float2(f.right.w, f.up.w);
    float3 v = isParallel ? f.forward.xyz : viewRay(uv, f);
    float z = isParallel ? parallelDepth(raw, f) : viewDepth(raw, f);
    float3 relative = isParallel ? parallelOffset(uv, raw, f) : v * z, n = safeNormalize(float3(normals.read(at).xyz));
    if (Raster::features() & filteredReflectionsFeature) n = normalize(n - normalize(v) * max(0.f, 0.02f + dot(n, normalize(v))));
    return float2(ambientOcclusion(uv, relative, n, z, f, depth, Raster::features()), z);
}

using OcclusionFragment = decltype(occlusionFragment<PlainRaster>);
template [[host_name("occlusionFragment")]] fragment OcclusionFragment occlusionFragment<SpecializedRaster>;

inline float coarseOcclusion(float2 uv, float z, constant Frame& f, texture2d<float> coarse, uint features) {
    float2 place = (uv / float2(f.right.w, f.up.w) - 0.5f) * 0.5f, cell = floor(place), share = place - cell;
    float2 middle = (cell + 1.f) / float2(coarse.get_width(), coarse.get_height());
    float4 open = coarse.gather(pointEdge, middle, int2(0), component::x);
    float4 depths = coarse.gather(pointEdge, middle, int2(0), component::y);
    float4 weights = float4(1.f - share.x, share.x, share.x, 1.f - share.x) *
                     float4(share.y, share.y, 1.f - share.y, 1.f - share.y);
    float reach = 0.028f * ((features & parallelProjectionFeature) ? 1.f : z) * length(f.up.xyz);
    weights = (weights + 1.e-3f) * (saturate(1.f - abs(depths - z) / reach) + 1.e-3f);
    return dot(open, weights) / dot(weights, 1.f);
}

struct TransmissionRecord {
    float4 optics, transmission;
};

inline float transmissionWeight(float amount, float3 l, float3 eye) {
    return amount * (0.46f + 0.74f * pow5(saturate(dot(l, -eye))));
}

struct Transmission {
    float3 tint;
    float amount;
    bool backOnly;

    bool receives(float3 n, float3 l) const {
        return amount > 0.f && (!backOnly || dot(n, l) < 0.f);
    }

    float3 light(float3 color, float3 eye, float3 l) const {
        return color * transmissionWeight(amount, l, eye) * tint;
    }
};

// Isotropic GGX with height-correlated Smith masking and Schlick Fresnel.
inline float3 brdf(float3 n, float3 eye, float3 color, float metal, float rough, float3 l, float specular) {
    float3 h = safeNormalize(eye + l);
    float nl = saturate(dot(n, l)), nv = max(0.001f, dot(n, eye)), nh = saturate(dot(n, h));
    float alpha2 = max(0.000016f, square(square(rough)));
    float D = alpha2 / (pi * square(square(nh) * (alpha2 - 1.f) + 1.f));
    float G = 0.5f / max(0.001f, nl * sqrt(square(nv) * (1.f - alpha2) + alpha2) +
                                     nv * sqrt(square(nl) * (1.f - alpha2) + alpha2));
    float3 f0 = mix(float3(0.04f * specular), color, saturate(metal));
    float3 fresnel =
        specular + saturate(metal) > 0.f ? f0 + (1.f - f0) * pow5(1.f - saturate(dot(eye, h))) : float3(0.f);
    float3 spec = min(float3(32.f), G * D * fresnel);
    float3 diffuse = (1.f - saturate(metal)) * color;
    if (metal < -1.f) {
        // Energy-normalized wrapped diffuse lobe for the interactive approximation.
        float3 wrap = float3(0.26f, 0.105f, 0.055f);
        float3 factor = max(0.f, dot(n, l) + wrap) / ((1.f + wrap) * (1.f + wrap));
        return diffuse * (1.f - fresnel) * mix(float3(nl), factor, 0.75f) + pi * spec * nl;
    }
    float foliage = max(0.f, -metal);
    float transmission = transmissionWeight(foliage, l, eye);
    return (diffuse * (1.f - fresnel) + pi * spec) * nl + diffuse * transmission;
}

struct PanelLight {
    float4 center, power, u, v;
};

struct PointLight {
    float4 positionRange;
    float4 intensity;
};

inline float3 glossyEnvironment(float3 r, float rough, float3 irradiance, constant Frame& f, texture2d<half> map,
                                 float scale = 1.f, bool filtered = true) {
    float coneWidthInTexels = square(rough) * float(map.get_width()) / (2.f * pi);
    float mip = filtered ? log2(max(1.f, coneWidthInTexels)) : rough * rough * float(map.get_num_mip_levels() - 1);
    float3 blurred = environmentRadiance(r, f, map, mip) * scale;
    return mix(blurred, irradiance, smoothstep(0.6f, 1.f, rough));
}

// https://www.unrealengine.com/en-US/blog/physically-based-shading-on-mobile
inline float3 glossyReflectance(float3 f0, float rough, float nv) {
    float4 r = rough * float4(-1.f, -0.0275f, -0.572f, 0.022f) + float4(1.f, 0.0425f, 1.04f, -0.04f);
    float grazing = min(r.x * r.x, exp2(-9.28f * nv)) * r.x + r.y;
    return f0 * (r.z - 1.04f * grazing) + max(0.f, r.w + 1.04f * grazing);
}

inline float solarElevationFactor(float height) {
    return 1.42f + 0.45f * saturate(1.f - height);
}

inline float3 sunlightAtSurface(constant Frame& f) {
    return f.illumination.x * solarTint(f) * solarElevationFactor(f.sun.y);
}

inline float3 broadSky(constant Frame& f, texture2d<half> skyMap) {
    // A four-direction hemisphere quadrature for broad diffuse sky lighting.
    float3 sky = scatteredLight(float3(0, 1, 0), f, skyMap) * 0.30f;
    sky += scatteredLight(float3(-0.8f, 0.6f, 0), f, skyMap) * 0.22f;
    sky += scatteredLight(float3(0.8f, 0.6f, 0), f, skyMap) * 0.22f;
    sky += scatteredLight(float3(0, 0.38f, -0.925f), f, skyMap) * 0.26f;
    return min(sky, float3(0.68f)) * 0.86f + float3(0.061f, 0.068f, 0.084f) * f.illumination.x;
}

inline float3 groundLight(constant Frame& f) {
    return float3(0.113f, 0.091f, 0.076f) * f.illumination.x;
}

inline float3 illuminate(float3 n, float3 eye, float3 color, float metal, float rough, float shadow, float ao,
                         float specular, constant Frame& f, texture2d<half> skyMap, constant float4* sh,
                         uint features, float3 transmission) {
    float3 l = f.sun.xyz;
    float nv = saturate(dot(n, eye));
    float3 f0 = mix(float3(0.04f * specular), color, saturate(metal));
    float3 diffuse = (1.f - saturate(metal)) * color;
    float3 sunlight = f.illumination.x * solarTint(f) * solarElevationFactor(l.y);
    float3 direct = brdf(n, eye, color, metal, rough, l, specular) * shadow * sunlight;
    float3 r = reflect(-eye, n), sky = 0.f, ground = 0.f, irradiance, reflected;
    if (f.environment.w > 1.5f) {
        irradiance = diffuseEnvironment(n, f, sh);
        if (features & filteredReflectionsFeature) {
            reflected = glossyReflectance(f0, rough, nv) *
                        glossyEnvironment(r, rough, diffuseEnvironment(r, f, sh), f, skyMap);
        } else {
            float level = rough * rough * float(skyMap.get_num_mip_levels() - 1);
            reflected = (f0 + (max(float3(1.f - rough), f0) - f0) * pow5(1.f - nv)) *
                        environmentRadiance(r, f, skyMap, level) * (1.f - 0.5f * rough);
        }
    } else if (f.environment.w > 0.f) {
        irradiance = f.environment.rgb;
        reflected = f0 * f.environment.rgb;
    } else {
        sky = broadSky(f, skyMap);
        ground = groundLight(f);
        irradiance = mix(ground, sky, saturate(0.49f * n.y + 0.51f));
        float3 env = mix(ground, scatteredLight(float3(r.x, max(r.y, 0.f), r.z), f, skyMap),
                         smoothstep(-0.07f, 0.045f, r.y));
        env = mix(env, irradiance, rough * rough);
        reflected = (f0 + (max(float3(1.f - rough), f0) - f0) * pow5(1.f - nv)) * env * (1.f - 0.5f * rough);
    }
    if (any(transmission > 0.f)) {
        float3 back = mix(ground, sky, saturate(0.51f - 0.49f * n.y));
        if (f.environment.w > 1.5f) back = diffuseEnvironment(-n, f, sh);
        else if (f.environment.w > 0.f) back = f.environment.rgb;
        irradiance += back * transmission;
    }
    float3 indirect = (diffuse * irradiance + reflected) * ao * smoothstep(-0.22f, 0.08f, l.y);
    return direct + indirect;
}

inline float3 illuminateLocally(LocalLight light, float3 r, float3 sunlight, float3 n, float3 eye, float3 color,
                                float metal, float rough, float shadow, float ao, float specular, constant Frame& f,
                                texture2d<half> around, constant float4* sh, uint features) {
    bool filtered = features & filteredReflectionsFeature;
    float3 direct = brdf(n, eye, color, metal, rough, f.sun.xyz, specular) * shadow * sunlight;
    float3 reflection = light.reflected;
    if (f.environment.w > 1.5f) {
        float scale = reflectionScale(light.reflected, diffuseEnvironment(r, f, sh));
        reflection = glossyEnvironment(r, rough, light.reflected, f, around, scale, filtered);
    } else if (features & skylightFieldFeature) {
        float3 incident = f.environment.rgb, diffuse = incident;
        if (f.environment.w == 0.f) {
            float3 ground = groundLight(f);
            float3 horizon = scatteredLight(float3(r.x, max(r.y, 0.f), r.z), f, around);
            incident = mix(ground, horizon, smoothstep(-0.07f, 0.045f, r.y));
            diffuse = mix(ground, broadSky(f, around), saturate(0.49f * r.y + 0.51f));
        }
        float scale = reflectionScale(light.reflected, diffuse);
        reflection = mix(incident * scale, light.reflected, smoothstep(0.6f, 1.f, rough));
    }
    float nv = saturate(dot(n, eye));
    float3 f0 = mix(float3(0.04f * specular), color, saturate(metal));
    float3 reflectance = filtered ? glossyReflectance(f0, rough, nv)
                                  : (f0 + (max(float3(1.f - rough), f0) - f0) * pow5(1.f - nv)) *
                                        (1.f - 0.5f * rough);
    float3 diffuse = (1.f - saturate(metal)) * color * light.diffuse;
    return direct + (diffuse + reflectance * reflection) * ao * smoothstep(-0.22f, 0.08f, f.sun.y);
}

inline float3 facingViewer(float3 n, float3 ray) {
    return normalize(n - ray * max(0.f, 0.02f + dot(n, ray)));
}

#include "FurLight.h"

template <typename Raster>
fragment half4 lightingFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                constant PointLight* lights [[buffer(1)]], constant uint2& counts [[buffer(2)]],
                                constant PanelLight* panels [[buffer(4)]], constant float4* sh [[buffer(3)]],
                                constant OccluderRecord* bodies [[buffer(5)]],
                                constant float4* capsules [[buffer(6)]],
                                constant uint& bodyCount [[buffer(7)]],
                                constant ShadowBlur& shadowBlur [[buffer(8)]],
                                constant BakedLight& bakedLight [[buffer(9)]],
                                constant StillShadow* stills [[buffer(10)]],
                                constant Plate& plate [[buffer(11)]],
                                constant float4* gridCoefficients [[buffer(12)]],
                                const device TransmissionRecord* transmissions [[buffer(13)]],
                                texture2d<half> albedo [[texture(0)]], texture2d<half> normals [[texture(1)]],
                                depth2d<float> depth [[texture(2)]], depth2d<float> shadowMap [[texture(3)]],
                                texture2d<half> clouds [[texture(4)]], texture2d<half> map [[texture(5)]],
                                texture2d<half> skyMap [[texture(6)]], texture3d<half> probes [[texture(7)]],
                                texture2d<half> effects [[texture(8)]], texture2d<half> flux [[texture(9)]],
                                array<depth2d<float>, 2> stillMaps [[texture(10)]],
                                texture2d<half> plateRoom [[texture(12)]], texture2d<half> plateSun [[texture(13)]],
                                texture2d<float> plateNearness [[texture(14)]],
                                texture2d<half> plateShade [[texture(15)]],
                                texture2d<half> plateGate [[texture(16)]],
                                constant SkylightGrid& grid [[buffer(14)]], constant float* heights [[buffer(15)]],
                                constant float4* upper [[buffer(16)]], texture2d<float> ground [[texture(17)]],
                                texture3d<half> skyField [[texture(18)]], texture3d<half> sunField [[texture(19)]],
                                texture2d<half> skyVisibility [[texture(20)]],
                                constant Fur* furs [[buffer(17)]], constant OccluderTiles& tiles [[buffer(18)]],
                                texture2d<float> coarseOpenness [[texture(21)]],
                                texture2d<half> veil [[texture(22)]]) {
    float2 uv = in.uv;
    SurroundingBodies nearBodies = Raster::features() & tiledOccludersFeature
                                       ? SurroundingBodies::among(tiles.around(in.position.xy))
                                       : SurroundingBodies::every(bodyCount);
    bool isParallel = Raster::features() & parallelProjectionFeature;
    float3 v = isParallel ? f.forward.xyz : viewRay(uv, f);
    float3 ray = normalize(v);
    float raw = depth.sample(pointEdge, uv);
    float z = isParallel ? parallelDepth(raw, f) : viewDepth(raw, f);
    float dist = raw > 0.f ? z * length(v) : 1e7f;
    float waterDist = (f.water.x - f.camera.y) / min(ray.y, -0.000001f);
    bool ocean = f.water.w > 0.f && ray.y < 0.f && waterDist > 0.f && waterDist < dist;
    float3 col = 0.f, n = 0.f;
    float shadow = 1.f;
    bool isCoat = false;
    uint mode = uint(f.atmosphere.w);
    if (mode == 4) return raw > 0.f ? half4(0.42h, 0.91h, 0.82h, 1.h) : half4(0.006h, 0.012h, 0.023h, 1.h);

    if (ocean) {
        col = oceanRadiance(uv, ray, waterDist, dist, f, map, albedo, depth, clouds, skyMap, probes, flux, n);
        dist = waterDist;
    } else if (raw == 0.f) {
        if (!(Raster::features() & plateFeature))
            col = f.environment.w > 0.f ? scatteredLight(ray, f, skyMap) : skyRadiance(ray, f, map, skyMap);
    } else {
        float3 relative = isParallel ? parallelOffset(uv, raw, f) : v * z;
        float3 p = f.camera.xyz + relative;
        float4 a = float4(albedo.sample(pointEdge, uv));
        float4 fx = float4(effects.sample(pointEdge, uv));
        float4 surface = float4(normals.sample(pointEdge, uv));
        Transmission thin = {float3(1.f), 0.f, false};
        if ((Raster::features() & transmissionFeature) && a.w == transmissionRecordTag) {
            TransmissionRecord record = transmissions[decodeTransmissionIndex(fx.rgb)];
            bool backOnly = record.transmission.w > 0.f;
            thin = {record.transmission.rgb, backOnly ? record.transmission.w : -fx.w, backOnly};
            a.w = 0.f;
            fx = float4(half4(record.optics));
        }
        n = safeNormalize(surface.xyz);
        if (Raster::features() & filteredReflectionsFeature) n = facingViewer(n, ray);
        float3 shadowNormal = thin.backOnly && dot(n, f.sun.xyz) < 0.f ? -n : n;
        bool isFurred = (Raster::features() & furFeature) && isFur(a.w);
        isCoat = isFurred;
        if (isFurred)
            shadow = furVisibility(p, shadowNormal, f, shadowMap);
        else
            shadow = Raster::features() & blurredShadowsFeature
                         ? blurredVisibility(p, shadowNormal, in.position.xy, f, shadowBlur, shadowMap)
                         : visibility(p, shadowNormal, f, shadowMap, Raster::features());
        if (Raster::features() & stillShadowsFeature) {
            float share = beyondTheMap(p, f);
            for (int i = 0; i < 2 && share > 0.f; ++i) {
                StillLight light = stillLight(p, shadowNormal, f, stills[i], stillMaps[i]);
                shadow += share * light.coverage * (light.visibility - 1.f);
                share *= 1.f - light.coverage;
            }
        }
        shadow *= cloudShadow(p, f, probes);
        if (Raster::features() & plateFeature) shadow *= gateOpening(p, plate, plateGate);
        float materialAO = saturate(2.f * length(surface.xyz) - 1.f);
        float ao = materialAO * ((Raster::features() & coarseOcclusionFeature) && !isFurred
                                     ? coarseOcclusion(uv, z, f, coarseOpenness, Raster::features())
                                     : ambientOcclusion(uv, relative, n, z, f, depth, Raster::features()));
        if (Raster::features() & occludersFeature) {
            float open = openness(p, n, f, sh, bodies, capsules, nearBodies, Raster::features());
            if (Raster::features() & shadedLampsFeature)
                open = bakedLightLeft(p, n, open, bakedLight, bodies, capsules, bodyCount);
            ao = min(ao, materialAO * open);
        }
        float3 transmission = thin.backOnly ? thin.tint * thin.amount : float3(0.f);
        FurSurface fur = {};
        float furred = 0.f;
        if (isFurred) {
            furred = furCoverage(a.w);
            fur = furSurface(furs[furIndex(a.w)], n, -ray, a.xyz, surface.w, fx, materialAO);
            a.w = 0.f;
            fx = float4(0.f, 0.f, 0.f, 1.f);
        }
        LocalLight light = {};
        float weight = 0.f, globalAO = ao;
        if (Raster::features() & (plateFeature | skylightFieldFeature)) {
            float3 sunlight = sunlightAtSurface(f);
            float3 r = reflect(ray, n);
            weight = 1.f;
            if (Raster::features() & plateFeature) {
                light = plateLight(p, n, r, plate, gridCoefficients, transmission);
            } else {
                SkylightLocation at = skylightLocation(p, grid, heights, ground);
                float vertexVisibility = float(skyVisibility.sample(pointEdge, uv).r);
                if (vertexVisibility >= 0.f) globalAO *= vertexVisibility;
                weight = at.weight;
                if (weight > 0.f)
                    light = fieldLight(at.position, n, r, transmission, vertexVisibility, sunlight, f, upper,
                                       skyField, sunField);
            }
            if (weight > 0.f)
                col = illuminateLocally(light, r, sunlight, n, -ray, a.xyz, a.w, surface.w, shadow, ao, fx.w, f,
                                        skyMap, sh, Raster::features());
            if (weight < 1.f) {
                float3 global = illuminate(n, -ray, a.xyz, a.w, surface.w, shadow, globalAO, fx.w, f, skyMap, sh,
                                           Raster::features(), transmission);
                col = mix(global, col, weight);
            }
            col += fx.rgb;
        } else {
            col = illuminate(n, -ray, a.xyz, a.w, surface.w, shadow, ao, fx.w, f, skyMap, sh, Raster::features(),
                             transmission) + fx.rgb;
        }
        if (isFurred) {
            float3 direct = furResponse(fur, f.sun.xyz) * shadow * sunlightAtSurface(f);
            float3 ambient = furAmbient(fur, light, weight, mix(globalAO, ao, weight), f, skyMap, sh);
            col = mix(col, direct + ambient * smoothstep(-0.22f, 0.08f, f.sun.y), furred);
        }
        if ((Raster::features() & transmissionFeature) && thin.receives(n, f.sun.xyz)) {
            float3 sunlight = sunlightAtSurface(f);
            col += thin.light(a.xyz, -ray, f.sun.xyz) * shadow * sunlight;
        }
        for (uint i = 0; i < counts.x; ++i) {
            float4 source = lights[i].positionRange;
            float3 delta = source.xyz - p;
            float d2 = dot(delta, delta);
            if (d2 >= square(source.w)) continue;
            float cutoff = square(1.f - square(d2 / square(source.w)));
            float3 l = safeNormalize(delta);
            float3 response = brdf(n, -ray, a.xyz, a.w, surface.w, l, fx.w);
            if (isFurred) response = mix(response, furResponse(fur, l), furred);
            if ((Raster::features() & transmissionFeature) && thin.receives(n, l))
                response += thin.light(a.xyz, -ray, l);
            col += response * lights[i].intensity.rgb * (cutoff / max(d2, 0.001f));
        }
        // Four-point quadrature for the interactive preview of rectangular emitters.
        for (uint i = 0; i < counts.y; ++i) {
            PanelLight panel = panels[i];
            float3 crossUV = cross(panel.u.xyz, panel.v.xyz);
            for (int j = 0; j < 4; ++j) {
                float3 q = panel.center.xyz + (j & 1 ? 0.57735f : -0.57735f) * panel.u.xyz +
                           (j & 2 ? 0.57735f : -0.57735f) * panel.v.xyz;
                float3 delta = q - p, l = safeNormalize(delta);
                float cosineArea = dot(crossUV, -l);
                if (panel.power.w > 0.f) cosineArea = abs(cosineArea);
                float3 response = brdf(n, -ray, a.xyz, a.w, surface.w, l, fx.w);
                if (isFurred) response = mix(response, furResponse(fur, l), furred);
                if ((Raster::features() & transmissionFeature) && thin.receives(n, l))
                    response += thin.light(a.xyz, -ray, l);
                col += panel.power.rgb * response * max(0.f, cosineArea) / (pi * max(0.0001f, dot(delta, delta)));
            }
        }
        float haze = 1.f - exp(-dist * f.atmosphere.x);
        col = mix(col, airlight(ray, haze, f), haze);
    }
    if (Raster::features() & plateFeature) {
        PlateProjection projection = projectToPlate(v, f, plate);
        float2 at = projection.uv;
        float4 room = float4(plateRoom.sample(linearEdge, at));
        float q = plateNearness.sample(linearEdge, at).r;
        float reach = plate.forwardAndReach.w;
        float objectPlateDepth = z * projection.depthScale;
        if (raw == 0.f || (room.a > 0.f && q > reach / objectPlateDepth)) {
            float3 sunlit = float3(plateSun.sample(linearEdge, at).rgb);
            float3 background;
            if (q <= plate.swayNearness) {
                background = swayingRadiance(room.rgb + sunlit, at, f.camera.w, plate.swayNearness, plateRoom,
                                              plateSun, plateNearness, plateShade);
            } else {
                float receiverViewDepth = reach / (q * projection.depthScale);
                float3 p = f.camera.xyz + v * receiverViewDepth;
                float kept = 1.f;
                if (plate.usesBodies) {
                    if (Raster::features() & occludersFeature) {
                        float3 up = float3(0.f, 1.f, 0.f);
                        kept = openness(p, up, f, sh, bodies, capsules, nearBodies, Raster::features());
                    }
                } else {
                    kept = bakedShade(p, f.sun.xyz, at, plate, plateShade);
                }
                float lit = Raster::features() & blurredShadowsFeature
                                ? blurredVisibility(p, f.sun.xyz, in.position.xy, f, shadowBlur, shadowMap)
                                : visibility(p, f.sun.xyz, f, shadowMap);
                background = room.rgb * kept * (1.f - plate.bounce * (1.f - lit)) + sunlit * lit;
            }
            col = raw == 0.f ? background : mix(col, background, saturate(room.a));
        }
    }
    if (mode == 1) col = n * 0.5f + 0.5f;
    if (mode == 2) col = float3(1.f - saturate(log2(dist + 1.f) / log2(f.options.w + 1.f)));
    if (mode == 3) col = float3(shadow);
    if (mode == 0 && f.clouds.w > 0.f) {
        float2 pixel = 1.f / float2(clouds.get_width(), clouds.get_height());
        // A symmetric reconstruction filter suppresses the marching pattern at cloud edges.
        float4 volume = 0.f;
        float weights = 0.f;
        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                float2 sampleUV = uv + float2(i, j) * pixel * 0.94f;
                float neighbor = depth.sample(pointEdge, sampleUV);
                float weight = (i == 0 ? 2.f : 1.f) * (j == 0 ? 2.f : 1.f);
                if (abs(raw - neighbor) > 0.15f * max(raw, neighbor)) weight *= 0.025f;
                volume += float4(clouds.sample(linearEdge, sampleUV)) * weight;
                weights += weight;
            }
        }
        volume /= weights;
        col = col * (1.f - volume.a) + volume.rgb;
    }
    if (Raster::features() & gatheredFeature) {
        float open = Raster::features() & veiledFeature ? 1.f - float(veil.sample(linearEdge, uv).a) : 1.f;
        return half4(half3(clamp(col, 0.f, f.sampling.y) * open), half(open));
    }
    return half4(half3(clamp(col, 0.f, 128.f)), Raster::features() & gatheredHaloFeature && !isCoat ? 0.h : 1.h);
}

using LightingFragment = decltype(lightingFragment<PlainRaster>);
template [[host_name("lightingFragment")]] fragment LightingFragment lightingFragment<PlainRaster>;
template [[host_name("occludedLightingFragment")]] fragment LightingFragment lightingFragment<OccludedRaster>;
template [[host_name("specializedLightingFragment")]] fragment LightingFragment lightingFragment<SpecializedRaster>;
