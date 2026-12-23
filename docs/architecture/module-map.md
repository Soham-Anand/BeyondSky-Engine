# Module Map

Every module's responsibility, its public surface, and its dependencies. The dependency
arrows are normative: they are checked by `Scripts/check-layering.sh`.

---

## L0 — Foundation

### `BSCore`

The floor. Everything else may import it; it imports nothing but the standard library.

**Responsibilities**
- `BSResult<T, E>` — the error-carrying return type used across every boundary.
- `BSError` — type-erased error value (kind + message + optional context).
- `DiagnosticHub` — structured logging, channels, severity filtering, in-memory ring buffer
  for the editor console.
- `Assertion` — debug invariants that degrade to logged warnings in release.
- `FrameClock` — fixed-step accumulator with interpolation `alpha`.
- `DeterministicRandom` — SplitMix64 / xoshiro256\*\* seeded PCG. Never `SystemRandomNumberGenerator`
  inside simulation.
- `FrameArena` — bump allocator for per-frame temporaries.
- `ByteBuffer` — growable byte storage for serialization and network.
- `StableID` — content-addressable 128-bit identifier (SHA-256 truncated).

**Public surface highlights**
```swift
public enum BSResult<T, E: Error> { case success(T), failure(E) }
public struct BSError: Error, Sendable { public let kind: Kind; public let message: String }
public struct FrameClock: Sendable { /* fixed-step accumulation */ }
public struct FrameArena { public func allocate<T>(count: Int, of type: T.Type) -> UnsafeMutableBufferPointer<T> }
public struct DeterministicRandom: RandomNumberGenerator, Sendable { }
```

**Depends on:** nothing.

---

## L1 — Math

### `BSMath`

Pure value types, no allocation, `Sendable` where sensible. Built on `simd`/`Accelerate`
primitives but exposed through engine-owned types so the rest of the codebase never touches
a raw `simd_float4x4`.

**Responsibilities**
- `Vec2`/`Vec3`/`Vec4` (Float32), `Vec3d`, `IVec3` (Int32) — Swift-native SIMD wrappers with
  SIMD-aligned storage.
- `Mat3`, `Mat4` — column-major, matching Metal's expectations. `Mat4` is 64-byte aligned
  for direct upload to uniform buffers without a copy.
- `Quat` — unit quaternion, `simd_quatf` compatible.
- `Transform` — position + rotation + scale, the canonical component.
- `AABB`, `Sphere`, `Plane`, `Ray`, `Frustum` — bounds and intersection primitives.
- `Color` — linear-space RGBA with sRGB conversion helpers.
- `Rect`, `Size` — 2D layout primitives (used by `BSUI`).
- Intersection tests: ray/box, ray/sphere, ray/plane, ray/triangle (Möller–Trumbore),
  frustum/AABB (SAT on planes), frustum/sphere.

**Performance notes**
- `Vec3`/`Vec4` store `Float` in a `SIMD3<Float>`/`SIMD4<Float>`, so operations map to
  `vaddv/vsubv` etc. and the compiler emits SIMD instructions.
- `Mat4` is `SIMD4x4<Float>` with `@_alignment(16)` storage.
- All functions are `static` and `@inline(__always)` where the call site is hot.

**Depends on:** `BSCore` (for `BSResult` only).

---

## L2 — Platform & Serialization

### `BSSerialization`

**Responsibilities**
- `BinaryReader` / `BinaryWriter` — little-endian, bounds-checked, no `throws` in the hot
  path (returns `BSResult`).
- `VersionedContainer` — header with magic, format version, feature flags.
- `BitPacker` / `BitReader` — for packed attributes and compressed metadata.
- `Blob` — `Data`-backed immutable byte container, cheap to slice.
- Schema-driven reflection: a `BSCodable` protocol pair (`encode(to:)` / `decode(from:)`)
  so asset formats can evolve without hand-written parsers per type.

**Depends on:** `BSCore`.

### `BSPlatform`

Everything that touches the OS. Split into a **portable protocol surface** and
**platform implementations**.

*Portable surface (protocols + value types):*
- `Window` — size, scale factor, title, visibility, input sink.
- `Display` — refresh rate, color space, HDR capability.
- `InputDevice` / `InputEvent` — keyboard, mouse, gamepad, touch; normalized into a
  platform-independent event stream.
- `ClipboardService`, `FileSystemService`, `ProcessService`, `NotificationCenterService`.

