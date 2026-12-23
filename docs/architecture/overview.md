# Architecture Overview

## Purpose

BeyondSky is a real-time 3D game engine for Apple platforms. It exists to make it possible
to write a game entirely in Swift — with Swift's type system, ARC-free hot paths, value
semantics, and direct access to every framework Apple ships.

This document defines the shape of the engine: its pillars, its layering rules, the anatomy
of a frame, and the boundaries between modules. Deeper dives live alongside it.

---

## 1. Design Pillars

### P1 — Apple-native

Every runtime capability comes from an Apple framework. The engine does not wrap a
third-party renderer, physics library, or asset pipeline; it uses Metal, MetalKit, AppKit,
SwiftUI, AVFoundation, GameController, Accelerate, and `MetalPerformanceShaders`.

> "Native" here means *no abstraction tax for its own sake*. We still abstract where the
> abstraction earns its keep (see §4, the honest-abstraction rule), but the abstraction is
> always thin enough to see through to Metal.

### P2 — Data-oriented

The engine's performance story is a cache story. On Apple silicon the memory hierarchy is
wide and flat, but the L1/L2 budget is still small. Therefore:

- Component data lives in **columnar (SoA) storage** grouped by archetype.
- Bulk iteration walks **chunks** of 256 entities, so the hot loop touches as few cache
  lines as possible and sees contiguous data the compiler can vectorize.
- Entity handles are **8-byte** packed integers, not class references.
- Reference types appear only at system boundaries, never inside the simulation core.

### P3 — Explicit everything

No hidden allocation, no implicit synchronization, no hidden clock. The engine answers
three questions for every byte and every lock:

- **Who owns it?** A named allocator with a documented lifetime.
- **Who may touch it concurrently?** Declared by the type, enforced by the compiler.
- **When does it die?** `deinit` for objects, arena reset for frame temporaries, residency
  eviction for GPU memory.

### P4 — Determinism

Given the same seed and the same input stream, the simulation produces the same result, on
any Apple silicon device, at any frame rate. This is not an aspiration — it is a hard
requirement that shapes the timestep, the RNG, the iteration order of every container, and
the threading model.

### P5 — Degrade, don't crash

Recoverable errors are values (`BSResult`), not exceptions. Debug builds assert invariants
loudly; release builds log, substitute a safe value, and keep the frame alive. A crash in a
shipped game is a worse outcome than a missing particle.

---

## 2. Layering

Modules form a strict DAG. A module may import only from **strictly lower** layers.

```
  ┌──────────────────────────────────────────────────────────────┐
  │  L6  Product            BSApp  ·  BSEditor                   │  macOS host, editor
  ├──────────────────────────────────────────────────────────────┤
  │  L5  Presentation       BSRendering  ·  BSUI                │  pixels & runtime UI
  ├──────────────────────────────────────────────────────────────┤
  │  L4  Simulation         BSECS  ·  BSPhysics  ·  BSAnimation  │  state over time
  │                         BSAudio                              │
  ├──────────────────────────────────────────────────────────────┤
  │  L3  Content            BSAssets  ·  BSShaders              │  data in, GPU-ready out
  ├──────────────────────────────────────────────────────────────┤
  │  L2  Platform           BSPlatform  ·  BSSerialization      │  OS surface
  ├──────────────────────────────────────────────────────────────┤
  │  L1  Math                BSMath                              │  pure value types
  ├──────────────────────────────────────────────────────────────┤
  │  L0  Foundation          BSCore                              │  Result, Log, Clock, RNG
  └──────────────────────────────────────────────────────────────┘
```

**The layering rule, stated exactly:** for any module `M` at layer `L`, every import must
resolve to a module at layer `< L`. There are no exceptions, no `L5 imports L5` sideways
edges, and no cycles. `Scripts/check-layering.sh` parses all `import` statements across
`Sources/` and fails CI on violation.

Cross-layer communication is *pull*-based, never *push*-based: a lower layer exposes
protocols and callbacks, and a higher layer registers into them. The lower layer never
references a higher-layer type. This is why `BSPlatform` knows nothing about rendering, and
`BSECS` knows nothing about Metal.

---

