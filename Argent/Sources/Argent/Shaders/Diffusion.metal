// Surface diffusion for a closed piece of material. Select a local glossy/diffuse
// event or an off-site diffuse event, dividing the paths by their selection
// probabilities. The lens still sees the actual first hit and its normal.
__attribute__((noinline)) void scatterDiffuse(primitive_acceleration_structure scene, const device Vertex* vertices,
                                              const device uint* indices, uint material, float2 profile,
                                              thread Stream& stream, thread Surface& s, thread float3& p,
                                              thread float3& face, thread float3& eye, thread float& bias,
                                              thread float3& power) {
    float strength = profile.x;
    float3 tint = s.reflectance;
    float nv = saturate(dot(s.normal, eye));
    float3 exitTransmittance = 1.f - fresnelSchlick(s.f0, nv);
    float probability = strength * (1.f - selection(s, nv));
    float2 choose = stream.sample();
    if (choose.x >= probability) {
        s.reflectance *= 1.f - strength;
        power /= max(1.e-7f, 1.f - probability);
        return;
    }
    power *= strength / max(probability, 1.e-7f);
    s.reflectance = tint * exitTransmittance * (1.f - s.metal);
    s.metal = 0.f;
    s.f0 = 0.f;

    // The normalized radial density is a mixture of exponentials. Project
    // the tangent disk onto the same surface. Do not leak into another fruit
    // or through a nearby leaf. At an open boundary retain the local response.
    float2 random = stream.sample();
    float scale = profile.y;
    float radius = -log(max(1.e-8f, random.x)) * scale * (choose.y < 0.25f ? 1.f : 3.f);
    if (radius < 2.f * bias) return;
    float angle = TAU * random.y;
    float3 direction = s.x * cos(angle) + s.y * sin(angle);
    float3 at = p + radius * direction;
    float reach = 0.22f * scale + 0.52f * radius;
    ray probe(at + s.normal * reach, -s.normal, 0.f, 2.f * reach);
    intersector<triangle_data> project;
    project.assume_geometry_type(geometry_type::triangle);
    auto hit = project.intersect(probe, scene);
    if (hit.type == intersection_type::none) return;
    const device uint* ids = indices + hit.primitive_id * 3;
    Vertex a = vertices[ids[0]];
    if (a.surface != material) return;
    Vertex b = vertices[ids[1]], c = vertices[ids[2]];
    float3 u = b.position - a.position, v = c.position - a.position;
    float3 raw = unitVector(cross(u, v));
    raw = dot(raw, face) < 0.f ? -raw : raw;
    if (dot(raw, s.normal) < 0.42f) return;
    float2 w = hit.triangle_barycentric_coord;
    float3 n = unitVector(a.normal + (b.normal - a.normal) * w.x + (c.normal - a.normal) * w.y);
    if (dot(n, raw) < 0.f) n = -n;
    if (dot(n, raw) < 0.18f || dot(n, s.normal) < 0.38f) return;
    face = raw;
    p = a.position + (w.x * u + w.y * v);
    bias = geometricError(p, u, v);
    eye = n;
    s.normal = n;
    s.x = ortho(n);
    s.y = cross(n, s.x);
}
