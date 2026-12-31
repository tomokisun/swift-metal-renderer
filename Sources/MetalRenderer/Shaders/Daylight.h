constant float brightestReflection = 8192.f;

inline half square(half x) {
    return x * x;
}

inline half pow5(half x) {
    return square(square(x)) * x;
}

inline half3 solarResponse(float3 n, float3 eye, half3 color, half metal, half rough, float3 l, half specular) {
    float3 h = normalize(eye + l);
    half facing = half(dot(n, l)), nl = saturate(facing), nv = max(0.001h, half(dot(n, eye)));
    float alpha2 = max(0.000016f, square(square(float(rough)))), nh = saturate(dot(n, h));
    float narrowness = square(nh) * (alpha2 - 1.f) + 1.f;
    half width2 = half(alpha2), rest = 1.h - width2;
    half masks = nl * sqrt(square(nv) * rest + width2) + nv * sqrt(square(nl) * rest + width2);
    float lobe = alpha2 * 0.5f / (square(narrowness) * max(0.001f, float(masks)));
    half solid = saturate(metal);
    half3 f0 = mix(half3(0.04h * specular), color, solid);
    half3 fresnel = specular + solid > 0.h ? f0 + (1.h - f0) * pow5(1.h - half(saturate(dot(eye, h)))) : half3(0.h);
    half3 spec = half3(min(float3(32.f * pi), lobe * float3(fresnel)));
    half3 diffuse = (1.h - solid) * color;
    if (metal < -1.h) {
        half3 wrap = half3(0.26h, 0.105h, 0.055h);
        half3 factor = max(0.h, facing + wrap) / ((1.h + wrap) * (1.h + wrap));
        return diffuse * (1.h - fresnel) * mix(half3(nl), factor, 0.75h) + spec * nl;
    }
    half back = metal < 0.h ? -metal * (0.46h + 0.74h * pow5(half(saturate(-dot(l, eye))))) : 0.h;
    return (diffuse * (1.h - fresnel) + spec) * nl + diffuse * back;
}

inline half3 surroundingLight(half3 direction, constant Frame& f, constant float4* sh) {
    half2 turn = half2(f.environment.xy);
    half3 n = half3(direction.x * turn.y - direction.z * turn.x, direction.y,
                    direction.x * turn.x + direction.z * turn.y);
    float gain = f.environment.z;
    half3 sum = half3((sh[0].rgb * 0.2820947918f - sh[6].rgb * 0.315391565f) * gain);
    sum += half3(sh[1].rgb * (0.488602512f * gain)) * n.x;
    sum += half3(sh[2].rgb * (0.488602512f * gain)) * n.y;
    sum += half3(sh[3].rgb * (0.488602512f * gain)) * n.z;
    sum += half3(sh[4].rgb * (1.09254843f * gain)) * (n.x * n.y);
    sum += half3(sh[5].rgb * (1.09254843f * gain)) * (n.y * n.z);
    sum += half3(sh[7].rgb * (1.09254843f * gain)) * (n.x * n.z);
    sum += half3(sh[6].rgb * (0.946174695f * gain)) * (n.z * n.z);
    sum += half3(sh[8].rgb * (0.546274215f * gain)) * (n.x * n.x - n.y * n.y);
    return max(sum, 0.h);
}

inline half3 surroundingReflection(half3 r, half rough, constant Frame& f, texture2d<half> map,
                                   constant float4* sh) {
    half3 even = surroundingLight(r, f, sh);
    if (rough >= 1.h) return even;
    float widthInTexels = square(float(rough)) * float(map.get_width()) / (2.f * pi);
    float3 seen =
        float3(map.sample(panoramaSampler, panoramaUV(float3(r), f), level(log2(max(1.f, widthInTexels)))).rgb);
    return mix(half3(min(seen * f.environment.z, brightestReflection)), even, smoothstep(0.6h, 1.h, rough));
}

inline half3 glossyReflectance(half3 f0, half rough, half nv) {
    half4 r = rough * half4(-1.h, -0.0275h, -0.572h, 0.022h) + half4(1.h, 0.0425h, 1.04h, -0.04h);
    half grazing = min(r.x * r.x, exp2(-9.28h * nv)) * r.x + r.y;
    return f0 * (r.z - 1.04h * grazing) + max(0.h, r.w + 1.04h * grazing);
}

inline half sunShare(float3 p, float3 normal, constant Frame& f, depth2d<float> map, constant StillShadow* stills,
                     array<depth2d<float>, 2> stillMaps, bool isFurred) {
    uint features = rasterFeatures;
    float shadow = isFurred ? furVisibility(p, normal, f, map) : visibility(p, normal, f, map, features);
    if (features & stillShadowsFeature) {
        float share = beyondTheMap(p, f);
        for (int i = 0; i < 2 && share > 0.f; ++i) {
            StillLight light = stillLight(p, normal, f, stills[i], stillMaps[i]);
            shadow += share * light.coverage * (light.visibility - 1.f);
            share *= 1.f - light.coverage;
        }
    }
    return half(shadow);
}

