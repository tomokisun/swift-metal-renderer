inline float3 interfaceReflectance(float v, float n1, float n2, float film) {
    float sin2 = (1.f - v * v) * pow2(n1 / n2);
    if (sin2 >= 1.f) return 1.f;
    float t = sqrt(saturate(1.f - sin2));
    if (film <= 0.f) {
        float rs = (n1 * v - n2 * t) / (n1 * v + n2 * t);
        float rp = (n2 * v - n1 * t) / (n2 * v + n1 * t);
        return 0.5f * (rs * rs + rp * rp);
    }
    // Evaluate the three wavelength bands of a single MgF2 anti-reflection layer.
    float n = 1.38f;
    float f = sqrt(max(0.f, 1.f - (1.f - v * v) * pow2(n1 / n)));
    float2 a = float2((n1 * v - n * f) / (n1 * v + n * f), (n * v - n1 * f) / (n * v + n1 * f));
    float2 b = float2((n * f - n2 * t) / (n * f + n2 * t), (n2 * f - n * t) / (n2 * f + n * t));
    float3 phase = cos(2.f * TAU * n * f * film / float3(620.f, 545.f, 460.f));
    float2 A = a * a + b * b, B = 1.f + (a * a) * (b * b);
    float3 px = 2.f * a.x * b.x * phase, py = 2.f * a.y * b.y * phase;
    return saturate(0.5f * ((A.x + px) / max(B.x + px, 1e-6f) + (A.y + py) / max(B.y + py, 1e-6f)));
}

inline float2 aperture(float2 xi, float bladeCount) {
    float f = xi.x * bladeCount;
    float start = floor(f), d = TAU / bladeCount;
    return sqrt(xi.y) * mix(float2(cos(start * d), sin(start * d)),
                            float2(cos((start + 1.f) * d), sin((start + 1.f) * d)), fract(f));
}

inline ray cameraRay(uint2 pixel, constant Exposure& f, thread Stream& seq, thread float3& spectral) {
    float2 uv = (float2(pixel + f.gate.xy) + seq.sample()) / float2(f.gate.zw);
    float2 ndc = (uv * 2.f - 1.f) * float2(1, -1);
    float2 sample = seq.sample();
    float dt = sample.x;
    float4 origin = mix(f.start.eye, f.end.eye, dt);
    float4 horizontal = mix(f.start.u, f.end.u, dt);
    float4 vertical = mix(f.start.v, f.end.v, dt);
    float4 axis = mix(f.start.axis, f.end.axis, dt);
    float r2 = dot(ndc, ndc);
    // Small lateral color shift. A band-limited film averages overlapping
    // responses instead of assigning an entire path to a single channel.
    float lambda = sample.y * 2.f - 1.f;
    float2 gate = ndc * (1.f + r2 * (horizontal.w + lambda * vertical.w));
    spectral = float3(1.f + 0.43f * lambda, 1.f, 1.f - 0.43f * lambda);
    if (vertical.w == 0.f) spectral = 1.f;
    float3 sensor = gate.x * horizontal.xyz + gate.y * vertical.xyz;
    float2 pupil = aperture(seq.sample(), f.lens.x) * axis.w;
    float3 shift = normalize(horizontal.xyz) * pupil.x + normalize(vertical.xyz) * pupil.y;
    float3 view = axis.xyz + sensor;
    return ray(origin.xyz + shift, normalize(view * origin.w - shift), 0.001f, 1.e7f);
}
