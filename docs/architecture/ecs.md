# ECS Design

> **Requirement:** the ECS must be the fastest reasonable option on Apple silicon, regardless
> of implementation cost. This document explains the storage model chosen to satisfy that,
> and the trade-offs accepted to get there.

---

## 1. Design Goals, In Priority Order

1. **Bulk iteration speed.** The dominant cost in a game simulation is not the logic — it is
   touching memory. Iterating 50,000 entities' transforms must approach memory bandwidth,
   not pointer-chasing speed.
2. **SIMD-friendliness.** A transform update should compile to `vaddv`/`vrotate` over
   vectors, not a scalar loop.
3. **Structural change cost.** Adding/removing a component must be cheap enough to do
   during gameplay (a character picks up a weapon → gains an `InventoryComponent`).
4. **Query planning.** A query should resolve its matching storage once, not per-iteration.
5. **Parallel iteration safety.** Two systems must be able to iterate disjoint component
   sets concurrently with the compiler's knowledge.
6. **Change detection.** "Move only the entities that changed" must be cheap; running the
   full transform update on 50,000 entities when 12 moved is unacceptable.

---

## 2. Chosen Model: Archetype Storage with Columnar Components

### 2.1 The idea

Entities are grouped into **archetypes**. An archetype is defined by an exact *signature*:
the sorted set of component types an entity has. All entities in an archetype store their
components in **parallel arrays** (struct-of-arrays), one array per component type.

```
Archetype "Transform + Velocity + MeshTag"        Entity count: 12,480
┌──────────────┬──────────────┬──────────────┬──────────────┐
│ Transform    │ Velocity     │ MeshTag      │ entityIDs    │
│ (SoA)        │ (SoA)        │ (no storage) │              │
├──────────────┼──────────────┼──────────────┼──────────────┤
│ [0] pos,rot  │ [0] vx,vy,vz │              │ 0x0000_000A  │
│ [1] pos,rot  │ [1] vx,vy,vz │              │ 0x0000_000B  │
│ …            │ …            │              │ …            │
│ [12479]      │ [12479]      │              │ 0x0000_31AF  │
└──────────────┴──────────────┴──────────────┴──────────────┘
```

An entity's components are **not** a contiguous struct. That is the point: when the
transform system updates positions, it walks one contiguous array of `Transform` values
with no per-entity indirection and no other data interleaved.

### 2.2 Why not the alternatives

| Model | Bulk iteration | Structural change | Parallel access | Verdict |
|---|---|---|---|---|
| Class-per-entity (Unity-style) | ✗ pointer chasing, cache misses | ✓ O(1) | ✗ shared objects | Rejected |
| Sparse set (EnTT-style) | ✓ for one type | ✓ O(1) | ~ needs per-type split | Good, but not enough |
| Hybrid (ours) | ✓✓ archetype columns for bulk | ~ archetype migration | ✓ per-column disjointness | **Chosen** |

The hybrid resolves the classic archetype trade-off:

- **Archetype columns** are the default for any component that participates in bulk
  iteration. This is where the raw speed lives.
- **Sparse sets** are available as an opt-in storage mode for *tag-like* components that are
  written rarely and read as membership tests only (e.g. `IsPlayerControlled`,
  `NeedsNavmeshUpdate`). A component opts in by declaring
  `static var storage: ComponentStorage = .sparseSet`.

In practice the sparse-set path handles a small minority of components, so the complexity
is contained while bulk iteration stays fully columnar.

### 2.3 Tags

A **tag component** has no payload (`struct MeshTag: Component {}`). Tags occupy a slot in
the archetype signature but **no column is allocated** — membership is implied by the
archetype. Checking "does entity E have `MeshTag`?" is a signature lookup, O(1).

This makes tags free in both memory and time, which is exactly what you want for the dozens
of marker components a real game accumulates.

---

## 3. Entity Identity

```swift
public struct Entity: Hashable, Sendable, Comparable {
    @usableFromInline internal var index: UInt32
    @usableFromInline internal var generation: UInt32
}
```

- **8 bytes total.** Fits in a register, packs into a `UInt64`, and can be used as a
  dictionary key without allocation.
- **Generation counter.** When an entity index is recycled, the generation increments.
  A stale `Entity` handle from a previous life fails all lookups instead of silently
  addressing a different entity. This is the classic ABA problem, and it is solved by
  generation rather than by hoping the game code checked.
- **Index recycling** uses a free list (an intrusive stack threaded through the entity
  table), so destruction is O(1).

Entities are values. Passing an `Entity` to another thread copies 8 bytes and is always safe.

---

## 4. Storage Layout

### 4.1 Component columns

```swift
public protocol Component: Sendable {
    static var typeID: ComponentTypeID { get }
    static var storage: ComponentStorage { get }   // .archetype (default) | .sparseSet
    static var isTag: Bool { get }
}

public protocol ComponentColumn: AnyObject {
    var componentTypeID: ComponentTypeID { get }
    var count: Int { get }
    func appendUninitialized() -> Int          // returns row index
    func remove(at row: Int, swappingWith: Int) // swap-remove
    func copyRow(from: Int, to: Int)
    func swapRows(_ a: Int, _ b: Int)
    func clear()
}
```

