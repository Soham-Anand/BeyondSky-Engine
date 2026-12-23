# Roadmap — Competition Track

**Target:** Swift Student Challenge 2027. Submissions open **8 February 2027**, close
**28 February 2027**. Winners announced at WWDC 2027.

This roadmap replaces the original seven-phase engine plan. That plan was written
for an open-ended engine; this one is written for a specific game on a fixed
deadline, with a fallback renderer built early enough that the deadline cannot be
missed.

Design document: [design/beyondsky-racing.md](design/beyondsky-racing.md)

---

## The rule

**Week 2 ends with a shippable raster renderer.** Everything after that is
improvement. If the ray tracer, the AI, the weather, or all three fall over, the
submission still builds, runs, and races.

---

## Schedule

| Week | Dates | Focus | Ends with |
|---|---|---|---|
| **1** | Nov 11 – 17 | Foundations | A window that opens and presents frames |
| **2** | Nov 18 – 24 | G-buffer raster renderer | **A shippable renderer.** Fallback secured |
| **3** | Nov 25 – Dec 1 | Circuit generation | A road on a cliff, seen from a debug camera |
| **4** | Dec 2 – 8 | ECS + instancing | 300,000 objects on screen |
| **5** | Dec 9 – 15 | Placeholder car + camera | **Playable.** A box on a road you can drive |
| **6** | Dec 16 – 22 | Polaris v1 | Half-resolution pipeline with temporal upscale |
| **7** | Dec 23 – 29 | Motion vectors + denoiser | Clean temporal accumulation, no smearing |
| **8** | Dec 30 – Jan 5 | Ray pass: sun, sky, heightfield shadows | Ray-traced direct lighting |
| **9** | Jan 6 – 12 | Vehicle physics | **A car that feels like a car** |
| **10** | Jan 13 – 19 | Race logic + timing + HUD | Laps, sectors, positions, results |
| **11** | Jan 20 – 26 | AI opponents | A real race |
| **12** | Jan 27 – Feb 2 | Weather, particles, sea, audio | The world is alive |
| **13** | Feb 3 – 9 | Performance, polish, audio pass | 60 fps, tuned |
| **14** | Feb 10 – 16 | **Feature freeze** + demo video | Video shot and edited |
| **15** | Feb 17 – 23 | Writeup, packaging, clean-machine test | Submission ZIP ready |
| — | Feb 24 – 28 | Buffer | Deadline |

---

## Week detail

### Week 1 — Foundations
`BSCore` (`FrameClock` with fixed timestep, `DiagnosticHub`, `FrameArena`),
`BSMath` (complete), `BSRendering` (`RenderContext`: device, queue, swapchain, HDR
format negotiation), the frame loop in `BSApp`.

**Done when:** the window opens, the swapchain presents, and the frame clock
reports a steady 60 Hz with a fixed simulation step.

### Week 2 — G-buffer raster renderer
The **fallback**. Depth prepass-free G-buffer (albedo, normal + roughness, material,
depth), a vertex layout, camera and projection, a simple forward-ish shade with a
directional light, depth fog, AgX tonemap.

**Done when:** a lit scene renders correctly, and this branch is tagged
`fallback-raster` as a known-good shipping state.

### Week 3 — Circuit generation
Seeded circuit spline → analytic heightfield → road ribbon mesh → terrain mesh.
Track-side dressing comes later. Debug camera with free-fly and orbit.

**Done when:** the full circuit is visible from above and drivable-looking from
ground level.

### Week 4 — ECS and instancing
The archetype ECS: entities, components, archetype storage, columnar chunks,
queries, chunked iteration, change detection. Instance buffer written from ECS
columns.

**Done when:** 300,000 scattered objects render, and the HUD counter shows the
count.

### Week 5 — Playable
A placeholder vehicle integrated as a kinematic body over the heightfield. Chase
camera with damped springs. Basic input.

**Done when:** you can drive around the circuit. **This is the milestone that
de-risks the project** — everything from here is refinement of something that
already works.

### Week 6 — Polaris v1
Internal render resolution at 0.6×, temporal accumulation, edge-aware spatial
upscale, sharpening. The upscaler becomes its own module with a clear interface.

**Done when:** the game runs at half resolution with no visible quality loss, and
the internal/external resolution is switchable at runtime.

### Week 7 — Motion vectors and denoiser
Motion-vector generation from the previous frame's transforms. Reprojection-based
temporal accumulation. À-Trous edge-aware denoiser guided by G-buffer normal and
depth.

