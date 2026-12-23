/// The overlay renderer: how the in-game HUD is drawn.
///
/// The HUD is drawn by the engine's own renderer rather than by SwiftUI, for three
/// reasons: it shares the game's visual language, it animates at frame rate without
/// a layout pass, and it can be diegetic.
///
/// Everything is batched into a single vertex buffer and drawn in one call. Text
/// and shapes go through the same path, so the HUD costs one draw call in total.

import Foundation
import Metal
import simd

/// A batched overlay renderer.
public final class OverlayRenderer: @unchecked Sendable {
    /// A colour, in linear RGBA.
    public typealias Color = SIMD4<Float>

    /// One vertex of the overlay mesh.
    struct Vertex {
        var position: SIMD2<Float>
        var uv: SIMD2<Float>
        var color: Color
    }

    /// The glyph atlas used for text.
    public let atlas: GlyphAtlas

    /// The device the pipeline states are created with.
    ///
    /// This must be the *same* device that owns the command buffer the overlay is
    /// encoded into. A pipeline state created on a different device is rejected by
    /// Metal at draw time, and the draws are silently dropped.
    private let device: MTLDevice

    private var vertices: [Vertex] = []
    private var vertexBuffer: (any MTLBuffer)?
    private var pipeline: MTLRenderPipelineState?
    private var sampler: MTLSamplerState?

    /// The size of the surface being drawn onto, in pixels.
    public private(set) var surfaceSize: CGSize = CGSize(width: 0, height: 0)

    /// The number of vertices in the current batch.
    public var vertexCount: Int { vertices.count }

    /// The number of draw calls submitted since the last reset.
    public private(set) var drawCallCount: Int = 0

