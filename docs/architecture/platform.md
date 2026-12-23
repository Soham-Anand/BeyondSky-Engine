# Platform Abstraction

## 1. Strategy

BeyondSky targets Apple platforms only. The platform layer therefore exists to serve two
purposes, not to become portable:

1. **Separate engine logic from AppKit/UIKit.** Game code must not import `AppKit`.
2. **Prepare for iOS.** macOS first, iOS second — but the seams exist from day one so
   that Phase 7 is an additive change rather than a rewrite.

There is **no** abstraction for platforms the engine will never target (Windows, Linux,
Web). Creating a portable abstraction for platforms you don't ship is speculative
generality, and it costs performance and clarity.

---

## 2. Module Split

```
BSPlatform/                 (portable protocols + value types — no OS imports)
├── Window.swift            protocol + WindowDescriptor
├── Display.swift           DisplayInfo, PixelFormat, refresh rate
├── Input/
│   ├── InputEvent.swift    normalized events
│   ├── InputDevice.swift
│   └── InputState.swift    per-frame snapshot of held keys/buttons
├── FileSystem.swift        protocol
├── Clipboard.swift         protocol
├── Process.swift           protocol
└── Services.swift          service registry

BSPlatform_macOS/          (macOS implementations)
├── MacWindow.swift         NSWindow + MTLCAMetalLayer
├── MacFileSystem.swift
├── MacClipboard.swift
├── MacInputTranslator.swift  CGEvent → InputEvent
├── MacGameController.swift   GameController → InputEvent
└── MacPerformance.swift      P/E core counts, thermal state
```

`BSPlatform` contains **no** `import AppKit`. This is enforced: the layering check also
verifies that `BSPlatform` does not import any OS framework that isn't available on every
target platform.

---

## 3. Window & Display

```swift
public protocol Window: AnyObject {
    var title: String { get set }
    var frame: Rect { get set }
    var scaleFactor: CGFloat { get }
    var backingScaleFactor: CGFloat { get }   // 1.0 or 2.0
    var isVisible: Bool { get set }
    var swapchain: SwapchainDescriptor? { get }
    func makeCurrent()
    func show()
    func close()
}
```

### macOS specifics

- `NSWindow` with a `CAMetalLayer`-backed `NSView` (`MTKView` is an option, but the engine
  uses a plain `CAMetalLayer` for full control over the drawable format and present timing).
- `CAMetalLayer.displaySyncEnabled = true` for vsync; the engine also supports
  `presentsWithTransaction` for latency control.
- Drawable format is negotiated at runtime: `bgra8Unorm_srgb` for SDR, and
  `bgra10_xr_srgb` (extended range) when the display reports HDR and
  `NSScreen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1.0`.
- `windowDidChangeBackingProperties` triggers a re-allocation of size-dependent resources.

### iOS specifics (Phase 7)

- `UIWindow` + `CAMetalLayer`, no resizable window.
- `UIWindowScene` lifecycle, `CADisplayLink` driving the frame loop.
- Thermal state monitoring (`ProcessInfo.thermalState`) to scale down resolution and
  shadow quality when the device is hot.

---

## 4. Input

### 4.1 Normalized events

```swift
public enum InputEvent: Sendable {
    case keyDown(KeyCode, modifiers: KeyModifiers)
    case keyUp(KeyCode, modifiers: KeyModifiers)
    case mouseMoved(pointer: Vec2, delta: Vec2)
    case mouseButtonDown(button: MouseButton, pointer: Vec2)
    case mouseButtonUp(button: MouseButton, pointer: Vec2)
    case scroll(Vec2)
    case gamepad(GamePadEvent)
    case touch(TouchEvent)
}
```

### 4.2 Frame snapshot

Rather than dispatching events, the input layer maintains a **state snapshot** rebuilt at
the start of each frame:

```swift
public struct InputState: Sendable {
    public var keysDown: Set<KeyCode>
    public var keysPressedThisFrame: Set<KeyCode>
    public var keysReleasedThisFrame: Set<KeyCode>
    public var pointerPosition: Vec2
    public var pointerDelta: Vec2
    public var buttonsDown: Set<MouseButton>
    public var gamepad: GamePadState
}
```

This makes gameplay code **frame-coherent**: a key press and a key hold are read the same
way every frame, with no event-queue races. Action-mapping ("WASD moves") happens above
this layer, in `BSECS` as an `InputSystem` that converts raw input into gameplay intents.

### 4.3 macOS translation

- `NSEvent` for keyboard and mouse, `CGEvent` for low-level gamepad and raw input.
- `GameController` framework for MFi and generic gamepads, with per-pad element state.
- Key repeat is **disabled** at the window level (`keyEquivalent` handling) because the
  engine drives its own repeat logic from `keysDown` + timing.

---

## 5. File System

```swift
public protocol FileSystem: Sendable {
    func exists(_ path: Path) -> Bool
    func read(_ path: Path) throws -> Data
    func write(_ data: Data, to path: Path) throws
    func list(_ path: Path) throws -> [Path]
    func createDirectory(_ path: Path) throws
    func attributes(_ path: Path) throws -> FileAttributes
}
```

Implementations are **synchronous** for reads under a threshold and provide an
`async` wrapper for large files, so that the game loop is never blocked by disk I/O.

`Path` is a lightweight value type (a `String` wrapper with normalization) — not a class,
so it can be stored in components without retain/release traffic.

---

## 6. Performance & System Services

`MacPerformance` exposes:
- `activePerformanceCoreCount` / `activeEfficiencyCoreCount` via
  `sysctlbyname("hw.perflevel0.physicalcpu")` / `hw.perflevel1.physicalcpu`.
- `thermalState` via `ProcessInfo.processInfo.thermalState`.
- `powerStateIsLowPowerModeEnabled` via `ProcessInfo.processInfo.isLowPowerModeEnabled`.

The engine scales quality automatically:
- Low Power Mode → shadow resolution halved, post-processing reduced, simulation fixed
  step lowered to 30 Hz.
- Thermal state `.serious`/`.critical` → resolution scale drops to 0.75× / 0.6×.

---

## 7. Platform Capability Matrix

| Feature | macOS | iOS (Phase 7) |
|---|---|---|
| Metal 3 | ✅ | ✅ |
| `bgra10_xr_srgb` HDR swapchain | ✅ (supported displays) | ✅ (limited) |
| Cascaded shadow maps | ✅ | ✅ |
| Compute shaders (skinning) | ✅ | ✅ |
| GameController | ✅ | ✅ |
| Multiple windows | ✅ | ❌ |
| File system access | ✅ (sandboxed) | ✅ (sandboxed) |
| Apple Silicon required | ❌ (Intel supported via feature levels) | ✅ |

---

## 8. Future Work

- **iOS host** (`BSApp_iOS`) — `UIApplication` delegate, `CADisplayLink` frame loop,
  touch input, safe-area handling.
- **Game controller** — full MFi support with haptics via `GCHapticEngine`.
- **Vision Pro** — `Metal` + `ARKit` for spatial; a `BSPlatform_visionOS` target would
  follow the same protocol shape.
