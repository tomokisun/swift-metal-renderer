struct Fur {
    float2 roughness, slopes;
    float pigment, whiteShare;
    float2 reach;
};

struct FurLobe {
    float2 width;
    float slope;
};

struct FurSurface {
    float3x3 frame;
    float3 view;
    float3 diffuse, dye;
    float wrap, whiteShare, open, fresnel;
    FurLobe root, tip;
};

inline bool isFur(float tag) {
    return tag <= furTag;
}

inline uint furIndex(float tag) {
    return uint(furTag - tag);
}

inline float furCoverage(float tag) {
    return 2.f * fract(-tag);
}

inline FurLobe furLobe(float roughness, float slope, float order, float spread) {
    float a = saturate(roughness);
    float2 variance = square(a) * float2(1.f, square(a));
    variance = mix(variance, variance.yx, 0.5f * (1.f - square(square(order))));
    variance += spread + 0.5f * square(slope) * (1.f - square(order));
    return {sqrt(clamp(variance, float2(1.e-5f), float2(1.f))), order * slope};
}

inline FurSurface furSurface(constant Fur& fur, float3 n, float3 eye, float3 color, float roughness, float4 fibers,
                             float occlusion) {
    float order = saturate(length(fibers.xyz));
    float3 along = fibers.xyz - dot(n, fibers.xyz) * n;
    if (dot(along, along) < 1.e-10f) along = cross(n, abs(n.y) > 0.9f ? float3(1, 0, 0) : float3(0, 1, 0));
    along = normalize(along);
    FurSurface s;
    s.frame = float3x3(along, cross(n, along), n);
    s.view = eye * s.frame;
    s.view.z = max(1.e-4f, s.view.z);
    s.view = normalize(s.view);
    float grazing = max(0.45f * (1.f - square(roughness)), 0.04f);
    s.fresnel = 0.04f + (grazing - 0.04f) * pow5(1.f - s.view.z);
    color = saturate(color);
    s.diffuse = color * (1.f - s.fresnel);
    s.dye = pow(clamp(color / max(1.e-5f, max3(color.x, color.y, color.z)), 1.e-5f, 1.f), float3(fur.pigment));
    s.wrap = 0.5f * dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    s.whiteShare = fur.whiteShare;
    s.open = smoothstep(0.3f, 0.98f, occlusion);
    s.root = furLobe(roughness * fur.roughness.x, fur.slopes.x, order, fibers.w);
    s.tip = furLobe(roughness * fur.roughness.y, fur.slopes.y, order, fibers.w);
    return s;
}

inline float projectedArea(FurLobe lobe, float3 w) {
    float center = w.z + w.x * lobe.slope;
    return max(w.z, 0.5f * (center + length(float3(w.xy * lobe.width, center))));
}

inline float masking(FurLobe lobe, float3 v, float3 l) {
    return 1.f / max(1.e-10f, projectedArea(lobe, v) * l.z + projectedArea(lobe, l) * v.z - v.z * l.z);
}

inline float2 stretchedHalf(FurLobe lobe, float3 h) {
    return (h.xy - float2(lobe.slope * h.z, 0.f)) / lobe.width;
}

inline float lobeResponse(FurLobe lobe, float3 h, float3 v, float3 l) {
    float2 q = stretchedHalf(lobe, h);
    float density = 1.f / (lobe.width.x * lobe.width.y * square(dot(q, q) + square(h.z)));
    return 0.25f * l.z * density * masking(lobe, v, l);
}

inline float3 furResponse(FurSurface s, float3 light) {
    float3 l = light * s.frame;
    float3 scattered = s.diffuse * max(0.f, l.z + s.wrap) / square(1.f + s.wrap);
    if (l.z <= 0.f) return scattered;
    float3 h = normalize(l + s.view);
    float3 root = lobeResponse(s.root, h, s.view, l) * s.dye;
    float tip = lobeResponse(s.tip, h, s.view, l);
    return scattered + s.fresnel * s.open * mix(root, float3(tip), s.whiteShare);
}

inline float3 bouncedOcclusion(float open, float3 color) {
    float3 a = 2.0404f * color - 0.3324f, b = 0.6417f - 4.7951f * color, c = 2.7552f * color + 0.6903f;
    return max(float3(open), ((open * a + b) * open + c) * open);
}

