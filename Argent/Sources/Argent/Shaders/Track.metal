// Display-only history. The raw estimate is kept separately and never blends
// between views. A record describes a visible surface, not a screen-space trail.
struct HistoryPixel {
    float4 valueCount;
    half4 normalDepth;
    half4 tintMoment;
};

inline float3 pinholeDirection(float2 xy, constant Exposure& f) {
    float2 q = ((xy + 0.5f) * 2.f / float2(f.size.xy) - 1.f) * float2(1, -1);
    float2 gate = q * (1.f + f.start.u.w * dot(q, q));
    return unitVector(f.start.axis.xyz + f.start.u.xyz * gate.x + f.start.v.xyz * gate.y);
}

inline float2 priorPixel(float3 delta, constant LensState& camera, float2 size) {
    float z = dot(delta, camera.axis.xyz);
    if (z <= 0.00001f) return float2(-1);
    float2 p = float2(dot(delta, camera.u.xyz), -dot(delta, camera.v.xyz)) /
               (z * float2(dot(camera.u.xyz, camera.u.xyz), dot(camera.v.xyz, camera.v.xyz)));
    // Invert radial distortion with fixed point iterations in normalized gate space.
    float2 q = p;
    for (int k = 0; k < 3; k++)
        q = p / max(0.25f, 1.f + camera.u.w * dot(q, q));
    return (q + 1.f) * (0.5f * size) - 0.5f;
}

inline HistoryPixel combineHistory(constant Exposure& f, constant LensState& old, Estimate sample,
                                   const device HistoryPixel* past, float2 xy) {
    float3 rgb = sample.mean.xyz;
    float depth = float(sample.normal.w);
    float3 tint = float3(sample.albedo.rgb);
    float rough = float(sample.albedo.a);
    float3 normal = float3(sample.normal.xyz);
    float effective = 0.f, second = 0.f;
    float3 accumulated = 0.f;
    if (depth > 0.f && depth < 65504.f && old.eye.w > 0.f && dot(old.axis.xyz, f.start.axis.xyz) > 0.88f) {
        float3 current = pinholeDirection(xy, f);
        float3 delta = f.start.eye.xyz + depth * current - old.eye.xyz;
        float2 size = float2(f.size.xy);
        float2 point = priorPixel(delta, old, size);
        if (dot(delta, old.axis.xyz) > 0.f && all(point >= -0.5f) && all(point < size - 0.5f)) {
            float dist = length(delta);
            float along = abs(dot(current, normal));
            float footprint = 2.f * dist * length(old.u.xyz) / size.x;
            float depthLimit = 0.28f + 0.00092f * dist + 1.84f * footprint / max(0.26f, along);
            float speed = distance(point, xy);
            float2 sub = fract(point);
            float cover = 0.f;
            float4 result = 0.f;
            int2 origin = int2(floor(point));
            for (int j = 0; j <= 1; ++j)
                for (int i = 0; i <= 1; ++i) {
                    int2 p = origin + int2(i, j);
                    if (any(p < 0) || any(uint2(p) >= f.size.xy)) continue;
                    HistoryPixel h = past[p.x + p.y * f.size.x];
                    float2 w = 1.f - abs(float2(i, j) - sub);
                    float zdiff = abs(float(h.normalDepth.w) - dist);
                    float agreement = dot(normal, float3(h.normalDepth.xyz));
                    float3 a = float3(h.tintMoment.xyz);
                    float3 d = tint - a;
                    float visible = 1.f - smoothstep(0.55f, 1.75f, zdiff / depthLimit);
                    float same =
                        smoothstep(-0.1f, 0.82f, agreement) * (1.f - 0.36f * smoothstep(0.005f, 0.103f, dot(d, d)));
                    float weight = w.x * w.y * visible * same;
                    // Reapply the fine diffuse pattern at the actual hit instead
                    // of letting repeated reprojections blur the surface texture.
                    float3 compensation =
                        mix(float3(1), clamp((tint + 0.029f) / (a + 0.029f), 0.66f, 1.52f),
                            smoothstep(0.18f, 0.48f, rough) * (1.f - smoothstep(0.0f, 0.017f, dot(d, d))));
                    result += weight * float4(h.valueCount.rgb * compensation, h.valueCount.w);
                    second += weight * float(h.tintMoment.w);
                    cover += weight;
                }
            if (cover > 0.035f) {
                result /= cover;
                second /= cover;
                float matte = smoothstep(0.12f, 0.53f, rough);
                float persistence = mix(2.6f, 5.3f, matte);
                float cap = persistence / (1.f + 0.023f * speed);
                float recent = intensity(rgb), prior = intensity(result.rgb);
                float fading = smoothstep(recent * 3.f + 0.045f, recent * 9.f + 0.22f, prior);
                effective = min(result.w, cap) * smoothstep(0.01f, 0.32f, cover);
                effective *= 1.f - fading * (1.f - matte) * 0.25f;
                accumulated = result.rgb;
            }
        }
    }
    float next = 1.f + effective;
    float3 mean = (accumulated * effective + rgb) / next;
    float moment = (second * effective + pow2(intensity(rgb))) / next;
    return {float4(mean, next), sample.normal, half4(half3(tint), half(min(65000.f, moment)))};
}

kernel void stabilizeView(constant Exposure& f [[buffer(0)]], const device Estimate* records [[buffer(1)]],
                          const device HistoryPixel* past [[buffer(2)]],
                          device HistoryPixel* destination [[buffer(3)]],
                          constant LensState& previous [[buffer(4)]],
                          texture2d<half, access::write> output [[texture(0)]],
                          uint2 p [[thread_position_in_grid]]) {
    uint index = p.x + f.size.x * p.y;
    HistoryPixel h;
    if (f.schedule.z == 1u) {
        h = combineHistory(f, previous, records[index], past, float2(p));
        destination[index] = h;
    } else
        h = past[index];
    float l = intensity(h.valueCount.rgb);
    float variance = max(0.f, float(h.tintMoment.w) - l * l);
    float count = h.valueCount.w;
    float residual = (1.f / (1.f + count)) * 0.002f;
    float estimate = count > 1.15f ? variance / max(1.f, count - 1.f) + residual : 0.03f + l * l;
    output.write(half4(half3(clamp(h.valueCount.rgb, 0.f, 65000.f)), half(min(65000.f, estimate))), p);
}
