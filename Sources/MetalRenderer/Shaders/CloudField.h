// Horizontal coordinates are periodic. The vertical coordinate spans one layer.
constexpr sampler inLayer(coord::normalized, s_address::repeat, t_address::clamp_to_edge, r_address::repeat,
                          filter::linear, mip_filter::linear);
struct Puff {
    float4 center, inverseRadii;
};

inline float3 fieldUV(float3 p, float span) {
    return float3(p.x / span + 0.5f, p.y, p.z / span + 0.5f);
}
inline float3 layerPosition(float3 uv, float span) {
    return float3((uv.x - 0.5f) * span, uv.y, (uv.z - 0.5f) * span);
}
inline float3 wrapLayer(float3 p, float period) {
    p.xz -= period * round(p.xz / period);
    return p;
}

// Advect a periodic density volume through a smoothly varying horizontal
// flow. Sample the shadow field in the same coordinates as the camera rays.
inline float3 weatherPosition(float3 p, constant Frame& f) {
    if (f.volume.y > 0.f) return p;
    float2 wind = sin(p.zx * float2(0.371f, -0.283f) + p.xz * float2(0.087f, 0.139f));
    p.xz += wind * float2(0.86f, 0.74f);
    return p;
}
inline float4 billow(texture3d<half> noise, float3 p) {
    return float4(noise.sample(linearRepeat, p, level(0.f)));
}
inline float smoothUnion(float a, float b, float k) {
    float h = max(0.f, k - abs(a - b)) / k;
    return max(a, b) + 0.25f * k * h * h;
}
inline float fineErosion(float3 uv, texture3d<half> noise) {
    float4 detail = billow(noise, uv * float3(19.f, 2.45f, 19.f));
    float4 grains = billow(noise, uv * float3(49.f, 6.7f, 49.f) + detail.rgb * 0.09f);
    float4 edge = billow(noise, uv * float3(123.f, 14.7f, 123.f) + grains.gbr * 0.095f);
    return (detail.g - 0.455f) * 0.081f + (detail.w - 0.49f) * 0.042f + (grains.g - 0.495f) * 0.054f +
           (edge.w - 0.49f) * 0.018f + (edge.g - 0.44f) * 0.023f;
}

kernel void buildCloudShape(constant Frame& f [[buffer(0)]], const device Puff* puffs [[buffer(1)]],
                            texture3d<half> noise [[texture(0)]],
                            texture3d<half, access::write> shape [[texture(1)]],
                            uint3 id [[thread_position_in_grid]]) {
    float3 uv = (float3(id) + 0.5f) / float3(shape.get_width(), shape.get_height(), shape.get_depth());
    float span = f.volume.x;
    float3 p = layerPosition(uv, span);
    float4 broad = billow(noise, uv * float3(1.f, 0.37f, 1.f));
    float field = f.volume.y > 0.f ? 1.f : 2.f;
    float4 coarse = billow(noise, uv * float3(2.f * field, 0.6f, 2.f * field) + broad.gbr * 0.074f);
    float4 small = billow(noise, uv * float3(5.f * field, 1.36f, 5.f * field) + coarse.rgb * 0.045f);
    float boundary = -1.f;
    if (f.volume.y > 0.f) {
        // Inversion layer with a broken, undulating top.
        float envelope = 0.45f + (f.clouds.z - 0.5f) * 0.18f + 0.35f * (broad.r - 0.5f) + 0.19f * (broad.g - 0.45f);
        float lift = 0.12f * (coarse.g - 0.43f) + 0.078f * (coarse.r - 0.48f) + 0.065f * (small.g - 0.45f);
        float holes = smoothstep(0.32f, 0.82f, 1.f - broad.r * 0.56f - f.clouds.z * 0.68f);
        boundary = (envelope + lift - holes - uv.y) * 0.42f;
    } else {
        p += (broad.rgb - float3(0.5f, 0.46f, 0.5f)) * float3(0.39f, 0.11f, 0.39f);
        p += (coarse.rgb - float3(0.5f, 0.45f, 0.5f)) * float3(0.23f, 0.105f, 0.23f);
        for (uint g = 0; g < 36; ++g) {
            Puff group = puffs[g * 32];
            float3 rel = wrapLayer(p - float3(group.center.x, 0, group.center.z), span);
            float bound = length(rel.xz) - group.center.w;
            if (bound > 0.12f) {
                boundary = max(boundary, -bound - 0.06f);
                continue;
            }
            float d = -4.f;
            for (uint i = 1; i < 32; ++i) {
                Puff cell = puffs[g * 32 + i];
                float3 local = (rel - cell.center.xyz) * cell.inverseRadii.xyz;
                float sdf = (1.f - length(local)) * cell.center.w;
                d = smoothUnion(d, sdf, 0.017f);
            }
            boundary = max(boundary, d);
        }
        float turbulence = 0.128f * (coarse.g - 0.46f) + 0.113f * (small.g - 0.448f) + 0.061f * (small.a - 0.46f);
        boundary += turbulence * smoothstep(-0.083f, -0.033f, boundary);
        boundary += (f.clouds.z - 0.5f) * 0.074f;
    }
    boundary = min(boundary, min(uv.y - 0.039f + 0.12f * (small.g - 0.43f), 0.977f - uv.y));
    shape.write(half4(half(clamp(boundary, -0.38f, 0.35f))), id);
}

inline float boundaryAt(float3 p, float span, texture3d<half> shape) {
    return float(shape.sample(inLayer, fieldUV(p, span), level(0.f)).r);
}