Each column is a typed struct wrapping a contiguous `UnsafeMutableBufferPointer<T>`:

```swift
public struct TypedColumn<T: Component>: ComponentColumn {
    private var storage: UnsafeMutableBufferPointer<T>
    private var capacity: Int
}
```

**Alignment.** Column storage is allocated with 64-byte alignment so that a
`Transform` (48 bytes) never straddles a cache line unnecessarily and 128-bit SIMD loads
stay aligned. `Transform` itself is laid out to be `SIMD3<Float>`-aligned:

```swift
public struct Transform: Component {
    public var position: SIMD3<Float>
    public var rotation: simd_quatf
    public var scale:  SIMD3<Float>
}
```

### 4.2 Chunking

Columns are not iterated as one giant array. The world splits each archetype's rows into
**chunks of 256 entities**. A chunk is the unit of iteration, of parallel dispatch, and of
change detection.

```
Archetype rows:  [0 ................ 255][256 .............. 511][512 ...]
                  └─ chunk 0 ─────────┘└─ chunk 1 ────────┘└─ chunk 2 ─┘
```

Why 256? It is a balance:
- Large enough that per-chunk overhead (getting a typed pointer, a bounds check) amortizes.
- Small enough that a chunk's component data fits comfortably in L1/L2 for the common
  component sizes, and that work-stealing distributes it evenly.

