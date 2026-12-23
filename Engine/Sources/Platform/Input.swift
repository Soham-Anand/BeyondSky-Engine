/// Input, normalized away from the operating system.
///
/// The engine never dispatches input events. Instead, the platform layer rebuilds a
/// **state snapshot** at the start of every frame, so gameplay code always reads
/// input the same way: "is this key held", "was it pressed this frame", "where is the
/// pointer". That makes input frame-coherent and removes a whole class of race
/// between the event queue and the simulation.

import Foundation

// MARK: - Key codes

/// A physical key, independent of the keyboard layout.
public enum KeyCode: UInt16, Sendable, Hashable, CaseIterable {
    case a = 0
    case b, c, d, e, f, g, h, i, j, k, l, m
    case n, o, p, q, r, s, t, u, v, w, x, y, z
    case `0` = 0x30, `1`, `2`, `3`, `4`, `5`, `6`, `7`, `8`, `9`
    case escape
    case space
    case returnKey
    case tab
    case leftShift, rightShift
    case leftControl, rightControl
    case leftOption, rightOption
    case upArrow, downArrow, leftArrow, rightArrow
    case comma, period, slash, semicolon, quote
    case leftBracket, rightBracket, backslash, minus, equal, grave
    case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
}

/// The modifier keys held during an event.
public struct KeyModifiers: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let shift = KeyModifiers(rawValue: 1 << 0)
    public static let control = KeyModifiers(rawValue: 1 << 1)
    public static let option = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
    public static let capsLock = KeyModifiers(rawValue: 1 << 4)
}

// MARK: - Pointer

/// A mouse button.
public enum MouseButton: Sendable, Hashable {
    case left
    case right
    case other(Int)
}

/// The state of the pointer.
public struct PointerState: Sendable {
    /// Position in view space, in points.
    public var position: SIMD2<Float>
    /// Movement since the previous frame, in points.
    public var delta: SIMD2<Float>
    /// Accumulated scroll since the previous frame.
    public var scroll: SIMD2<Float>
    /// Buttons currently held.
    public var buttonsDown: Set<MouseButton>

    public init() {
        position = .zero
        delta = .zero
        scroll = .zero
        buttonsDown = []
    }
}

// MARK: - Game pad

/// The state of one game controller.
public struct GamePadState: Sendable {
    /// The left stick, in `-1...1` per axis.
    public var leftStick: SIMD2<Float>
    /// The right stick, in `-1...1` per axis.
    public var rightStick: SIMD2<Float>
    /// The analog triggers, in `0...1`.
    public var leftTrigger: Float
    public var rightTrigger: Float
    /// Buttons currently held.
    public var buttonsDown: Set<UInt16>

    public init() {
        leftStick = .zero
        rightStick = .zero
        leftTrigger = 0
        rightTrigger = 0
        buttonsDown = []
    }

    public var isConnected: Bool { !(leftStick == .zero && rightStick == .zero && buttonsDown.isEmpty) }
}

// MARK: - Input state

/// A frame-coherent snapshot of every input device.
public struct InputState: Sendable {
    /// Keys held right now.
    public internal(set) var keysDown: Set<KeyCode>
    /// Keys that went down since the previous frame.
    public internal(set) var keysPressed: Set<KeyCode>
    /// Keys that came up since the previous frame.
    public internal(set) var keysReleased: Set<KeyCode>
    /// The modifier keys held right now.
    public internal(set) var modifiers: KeyModifiers
    /// The pointer.
    public internal(set) var pointer: PointerState
    /// The first connected game controller.
    public internal(set) var gamePad: GamePadState
    /// Whether any key, button, or trigger was engaged since the previous frame.
    public internal(set) var anyInputThisFrame: Bool

    public init() {
        keysDown = []
        keysPressed = []
        keysReleased = []
        modifiers = []
        pointer = PointerState()
        gamePad = GamePadState()
        anyInputThisFrame = false
    }

    /// Whether a key is held.
    public func isDown(_ key: KeyCode) -> Bool { keysDown.contains(key) }

    /// Whether a key went down this frame.
    public func wasPressed(_ key: KeyCode) -> Bool { keysPressed.contains(key) }

    /// Whether a key came up this frame.
    public func wasReleased(_ key: KeyCode) -> Bool { keysReleased.contains(key) }

    /// Whether a mouse button is held.
    public func isDown(_ button: MouseButton) -> Bool { pointer.buttonsDown.contains(button) }
}

// MARK: - Input source

/// Accumulates raw device events into a frame-coherent `InputState`.
///
/// The platform layer owns one of these and hands the game a fresh snapshot each
/// frame.
public final class InputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var state = InputState()
    private var pendingPressed: Set<KeyCode> = []
    private var pendingReleased: Set<KeyCode> = []
    private var pendingModifiers: KeyModifiers = []
    private var pendingPointer = PointerState()
    private var pendingGamePad = GamePadState()
    private var pendingAnyInput = false

    public init() {}

    public func keyDown(_ key: KeyCode, modifiers: KeyModifiers) {
        lock.lock()
        state.keysDown.insert(key)
        pendingPressed.insert(key)
        pendingModifiers = modifiers
        pendingAnyInput = true
        lock.unlock()
    }

    public func keyUp(_ key: KeyCode, modifiers: KeyModifiers) {
        lock.lock()
        state.keysDown.remove(key)
        pendingReleased.insert(key)
        pendingModifiers = modifiers
        lock.unlock()
    }

    public func mouseMoved(to position: SIMD2<Float>, delta: SIMD2<Float>) {
        lock.lock()
        pendingPointer.position = position
        pendingPointer.delta = delta
        lock.unlock()
    }

    public func mouseButton(_ button: MouseButton, down: Bool) {
        lock.lock()
        if down {
            pendingPointer.buttonsDown.insert(button)
            pendingAnyInput = true
        } else {
            pendingPointer.buttonsDown.remove(button)
        }
        lock.unlock()
    }

    public func scrolled(by delta: SIMD2<Float>) {
        lock.lock()
        pendingPointer.scroll += delta
        lock.unlock()
    }

    public func updateGamePad(_ pad: GamePadState) {
        lock.lock()
        pendingGamePad = pad
        if pad.isConnected { pendingAnyInput = true }
        lock.unlock()
    }

    /// Produces this frame's snapshot and clears the per-frame deltas.
    public func snapshot() -> InputState {
        lock.lock()
        defer { lock.unlock() }

        state.keysPressed = pendingPressed
        state.keysReleased = pendingReleased
        state.modifiers = pendingModifiers
        state.pointer = pendingPointer
        state.gamePad = pendingGamePad
        state.anyInputThisFrame = pendingAnyInput

        pendingPressed.removeAll()
        pendingReleased.removeAll()
        pendingPointer.delta = .zero
        pendingPointer.scroll = .zero
        pendingAnyInput = false

        return state
    }
}