## 3. The Honest-Abstraction Rule

Abstractions are a liability: they cost a dynamic dispatch, they leak, and they hide the
capability you actually need. So the engine only introduces an abstraction when **at least
two** of these hold:

1. Two genuinely different backends exist *today* (not hypothetically).
2. The abstraction is a **protocol with value semantics**, so it doesn't cost a heap
   allocation or a dynamic dispatch in the hot path.
3. The abstraction exists to *isolate change* in a third-party-ish dependency we can't
   control (e.g. a future non-Apple backend), and that isolation has been paid for.

A concrete example of what this means in practice: `BSRendering` does **not** define a
`GraphicsDevice` protocol with `MetalGraphicsDevice` and `FutureGraphicsDevice`
implementations. v1 ships exactly one backend. Instead it defines narrow value-typed
capability structs (`RenderCapabilities`, `PipelineStateDescriptor`) that *describe* Metal's
behavior so that feature-level branching is data, not branching on a backend enum.

---

## 4. Module Map (Summary)

Full detail in [module-map.md](module-map.md).

| Layer | Module | One-line responsibility |
|---|---|---|
| L0 | `BSCore` | Result type, logging, assertions, clock, deterministic RNG, allocators |
| L1 | `BSMath` | SIMD vectors, matrices, quaternions, transforms, bounds, frustum, color |
| L2 | `BSSerialization` | Binary reader/writer, versioning, bit packing, blob containers |
| L2 | `BSPlatform` | Window, display, input, filesystem, clipboard, process services |
| L3 | `BSShaders` | Metal library management, function lookup, reflection, variant caching |
| L3 | `BSAssets` | Asset registry, loaders, dependency graph, hot reload, cooking |
| L4 | `BSECS` | Entities, components, archetypes, chunked queries, systems, scheduling |
| L4 | `BSPhysics` | Broadphase, narrowphase, constraint solver, rigid bodies |
| L4 | `BSAnimation` | Skeletal skinning, pose evaluation, blend graphs |
| L4 | `BSAudio` | Voice management, buses, mixing, spatialization, streaming |
| L5 | `BSRendering` | Render graph, pipelines, mesh/texture binding, culling, lighting, post |
| L5 | `BSUI` | Retained-mode runtime UI: layout, scene graph, text, input routing |
| L6 | `BSApp` | macOS host: AppKit/MetalKit view, main loop, editor window |
| L6 | `BSEditor` | Inspector panels, asset browser, entity hierarchy, gizmos |

---

## 5. Frame Anatomy

A frame is a **fixed sequence of phases**, each owned by exactly one module. This is the
engine's central contract: nothing runs "whenever it feels like it."

```
 ┌──────────────────────────────────────────────────────────────────────┐
 │ 0  INPUT      BSPlatform    Poll devices → normalize → event queue   │  t0
 ├──────────────────────────────────────────────────────────────────────┤
 │ 1  SIMULATE   BSECS         Fixed-timestep steps: input → physics →   │
 │                            animation → gameplay → audio cues         │
 ├──────────────────────────────────────────────────────────────────────┤
 │ 2  PREPARE    BSRendering   Visibility build, culling, LOD, skinning │
 │               BSAnimation   dispatch                               │
 ├──────────────────────────────────────────────────────────────────────┤
 │ 3  RECORD     BSRendering   Render graph compile → command encode   │
 ├──────────────────────────────────────────────────────────────────────┤
 │ 4  SUBMIT     BSRendering   Commit → GPU → present                  │
 ├──────────────────────────────────────────────────────────────────────┤
 │ 5  UI         BSUI          Layout, hit-test, draw                   │
 │               BSEditor      (editor only)                           │
 └──────────────────────────────────────────────────────────────────────┘
```

Key invariants:

- **Phase 1 is fixed-step.** The simulation advances in constant `dt` (default 1/60 s),
  consuming accumulated real time. A slow frame produces multiple simulation steps (up to a
  clamp of 5) — never a variable `dt`. This is what makes P4 determinism possible.
- **Phase 1 may not read the wall clock.** Only the fixed `dt` and the simulation's own
  monotonic tick counter.
