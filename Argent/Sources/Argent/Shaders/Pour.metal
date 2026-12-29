// Backtrace a free pour. Each infinitesimal incoming disk replaces an equal
// area of the surface and advects the existing mixture radially outwards.
// The final draw-through shears the surface along the pitcher trajectory.
kernel void pourCoffee(texture2d<half, access::write> foam [[texture(0)]], const device float4* flow [[buffer(0)]],
                       constant uint& count [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    float2 q = (float2(gid) + 0.5f) * (2.f / float(foam.get_width())) - 1.f;
    float2 axis = float2(0.934f, 0.357f);
    q = float2(dot(axis, q), dot(q, float2(-axis.y, axis.x)));
    float radial = length(q);
    float2 p = q;
    float2 wander = float2(fbm(q * 3.31f), fbm(q * 3.87f + 1.91f)) - 0.51f;
    float2 detail = float2(fbm(q * 13.5f), fbm(q * 14.8f + 2.7f)) - 0.5f;
    p += 0.095f * wander + 0.027f * detail;
    p.x += 0.075f * sin(p.y * 2.7f + 1.f) * p.y + 0.036f * p.y;
    float drawn = p.x - 0.028f * p.y;
    float2 end = p;
    p.y += 0.29f * exp(-pow2(drawn / (0.15f + 0.058f * p.y))) * (1.f - 0.52f * abs(p.y));
    float milk = 0.f;
    float marbling = 0.f;
    if (radial < 0.98f) {
        for (uint k = 0; k < count; k++) {
            float4 drop = flow[k];
            float2 delta = p - drop.xy;
            float d2 = dot(delta, delta);
            if (d2 < drop.z) {
                milk = drop.w;
                marbling = float(k) / float(count);
                break;
            }
            p -= delta * (1.f - sqrt(max(0.f, 1.f - drop.z / max(d2, 1.e-9f))));
        }
        float pullWidth = 0.016f * smoothstep(-0.796f, 0.18f, end.y) + 0.004f;
        float threadMilk = (1.f - smoothstep(0.42f, 1.23f, abs(drawn) / pullWidth)) *
                           smoothstep(-0.804f, -0.71f, end.y) * (1.f - smoothstep(0.24f, 0.346f, end.y));
        milk = max(milk, threadMilk * 0.92f);
    }
    foam.write(half4(half(milk), half(marbling), 0, 0), gid);
}
