// A physically traced taking lens. Axial coordinates start at the first rear
// vertex and increase towards the scene. The camera is anchored at the
// scene-side principal plane, even when focus changes.
struct GlassFace {
    float4 geometry; // vertex z, signed curvature, clear radius, reserved
    float4 medium;   // d-line index and Cauchy coefficient
};

struct GlassRay {
    float3 origin, direction;
    float index;
    float transmission;
    bool clear;
};

struct Derivatives {
    float3 originX, originY;
    float3 directionX, directionY;
};

// Implicit intersection with k*dot(p,p) - 2*p.z = 0 is stable for flat
// faces too. Differentiate the surface constraint to propagate the two
// film-slope derivatives to the stop.
inline void propagateDerivative(thread float3& dp, thread float3& dd, float t, float3 d, float3 n, float curvature,
                                float cosine, float eta, float k, float kPrime) {
    float3 drift = dp + t * dd;
    dp = drift + d * (dot(n, drift) / cosine);
    float3 dn = curvature * dp;
    float dc = -(dot(dn, d) + dot(n, dd));
    dd = eta * dd + k * dn + kPrime * dc * n;
}

template <bool derivatives>
inline bool crossLens(constant GlassFace& face, float chroma, thread GlassRay& r, thread Derivatives& jac) {
    float3 start = r.origin - float3(0, 0, face.geometry.x);
    float curvature = face.geometry.y;
    float b = r.direction.z - curvature * dot(start, r.direction);
    float c = curvature * dot(start, start) - 2.f * start.z;
    float disc = b * b - curvature * c;
    if (disc <= 1.e-9f || b <= 0.f) return false;
    float t = c / (b + sqrt(disc));
    if (t < -0.00001f) return false;
    float3 p = start + r.direction * t;
    float3 n = curvature * p - float3(0, 0, 1);
    float cosIn = -dot(n, r.direction);
    float index = face.medium.x + chroma * face.medium.y;
    float eta = r.index / index;
    float transmit = 1.f - eta * eta * (1.f - cosIn * cosIn);
    if (transmit <= 1.e-9f || cosIn <= 0.f) return false;
    float cosOut = sqrt(transmit);
    float k = eta * cosIn - cosOut;
    if (derivatives) {
        float slope = eta - eta * eta * cosIn / cosOut;
        propagateDerivative(jac.originX, jac.directionX, t, r.direction, n, curvature, cosIn, eta, k, slope);
        propagateDerivative(jac.originY, jac.directionY, t, r.direction, n, curvature, cosIn, eta, k, slope);
    }
    if (dot(p.xy, p.xy) > pow2(face.geometry.z)) r.clear = false;
    float rs = (eta * cosIn - cosOut) / (eta * cosIn + cosOut);
    float rp = (cosIn - eta * cosOut) / (cosIn + eta * cosOut);
    float base = pow2((eta - 1.f) / (eta + 1.f));
    r.transmission *= (1.f - 0.5f * (rs * rs + rp * rp)) / max(1.e-6f, 1.f - base);
    r.origin += r.direction * t;
    r.direction = eta * r.direction + k * n;
    r.index = index;
    return r.direction.z > 0.00001f;
}

inline float2 stopSlope(float3 dp, float3 dd, float t, float3 direction) {
    float3 at = dp + t * dd;
    return at.xy - direction.xy * (at.z / direction.z);
}

__attribute__((noinline)) bool throughObjective(constant GlassFace* surfaces, constant Exposure& f, float2 ndc,
                                                float2 aperturePoint, float2 instant, thread ray& path,
                                                thread float3& sensitivity) {
    float t = instant.x;
    float4 eye = mix(f.start.eye, f.end.eye, t);
    float3 forward = unitVector(mix(f.start.axis.xyz, f.end.axis.xyz, t));
    float3 lateral = mix(f.start.u.xyz, f.end.u.xyz, t);
    float3 up = unitVector(cross(lateral, forward));
    float3 right = cross(forward, up);
    float4 optics = mix(f.backStart, f.backEnd, t);
    float2 emitter = -ndc * f.train.zw / optics.w;
    float2 stop = aperturePoint * optics.z;
    uint apertureID = f.counts.y;
    if (dot(stop, stop) > pow2(surfaces[apertureID].geometry.z)) return false;
#if defined(SPECTRAL_GLASS)
    float wave = 380.f + 360.f * instant.y;
#else
    float wave = mix(459.f, 663.f, instant.y);
#endif
    float chroma = (1.f / pow2(wave) - 1.f / pow2(587.56f)) / (1.f / pow2(486.13f) - 1.f / pow2(656.27f));
    float2 slope = (stop - f.train.x * emitter) / optics.y;
    GlassRay r;
    Derivatives jac;
    float weight = 0.f;
    // Solve for the direction reaching a sampled point on the actual internal
    // diaphragm. Intermediate Newton guesses may pass outside clear apertures.
    for (int iteration = 0; iteration < 6; iteration++) {
        float inv = rsqrt(1.f + dot(slope, slope));
        float3 d = float3(slope, 1) * inv;
        r = {float3(emitter, -optics.x), d, 1.f, 1.f, true};
        jac = {float3(0), float3(0), inv * (float3(1, 0, 0) - d * d.x), inv * (float3(0, 1, 0) - d * d.y)};
        for (uint i = 0; i < apertureID; i++) {
            if (!crossLens<true>(surfaces[i], chroma, r, jac)) return false;
        }
        float reach = (surfaces[apertureID].geometry.x - r.origin.z) / r.direction.z;
        if (reach < 0.f) return false;
        r.origin += r.direction * reach;
        float2 residual = stop - r.origin.xy;
        float2 dx = stopSlope(jac.originX, jac.directionX, reach, r.direction);
        float2 dy = stopSlope(jac.originY, jac.directionY, reach, r.direction);
        float determinant = dx.x * dy.y - dx.y * dy.x;
        if (abs(determinant) < 1.e-8f) return false;
        if (dot(residual, residual) < 0.00000004f) {
            if (!r.clear) return false;
            // Change of variables from film slopes to stop area, normalized
            // to the on-axis paraxial exposure for this f-number.
            weight = pow2(optics.y) * pow2(inv * inv) / abs(determinant);
            break;
        }
        slope += float2(dy.y * residual.x - dy.x * residual.y, dx.x * residual.y - dx.y * residual.x) / determinant;
    }
    if (weight <= 0.f) return false;
    for (uint i = apertureID + 1; i < f.counts.x; i++) {
        if (!crossLens<false>(surfaces[i], chroma, r, jac) || !r.clear) return false;
    }
    float last = surfaces[f.counts.x - 1].geometry.x;
    float z = f.train.y + r.origin.z - last;
    float3 start = eye.xyz + optics.w * (r.origin.x * right + r.origin.y * up + z * forward);
    float3 outgoing = unitVector(r.direction.x * right + r.direction.y * up + r.direction.z * forward);
    path = ray(start, outgoing, 0.0001f, 1.e7f);
#if defined(SPECTRAL_GLASS)
    sensitivity = weight * r.transmission;
#else
    float lambda = instant.y * 2.f - 1.f;
    sensitivity = weight * r.transmission * float3(1.f + lambda, 1.07f - 0.21f * lambda * lambda, 1.f - lambda);
#endif
    return all(isfinite(sensitivity)) && all(isfinite(outgoing));
}
