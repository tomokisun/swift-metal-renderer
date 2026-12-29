#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;
// A stage containing only the mechanical finishes needs no volume,
// microfoam, food-surface or non-local diffusion code.
constant bool traceGlassObjective [[function_constant(1)]];
constant bool mechanicalOnly [[function_constant(0)]];
constant float PI = 3.14159265358979323846f;
constant float TAU = 6.2831853071795864769f;
struct Vertex {
    float3 position, normal;
    float2 uv;
    float edge;
    uint surface;
};
struct Substance {
    float4 base, detail, optical;
    uint4 flags;
    float4 scatter;
};
struct Panel {
    float4 center, u, v, L;
    uint4 visibility;
};
struct LensState {
    float4 eye, axis, u, v;
};
struct Exposure {
    LensState start, end;
    float4 field, lens, film;
    uint4 size, path, schedule;
    float4 mist, flow, detector;
    uint4 gate; // global pixel origin, full photographic gate
    uint4 counts;
    float4 train, backStart, backEnd;
};
struct Estimate {
    float4 mean;
    half4 albedo;
    half4 normal;
};

inline float pow2(float x) {
    return x * x;
}
inline float pow5(float x) {
    float a = x * x;
    return x * a * a;
}
inline float intensity(float3 c) {
    return dot(c, float3(0.212639f, 0.715169f, 0.072192f));
}
inline float peak(float3 v) {
    return max(max(v.x, v.y), v.z);
}
inline float3 unitVector(float3 p) {
    return p * rsqrt(max(dot(p, p), 1.e-24f));
}
inline float3 ortho(float3 n) {
    return normalize(cross(fabs(n.z) < 0.75f ? float3(0, 0, 1) : float3(0, 1, 0), n));
}
inline float3x3 axes(float3 n) {
    float3 x = ortho(n);
    return float3x3(x, cross(n, x), n);
}
// Triangle intersection loses precision at a different scale from the hit
// position. Include the longest projected edge even at the world origin.
inline float geometricError(float3 p, float3 ab, float3 ac) {
    float span = peak(max(max(abs(ab), abs(ac)), abs(ab - ac)));
    return 0.000032f + 0.00000055f * peak(abs(p)) + 0.00000028f * span;
}

inline float3 offsetOrigin(float3 p, float3 face, float3 dir, float push) {
    return p + (dot(face, dir) < 0 ? -push : push) * face;
}
