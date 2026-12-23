#include <metal_stdlib>

using namespace metal;

/// The overlay mesh.
///
/// Positions arrive already in normalised device coordinates — the CPU converts
/// from pixel space, which keeps the shader trivial and lets the HUD mix pixel-space
/// layout with device-space geometry in one buffer.
struct OverlayVertex {
    float2 position [[attribute(0)]];
    float2 uv       [[attribute(1)]];
    float4 color    [[attribute(2)]];
};

struct OverlayVertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
};

vertex OverlayVertexOut bs_overlay_vertex(
    const device OverlayVertex *vertices [[buffer(0)]],
    uint vertexID [[vertex_id]]
) {
    OverlayVertexOut out;
    out.position = float4(vertices[vertexID].position, 0.0, 1.0);
    out.uv = vertices[vertexID].uv;
    out.color = vertices[vertexID].color;
    return out;
}

/// Samples the glyph atlas and blends it over the destination.
///
/// The atlas stores coverage in the red channel. Text is therefore drawn by alpha
/// blending the glyph colour scaled by coverage.
fragment float4 bs_overlay_fragment(
    OverlayVertexOut in [[stage_in]],
    texture2d<float> atlas [[texture(0)]],
    sampler atlasSampler [[sampler(0)]]
) {
    float coverage = atlas.sample(atlasSampler, in.uv).r;
    return float4(in.color.rgb, in.color.a * coverage);
}
