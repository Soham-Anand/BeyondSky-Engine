# ADR-0001: Swift 6 Language Mode with Complete Strict Concurrency

**Status:** Accepted
**Date:** 2026-11-11

## Context

BeyondSky is a multi-threaded engine. Swift 6's strict concurrency checking turns data
races from a runtime debugging exercise into a **compile-time error**. The cost of
adopting it early is real: some patterns that are idiomatic today (shared mutable
`final class`es, non-`Sendable` captures in `Task` closures) become illegal, and the
standard library's actor machinery can be verbose.

The alternative — shipping in Swift 5 mode and migrating later — means every module gets
audited and rewritten at once, under time pressure, while the engine is already
feature-complete and load-bearing. That is the worst possible time to do it.

## Decision

The engine builds in **Swift 6 language mode** with
`SWIFT_STRICT_CONCURRENCY = complete` from the first commit. `-warnings-as-errors` is
enabled in CI.

Concurrency rules the engine follows:

1. **Actors for long-lived mutable services.** `SimulationActor`, `RenderActor`, and the
   `MainActor` for UI. Ownership is explicit and compiler-checked.
2. **`Sendable` structs for data.** The simulation core is value-semantic wherever
   possible.
3. **A single `@unchecked Sendable` escape hatch.** `ComponentSpan<T>` in `BSECS`, which
   exposes raw column pointers. Its invariant is enforced by the system's access-set
   conflict analysis, not by the compiler, and it is the only such type in the simulation
   layer.
4. **`nonisolated(unsafe)` is banned**, checked by `Scripts/check-concurrency.sh`.
5. **Queues for timing, actors for ownership.** The frame loop uses dispatch queues for
   scheduling precision; actors define who owns what.

## Consequences

### Positive
- Data races in the simulation and render paths become compile errors.
- The compiler drives the design: if a type can't be shared, the design exposes it early.
- No future migration cost. The engine is Swift 6-native from day one.
- `Sendable` conformance becomes a design constraint, so accidental sharing is visible in
  API review.

### Negative
- Some ergonomics are lost. A few small `@unchecked Sendable` boxes and `nonisolated`
  closures are needed in the job system and the platform layer.
- Actor hops have latency; the engine must use queue-based scheduling for frame-critical
  work rather than `await`-based hops.
- Certain third-party-style patterns (a shared mutable cache class) are simply not
  available.

### Risks
- Swift 6's concurrency checking has rough edges; some legitimate patterns produce false
  positives. Mitigation: `sending`/`borrowing` parameters and scoped `withUnsafe*` helpers
  are used to work with the compiler rather than against it.

## Alternatives Considered

- **Swift 5 mode, migrate later.** Rejected: the migration is a rewrite under pressure,
  and it happens when the code is hardest to change.
- **`@preconcurrency import` everywhere.** Rejected: it silences the checker wholesale and
  reintroduces the race risk invisibly.
- **Single-threaded engine.** Rejected: it forfeits the parallel ECS and the render/sim
  overlap, which are core to the performance targets.