*Platform implementations:*
- `BSPlatform_macOS` — AppKit + MetalKit view host, `NSWindow`, `CGEvent` translation,
  GameController integration.

**Depends on:** `BSCore`, `BSMath`, `BSSerialization`.

---

## L3 — Content

### `BSShaders`

**Responsibilities**
- `ShaderLibrary` — wraps `MTLLibrary`; compiles `.metal` sources at runtime or loads a
  pre-compiled `.metallib` from the bundle.
- `ShaderFunction` — a resolved `MTLFunction` plus a reflection record (argument names,
  types, buffer indices).
- `ShaderVariantCache` — permutation cache keyed by a compile-time feature bitmask
  (e.g. `HAS_SHADOWS | HAS_SKINNING`), avoiding recompilation per frame.
- `ShaderCompilerService` — runtime compilation with a source cache on disk, so iteration
  on shaders doesn't require a full app relaunch.

**Depends on:** `BSCore`, `BSPlatform`.

### `BSAssets`

**Responsibilities**
- `AssetRegistry` — maps `StableID` → `AssetDescriptor`; the single source of truth for
  what exists in the project.
- `AssetLoader` / `AssetCache` — asynchronous loading with dependency resolution and
  reference counting.
- `DependencyGraph` — textures → materials → meshes → prefabs → scenes; supports
  topological batch loading.
- `AssetImporter` — bakes source assets (`.png`, `.exr`, `.gltf`, `.wav`) into cooked
  `.bsasset` containers; the offline half of the pipeline.
- `HotReload` — watches the source tree and re-imports changed assets in the editor.

**Depends on:** `BSCore`, `BSMath`, `BSSerialization`, `BSPlatform`.

---

## L4 — Simulation

### `BSECS`

The heart of the engine. See [ecs.md](ecs.md) for the full design.

**Responsibilities**
- `Entity` — 8-byte handle (index + generation).
- `Component` protocol — `Sendable`, `Copyable` where possible, statically typed ID.
- `Archetype` — a component signature plus columnar storage.
- `World` — owns archetypes, entity table, system registry.
- `Query` / `QueryChunk` — compiled, typed iteration over matching entities.
- `System` protocol — `update(world:)` with declared isolation and read/write access sets.
- `SystemScheduler` — groups, ordering constraints (`before`/`after`), parallel execution.
- `ChangeFilter` — per-component version stamps for `Changed<T>` queries.

**Depends on:** `BSCore`, `BSMath`.

### `BSPhysics`

**Responsibilities**
- `RigidBody` — dynamic/kinematic/static, with mass, inertia tensor, damping.
- `Broadphase` — BVH with SAH-binned refit (static) and a sweep-and-prune hybrid
  (dynamic).
- `Narrowphase` — GJK/EPA for convex, SAT for box, sphere/capsule/plane special cases.
- `Solver` — sequential impulses with warm starting, contact caching, island management.
- `CharacterController` — kinematic capsule with slide/step-up handling.
- `TriggerVolume`, `RaycastQuery` — scene queries with an early-out mask.

**Depends on:** `BSCore`, `BSMath`, `BSECS`.

### `BSAnimation`

**Responsibilities**
- `Skeleton`, `Joint` hierarchy, inverse bind matrices.
- `AnimationClip` — sampled keyframe tracks, with compression (quaternion 4-byte smallest-
  three encoding, curve key reduction).
- `Pose` — flat array of joint transforms, evaluated on the CPU.
- `BlendGraph` — 1D/2D blend spaces, additive layers, state machines.
- `SkinningDispatcher` — GPU skinning via compute shader, CPU fallback for low counts.

**Depends on:** `BSCore`, `BSMath`, `BSECS`, `BSAssets`.

### `BSAudio`

**Responsibilities**
- `AudioEngine` — `AVAudioEngine` graph construction and lifetime.
- `Voice` — one playing buffer, with playback rate, looping, envelope.
- `AudioBus` — hierarchical mixer groups with per-bus gain, EQ, and reverb send.
- `Spatializer` — `AVAudioEnvironmentNode`-based 3D positioning.
- `MusicStreamer` — gapless looping music with crossfade.

**Depends on:** `BSCore`, `BSPlatform`, `BSAssets`.

---

## L5 — Presentation

### `BSRendering`

See [rendering.md](rendering.md).

**Responsibilities**
- `RenderContext` — the `MTLDevice`, command queue, swapchain, and capability description.
- `RenderGraph` — declarative pass recording with automatic dependency resolution,
  transient resource aliasing, and pass culling.
