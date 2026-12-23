#include <metal_stdlib>

using namespace metal;

/// Output of the fullscreen-triangle vertex stage.
///
/// A fullscreen pass needs no vertex buffer: three vertices generated in the shader
/// cover the whole viewport. This is the cheapest possible draw and is the basis for
/// every post-processing pass in the renderer.
struct FullscreenVertexOut {
    float4 position [[position]];
    float2 uv;
};

/// Generates a fullscreen triangle.
///
/// The triangle is deliberately oversized (vertices at -1, -1 / 3, -1 / -1, 3) so that a
/// single triangle covers the viewport. Compared with a quad, this avoids the diagonal
/// seam: the rasterizer only generates fragments once, which improves early-Z and
/// reduces overdraw.
vertex FullscreenVertexOut bs_fullscreen_vertex(uint vertexID [[vertex_id]]) {
    const float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0),
    };

    FullscreenVertexOut out;
    out.position = float4(positions[vertexID], 0.0, 1.0);

    // Map clip space to UV space, flipping Y so that UV origin is top-left to match
    // the engine's texture coordinate convention.
    float2 uv = positions[vertexID] * float2(0.5, -0.5) + 0.5;
    out.uv = uv;

    return out;
}

/// Samples a texture with a solid-colour fallback.
///
/// Used as the blit fragment stage during Phase 2 bring-up and as the final copy in the
/// composite pass.
fragment float4 bs_fullscreen_fragment(
    FullscreenVertexOut in [[stage_in]],
    texture2d<float> source [[texture(0)]],
    sampler sourceSampler [[sampler(0)]]
) {
    const float4 fallback = float4(0.0, 0.0, 0.0, 1.0);

    // A zero-sized source means the render target has not been allocated yet. Return
    // black rather than sampling from an undefined texture.
    if (source.get_width() == 0u || source.get_height() == 0u) {
        return fallback;
    }

    return source.sample(sourceSampler, in.uv);
}