- **Phases 3 and 4 are split.** Command encoding happens without blocking on the GPU;
  submission presents the current frame while the previous one may still be in flight.
  The engine targets **2 frames of latency** by default, configurable.
- **Phase 5 runs after submission** so UI is never a frame late relative to gameplay.

### The tick model

```swift
// BSCore — the contract every host implements
public protocol GameHost: AnyObject {
    var frameClock: FrameClock { get }
    func run()
}
```

`FrameClock` accumulates real elapsed time, hands out fixed `dt` steps, and reports
`alpha` (the interpolation factor between the last two simulation states) so that
rendering can interpolate transform positions for smooth visuals at any refresh rate. On a
ProMotion display running at 120 Hz, the simulation still steps at 60 Hz, and the renderer
interpolates.

---

## 6. Error Handling Model

Three tiers, chosen by the nature of the failure:

| Tier | Mechanism | Use for |
|---|---|---|
| **Expected failure** | `BSResult<T, BSError>` returned | File missing, asset corrupt, shader compile error |
| **Invariant violation** | `precondition` in debug, logged + substituted in release | Index out of range, illegal state transition |
| **Unrecoverable** | `fatalError` | Engine misconfiguration detected at startup (e.g. no Metal device) |

`BSError` is a type-erased error wrapper (`BSError` struct with a `kind` enum + message)
so that errors can cross module boundaries without every module depending on every other
module's error enum.

No `throws` on any hot-path API. Errors are returned as values so the hot path stays
branch-predictable and allocation-free.

---

## 7. Memory Ownership

| Class | Owner | Lifetime | Allocator |
|---|---|---|---|
| Simulation state | `World` | Application | ARC / pools |
| Frame temporaries | `FrameArena` | One frame | Bump allocator, reset per frame |
| GPU resources | `ResourceRegistry` | Until evicted | `MTLHeap` residency budget |
| Asset bytes | `AssetCache` | Until invalidated | `mmap` of cooked container |
| Logs & telemetry | `DiagnosticHub` | Application | Ring buffers |

The **frame arena** is the key idea. Anything that would otherwise allocate during a frame —
visibility lists, culling results, draw batches, animation pose buffers — is allocated from
a bump arena that is reset at the top of each frame. This makes per-frame allocation
essentially free and removes the GC-like pause behaviour of a naive design.

---

## 8. Threading at a Glance

```
        Main Thread (MainActor)
        ├─ input polling, UI layout, system scheduling, presentation
        └─ never blocks on the GPU
                    │
    ┌───────────────┼───────────────────────────┐
    │               │                           │
 Job Threads     Render Thread              I/O Threads
 (4P cores)      (command encode/submit)     (asset decode, disk)
    │               │                           │
    └───────────────┴───────────────────────────┘
                    │
             World (simulation state)
```

Details, including how the job system maps onto heterogeneous P/E cores and how Swift 6
strict concurrency is satisfied, are in [concurrency.md](concurrency.md).

---

## 9. Performance Targets

At 1920×1080 on Apple M-series, targeting 60 Hz with a 16.6 ms frame budget:

| Phase | Budget | Notes |
|---|---|---|
| Input | 0.3 ms | Hardware events already batched by the OS |
| Simulation | 3.0 ms | Scales with entity count; job-parallel |
| Prepare (culling, skinning) | 2.0 ms | GPU skinning offloads work |
| Record + Submit | 2.5 ms | CPU-side encode only |
| GPU | ≤ 16.0 ms | Concurrent with the next frame's CPU work |
| UI | 1.0 ms | Only if the UI is visible |

These are hard budgets the engine measures itself against; `BSApp` exposes a live
frame-timing overlay. See [performance.md](performance.md).

---

## 10. Related Documents

- [Module Map](module-map.md) — per-module responsibilities and public API
- [ECS Design](ecs.md) — the simulation core
- [Rendering](rendering.md) — the presentation core
- [Assets](assets.md) — content pipeline
- [Concurrency](concurrency.md) — isolation and the job system
- [Platform](platform.md) — macOS/iOS split
- [Naming Conventions](naming-conventions.md)
- [Performance](performance.md)
- [Roadmap](../roadmap.md)
