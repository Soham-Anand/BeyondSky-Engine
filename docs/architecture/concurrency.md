# Concurrency Model

Swift 6 strict concurrency is not a feature the engine opts into — it is a **constraint the
engine is designed around**. Every shared piece of state in BeyondSky has a declared
isolation, and the compiler enforces it.

---

## 1. The Isolation Vocabulary

```swift
public enum Isolation {
    case mainActor        // UI, AppKit, anything touching the main run loop
    case simulationActor  // world state — a dedicated serial actor
    case renderActor      // render graph, command encoding
    case ioActor          // asset decode, disk I/O
    case concurrent       // value-semantic data, safe to share freely
}
```

The engine uses **`actor` isolation** for the three long-lived services, and **`Sendable`
value types** for everything else.

### The three core actors

| Actor | Owns | Runs on |
|---|---|---|
| `SimulationActor` | `World`, systems, simulation state | A dedicated thread |
| `RenderActor` | `RenderGraph`, `ResourceRegistry`, pipelines | A dedicated thread |
| `MainActor` | `BSApp` UI, editor, input window | The main thread |

Why an actor for simulation rather than a plain class with a lock? Because an actor gives
you:
- Exhaustive isolation checks at compile time.
- **Hop-based scheduling** for free — you can `await` a physics step without a manual
  queue.
- No accidental data races even when code grows.

---

## 2. The M-Series Core Topology Problem

Apple silicon CPUs are **heterogeneous**: performance cores (P) and efficiency cores (E).
On an M4 (as on the M1/M2/M3), there are 4 P-cores and 6 E-cores.

Naïve thread pools are a disaster here:

- If a worker thread lands on an E-core, it runs at roughly **half** the throughput of a
  P-core, and the last-finishing worker determines the frame time. One straggler on an
  E-core can cost 30–50% of the frame budget.
- If the OS migrates your hot worker to an E-core mid-frame, performance changes
  frame-to-frame.

### The Job System's answer

`JobSystem` is a **custom work-stealing thread pool** built on `DispatchQueue` with
explicit QoS and, where available, `pthread_set_qos_class_self_np` hints.

**Policy:**

| Work class | QoS | Core preference |
|---|---|---|
| `.interactive` (UI, late frame work) | `userInteractive` | P-core only |
| `.simulation` (ECS jobs) | `userInitiated` | P-core preferred, E-cores as spillover |
| `.bulk` (asset decode, compression) | `utility` | E-core preferred |

**Mechanisms used, in order of preference:**

1. **`DispatchQueue` QoS classes.** `userInteractive` queues are scheduled on P-cores by
   the OS. This is the main lever and it costs nothing.
2. **Worker count selection.** The simulation worker pool is sized to
   `min(activePerformanceCoreCount, ...)`, discovered at startup via
   `sysctlbyname("hw.perflevel0.physicalcpu")` (available on macOS 12+). E-cores are used
   for spillover work and for the bulk pool.
3. **Task affinity for critical work.** The frame's final join step is executed on the
   main actor at `userInteractive` QoS so the OS places it on a P-core.
4. **Thread pinning is deliberately avoided.** Pinning threads to cores breaks the OS's own
   migration decisions and is not portable to iOS. Instead, the engine *biases* QoS and
   measures.

**Consequence for the design:** any parallel section must be **work-stealing**, not
statically partitioned. If one chunk is 10× the cost of the others, a statically
partitioned pool stalls on the slowest worker, while work stealing redistributes it.

---

## 3. The Job System

```swift
public final class JobSystem: Sendable {
    public func parallelFor<C: ChunkProtocol>(
        _ chunks: C,
        priority: JobPriority = .simulation,
        _ body: @Sendable (C.Element) -> Void
    )
}
```

**Design:**

- **Work-stealing deque per worker.** Each worker has a local deque; idle workers steal
  from their neighbours. This is the same algorithm used by Swift concurrency's own task
  executor and by TBB.
- **Batching.** Small tasks are grouped so that a worker doesn't pay task overhead per
  chunk. Target batch size is calibrated at startup by measuring dispatch latency.
- **No allocation in the hot path.** Job descriptors live in a preallocated ring buffer.
- **Structured by default.** `parallelFor` is a *scope*: the caller waits, and the scope
  guarantees all work is complete before returning. No fire-and-forget races.

**Why not just use `TaskGroup`?** Swift's structured concurrency is excellent and *is* used
where it fits — the engine does use `async`/`await` for the asynchronous, I/O-shaped work
(asset loading, shader compilation). But for **tight, millisecond-scale, CPU-bound,
data-parallel** work, a custom pool wins:

- Swift task scheduling has per-task overhead (a few hundred nanoseconds) that matters at
  200-chunk granularity.
- Task groups don't expose work-stealing locality the same way.
- We need P/E core placement control that `Task` priorities don't map onto.

The rule: **structured concurrency for async work; the job system for parallel CPU work.**
The boundary is drawn at "does this operation block on I/O or a lock?" — if yes, use
`async`; if no, use the job system.

