# ADR-0008: Fixed-Timestep Deterministic Simulation

**Status:** Accepted
**Date:** 2026-11-11

## Context

Most game engines run their simulation with a variable timestep — `dt` is the real time
since the last frame, and that value is fed straight into the integration. It is simple
and it is what most prototypes do.

It is also non-deterministic, and it produces behaviour that changes with frame rate. A
jump that clears a 0.6 m ledge at 144 Hz clears a slightly different distance than at
60 Hz. A physics stack that is stable at one frame rate explodes at another. Bug reports
that cannot be reproduced are the direct result.

## Decision

The simulation runs on a **fixed timestep** with an accumulator, and the simulation
layer is **deterministic**.

### Rules

1. **Fixed step.** `dt` is a constant (1/60 s by default, configurable per project).
   Real elapsed time accumulates into the accumulator; whole steps are consumed.
2. **Step clamping.** At most 5 steps are consumed per frame (a "spiral of death"
   guard). If the accumulator still exceeds the clamp, the excess is dropped and a warning
   is logged — the simulation slows down rather than exploding.
3. **Rendering interpolation.** The renderer interpolates between the last two simulation
   states using `alpha` (the fractional part of the accumulator). This gives smooth
   visuals at any display refresh rate with a 60 Hz simulation.
4. **No wall clock in simulation.** Simulation code receives `dt` and a tick counter. It
   may not read the system clock.
5. **Seeded randomness only.** `DeterministicRandom` is seeded explicitly and threaded
   explicitly. `SystemRandomNumberGenerator` is banned in the simulation layer.
6. **Stable iteration order.** Every container iterated by simulation code has a
   deterministic order — sorted by entity index, archetype ID, or an explicit sort key.
   Dictionary iteration order is never relied upon.
7. **Thread-count independence.** Work partitioning cannot change results. Chunk-parallel
   ECS iteration writes to disjoint memory, so the number of workers does not affect the
   outcome.
8. **Physics island ordering.** Islands are solved serially in island-ID order, so the
   solver's floating-point accumulation order is fixed.

## Consequences

### Positive
- **Reproducible bugs.** A bug report includes a seed and an input stream; the engine
  replays it exactly.
- **Frame-rate independence.** The game plays the same at 60, 120, and 144 Hz.
- **Lockstep multiplayer becomes possible.** Deterministic simulation is a prerequisite.
- **Meaningful tests.** A unit test can assert an exact outcome, not an approximate one.
- **Stable physics.** Contact solvers behave identically on every machine.

### Negative
- **Simulation speed is capped** at `1/dt` steps per second of real time. A game
  configured for 1/30 s simulation runs at 30 Hz maximum, with rendering interpolated to
  the display rate.
- **Interpolation adds a frame of visual latency** in the transform path (the renderer
  shows the state between two simulation steps). This is the standard cost of fixed
  timestep and is usually imperceptible.
- **The accumulator must be clamped**, so a long stall (e.g. the app is backgrounded)
  causes the simulation to fall behind real time and then catch up at a limited rate. This
  is the correct behaviour — the alternative (a huge `dt`) explodes the physics.
- **Determinism is not bit-exact across CPU architectures.** Float32 arithmetic is
  IEEE-754, but `arm64` vs `arm64e` and different compiler versions can differ in the
  last bit. Acceptable: cross-device determinism is required, cross-*bit-exactness* is
  not, and the engine provides a deterministic comparison mode that tolerates a small
  epsilon.

### Risks
- **Poor choices of `dt` cause tunnelling.** Fast projectiles need continuous collision
  detection. Mitigation: `BSPhysics` provides swept-sphere CCD for fast bodies, and the
  physics step can be sub-stepped independently of the simulation step.

## Alternatives Considered

- **Variable timestep.** Rejected: non-deterministic, frame-rate dependent, and
  un-reproducible. It is the most common engine default and the most common source of
  "works on my machine" physics bugs.
- **Fixed timestep with interpolation.** Chosen. The interpolation cost is the price of
  smoothness at high refresh rates.
- **Deterministic but variable timestep** (fixed set of allowed `dt` values). Rejected:
  adds complexity without removing the frame-rate dependence.
