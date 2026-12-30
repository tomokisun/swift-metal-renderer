struct TraceDraw {
    Draw draw;
    float4 transmission;
};

// Refit only the instance level of the hierarchy. Local triangle buffers are
// immutable. The previous transforms remain available for first-hit motion.
kernel void animateInstances(constant Frame& f [[buffer(0)]], constant TraceDraw& input [[buffer(1)]],
                             const device Instance* children [[buffer(2)]],
                             device MTLAccelerationStructureInstanceDescriptor* instances [[buffer(3)]],
                             device MTLAccelerationStructureInstanceDescriptor* previous [[buffer(4)]],
                             device TraceObject* objects [[buffer(5)]], constant uint2& range [[buffer(6)]],
                             uint id [[thread_position_in_grid]]) {
    if (id >= range.y) return;
    constant Draw& draw = input.draw;
    uint i = range.x + id;
    Instance child = children[id];
    Instance parent = draw.transform;
    float3 p = rotateBy(child.position * parent.scale, parent.rotation) + parent.position;
    float3x3 m;
    for (uint k = 0; k < 3; ++k) {
        float3 axis = float3(0);
        axis[k] = child.scale[k];
        m[k] = rotateBy(rotateBy(axis, child.rotation) * parent.scale, parent.rotation);
    }
    if (draw.params.y == 7.f) {
        float gust = sin(dot(p.xz, float2(0.58f, 0.37f)) - f.camera.w * 2.1f) +
                     0.4f * sin(dot(p.xz, float2(-1.7f, 2.6f)) + f.camera.w * 3.5f);
        m[1] += float3(1, 0, 0.46f) * ((0.045f + 0.037f * gust) * child.scale.y);
    }
    previous[i] = instances[i];
    for (uint k = 0; k < 3; ++k)
        instances[i].transformationMatrix[k] = packed_float3(m[k]);
    instances[i].transformationMatrix[3] = packed_float3(p);
    // Cofactors = inverse transpose times a positive determinant. Shading
    // normalizes the result, so the common scale can be omitted.
    objects[i].normal = float3x3(cross(m[1], m[2]), cross(m[2], m[0]), cross(m[0], m[1]));
    objects[i].emission.rgb = draw.optics.rgb;
    objects[i].optics = float4(input.transmission.rgb, draw.optics.w);
    objects[i].translucency = input.transmission.w;
    objects[i].params = draw.params;
    objects[i].maps = draw.maps;
    objects[i].color = draw.color * float4(child.tint * parent.tint, 1.f);
}

kernel void writeTemporalInputs(
    const device Estimate* estimates [[buffer(0)]], const device Guide* guides [[buffer(1)]],
    constant Frame& f [[buffer(2)]], texture2d<half, access::write> color [[texture(0)]],
    texture2d<float, access::write> depth [[texture(1)]], texture2d<half, access::write> motion [[texture(2)]],
    texture2d<half, access::write> diffuse [[texture(3)]], texture2d<half, access::write> specular [[texture(4)]],
    texture2d<half, access::write> normal [[texture(5)]], texture2d<half, access::write> roughness [[texture(6)]],
    texture2d<half, access::write> reactive [[texture(7)]], uint2 xy [[thread_position_in_grid]]) {
    uint2 size = uint2(color.get_width(), color.get_height());
    if (any(xy >= size)) return;
    uint i = xy.x + xy.y * size.x;
    Guide g = guides[i];
    float3 v = viewRay((float2(xy) + 0.5f) / float2(size), f);
    float z = saturate(f.forward.w * length(v) / max(0.0001f, float(g.normalDistance.w)) - f.sun.w);
    if (g.normalDistance.w >= 65504.h) z = 0.f;
    half metal = g.motion.z;
    color.write(half4(half3(estimates[i].radiance.rgb), 1.h), xy);
    depth.write(float4(z), xy);
    motion.write(half4(g.motion.xy, 0.h, 0.h), xy);
    diffuse.write(half4(g.albedo.rgb * (1.h - metal), 1.h), xy);
    specular.write(half4(mix(half3(0.04h), g.albedo.rgb, metal), 1.h), xy);
    normal.write(half4(g.normalDistance.xyz, 1.h), xy);
    roughness.write(half4(g.albedo.w), xy);
    reactive.write(half4(g.motion.w), xy);
}