inline float3 reflectedLobe(FurSurface s, FurLobe lobe, constant Frame& f, texture2d<half> around, float3 even,
                            float scale) {
    constexpr uint count = 16;
    float3 stretched = float3(s.view.xy * lobe.width, s.view.z + lobe.slope * s.view.x);
    float area = 0.5f * (stretched.z + length(stretched));
    float3 pole = normalize(stretched), sum = 0.f;
    float pixels = float(around.get_width() * around.get_height()), row = 1.f / float(around.get_height());
    for (uint i = 0; i < count; ++i) {
        float turn = float(i) * 2.39996323f, z = 1.f - (float(i) + 0.5f) / float(count) * (1.f + pole.z);
        float3 m = pole + float3(sqrt(saturate(1.f - z * z)) * float2(cos(turn), sin(turn)), z);
        float3 h = normalize(float3(lobe.width * m.xy + float2(lobe.slope * m.z, 0.f), m.z));
        float3 l = reflect(-s.view, h);
        if (l.z <= 0.f) continue;
        float3 radiance = even;
        if (f.environment.w > 1.5f) {
            float2 q = stretchedHalf(lobe, h);
            float solid = 4.f * pi * area * lobe.width.x * lobe.width.y * square(dot(q, q) + square(h.z)) / float(count);
            float3 direction = s.frame * l;
            float texel = 2.f * square(pi) * max(length(direction.xz), row) / pixels;
            radiance = environmentRadiance(direction, f, around, 0.5f * log2(max(1.f, solid / texel))) * scale;
        }
        sum += l.z * masking(lobe, s.view, l) * area * radiance;
    }
    return sum / float(count);
}

inline LocalLight openLight(float3 n, float3 r, constant Frame& f, texture2d<half> around, constant float4* sh) {
    if (f.environment.w > 1.5f) {
        float3 light = diffuseEnvironment(n, f, sh);
        return {light, light};
    }
    if (f.environment.w > 0.f) return {f.environment.rgb, f.environment.rgb};
    float3 sky = broadSky(f, around), ground = groundLight(f);
    return {mix(ground, sky, saturate(0.49f * n.y + 0.51f)), mix(ground, sky, saturate(0.49f * r.y + 0.51f))};
}

inline float3 furAmbient(FurSurface s, LocalLight local, float share, float occlusion, constant Frame& f,
                         texture2d<half> around, constant float4* sh) {
    float3 n = s.frame[2], r = reflect(-(s.frame * s.view), n);
    LocalLight open = openLight(n, r, f, around, sh);
    float3 even = mix(open.reflected, local.reflected, share);
    float scale = 1.f;
    if (share > 0.f && f.environment.w > 1.5f)
        scale = mix(1.f, reflectionScale(local.reflected, diffuseEnvironment(r, f, sh)), share);
    float3 root = reflectedLobe(s, s.root, f, around, even, scale) * s.dye;
    float3 tip = 0.5f * reflectedLobe(s, s.tip, f, around, even, scale);
    float3 diffuse = s.diffuse * mix(open.diffuse, local.diffuse, share) * bouncedOcclusion(occlusion, s.diffuse);
    return diffuse + s.fresnel * s.open * mix(root, tip, s.whiteShare);
}

inline float furVisibility(float3 p, float3 n, constant Frame& f, depth2d<float> shadow) {
    float size = float(shadow.get_width()), span = 2.f * f.atmosphere.z / size;
    float facing = saturate(dot(n, f.sun.xyz));
    float3 clip = (f.shadowMatrix * float4(p + n * (span * (0.6f - 0.45f * facing)), 1.f)).xyz;
    float fade = 1.f - smoothstep(0.92f, 1.f, max(abs(clip.x), abs(clip.y)));
    if (fade <= 0.f || clip.z <= 0.f || clip.z >= 1.f) return 1.f;
    float2 center = (float2(0.5f, -0.5f) * clip.xy + 0.5f) * size, middle = floor(center) + 0.5f;
    float2 slope = (f.shadowMatrix * float4(n, 0.f)).xy * float2(0.25f, -0.25f) * span / max(0.25f, facing);
    float lit = 0.f, total = 0.f;
    for (int y = -2; y <= 2; ++y) {
        for (int x = -2; x <= 2; ++x) {
            float2 tap = middle + float2(x, y), offset = tap - center;
            float weight = square(saturate(1.f - dot(offset, offset) / 6.25f));
            float behind = (clip.z - shadow.sample(pointEdge, tap / size) + dot(offset, slope)) * size;
            lit += weight * (1.f - smoothstep(-0.16f, 0.42f, behind));
            total += weight;
        }
    }
    return mix(1.f, lit / total, fade);
}