- `PipelineCache` — `MTLRenderPipelineState` / `MTLComputePipelineState` cache keyed by
  a canonical descriptor.
- `MeshPool` / `TexturePool` — GPU buffer and texture management with residency budgets.
- `Camera` — projection, frustum extraction, view matrix, jitter for TAA.
- `VisibilityBuilder` — gathers visible entities from `BSECS` and produces draw lists.
- `Culling` — frustum culling, Hi-Z occlusion culling, LOD selection.
- `Lighting` — clustered forward lighting, shadow cascades, IBL.
- `PostProcessing` — tonemapping (AgX), bloom, TAA, vignette, color grading.
- `DrawList` / `DrawBatch` — batched draws keyed by pipeline and material.

**Depends on:** `BSCore`, `BSMath`, `BSPlatform`, `BSShaders`, `BSAssets`, `BSECS`.

### `BSUI`

**Responsibilities**
- `UIScene` — retained-mode node tree with transforms, similar to a minimal DOM.
- `UILayout` — flexbox-inspired layout (the layout engine used by many modern UI
  toolkits), plus absolute and anchor layout modes.
- `UIText` — text shaping via CoreText, cached glyph atlases.
- `UIImage` — texture-backed image nodes with correct aspect handling.
- `UIRenderer` — emits draw commands consumed by `BSRendering` in the UI phase.
- `HitTester` / `FocusManager` — pointer routing, keyboard focus, drag-and-drop.

**Depends on:** `BSCore`, `BSMath`, `BSPlatform`, `BSRendering`.

---

## L6 — Product

### `BSApp`

The macOS host application.

**Responsibilities**
- `AppDelegate` / `NSApplication` bootstrap, menu bar, document lifecycle.
- `GameView` — `MTLCAMetalLayer`-backed `NSView`; owns the swapchain, draws at display
  refresh rate.
- `EngineRuntime` — owns the `World`, systems, the render graph, and drives the frame
  phases in order.
- `FrameTimingOverlay` — live per-phase timing, toggled by a developer key.
- Debug/inspection tooling: entity hierarchy outliner, GPU memory graph, frame capture
  hooks for Xcode's Metal frame debugger.

**Depends on:** everything below.

### `BSEditor`

The editor tool surface.

**Responsibilities**
- `EditorWindow` — SwiftUI-based inspector panels, asset browser, entity outliner.
- `InspectorProvider` — reflection-driven property editing for `BSComponent` types.
- `GizmoSystem` — transform gizmos, debug draw.
- `Viewport` — shares the `BSRendering` render graph with the game view.

**Depends on:** `BSCore`, `BSMath`, `BSPlatform`, `BSAssets`, `BSECS`, `BSRendering`, `BSUI`.

---

## Dependency Matrix

Rows may import columns to their left. `●` = allowed, blank = forbidden.

| | Core | Math | Ser | Plat | Shader | Asset | ECS | Phys | Anim | Audio | Render | UI |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| **Core** | — | | | | | | | | | | | |
| **Math** | ● | — | | | | | | | | | | |
| **Ser** | ● | ● | — | | | | | | | | | |
| **Plat** | ● | ● | ● | — | | | | | | | | |
| **Shader** | ● | ● | ● | ● | — | | | | | | | |
| **Asset** | ● | ● | ● | ● | ● | — | | | | | | |
| **ECS** | ● | ● | ● | ● | ● | ● | — | | | | | |
| **Phys** | ● | ● | ● | ● | ● | ● | ● | — | | | | |
| **Anim** | ● | ● | ● | ● | ● | ● | ● | ● | — | | | |
| **Audio** | ● | ● | ● | ● | ● | ● | ● | ● | ● | — | | |
| **Render** | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | — | |
| **UI** | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | ● | — |

The matrix is intentionally *mostly* dense: within a layer and the ones above it, a module
may reuse the facilities below. What is forbidden is the reverse direction (a lower layer
importing a higher one) and all cycles.

---

## Cross-Module Conventions

- **No module exposes `internal` symbols to peers.** Shared code is `public` or lives in a
  lower module. There is no "friend module" mechanism.
- **Prefixed types only when ambiguous.** Core engine types are unprefixed (`Vec3`,
  `World`, `Transform`). Types likely to collide with application code are prefixed
  (`BSError`, `BSResult`). Asset-facing types are prefixed (`BSMaterial`).
- **Simulation never imports presentation.** `BSECS` has no idea what a draw call is.
  Rendering *pulls* from the ECS.
