# Architecture Decision Records

Each ADR captures a decision that is expensive to reverse. The format is deliberately
short: context, decision, consequences, and the alternatives that were rejected.

| # | Title | Status |
|---|---|---|
| [0001](0001-swift-6-strict-concurrency.md) | Swift 6 language mode with complete strict concurrency | Accepted |
| [0002](0002-metal-as-graphics-api.md) | Metal is the only graphics API in v1 | Accepted |
| [0003](0003-archetype-ecs.md) | Archetype storage with columnar components | Accepted |
| [0004](0004-deferred-render-graph.md) | Deferred render graph with transient resource aliasing | Accepted |
| [0005](0005-apple-only-toolchain.md) | An Apple-only toolchain: no third-party generators or runtimes | Accepted |
| [0006](0006-content-addressed-assets.md) | Content-addressed, offline-cooked asset pipeline | Accepted |
| [0007](0007-custom-physics.md) | Custom physics solver, no third-party library | **Superseded by [0010](0010-vehicle-physics.md)** |
| [0008](0008-fixed-timestep-determinism.md) | Fixed-timestep deterministic simulation | Accepted |
| [0009](0009-ray-tracing-architecture.md) | Raster geometry, trace light: the hybrid ray-tracing architecture | Accepted |
| [0010](0010-vehicle-physics.md) | Vehicle-specific physics, not a general purpose solver | Accepted |

> **Note on ADR-0007.** The general rigid-body solver was written for an
> open-ended engine. The project's scope is now a specific game on a fixed
> deadline, so the physics is scoped to what the game needs. See
> [0010](0010-vehicle-physics.md).

## Template

```markdown
# ADR-NNNN: Title

**Status:** Proposed | Accepted | Superseded by ADR-NNNN
**Date:** YYYY-MM-DD
**Deciders:** ...

## Context
What forces are at play. What problem are we solving?

## Decision
What we are doing, stated in the present tense.

## Consequences
### Positive
### Negative
### Risks

## Alternatives Considered
- **Option A** — why not.
```
