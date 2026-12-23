import AppKit
import Metal
import QuartzCore

/// Owns the Metal device, command queue, and the drawable-backed layer.
///
/// The surface is created on the main thread and then driven from the display-link
/// thread. Metal command encoding is thread-safe, and every field below is immutable
/// after `init` except `frameIndex`, which is only touched by the drawing thread.
///
/// Thread-safety: `@unchecked Sendable` because the class crosses an isolation boundary
/// (main thread → display-link thread) and the compiler cannot prove the invariant that
/// only the display-link thread mutates `frameIndex`. Metal objects themselves are
/// documented as thread-safe.
final class MetalSurface: @unchecked Sendable {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let layer: CAMetalLayer
    private var frameIndex: UInt64 = 0

    /// Creates the surface, or fails if the machine has no usable Metal device.
    init?(layer: CAMetalLayer) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue()
        else {
            return nil
        }

        self.device = device
        self.commandQueue = commandQueue
        self.layer = layer

        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.displaySyncEnabled = true
        layer.maximumDrawableCount = 3
    }

    /// The name of the active GPU, for diagnostics.
    var deviceName: String { device.name }

    /// Resizes the drawable backing store. The size is in *pixels*, not points.
    func resize(toPixelSize size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        layer.drawableSize = size
    }

    /// Encodes and presents one frame.
    ///
    /// This is the Phase 0 stub of the render phase: it clears the drawable. Phase 1
    /// replaces the body with the render graph's `RenderContext` submission path.
    func draw() {
        guard let drawable = layer.nextDrawable(),
              let commandBuffer = commandQueue.makeCommandBuffer()
        else {
            return
        }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(
            red: 0.043,
            green: 0.055,
            blue: 0.098,
            alpha: 1.0
        )

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()

        frameIndex &+= 1
    }
}
