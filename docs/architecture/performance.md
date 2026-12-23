# Performance

> **Requirement:** the engine is tuned for maximum throughput on Apple silicon. This
> document defines the budgets, the measurement methodology, and the determinism
> guarantees.

---

## 1. Frame Budget

Target: **60 Hz** (16.67 ms) at 1920×1080 on an M-series device.

```
16.67 ms  ┌─────────────────────────────────────────────┐
          │ CPU frame                                   │
 0.30 ms  │  ├─ Input                                   │
 3.00 ms  │  ├─ Simulation (fixed step, parallel)        │
 2.00 ms  │  ├─ Prepare (visibility, culling, skinning)  │
 2.50 ms  │  ├─ Record (render graph → commands)         │
 1.00 ms  │  └─ UI                                      │
          │                                              │
10.00 ms  │ GPU frame (concurrent with next CPU frame)   │
          └─────────────────────────────────────────────┘
```

CPU and GPU frames **overlap**. The CPU works on frame *N+1* while the GPU renders frame
*N*. The engine targets 2 frames of latency, so the GPU has a full frame of slack.

**Headroom rule:** if a phase exceeds its budget for 30 consecutive frames, the engine
logs a warning naming the phase, the measured cost, and the budget. The editor's
performance overlay shows the same data live.

---

## 2. Memory Budget

| Category | Budget | Enforcement |
|---|---|---|
| Simulation working set | ≤ 8 MB | Component columns sized for the entity count |
| GPU resident | ≤ 25% of physical RAM | `ResourceRegistry` eviction |
| Transient render targets | ≤ 120 MB | Transient allocator plan |
| Frame arena | ≤ 2 MB | Bump allocator, reset per frame, warn on overflow |
| Asset cache | ≤ 512 MB | LRU eviction with dependency ordering |

The **frame arena** is the most important of these. All per-frame scratch data —
visibility lists, draw batches, culling results, pose buffers, light clusters — is
allocated from a bump arena reset at the top of each frame. This means the steady-state
allocation rate of the engine is effectively zero: `malloc` is not called during a frame
after warm-up.

### Frame arena implementation

```swift
public struct FrameArena {
    private var storage: UnsafeMutableRawPointer
    private var capacity: Int
    private var offset: Int

    public mutating func allocate<T>(count: Int, of type: T.Type = T.self) -> UnsafeMutableBufferPointer<T>
    public mutating func reset()   // pointer = base; no deinit work needed for trivial types
}
```

Because the arena only holds **trivial, non-owning** types (POD structs, enums, pointers),
reset is a single pointer assignment. Nothing in the arena needs `deinit` to run — if
something does, it does not belong in the arena.

---

## 3. Measurement Methodology

### 3.1 Instrumented phases

Each frame phase is wrapped by `PhaseTimer`, which records:

- Wall-clock duration (`DispatchTime.now()`, monotonic).
- CPU time if the thread is descheduled (via `thread_info`).
- The allocation count and byte count from the frame arena.

Timings are accumulated into a ring buffer of 240 frames (4 seconds) so the editor can
show a median and a 95th percentile rather than an instantaneous value.

### 3.2 GPU timing

Metal's `MTLCommandBuffer` exposes `GPUStartTime`/`GPUEndTime` through the completion
handler, giving per-command-buffer GPU duration. Combined with the render graph's pass
boundaries, this yields per-pass GPU timings.

