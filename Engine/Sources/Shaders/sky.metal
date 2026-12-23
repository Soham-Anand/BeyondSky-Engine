#include <metal_stdlib>

using namespace metal;

/// Uniforms for the procedural sky.
///
/// The sky is analytic rather than a cubemap: it is evaluated per pixel from a
/// physically-inspired gradient plus a sun lobe. That means the sun can move during
/// the session without any texture streaming, and the ray-traced lighting pass can
/// sample exactly the same function — so the sky and the lighting always agree.
struct SkyUniforms {
    float3 sunDirection;
    float3 zenithColor;
    float3 horizonColor;
    float3 sunColor;
    float  sunIntensity;
    float  time;
    float  exposure;
    float  _padding;
};

struct SkyVertexOut {
    float4 position [[position]];
    float2 uv;
};

/// A fullscreen triangle. No vertex buffer; three vertices generated in the shader.
vertex SkyVertexOut bs_sky_vertex(uint vertexID [[vertex_id]]) {
    const float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0),
    };

    SkyVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);
    out.uv = positions[vertexID] * 0.5 + 0.5;
    return out;
}

/// Evaluates the sky.
fragment float4 bs_sky_fragment(
    SkyVertexOut in [[stage_in]],
    constant SkyUniforms &uniforms [[buffer(0)]]
) {
    // Rebuild a view ray from the screen position.
    float2 ndc = in.uv * 2.0 - 1.0;
    float3 ray = normalize(float3(ndc.x, ndc.y, 1.0));

    float height = saturate(ray.y * 0.5 + 0.5);

    // Gradient from horizon to zenith, with a tighter falloff near the horizon.
    float gradient = pow(saturate(height), 0.42);
    float3 color = mix(uniforms.horizonColor, uniforms.zenithColor, gradient);

    // The sun: a bright core plus a broad glow along the sun direction.
    float sunAmount = saturate(dot(ray, normalize(uniforms.sunDirection)));
    float disc = smoothstep(0.9985, 0.9995, sunAmount);
    float glow = pow(sunAmount, 220.0) * 0.55 + pow(sunAmount, 12.0) * 0.16;

    color += uniforms.sunColor * (disc * 12.0 + glow) * uniforms.sunIntensity;

    // A soft ground haze below the horizon.
    float ground = smoothstep(0.0, -0.08, ray.y);
    color = mix(color, uniforms.horizonColor * 0.42, ground);

    return float4(color, 1.0);
}