---

## 4. ECS Parallelism Without Races

The ECS's safety story rests on a single rule:

> **Two systems may run concurrently only if their accessed component types are disjoint.**

The scheduler enforces this:

```swift
public struct AccessSet: Sendable, Hashable {
    public var reads: Set<ComponentTypeID>
    public var writes: Set<ComponentTypeID>
}
```

At schedule-build time, the scheduler computes a conflict graph over all systems. Systems
with conflicting access sets are placed in the same serial group, ordered by their
declared `before`/`after` constraints. Systems with disjoint access sets run concurrently.

**The memory-safety argument:** if system A writes component type `T` and system B reads
component type `T`, the scheduler serializes them, so no two threads ever access the same
column concurrently. If A writes `T` and B writes `U`, they are different columns in
different archetypes — genuinely different memory. (Two different columns can be in the
same cache line only if the allocation places them adjacently; columns are 64-byte aligned
and separately allocated, so this cannot happen.)

**The `UnsafeMutableBufferPointer` problem.** Component columns are exposed to systems as
raw pointers, which are not `Sendable` under Swift 6. The engine resolves this with a
narrow, auditable escape hatch:

```swift
public struct ComponentSpan<T: Component>: @unchecked Sendable {
    @usableFromInline let base: UnsafeMutableBufferPointer<T>
    @usableFromInline let count: Int
    // Invariant: the caller must hold exclusive access for the duration of the span.
}
```

The `@unchecked Sendable` is confined to this one type, and the invariant is enforced by
the scheduler's conflict analysis. This is the *only* `@unchecked Sendable` in the
simulation layer, and it is a deliberate, documented trade: raw pointer access is what
makes the columnar iteration fast, and the safety guarantee comes from the scheduler
rather than from the compiler.

---

## 5. Rendering Concurrency

| Thread | Work |
|---|---|
| Main | Input, UI layout, present |
| Simulation actor | ECS steps, physics, animation |
| Render actor | Visibility build, graph compile, command encoding |
| I/O actor | Asset decode, file reads |

The render actor consumes simulation state through **double-buffered snapshots**, not
locks:

```swift
// Simulation publishes an immutable snapshot; rendering reads the previous one.
let snapshot = await simulationActor.publishRenderSnapshot()
await renderActor.enqueue(snapshot)
```

Publishing a snapshot must not allocate per frame, so snapshots are recycled through a
pool of preallocated buffers. Because the simulation is deterministic and fixed-step, the
snapshot for frame *N* is fully reproducible.

This "publish/consume with double buffering" pattern replaces what would otherwise be
lock contention between simulation and rendering. The cost is one frame of latency in the
gameplay→render path, which is invisible at 60 Hz and acceptable.

---

## 6. The Frame Loop

```swift
@MainActor
func frame() {
    let now = clock.mark()
    let steps = clock.accumulate(to: now)

    for _ in 0..<steps {
        Task { await simulationActor.step(dt: fixedDT) }   // serialized by the actor
    }

    Task { await renderActor.render(alpha: clock.alpha) }
}
```

Actually, the shipped implementation avoids `Task` per frame (task allocation per frame is
wasteful). The real loop uses a **dispatch-based** pump:

```swift
private let simulationQueue = DispatchQueue(label: "beyondsky.simulation", qos: .userInitiated)
private let renderQueue = DispatchQueue(label: "beyondsky.render", qos: .userInitiated)

func frame() {
    simulationQueue.async { self.simulationActor.stepNonAsync(dt: self.fixedDT) }
    renderQueue.async { self.renderActor.renderNonAsync(alpha: self.alpha) }
}
```

with the actors used for their *compile-time* isolation guarantees and the queues used for
the actual scheduling. The engine's rule: **actors define ownership; queues define
timing.**

---

## 7. Rules of Thumb

1. **Never** mutate simulation state from the render thread. Rendering reads snapshots.
2. **Never** read the wall clock inside simulation. Use the fixed `dt` and tick counter.
3. **Never** use `Task.detached` for CPU-bound parallel work. Use the job system.
4. **Never** share a class instance across actors without a deliberate `Sendable` wrapper
   or actor isolation.
5. Prefer `Sendable` structs. If you need a reference type, make it an actor or give it an
   explicit lock with a documented invariant.
6. Prefer `withTaskGroup` for I/O-shaped parallelism (loading 20 assets) and `parallelFor`
   for CPU-shaped parallelism (updating 50k transforms).

---

## 8. Verification

- The engine builds in **Swift 6 language mode** with `SWIFT_STRICT_CONCURRENCY = complete`
  and `-warnings-as-errors` in CI.
- `Scripts/check-concurrency.sh` greps for banned patterns:
  `Task.detached`, `DispatchQueue.global()` in engine code, `@unchecked Sendable` outside the
  allow-list, and `nonisolated(unsafe)`.
- `Tests/BSConcurrencyTests.swift` runs the simulation and render actors concurrently under
  Thread Sanitizer.