    public init?(device: MTLDevice, atlas: GlyphAtlas) {
        self.device = device
        self.atlas = atlas

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            return nil
        }
        self.sampler = sampler
    }

    /// Builds the render pipeline for the overlay.
    public func configure(library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
        guard let vertexFunction = library.makeFunction(name: "bs_overlay_vertex"),
              let fragmentFunction = library.makeFunction(name: "bs_overlay_fragment")
        else {
            throw BSError(.notFound, "Overlay shader functions not found in the library")
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    /// Starts a new frame's batch.
    public func begin(surfaceSize: CGSize) {
        self.surfaceSize = surfaceSize
        vertices.removeAll(keepingCapacity: true)
        drawCallCount = 0
    }

    // MARK: Primitives

    /// Converts a point in top-left-origin pixel space into normalised device
    /// coordinates.
    private func ndc(_ x: Float, _ y: Float) -> SIMD2<Float> {
        let width = Float(surfaceSize.width)
        let height = Float(surfaceSize.height)
        guard width > 0, height > 0 else { return .zero }
        return SIMD2(x / width * 2 - 1, 1 - y / height * 2)
    }

    /// Appends a textured rectangle.
    ///
    /// The four corners are emitted explicitly rather than as a diagonal pair, so each
    /// UV stays attached to the corner it belongs to. `uv` is `(u0, v0, u1, v1)`, with
    /// `v0` at the top of the rectangle and `v1` at the bottom.
    public func fill(rect: CGRect, uv: SIMD4<Float>, color: Color) {
        let p0 = ndc(Float(rect.minX), Float(rect.minY))
        let p1 = ndc(Float(rect.maxX), Float(rect.minY))
        let p2 = ndc(Float(rect.maxX), Float(rect.maxY))
        let p3 = ndc(Float(rect.minX), Float(rect.maxY))

        let c0 = SIMD2(uv.x, uv.y)
        let c1 = SIMD2(uv.z, uv.y)
        let c2 = SIMD2(uv.z, uv.w)
        let c3 = SIMD2(uv.x, uv.w)

        vertices.append(Vertex(position: p0, uv: c0, color: color))
        vertices.append(Vertex(position: p1, uv: c1, color: color))
        vertices.append(Vertex(position: p2, uv: c2, color: color))

        vertices.append(Vertex(position: p0, uv: c0, color: color))
        vertices.append(Vertex(position: p2, uv: c2, color: color))
        vertices.append(Vertex(position: p3, uv: c3, color: color))
    }

    /// Appends a solid rectangle.
    public func fill(rect: CGRect, color: Color) {
        fill(rect: rect, uv: SIMD4(0, 0, 1, 1), color: color)
    }

    /// Appends a rectangle outline of the given thickness.
    public func stroke(rect: CGRect, thickness: Float, color: Color) {
        let t = CGFloat(thickness)
        fill(rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: t), color: color)
        fill(rect: CGRect(x: rect.minX, y: rect.maxY - t, width: rect.width, height: t), color: color)
        fill(rect: CGRect(x: rect.minX, y: rect.minY, width: t, height: rect.height), color: color)
        fill(rect: CGRect(x: rect.maxX - t, y: rect.minY, width: t, height: rect.height), color: color)
    }

    /// Appends a line of text with its top-left corner at `origin`.
    public func text(
        _ string: String,
        at origin: CGPoint,
        color: Color,
        scale: Float = 1.0,
        alignment: TextAlignment = .left
    ) {
        guard !string.isEmpty else { return }

        var penX = Float(origin.x)

        if alignment != .left {
            let width = atlas.width(of: string) * scale
            penX -= alignment == .center ? width * 0.5 : width
        }

        // The text baseline, in screen pixels.
        let baseline = Float(origin.y) + atlas.ascent * scale

        // Each glyph lives in a fixed-size cell whose baseline sits at a fixed
        // fraction of the cell height. Placing the cell so its baseline lands on the
        // text baseline puts every glyph on the same line.
        let cellSize = Float(atlas.cellSize)
        let cellHeight = cellSize * scale
        let cellTop = baseline - (1.0 - atlas.baselineRatio) * cellHeight

        for character in string {
            guard let glyph = atlas.glyph(for: character) else { continue }

            if character != " " {
                let u0 = glyph.uvRect.x
                let u1 = glyph.uvRect.z
                let v0 = glyph.uvRect.y   // top of the cell in screen space
                let v1 = glyph.uvRect.w   // bottom of the cell in screen space

                // The glyph's ink starts at the pen, offset by its left side bearing.
                let x0 = penX + glyph.bearingX * scale
                let x1 = x0 + cellSize * scale
                let y0 = cellTop
                let y1 = cellTop + cellHeight

                let p0 = ndc(x0, y0)
                let p1 = ndc(x1, y0)
                let p2 = ndc(x1, y1)
                let p3 = ndc(x0, y1)

                let c0 = SIMD2(u0, v0)
                let c1 = SIMD2(u1, v0)
                let c2 = SIMD2(u1, v1)
                let c3 = SIMD2(u0, v1)

                vertices.append(Vertex(position: p0, uv: c0, color: color))
                vertices.append(Vertex(position: p1, uv: c1, color: color))
                vertices.append(Vertex(position: p2, uv: c2, color: color))

                vertices.append(Vertex(position: p0, uv: c0, color: color))
                vertices.append(Vertex(position: p2, uv: c2, color: color))
                vertices.append(Vertex(position: p3, uv: c3, color: color))
            }

            penX += glyph.advance * scale
        }
    }

    /// The width of a string in pixels, at the given scale.
    public func width(of string: String, scale: Float = 1.0) -> Float {
        atlas.width(of: string) * scale
    }

    // MARK: Submission

    /// Encodes the batch into a render command encoder.
    public func encode(into encoder: MTLRenderCommandEncoder) {
        guard !vertices.isEmpty, let pipeline, let sampler else { return }

        let vertexCount = vertices.count
        let byteCount = vertexCount * MemoryLayout<Vertex>.stride

        if vertexBuffer == nil || vertexBuffer?.length ?? 0 < byteCount {
            vertexBuffer = device.makeBuffer(
                length: max(byteCount, 4096),
                options: .storageModeShared
            )
        }

        guard let vertexBuffer else { return }

        vertices.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                memcpy(vertexBuffer.contents(), base, byteCount)
            }
        }

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setFragmentTexture(atlas.texture, index: 0)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertexCount)
        drawCallCount += 1
    }
}

/// How text is positioned relative to its origin.
public enum TextAlignment: Sendable {
    case left
    case center
    case right
}