inline float boundaryDensity(float3 p, float d, float2 layout, texture3d<half> noise) {
    if (d <= -0.055f) return 0.f;
    if (d >= 0.083f) return 1.f;
    float3 uv = fieldUV(p, layout.x);
    float detail;
    if (layout.y > 0.f) {
        // Shallow stratiform mixing has a smaller vertical range than convection.
        float4 wisps = billow(noise, uv * float3(12.f, 2.45f, 12.f));
        float4 fine = billow(noise, uv * float3(35.f, 6.7f, 35.f) + wisps.rgb * 0.07f);
        detail = (wisps.g - 0.46f) * 0.038f + (fine.g - 0.49f) * 0.019f + (fine.w - 0.49f) * 0.011f;
    } else {
        detail = fineErosion(uv, noise);
    }
    return smoothstep(-0.007f, 0.024f, d + detail * smoothstep(-0.055f, -0.028f, d));
}

inline float densityAt(float3 p, float2 layout, texture3d<half> shape, texture3d<half> noise) {
    if (p.y <= 0.f || p.y >= 1.f) return 0.f;
    return boundaryDensity(p, boundaryAt(p, layout.x, shape), layout, noise);
}

// Cache sun transmittance, optical depth, local density and upward visibility.
// Mip levels then give progressively broader neighborhoods for the predictor.
kernel void lightCloudShape(constant Frame& f [[buffer(0)]], texture3d<half> noise [[texture(0)]],
                            texture3d<half, access::write> probes [[texture(1)]],
                            texture3d<half> shape [[texture(2)]], uint3 id [[thread_position_in_grid]]) {
    float3 uv = (float3(id) + 0.5f) / float3(probes.get_width(), probes.get_height(), probes.get_depth());
    float3 p = layerPosition(uv, f.volume.x);
    float3 sun = f.sun.xyz;
    float extinction = f.volume.w;
    float rate = 0.011f;
    float depth = 0.f;
    float limit = min(9.f, (1.f - p.y) / max(0.0001f, sun.y));
    float t = 0.f;
    for (int i = 0; i < 88 && t < limit && depth < 15.f; ++i) {
        float ds = min(rate, limit - t);
        float3 q = p + (t + 0.5f * ds) * sun;
        float sd = boundaryAt(q, f.volume.x, shape);
        depth += smoothstep(-0.013f, 0.033f, sd) * ds * extinction;
        t += ds;
        rate = clamp(max(-sd * 0.45f, rate * 1.037f), 0.011f, 0.22f);
        if (sd > -0.026f) rate = 0.019f;
    }
    float upward = 0.f;
    for (int j = 0; j < 16 && upward < 9.f; ++j) {
        float3 q = p + float3(0, (float(j) + 0.5f) * 0.046f, 0);
        if (q.y >= 1.f) break;
        upward += smoothstep(-0.014f, 0.03f, boundaryAt(q, f.volume.x, shape)) * extinction * 0.046f;
    }
    float d = densityAt(p, f.volume.xy, shape, noise);
    probes.write(half4(half(exp(-depth)), half(min(16.f, depth)), half(d), half(exp(-upward))), id);
}

inline float cloudPhase(float mu, float g) {
    return (1.f - g * g) / pow(max(0.0001f, 1.f + g * g - 2.f * g * mu), 1.5f);
}
inline float dropletPhase(float mu) {
    return 0.88f * cloudPhase(mu, 0.76f) + 0.12f * cloudPhase(mu, -0.22f);
}

struct CloudFeatures {
    float4 a, b, c, d;
};

inline float4 probeAt(float3 p, float span, texture3d<half> probes, float lod) {
    if (p.y >= 1.f) return float4(1.f, 0.f, 0.f, 1.f);
    return float4(probes.sample(inLayer, fieldUV(p, span), level(lod)));
}

inline CloudFeatures featuresAt(float3 p, float3 dir, float density, float sd, constant Frame& f,
                                texture3d<half> probes) {
    float span = f.volume.x;
    float4 local = probeAt(p, span, probes, 0.f);
    float4 medium = probeAt(p, span, probes, 1.4f);
    float4 wide = probeAt(p, span, probes, 3.2f);
    float4 ahead = probeAt(p + dir * 0.11f, span, probes, 1.5f);
    float mu = dot(dir, f.sun.xyz);
    return {float4(density, clamp(sd * 6.f, -0.25f, 1.f), p.y, mu),
            float4(f.sun.y, dir.y, saturate(f.volume.w / 125.f), pow(saturate(mu), 8.f)),
            float4(local.x, local.y / 16.f, local.w, medium.x), float4(medium.z, wide.x, wide.z, ahead.x)};
}

// 16 features -> 16 -> 16 -> two square-root radiances. Row-major input groups
// align to half4 so the same exported model runs in compute and fragment stages.
inline float2 evaluateCloudNetwork(CloudFeatures features, constant half4* weights) {
    half4 x[4] = {half4(features.a), half4(features.b), half4(features.c), half4(features.d)};
    half4 y[4];
#pragma clang loop unroll(full)
    for (int l = 0; l < 2; ++l) {
        const int base = 68 * l;
#pragma clang loop unroll(full)
        for (int output = 0; output < 4; ++output) {
            half4 sum = weights[base + 64 + output];
#pragma clang loop unroll(full)
            for (int k = 0; k < 4; ++k) {
                int i = base + 16 * k + output;
                sum += x[k].x * weights[i] + x[k].y * weights[i + 4] + x[k].z * weights[i + 8] +
                       x[k].w * weights[i + 12];
            }
            y[output] = max(sum, 0.025h * sum);
        }
        for (int k = 0; k < 4; ++k)
            x[k] = y[k];
    }
    float2 result = float2(weights[144].xy);
    for (int k = 0; k < 4; ++k) {
        result += float2(dot(x[k], weights[136 + k]), dot(x[k], weights[140 + k]));
    }
    result = clamp(result, 0.f, float2(6.f, 1.f));
    return result * result;
}