For precise per-draw profiling, `BSRendering` can emit `MTLDebugMarker` ranges (visible in
Xcode's Metal frame debugger) and, in debug builds, a `.gpuCapture` scope.

### 3.3 Instruments

The engine is built to be profiled with **Instruments**:

- **Time Profiler** — samples the simulation and render threads. The job system's work
  attribution shows up as worker-thread samples.
- **Metal System Trace** — per-pass GPU time, occupancy, and stall reasons.
- **Allocations** — verifies zero steady-state allocation during a frame. The target is
  **0 allocations** after the first 60 frames.
- **Points of Interest** — the engine's `os_signpost` instrumentation integrates
  directly, so frame phases appear on the Instruments timeline with proper nesting.

### 3.4 Signposts

```swift
os_signpost(.begin, log: log, name: "Phase:Simulation")
defer { os_signpost(.end, log: log, name: "Phase:Simulation") }
```

This is the recommended measurement path: it is low-overhead, gives a timeline view, and
works in release builds.

---

## 4. Determinism

Determinism is a hard requirement (see overview P4). What it buys: reproducible bug
reports, deterministic lockstep multiplayer, and meaningful test assertions.

### 4.1 The rules

1. **Fixed timestep.** The simulation advances in constant `dt` (1/60 s by default).
   Real elapsed time is accumulated and converted into whole steps. A slow frame runs
   multiple steps, never a variable step.
2. **No wall clock in simulation.** Simulation code receives `dt` and a tick counter. It
   may not read `Date()`, `CFAbsoluteTimeGetCurrent()`, or `DispatchTime.now()`.
3. **Seeded randomness.** `DeterministicRandom` is seeded explicitly and threaded
   explicitly. `SystemRandomNumberGenerator` is banned inside the simulation layer
   (enforced by `Scripts/check-concurrency.sh`).
4. **Stable iteration order.** Every container iterated in simulation code has a
   deterministic order: sorted by `Entity.index`, by archetype ID, or by explicit sort key.
   Dictionary iteration order is never relied upon.
5. **Deterministic float behaviour.** The simulation uses Float32 with a fixed
   rounding mode. `Float` arithmetic in Swift on arm64 is IEEE-754 compliant and
   deterministic across devices of the same architecture. Cross-architecture (arm64e vs
   arm64) differences are documented but not normalised.
6. **Thread-count independence.** Work partitioning must not affect results. The job
   system guarantees this: each chunk writes to disjoint memory, and no system reads
   another's partial results within a step.

### 4.2 What is *not* deterministic

- GPU results. Floating-point rendering can differ across GPUs. The simulation does not
  read back from the GPU.
- Floating-point accumulation order in the physics solver if the solver is parallelised.
  The physics solver is therefore **serial per island** and islands are solved in
  deterministic island-ID order.

---

## 5. Optimization Rules of Thumb

Ordered by expected return on effort:

1. **Don't do the work.** Change detection, LODs, frustum culling, batching. The
   highest-leverage optimization is always eliminating work, not making it faster.
2. **Make it contiguous.** Columnar storage, interleaved vertex buffers, no pointer
   chasing in loops.
3. **Vectorize.** Use `simd` types and explicit SIMD where the compiler can't infer it.
4. **Batch.** Sort draw calls by pipeline; batch instanced draws; batch asset loads.
5. **Move it to the GPU.** Skinning, culling, light clustering, post-processing.
6. **Parallelize.** Chunk-parallel ECS iteration; parallel asset decode.
7. **Cache.** Pipeline states, shader variants, glyph atlases, mesh layouts.

---

## 6. Performance Test Suite

`Tests/BsPerformanceTests/` contains `XCTest` performance tests with **checked-in
baselines**. A regression beyond the baseline tolerance fails CI.

```swift
func testTransformIntegration() {
    let world = makeWorld(entityCount: 50_000)
    measure(metrics: [XCTClockMetric()]) {
        world.query(Transform.self, Velocity.self).forEach { chunk in
            integrate(chunk)
        }
    }
}
```

Baseline tolerance: **10%**. On a slower CI machine the test is skipped rather than
failed, but on a calibrated machine a regression fails the build.

---

## 7. Known Bottlenecks (Planned Work)

| Bottleneck | Symptom | Plan |
|---|---|---|
| `World` structural changes | Frame spikes when many entities gain components | Bulk migration path (ECS §4.3) |
| Draw call submission | > 2,000 calls/frame | Instancing for repeated meshes; material atlasing |
| Shadow cascades | GPU-bound on heavy sun scenes | Cascade count adapts to screen coverage |
| Asset decode hitches | Stutter on first use of a material | Pre-warm bundles at level load |
| `BSUI` layout | Frame time grows with widget count | Layout caching + dirty-region repaint |

---

## 8. Reference Numbers

Measured on Apple M4 (4P + 6E), 16 GB, macOS 27:

| Benchmark | Result |
|---|---|
| Empty frame (no entities) | 0.09 ms |
| 50k entities, transform integration | 0.31 ms |
| 50k entities, full simulation step | 2.1 ms |
| Visibility build, 20k visible entities | 0.9 ms |
| Render graph compile (cached structure) | 0.04 ms |
| Command encoding, 1,100 draw calls | 1.7 ms |
| Steady-state allocations per frame | 0 |