fragment half4 daylightFragment(Screen in [[stage_in]], constant Frame& f [[buffer(0)]],
                                constant float4* sh [[buffer(3)]], constant OccluderRecord* bodies [[buffer(5)]],
                                constant float4* capsules [[buffer(6)]], constant uint& bodyCount [[buffer(7)]],
                                constant StillShadow* stills [[buffer(10)]],
                                const device TransmissionRecord* transmissions [[buffer(13)]],
                                constant Fur* furs [[buffer(17)]], constant OccluderTiles& tiles [[buffer(18)]],
                                texture2d<half> albedo [[texture(0)]], texture2d<half> normals [[texture(1)]],
                                depth2d<float> depth [[texture(2)]], depth2d<float> shadowMap [[texture(3)]],
                                texture2d<half> surroundings [[texture(6)]], texture2d<half> effects [[texture(8)]],
                                array<depth2d<float>, 2> stillMaps [[texture(10)]],
                                texture2d<float> coarseOpenness [[texture(21)]]) {
    uint features = rasterFeatures;
    uint2 place = uint2(in.position.xy);
    float3 v = viewRay(in.uv, f);
    float reach2 = dot(v, v), inverse = rsqrt(reach2);
    float3 ray = v * inverse, l = f.sun.xyz;
    float raw = depth.read(place);
    half daylight = half(smoothstep(-0.22f, 0.08f, l.y)), whole = features & gatheredHaloFeature ? 0.h : 1.h;
    if (raw == 0.f) return half4(half3(clamp(environmentRadiance(ray, f, surroundings, 0.f), 0.f, 128.f)), whole);
    float z = viewDepth(raw, f);
    float3 relative = v * z, p = f.camera.xyz + relative;
    half4 a = albedo.read(place), fx = effects.read(place), surface = normals.read(place);
    Transmission thin = {float3(1.f), 0.f, false};
    if ((features & transmissionFeature) && a.w == transmissionRecordTag) {
        TransmissionRecord record = transmissions[decodeTransmissionIndex(float3(fx.rgb))];
        bool backOnly = record.transmission.w > 0.f;
        thin = {record.transmission.rgb, backOnly ? record.transmission.w : -float(fx.w), backOnly};
        a.w = 0.h;
        fx = half4(record.optics);
    }
    float span = max(1.e-6f, length(float3(surface.xyz)));
    float3 n = float3(surface.xyz) / span;
    if (features & filteredReflectionsFeature) n = facingViewer(n, ray);
    half materialAO = half(saturate(2.f * span - 1.f));
    float turned = dot(n, l);
    bool isFurred = (features & furFeature) && isFur(float(a.w));
    float3 shadowNormal = thin.backOnly && turned < 0.f ? -n : n;
    half shadow = 1.h;
    if (turned > 0.f || a.w < 0.h || thin.amount > 0.f)
        shadow = sunShare(p, shadowNormal, f, shadowMap, stills, stillMaps, isFurred);
    float open = (features & coarseOcclusionFeature) && !isFurred
                     ? coarseOcclusion(in.uv, z, f, coarseOpenness, features)
                     : ambientOcclusion(in.uv, relative, n, z, f, depth, features);
    half ao = materialAO * half(open);
    if (features & occludersFeature) {
        SurroundingBodies near = features & tiledOccludersFeature
                                     ? SurroundingBodies::among(tiles.around(in.position.xy))
                                     : SurroundingBodies::every(bodyCount);
        ao = min(ao, materialAO * half(openness(p, n, f, sh, bodies, capsules, near, features)));
    }
    FurSurface fur = {};
    float furred = 0.f;
    if (isFurred) {
        furred = furCoverage(float(a.w));
        fur = furSurface(furs[furIndex(float(a.w))], n, -ray, float3(a.xyz), float(surface.w), float4(fx),
                         float(materialAO));
        a.w = 0.h;
        fx = half4(0.h, 0.h, 0.h, 1.h);
    }
    half3 sunlight = half3(sunlightAtSurface(f)), side = half3(n), color = a.xyz;
    half solid = saturate(a.w), rough = surface.w, nv = saturate(half(-dot(n, ray)));
    half3 f0 = mix(half3(0.04h * fx.w), color, solid), diffuse = (1.h - solid) * color;
    half3 around = surroundingLight(side, f, sh);
    if (thin.backOnly) around += surroundingLight(-side, f, sh) * half3(thin.tint * thin.amount);
    half3 mirrored = half3(reflect(ray, n));
    half3 reflected =
        glossyReflectance(f0, rough, nv) * surroundingReflection(mirrored, rough, f, surroundings, sh);
    half3 col = (diffuse * around + reflected) * (ao * daylight) + fx.rgb;
    if (shadow > 0.h) col += solarResponse(n, -ray, color, a.w, rough, l, fx.w) * sunlight * shadow;
    if (isFurred) {
        float3 direct = furResponse(fur, l) * float(shadow) * sunlightAtSurface(f);
        float3 ambient = furAmbient(fur, {}, 0.f, float(ao), f, surroundings, sh);
        col = half3(mix(float3(col), direct + ambient * float(daylight), furred));
    }
    if ((features & transmissionFeature) && thin.receives(n, l))
        col += half3(thin.light(float3(color), -ray, l)) * shadow * sunlight;
    float dist = z * reach2 * inverse, haze = 1.f - exp(-dist * f.atmosphere.x);
    col = mix(col, half3(airlight(ray, haze, f)), half(haze));
    return half4(clamp(col, 0.h, 128.h), isFurred ? 1.h : whole);
}
