import AppKit
import Metal
import QuartzCore

/// The view that hosts the Metal layer.
///
/// The view owns the drawable geometry: `CAMetalLayer.drawableSize` must be set in
/// *pixels*, which is the view's bounds multiplied by the window's backing scale
/// factor. Getting this wrong is the classic "everything is blurry / half size" macOS
/// bug.
///
/// The view also owns the `MTLDevice`. The layer must be given a device before it will
/// vend a drawable — without one, `nextDrawable()` returns nil and nothing can be
/// rendered at all.
@MainActor
final class GameView: NSView {
    /// The drawable-backed layer.
    let metalLayer = CAMetalLayer()

    /// The Metal device the layer draws with.
    let device: MTLDevice?

    override init(frame frameRect: NSRect) {
        device = MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect)

        wantsLayer = true
        layer = metalLayer

        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = 3
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("GameView does not support NSCoder initialization")
    }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 1
        let pixelSize = CGSize(
            width: (bounds.width * scale).rounded(),
            height: (bounds.height * scale).rounded()
        )
        guard pixelSize.width >= 1, pixelSize.height >= 1 else { return }
        metalLayer.drawableSize = pixelSize
    }
}
