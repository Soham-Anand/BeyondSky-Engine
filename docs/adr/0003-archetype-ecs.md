# ADR-0003: Archetype Storage with Columnar Components

**Status:** Accepted
**Date:** 2026-11-11

## Context

The simulation's performance is dominated by bulk iteration — tens of thousands of
entities, updated every frame, in the same handful of component types. The storage model
therefore determines the engine's frame time more than any other single choice.

The requirement is explicit: **the fastest option, regardless of implementation cost.**
That rules out any solution that trades iteration speed for convenience.

The candidate models:

1. **Class-per-entity** (Unity-style): each entity is an object; components are
   fields. Flexible, but every access is a pointer chase, memory is scattered, and
   parallel iteration is unsafe.
2. **Sparse set** (EnTT-style): one dense array per component type, indexed by entity.
   Fast per-type iteration, O(1) structural changes, but multi-component queries require
   per-entity lookups into multiple arrays — decent, but not optimal.
3. **Archetype with columnar components**: entities grouped by exact component signature;
   each component type stored as a contiguous array within the group.

Model 3 gives the fastest possible bulk iteration — a single contiguous array walked with
no indirection, SIMD-friendly and cache-friendly — at the cost of structural changes
requiring archetype migration.

## Decision

The engine uses **archetype storage with columnar (SoA) component arrays**, chunked at
256 entities.

Details:

- **Hybrid with sparse sets.** A component may declare
  `static var storage: ComponentStorage = .sparseSet`, which is used for tag-like or
  rarely-read components. The default is `.archetype`.
- **Tags occupy no storage.** A tag component contributes to the signature but allocates
  no column.
- **Chunks are the unit of iteration, parallelism, and change detection.**
- **Per-chunk version stamps** implement `Changed<T>` filtering at chunk granularity.
- **Bulk migration path** for the pathological case of many entities gaining the same
  component in one frame.

The full design is in [ecs.md](../architecture/ecs.md).

## Consequences

### Positive
- Bulk iteration is the theoretical optimum for this access pattern: one contiguous
  array, no indirection, no bounds ambiguity, and vectorizable by the compiler.
- Parallel iteration is trivially safe: chunks are disjoint rows of disjoint columns, so
  two workers never touch the same cache line.
- Change detection at chunk granularity is cheap and precise enough to make
  "process only what changed" practical.
- Query plans are resolved once against the archetype set, not per entity.

### Negative
- **Structural changes cause migration.** Adding a component moves the entity between
  archetypes, copying the intersection of component values. O(component count) per entity.
- **Component size variance hurts.** A 512-byte component sharing an archetype with a
  16-byte one pulls more cache lines through the loop.
- **Query plans are invalidated** when archetypes are created or destroyed.
- **Migration causes archetype churn** in a game that constantly adds and removes
  components, which fragments the archetype space over time. Mitigation: the engine
  offers "archetype compaction" as a maintenance operation.

### Risks
- If a game turns out to be dominated by structural changes rather than iteration, the
  model is wrong for it. Mitigation: the sparse-set storage mode provides an escape
  hatch per component, so the decision can be revised per-component without a rewrite.
- Fragmentation over long sessions. Mitigation: compaction is a planned operation.

## Alternatives Considered

- **Class-per-entity.** Rejected: pointer chasing destroys cache locality; it is the
  single biggest performance mistake available in an ECS.
- **Pure sparse set.** Rejected as the *sole* model: multi-component queries become
  per-entity multi-array lookups. Retained as the opt-in storage mode for tag-like
  components.
- **Pure archetype without chunking.** Rejected: per-archetype iteration has too much
  per-iteration overhead when an archetype is huge, and chunking is required for
  work-stealing parallelism and per-chunk change detection.
- **Hybrid as the default (sparse sets for rare components).** Rejected: the "rare"
  judgement is game-specific and error-prone; making it an explicit per-component
  declaration keeps the decision with the author.