template <typename Raster> inline float distanceAlongView(float raw, constant Frame& f) {
    return Raster::features() & parallelProjectionFeature ? parallelDepth(raw, f) : viewDepth(raw, f);
}

template <typename Raster> inline float2 onFilm(float3 direction, float2 uv, constant Frame& f) {
    float2 span = float2(length(f.right.xyz), length(f.up.xyz));
    float2 plane = float2(dot(direction, f.right.xyz), -dot(direction, f.up.xyz)) / span;
    if (Raster::features() & parallelProjectionFeature) return plane;
    return plane - (uv - 0.5f) * 2.f * span * dot(direction, f.forward.xyz);
}

template <typename Raster>
inline float3 furFringe(float3 base, float2 uv, constant Frame& f, constant Fur* furs, texture2d<half> image,
                        depth2d<float> depth, texture2d<half> albedo, texture2d<half> normals,
                        texture2d<half> effects) {
    if (isFur(albedo.sample(pointEdge, uv).w)) return base;
    float2 pixel = float2(f.right.w, f.up.w);
    float behind = depth.sample(pointEdge, uv);
    bool isNearFur = false;
    for (int j = -1; j <= 1; ++j) {
        for (int i = -1; i <= 1; ++i) {
            float2 at = uv + pixel * float2(i, j) * 3.f;
            isNearFur |= isFur(albedo.sample(pointEdge, at).w) && depth.sample(pointEdge, at) > behind;
        }
    }
    if (!isNearFur) return base;
    float background = distanceAlongView<Raster>(behind, f);
    float3 lit = 0.f;
    float total = 0.f, cover = 0.f;
    for (int j = -3; j <= 3; ++j) {
        for (int i = -3; i <= 3; ++i) {
            float2 offset = float2(i, j), at = uv + pixel * offset;
            float tag = float(albedo.sample(pointEdge, at).w);
            if (!isFur(tag)) continue;
            constant Fur& fur = furs[furIndex(tag)];
            float z = distanceAlongView<Raster>(depth.sample(pointEdge, at), f);
            if (z + 0.015f >= background) continue;
            float4 surface = float4(normals.sample(pointEdge, at));
            float2 outward = onFilm<Raster>(normalize(surface.xyz), at, f);
            float slant = length(outward);
            if (slant < 1.e-5f) continue;
            outward /= slant;
            float rise = -dot(offset, outward);
            if (rise <= 0.f) continue;
            float4 fibers = float4(effects.sample(pointEdge, at));
            float rougher = surface.w - float(normals.sample(pointEdge, at - pixel * outward).w);
            float longer = 0.5f + 0.5f * rougher / max(sqrt(fibers.w + square(rougher)), 1.e-5f);
            float isParallel = Raster::features() & parallelProjectionFeature ? 1.f : 0.f;
            float pitch = 2.f * length(f.up.xyz) * pixel.y * mix(z, 1.f, isParallel);
            float height = mix(fur.reach.x, fur.reach.y, longer) * slant / pitch;
            float2 tips = offset + onFilm<Raster>(fibers.xyz, at, f) * rise;
            float aside = dot(tips, float2(-outward.y, outward.x));
            float part = saturate(1.f - abs(aside)) * saturate(1.f + height - rise) * saturate(height) *
                         furCoverage(tag);
            if (part <= 0.f) continue;
            lit += part * float3(image.sample(pointEdge, at).rgb);
            total += part;
            cover = max(cover, part);
        }
    }
    return mix(base, lit / max(total, 1.e-6f), cover);
}
