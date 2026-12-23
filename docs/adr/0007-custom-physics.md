# ADR-0007: Custom Physics Solver, No Third-Party Library

**Status:** Accepted
**Date:** 2026-11-11

## Context

Every game needs collision detection and rigid body dynamics. The available options:

1. **Bullet / PhysX / Box2D via C or C++**, wrapped for Swift.
2. **A Swift physics library** (there is no mature, performant one).
3. **Write one.**

Options 1 and 2 both bring in a foreign memory model, a foreign object model, and a
binding layer. Bullet is ~500k lines of C++ and brings its own collision shapes,
broadphase, constraint solver, and serialization format — none of which integrate with the
engine's ECS or asset pipeline. Binding it means either duplicating state or building an
interoperability layer with real complexity.

The engine is also **deterministic** (ADR-0008). Most third-party physics engines are
deterministic only on a single platform with a fixed binary; cross-platform determinism
is generally not offered.

## Decision

`BSPhysics` is a **custom Swift physics engine**, integrated natively with the ECS.

Scope:

- **Shapes:** sphere, capsule, box, plane, convex hull, compound (hierarchy of shapes).
- **Broadphase:** a BVH with SAH-binned construction for static geometry; a sweep-and-prune
  hybrid for dynamic bodies.
- **Narrowphase:** analytic sphere/capsule/plane tests; SAT for boxes; GJK + EPA for
  general convex pairs.
- **Solver:** sequential impulses with warm starting, contact caching, and island
  management (islands are solved serially, in deterministic island-ID order).
- **Integration:** semi-implicit Euler with a fixed timestep and optional sub-stepping.
- **Character controller:** a kinematic capsule with slide and step-up handling.
- **Scene queries:** raycasts and overlap queries with layer masks.

Everything is written to integrate with the engine's ECS directly: a rigid body *is* a
component, a collider *is* a component, and the broadphase consumes the ECS's transform
columns directly.

## Consequences

### Positive
- **Full integration.** Bodies and colliders are ECS components; there is no mirror
  world to keep in sync.
- **Determinism.** The solver's ordering is fully under our control, so cross-device
  determinism is achievable.
- **No C++ dependency.** The engine stays pure Swift; the binary stays small.
- **Exactly the physics the game needs**, with no dead features.
- **Tunable.** Contact stiffness, Baumgarte factor, solver iteration count, and
  restitution thresholds are all engine parameters that a designer can tune in the
  editor.

### Negative
- **Significant engineering cost.** Broadphase, narrowphase, and a stable solver are
  among the hardest things to get right. Estimated at 3–4 weeks of focused work.
- **Feature gaps.** Vehicle physics, cloth, soft bodies, and fluids are out of scope and
  would need separate work.
- **Risk of instability.** A hand-written solver is easy to get subtly wrong, producing
  jitter or sinking. Mitigated by extensive unit tests against analytic expectations and
  a soak test that runs 100k simulated frames.

### Risks
- **Solver quality vs. mature engines.** Bullet's solver is battle-tested; ours will
  initially be less robust for pathological stacks. Mitigation: conservative default
  parameters (8 iterations, 0.2 Baumgarte, warm starting) and an editor tool that makes
  tuning visible.

## Alternatives Considered

- **Bullet (C++) with a Swift wrapper.** Rejected: C++ interop, a parallel world model,
  non-determinism across platforms, and a large binary cost. Also contrary to the
  "entirely in Swift" requirement.
- **PhysX.** Rejected: heavier, licence-encumbered for some uses, same integration
  problems.
- **Box2D (C++).** Rejected: 2D only — wrong dimensionality for a 3D engine.
- **A third-party Swift physics library.** Rejected: none exist at the required quality
  and performance.
- **No physics at all.** Rejected: a 3D engine without collision is not usable.