**Done when:** fast camera motion does not smear, and the traced buffer converges
cleanly.

### Week 8 — The ray pass
Compute ray pass: sun shadow rays marched against the analytic heightfield, sky and
sun BSDF sampling from an atmospheric model, direct lighting composited with the
G-buffer. Time of day begins driving the sun.

**Done when:** the scene is lit by traced sun and sky, and the sun visibly moves.

### Week 9 — Vehicle physics
The real vehicle: four-wheel raycast suspension, engine torque curve, gearbox,
brakes, slip-angle lateral model, weight transfer, aerodynamic drag.

**Done when:** it corners, it slides, it brakes, and it accelerates out of a
corner. *This week requires the most human input of the entire project.*

### Week 10 — Race logic and HUD
Checkpoints, lap counting, live positions, lap and sector timing, countdown,
results panel. The HUD in full, including the entity counter and the minimap.

**Done when:** a complete two-lap race runs with a results screen, and the car is
still the only participant.

### Week 11 — AI opponents
Racing-line computation, curvature-based target speed, lookahead steering, braking
distance, overtaking offsets, and honest (no rubber-banding) behaviour.

**Done when:** five cars race, they can be caught, and they sometimes make
mistakes.

### Week 12 — Weather, particles, sea, audio
The GPU particle system; rain, spray, tyre dust, exhaust. Weather states driving
fog, cloud cover, and road wetness. The ocean. Runtime-synthesised engine, tyre,
wind, sea, and rain audio.

**Done when:** the weather visibly changes during a lap, and the engine note
responds to the throttle.

### Week 13 — Performance and polish
Profiling with Instruments, frame budget enforcement, resolution scaling, the
remaining post effects, audio tuning, UI refinement, and a bug burn-down.

**Done when:** 60 fps at 1440p on an M4 with the full world, and no known crash.

### Week 14 — Feature freeze and video
**No new features after this point.** Build the release configuration, record the
demo video, edit it.

### Week 15 — Packaging
Writeup (including the architecture story and the screen-space honesty note),
submission ZIP, clean-machine test on a Mac that is not the developer's, and a
final pass on the first-three-seconds experience.

---

## Decision gates

| Date | Gate | If it fails |
|---|---|---|
| **Dec 1** (W3) | The circuit looks good enough to be worth polishing | Simplify the terrain; keep the road |
| **Dec 15** (W5) | The game is playable | Cut the placeholder car's polish, not the loop |
| **Jan 5** (W8) | The ray pass is visually convincing | Ship the raster path with a good sky and shadows |
| **Jan 26** (W11) | The race is complete and fun | Ship the time-trial variant (a single lap, no AI) — the circuit and the driving are the product |
| **Feb 9** (W13) | 60 fps with everything on | Reduce internal resolution; cut weather; cut particles |
| **Feb 16** (W14) | Feature freeze holds | Nothing new. Fix only |

The Jan 26 fallback is important: a single-car time trial on the same circuit with
the same renderer is still a complete, submittable racing game. AI is the last
thing to go.

---

## Parallel track — the developer's own work

These are on the critical path and cannot be done by the assistant.

| When | Task |
|---|---|
| **This week** | Verify the licence on the 4–5 car models. **If they are from a commercial title, they cannot ship.** |
| **This week** | Get the car models onto this machine and identify their format (glTF? FBX? OBJ?). |
| **W2** | Source or author the material and texture set: road surface, cliff rock, sand, sea, sky-facing surfaces. |
| **W3** | Decide the circuit's *shape language* by hand — the spline control points are authored, not random, even though the seed varies them. |
| **W4–W13** | Continuous playtesting and car-feel tuning. This is the single largest contribution to the final quality. |
| **W6** | Write the submission text. It takes longer than you think and it is what the judges read first. |
| **W14** | Record and edit the demo video. |
| **W15** | Read every line of the writeup as if you were a judge who does not know what an archetype ECS is. |

---

## Beyond the competition

The engine work is not throwaway. Once the game ships, the original phased plan
resumes:

- General physics, per [ADR-0007](adr/0007-custom-physics.md).
- The full render graph with transient aliasing, per [ADR-0004](adr/0004-deferred-render-graph.md).
- The content-addressed asset pipeline, per [ADR-0006](adr/0006-content-addressed-assets.md).
- The editor, runtime UI, and the iOS host.

Those phases remain the plan; they simply are not this submission.
