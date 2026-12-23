/// The window surface the engine draws into.
///
/// `BSMetalView` is an AppKit view that owns a Metal layer, runs the per-frame
/// callback in step with the display, and turns keyboard and mouse events into
/// engine input. The editor and every game use it, so they all behave the same way.

import AppKit
import Metal
import QuartzCore

/// A mouse or scroll event, in the view's own coordinates (points, origin at the
/// top-left corner).
public struct BSMouseEvent: Sendable {
    public enum Kind: Sendable {
        case down, up, dragged, moved, scrolled
        /// Pinch amount. Positive means the fingers moved apart.
        case magnified
        /// Rotation in radians. Positive follows the trackpad's clockwise direction.
        case rotated
        /// Two-finger swipe velocity/distance.
        case swiped
    }

    public var kind: Kind
    public var button: MouseButton
    public var location: SIMD2<Float>
    public var delta: SIMD2<Float>
    public var scroll: SIMD2<Float>
    public var hasPreciseScrollingDeltas: Bool
    public var magnification: Float
    public var rotation: Float
    public var phase: NSEvent.Phase
    public var modifiers: KeyModifiers
    public var clickCount: Int
}

/// A key press or release.
public struct BSKeyEvent: Sendable {
    public var key: KeyCode?
    /// The Mac's own number for the key, for keys the engine has no name for (such as Delete).
    public var macKeyCode: UInt16
    public var isDown: Bool
    public var isRepeat: Bool
    public var modifiers: KeyModifiers
    /// The typed characters, ignoring modifiers (for example "w").
    public var characters: String
}

/// Timing for one displayed frame.
public struct BSFrameInfo: Sendable {
    /// Seconds since the previous frame.
    public var deltaTime: Float
    /// Seconds since the view started rendering.
    public var time: Double
}

extension KeyModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var result: KeyModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.capsLock) { result.insert(.capsLock) }
        self = result
    }
}

@MainActor
open class BSMetalView: NSView {
    public let metalLayer = CAMetalLayer()
    public let metalDevice: MTLDevice?
    /// Keyboard and mouse state for games that read input once per frame.
    public let input = InputCollector()

    /// Called once per displayed frame.
    public var onFrame: ((BSFrameInfo) -> Void)?
    /// Called for every mouse event.
    public var onMouse: ((BSMouseEvent) -> Void)?
    /// Called for every key event. Return true if the event was used.
    public var onKey: ((BSKeyEvent) -> Bool)?

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var startTimestamp: CFTimeInterval = 0
    private var trackingArea: NSTrackingArea?
    private var mouseIsCaptured = false

    /// Whether the view starts drawing as soon as it is in a window.
    public var rendersAutomatically = true

    public override init(frame frameRect: NSRect) {
        metalDevice = MTLCreateSystemDefaultDevice()
        super.init(frame: frameRect)

        wantsLayer = true
        layer = metalLayer
        metalLayer.device = metalDevice
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = false
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = 3
        // The shaders output display-ready sRGB values, so say so.
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("BSMetalView does not support NSCoder initialization")
    }

    // MARK: Size

    /// The drawable size in pixels.
    public var pixelSize: CGSize { metalLayer.drawableSize }

    public override func layout() {
        super.layout()
        updateDrawableSize()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 1
        metalLayer.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width >= 1, size.height >= 1 else { return }
        metalLayer.drawableSize = size
    }

