// The CPU-side records are defined in RendererResources.swift and Scene.swift.
struct Frame {
    float4x4 viewProjection, shadowMatrix;
    float4 camera;       // xyz eye, w time in seconds
    float4 right, up;    // scaled ray basis, w reciprocal width / height
    float4 forward;      // w reversed-Z numerator
    float4 sun;          // w reversed-Z denominator offset
    float4 atmosphere;   // haze, exposure, shadow extent, debug view
    float4 clouds;       // altitude, thickness, coverage, density
    float4 water;        // height, wave amplitude, absorption, enabled
    float4 options;      // xy wind offset, z cloud steps, w far clipping distance
    float4 environment;  // uniform environment when w is positive
    float4 illumination; // sun intensity, angular radius, near clip, reserved
    float4 sky, solar;   // Rayleigh, Mie, ozone, altitude and solar transmittance
    float4 volume;       // horizontal period, cloud type, scatter model, extinction
    float4 hazeAwayAndPresence, hazeToward;
    float4 sampling;     // texture level bias, brightest gathered sample, turn of the occlusion pattern
};

struct Instance {
    float3 position;
    float4 rotation;
    float3 scale;
    float3 tint;
};

struct Draw {
    Instance transform;
    float4 color;
    float4 params, maps, optics; // metallic, procedural material, frequency, use texture
};

struct Vertex {
    float3 position, normal;
    float2 uv;
    half4 tangent;
};

struct SilhouettePoint {
    packed_float3 position;
    ushort2 uv;
};

inline float2 textureCoordinates(Vertex v) {
    return v.uv;
}

inline float2 textureCoordinates(SilhouettePoint p) {
    return float2(p.uv) / 65535.f;
}

template <typename Tint> struct MeshVarying {
    float4 clip [[position]];
    float3 world;
    float3 normal;
    Tint tint;
    float2 uv;
    float4 tangent;
};

using Varying = MeshVarying<float3>;

struct Surface {
    half4 color [[color(0)]]; // negative metal values encode translucency
    half4 effects [[color(2)]];
    half4 normal [[color(1)]]; // roughness in alpha
};

struct Screen {
    float4 position [[position]];
    float2 uv;
};

constexpr sampler materialSampler(coord::normalized, address::repeat, filter::linear, mip_filter::linear,
                                  max_anisotropy(4));
constexpr sampler linearRepeat(coord::normalized, address::repeat, filter::linear, mip_filter::linear);
constexpr sampler linearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler pointEdge(coord::normalized, address::clamp_to_edge, filter::nearest);
constant float pi = 3.14159265359f;

constant uint rasterFeatures [[function_constant(1)]];
constant uint occludersFeature = 1u << 0;
constant uint filteredReflectionsFeature = 1u << 1;
constant uint defocusFeature = 1u << 2;
constant uint blurredShadowsFeature = 1u << 3;
constant uint shadedLampsFeature = 1u << 4;
constant uint parallelProjectionFeature = 1u << 5;
constant uint plateFeature = 1u << 6;
constant uint stillShadowsFeature = 1u << 7;
constant uint transmissionFeature = 1u << 8;
constant uint skylightFieldFeature = 1u << 9;
constant uint furFeature = 1u << 10;
constant uint gatheredHaloFeature = 1u << 11;
constant uint coarseOcclusionFeature = 1u << 12;
constant uint tiledOccludersFeature = 1u << 13;
constant uint decidedShadowsFeature = 1u << 14;
constant uint matteFeature = 1u << 15;
constant bool storesMatte = (rasterFeatures & matteFeature) != 0u;
constant uint sharpenedTexturesFeature = 1u << 16;
constant uint gatheredFeature = 1u << 17;
constant uint veiledFeature = 1u << 18;
constant uint plainSurfaceFeature = 1u << 21;
constant bool storesSkyVisibility = (rasterFeatures & skylightFieldFeature) != 0u;

struct SpecializedSurface {
    Surface surface;
    half skyVisibility [[color(3), function_constant(storesSkyVisibility)]];
    half2 matte [[color(4), function_constant(storesMatte)]];
};

struct PlainRaster {
    using Output = Surface;

    static uint features() {
        return 0u;
    }
};

struct OccludedRaster {
    static uint features() {
        return occludersFeature;
    }
};

struct SpecializedRaster {
    using Output = SpecializedSurface;

    static uint features() {
        return rasterFeatures;
    }
};

inline float3 rotateBy(float3 p, float4 q) {
    return p + 2.f * cross(q.xyz, cross(q.xyz, p) + q.w * p);
}

inline float3 viewRay(float2 uv, constant Frame& f) {
    float2 ndc = float2(2.f, -2.f) * uv + float2(-1.f, 1.f);
    return f.forward.xyz + f.right.xyz * ndc.x + f.up.xyz * ndc.y;
}

inline float viewDepth(float z, constant Frame& f) {
    return f.forward.w / (z + f.sun.w);
}

inline float parallelDepth(float z, constant Frame& f) {
    return f.sun.w - z * f.forward.w;
}

inline float3 parallelOffset(float2 uv, float z, constant Frame& f) {
    return viewRay(uv, f) + f.forward.xyz * (parallelDepth(z, f) - 1.f);
}

inline float square(float x) {
    return x * x;
}
inline float pow5(float x) {
    return square(square(x)) * x;
}
inline float3 safeNormalize(float3 x) {
    return x * rsqrt(max(1e-12f, dot(x, x)));
}
inline float2 rotate2(float2 p) {
    return float2(0.8f * p.x - 0.6f * p.y, 0.6f * p.x + 0.8f * p.y);
}
inline float interleaved(float2 p) {
    return fract(52.982f * fract(dot(p, float2(0.06711056f, 0.00583715f))));
}