Chunking also gives a natural unit for **parallel iteration**: each chunk is independent,
so the job system can hand chunks to different threads with no locks and no false sharing
(provided two systems don't write the same component type, which the scheduler prevents).

### 4.3 Archetype migration

Adding or removing a component changes an entity's signature, so the entity must move to a
different archetype.

```
Archetype A: [Transform, Velocity]          Archetype B: [Transform, Velocity, Health]
  row 0: e42                                  row 0: e17
  row 1: e43  ── add Health ──▶               row 1: e42   ← migrated
  row 2: e44                                  row 2: e43   ← migrated
                                             row 3: e44
```

Migration is O(components moved) and implemented as:
1. Reserve a row in the destination archetype (append).
2. Copy the **intersection** of old and new signatures from the old columns.
3. Initialise the newly present components to their default value.
4. `swapRemove` the entity from the old archetype (last row is moved into the hole).
5. Update the entity table entry.

The cost is proportional to the number of component *values* copied — not to the number of
entities. This is the classic archetype weakness, and it is acceptable because structural
changes are orders of magnitude rarer than reads.

**Mitigation — the staging table.** For the pathological case (thousands of entities gaining
the same component in one frame), the world supports a `DeferredStructuralChange` batch:
changes are recorded and applied once at a phase boundary, and entities with identical
source/destination archetypes are migrated in bulk.

---

## 5. Queries

### 5.1 Declaration

```swift
let query = world.query(Transform.self, Velocity.self)

query.forEach { chunk in
    let transforms = chunk.column(Transform.self)   // UnsafeMutableBufferPointer<Transform>
    let velocities = chunk.column(Velocity.self)

    for i in 0..<chunk.count {
        transforms[i].position += velocities[i].linear * dt
    }
}
```

### 5.2 How a query is resolved

A query is a **plan**, computed once and cached on the world:

1. Compute the query's **required signature** (all listed types) and **excluded signature**
   (`Without<T>`).
2. Find all archetypes matching → an ordered list of `(archetype, chunkIndex)` pairs.
3. The plan is invalidated only when an archetype is created/destroyed (rare) — not when
   entity membership changes. New archetypes are appended to existing plans lazily.

Query resolution is therefore **O(archetypes)** once, then **O(chunks)** per iteration, with
zero allocation inside the loop.

### 5.3 Query variants

```swift
world.query(Transform.self, Velocity.self)                       // with
world.query(Transform.self).without(RigidBodyComponent.self)     // without
world.query(Changed<Transform>.self, Velocity.self)              // changed filter
world.query(Transform.self).ordered(by: \position)              // sorted (rare, allocates)
```

`Changed<T>` uses **per-chunk change stamps** (see §7) so it costs nothing when nothing
changed.

### 5.4 Access modes

Queries declare read/write intent, and the scheduler uses it to parallelise safely:

```swift
world.query(writing: Transform.self, reading: Velocity.self)
```

Writing to a component type marks it dirty for the current frame, which is what drives
`Changed<T>` detection and render dirty-rectangles.

---

## 6. Systems

```swift
public protocol System: Sendable {
    static var isolation: SystemIsolation { get }   // .main | .serial | .parallel
    func update(world: World, context: SystemContext) 
}
```

- **`.main`** — runs on the main actor. Used for systems that touch UI or AppKit.
- **`.serial`** — runs on a dedicated simulation thread in declaration order.
- **`.parallel`** — runs across the job system's worker threads, chunk-parallel.

### 6.1 Scheduling

The `SystemScheduler` builds a dependency graph from:

- Explicit `before`/`after` constraints between named systems.
- Implicit ordering: systems touching the same component type in conflicting access modes
  are serialized; conflicting access is detected at schedule-build time and reported as a
  warning in debug.

Parallel systems with disjoint component access run **concurrently** — this is the payoff
of columnar storage: "the transform system writes `Transform`, the AI system writes
`BrainState`" means they can run at the same time with zero synchronization, because they
touch different memory.

### 6.2 Chunk-parallel dispatch

```swift
func update(world: World, context: SystemContext) {
    let plan = world.query(Transform.self, Velocity.self).plan()
    jobSystem.parallelFor(plan.chunks) { chunk in
        // Each chunk is a disjoint region of memory. No locks.
    }
}
```

The job system guarantees chunk `c` is handled by exactly one worker. Because chunks are
disjoint rows of disjoint columns, two workers never write the same cache line.

---

## 7. Change Detection

Every component type has a **version counter**, incremented whenever any entity's component
of that type is written. But a global counter cannot tell you *which* entities changed.

Solution: **per-chunk stamps**.

```
Archetype "Transform + Velocity"
  chunk 0: transformVersion = 17, velocityVersion = 17
  chunk 1: transformVersion = 12, velocityVersion = 17   ← transform chunk is stale
```

Each column tracks a `version` per chunk. Writing to a row bumps the chunk's stamp for that
column. A `Changed<T>` query checks `chunk.column(T).version != lastSeenVersion[T]` and
skips clean chunks entirely.

Cost: writing a component bumps one integer (a single store to a hot cache line — cheap,
and the chunk's stamp line is shared by read-mostly access, so it stays cached). Benefit:
a `Changed<T>` query over 50,000 entities that inspects 12 of them costs the time of
12 entities plus the cost of scanning ~200 chunk stamps (200 integers, one cache line each,
~12 KB total — a few microseconds).

This is what makes "rebuild only what changed" practical at scale.

---

## 8. Relationships

Arbitrary graph relationships (a character holding an item, a turret mounted on a vehicle)
are a classic ECS weak point. The engine's model:

- **Parent/child** relationships use the built-in `ChildOf`/`ChildrenOf` components and a
  `Hierarchy` utility that maintains world transforms. This is the common case and is fast.
- **Arbitrary references** use a `ComponentHandle<T>`-style typed reference stored as an
  `Entity` + generation, so a dangling reference is detected, not a use-after-free.
- **True graphs** (many-to-many) are stored as components on the *relationship* side,
  e.g. `struct Carries: Component { var item: Entity }` on the character. The engine
  provides `Query` iteration to find them; it does not maintain reverse indexes
  automatically (that is a per-game decision, and the engine will not guess).

---

## 9. Memory Layout & Cache Behaviour

For a typical frame with 50,000 entities:

| Component | Size | Total | Fits in |
|---|---|---|---|
| `Transform` | 48 B | 2.4 MB | L2 (M4: 12 MB shared L2) |
| `Velocity` | 16 B | 800 KB | L2 |
| `MeshTag` | 0 B | 0 B | — |

Updating all transforms touches 2.4 MB — comfortably L2-resident on M-series, so the update
is a streaming read-modify-write at L2 bandwidth rather than a DRAM round trip.

The architecture goal is to keep the **per-frame working set under ~8 MB** so the simulation
stays in cache on a 16 GB machine with the GPU and OS also competing.

---

## 10. Performance Targets

Measured on Apple M4, 50,000 entities, `Transform` + `Velocity`:

| Operation | Target |
|---|---|
| Full transform integration (50k entities, 1 chunk-parallel pass) | < 0.35 ms |
| Query plan resolution (cached) | < 1 µs |
| Structural change (add component to 1 entity) | < 2 µs |
| Structural change (add component to 10k entities) | < 4 ms (bulk path) |
| `Changed<T>` query over 50k entities with 12 changed | < 30 µs |
| Entity create + destroy churn (10k ops) | < 1.5 ms |

These are enforced by `Tests/BSECSPerformanceTests.swift` using `XCTest`'s
`measure` API with baselines stored in the repository.

---

## 11. Known Limitations (Accepted)

1. **Structural changes cause archetype migration**, which is O(component count) per
   entity. Accepted: structural changes are rare, and the bulk path mitigates the worst
   case.
2. **Component size affects performance.** A 512-byte component in the same archetype as a
   16-byte one makes iteration touch more cache lines. Mitigation: components with wildly
   different sizes should not share an archetype — put the bulky one in a sparse set, or
   accept the cost.
3. **Query plans are invalidated** when archetypes change. Accepted: archetype creation is
   rare, and plans are rebuilt in O(archetypes).
4. **No automatic reverse indexes.** Accepted by design; see §8.
