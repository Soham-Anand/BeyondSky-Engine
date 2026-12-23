# ADR-0010: Vehicle-Specific Physics, Not a General Purpose Solver

**Status:** Accepted
**Date:** 2026-11-11
**Supersedes:** [ADR-0007](0007-custom-physics.md)

## Context

[ADR-0007](0007-custom-physics.md) committed the engine to a general-purpose
rigid-body solver: BVH broadphase, GJK/EPA narrowphase, sequential impulses with
warm starting, island management, compound shapes, and a full constraint solver.

That was written when the engine's scope was open-ended — an engine for an unknown
game. The project is now a specific game with a hard deadline: a coastal racing
game, submitted to the Swift Student Challenge on 28 February 2027.

Only one thing in that game needs physics: **one car** (plus a handful of AI
opponents using the same model). The world is terrain — a heightfield — and the
collision surfaces are the road and the ground.

A general solver would spend its entire budget on generality that this game never
exercises: compound convex shapes, stacking, friction pairs, joint constraints,
continuous collision, and a robust solver that doesn't explode under load. It would
also be *worse* for the car's feel, because a general solver's contact model is
coarse and its behaviour is hard to tune into something that feels good in the
hands.

## Decision

`BSPhysics` implements a **vehicle-specific simulation**, not a general rigid-body
engine.

### Scope

- **Raycast vehicle model.** Four (optionally six) wheel raycasts against the
  terrain heightfield and the road mesh. Suspension spring + damper per wheel,
  driven by the ray's compression.
- **Longitudinal model.** Engine torque curve, gearbox with ratios and shift
  points, clutch, engine braking, wheel slip ratio.
- **Lateral model.** Slip-angle-based lateral force with a configurable peak and a
  falloff past the peak, which is what produces controllable drift.
- **Weight transfer.** Longitudinal and lateral load transfer computed from
  acceleration, which changes per-wheel grip. This is what makes a car *feel* like
  it has weight.
- **Aerodynamic drag** and **rolling resistance**, so top speed is emergent rather
  than a clamp.
- **Terrain interaction.** Grip varies with surface (road / dirt / grass), and the
  heightfield query is analytic, so the car follows the ground exactly.

### Out of scope

No general rigid-body solver. No GJK or EPA. No convex hull collision. No
constraint solver. No stacking. No compound shapes. No character controller. No
ragdolls. No collision between arbitrary objects.

AI opponents use the **same vehicle model** plus a controller (see below) — they
are not simulated separately, so they behave consistently and cannot cheat.

### AI opponents

AI cars follow a **precomputed racing line** — a spline through the circuit,
computed once at load by iteratively smoothing the centreline toward the
shortest-path-within-limits solution — with a **curvature-based target speed**:
each point on the line carries a maximum cornering speed derived from the local
radius and the grip limit. The controller steers toward a lookahead point and
throttles to match the target speed, with a small lateral offset for overtaking.

This is a line-following controller, not an agent. It is predictable, it is fair,
and it costs about a day instead of a week.

## Consequences

### Positive
- **Roughly a quarter of the work** of a general solver, and none of the risk.
- **The feel is directly tunable.** Every parameter — grip curve, spring rate,
  damping, torque curve, weight-transfer coefficients — is exposed and meaningful,
  because there is exactly one vehicle to tune.
- **Deterministic and simple to reason about.** Four raycasts and a handful of
  equations, run at a fixed timestep, are trivially reproducible.
- **The physics is honest.** The writeup can say "we wrote a raycast vehicle
  model" and that is exactly what exists.

### Negative
- **The engine is not reusable for other games.** This is a real cost. The
  `BSPhysics` module is scoped to vehicles and should be named as such.
- **No interaction between the car and other cars.** Contact between vehicles is
  not simulated; cars pass through each other. Accepted for v1; a simple
  separation impulse could be added if it proves necessary.
- **No airborne physics beyond a ballistic fallback.** A car that leaves a ramp
  follows a simple parabolic arc rather than a full rigid body.

### Risks
- **The car might feel wrong.** This is the single highest-risk item in the
  project, because it cannot be resolved without human hands on the keyboard. The
  plan allocates explicit tuning sessions and treats a first playable car as a
  milestone, not a late step.

## Alternatives Considered

- **Keep the general solver from ADR-0007.** Rejected: it spends the physics
  budget on generality this game does not use, and it would compete directly with
  the renderer for the same scarce weeks.
- **Use a third-party physics library.** Rejected for the same reasons as ADR-0007,
  plus the determinism requirement.
- **A simplified kinematic car** (move along the track, no physics). Rejected: the
  entire appeal of a racing game is how the car feels under the hands.