    // MARK: Frame loop

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            updateDrawableSize()
            if rendersAutomatically { startRendering() }
        } else {
            stopRendering()
        }
    }

    public func startRendering() {
        guard displayLink == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayLinkFired(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
        lastTimestamp = 0
        startTimestamp = 0
    }

    public func stopRendering() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        // Use scheduled presentation targetTimestamp when valid to avoid callback wake-up jitter.
        let sampleTime = link.targetTimestamp > 0 ? link.targetTimestamp : link.timestamp
        if lastTimestamp == 0 {
            lastTimestamp = sampleTime
            startTimestamp = sampleTime
        }
        var rawDelta = sampleTime - lastTimestamp
        if rawDelta <= 0 { rawDelta = link.duration }
        lastTimestamp = sampleTime
        let delta = Float(max(0.001, min(0.05, rawDelta)))
        onFrame?(BSFrameInfo(deltaTime: delta, time: max(0, sampleTime - startTimestamp)))
    }

    // MARK: Keyboard

    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func keyDown(with event: NSEvent) {
        let key = KeyMapping.key(forMacKeyCode: event.keyCode)
        let modifiers = KeyModifiers(event.modifierFlags)
        if let key { input.keyDown(key, modifiers: modifiers) }
        let handled = onKey?(BSKeyEvent(key: key, macKeyCode: event.keyCode, isDown: true, isRepeat: event.isARepeat,
                                        modifiers: modifiers,
                                        characters: event.charactersIgnoringModifiers ?? "")) ?? false
        if !handled { super.keyDown(with: event) }
    }

    public override func keyUp(with event: NSEvent) {
        let key = KeyMapping.key(forMacKeyCode: event.keyCode)
        let modifiers = KeyModifiers(event.modifierFlags)
        if let key { input.keyUp(key, modifiers: modifiers) }
        _ = onKey?(BSKeyEvent(key: key, macKeyCode: event.keyCode, isDown: false, isRepeat: false, modifiers: modifiers,
                              characters: event.charactersIgnoringModifiers ?? ""))
    }

    public override func flagsChanged(with event: NSEvent) {
        let modifiers = KeyModifiers(event.modifierFlags)
        guard let key = KeyMapping.key(forMacKeyCode: event.keyCode) else { return }
        let isDown: Bool
        switch key {
        case .leftShift, .rightShift: isDown = modifiers.contains(.shift)
        case .leftControl, .rightControl: isDown = modifiers.contains(.control)
        case .leftOption, .rightOption: isDown = modifiers.contains(.option)
        default: return
        }
        if isDown { input.keyDown(key, modifiers: modifiers) } else { input.keyUp(key, modifiers: modifiers) }
        _ = onKey?(BSKeyEvent(key: key, macKeyCode: event.keyCode, isDown: isDown, isRepeat: false,
                              modifiers: modifiers, characters: ""))
    }

    public override func resignFirstResponder() -> Bool {
        // Letting go of focus must not leave keys stuck down.
        for key in KeyCode.allCases { input.keyUp(key, modifiers: []) }
        setMouseCaptured(false)
        return super.resignFirstResponder()
    }

    // MARK: Mouse

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func location(of event: NSEvent) -> SIMD2<Float> {
        let point = convert(event.locationInWindow, from: nil)
        return SIMD2<Float>(Float(point.x), Float(bounds.height - point.y))
    }

    private func send(_ kind: BSMouseEvent.Kind, button: MouseButton, event: NSEvent) {
        let position = location(of: event)
        let delta = SIMD2<Float>(Float(event.deltaX), Float(event.deltaY))
        let scroll = SIMD2<Float>(Float(event.scrollingDeltaX), Float(event.scrollingDeltaY))

        input.mouseMoved(to: position, delta: delta)
        switch kind {
        case .down: input.mouseButton(button, down: true)
        case .up: input.mouseButton(button, down: false)
        case .scrolled: input.scrolled(by: scroll)
        default: break
        }
        onMouse?(BSMouseEvent(kind: kind, button: button, location: position, delta: delta,
                              scroll: scroll, hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
                              magnification: 0, rotation: 0, phase: event.phase,
                              modifiers: KeyModifiers(event.modifierFlags),
                              clickCount: event.clickCount))
    }

    private func sendGesture(_ kind: BSMouseEvent.Kind, event: NSEvent,
                             delta: SIMD2<Float> = .zero, magnification: Float = 0,
                             rotation: Float = 0) {
        let position = location(of: event)
        input.mouseMoved(to: position, delta: delta)
        onMouse?(BSMouseEvent(kind: kind, button: .left, location: position, delta: delta,
                              scroll: .zero, hasPreciseScrollingDeltas: false,
                              magnification: magnification, rotation: rotation,
                              phase: event.phase, modifiers: KeyModifiers(event.modifierFlags),
                              clickCount: event.clickCount))
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        send(.down, button: .left, event: event)
    }
    public override func mouseUp(with event: NSEvent) { send(.up, button: .left, event: event) }
    public override func mouseDragged(with event: NSEvent) { send(.dragged, button: .left, event: event) }
    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        send(.down, button: .right, event: event)
    }
    public override func rightMouseUp(with event: NSEvent) { send(.up, button: .right, event: event) }
    public override func rightMouseDragged(with event: NSEvent) { send(.dragged, button: .right, event: event) }
    public override func otherMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        send(.down, button: .other(event.buttonNumber), event: event)
    }
    public override func otherMouseUp(with event: NSEvent) { send(.up, button: .other(event.buttonNumber), event: event) }
    public override func otherMouseDragged(with event: NSEvent) { send(.dragged, button: .other(event.buttonNumber), event: event) }
    public override func mouseMoved(with event: NSEvent) { send(.moved, button: .left, event: event) }
    public override func scrollWheel(with event: NSEvent) { send(.scrolled, button: .left, event: event) }
    public override func magnify(with event: NSEvent) {
        sendGesture(.magnified, event: event, magnification: Float(event.magnification))
    }
    public override func rotate(with event: NSEvent) {
        sendGesture(.rotated, event: event, rotation: Float(event.rotation).degreesToRadians)
    }
    public override func swipe(with event: NSEvent) {
        sendGesture(.swiped, event: event,
                    delta: SIMD2<Float>(Float(event.deltaX), Float(event.deltaY)))
    }

    public override func beginGesture(with event: NSEvent) {
        sendGesture(.moved, event: event)
    }

    public override func endGesture(with event: NSEvent) {
        sendGesture(.moved, event: event)
    }

    /// Shows a hand cursor during mouse-look without calling `CGAssociateMouseAndMouseCursorPosition(0)`,
    /// which breaks trackpad and SwiftUI drag deltas on modern macOS.
    public func setMouseCaptured(_ captured: Bool) {
        guard captured != mouseIsCaptured else { return }
        mouseIsCaptured = captured
        if captured {
            NSCursor.closedHand.push()
        } else {
            NSCursor.pop()
        }
    }

    // MARK: Pictures

    /// The next drawable, sized to the view.
    public func nextDrawable() -> CAMetalDrawable? {
        metalLayer.nextDrawable()
    }
}
