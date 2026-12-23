# BeyondSky: Coastal Circuit — Design

**A racing game built on BeyondSky Engine, an original 3D engine written entirely in
Swift for Apple platforms.**

Submission target: Swift Student Challenge 2027 (submissions 8–28 February 2027).

---

## 1. Pitch

A coastal cliff circuit at golden hour. You race four opponents down a road carved
into a headland above the sea, while the world around you is rendered by a path
tracer we wrote from scratch — running at half resolution through **Polaris**, our own
edge-aware temporal upscaler — and simulated by an archetype ECS holding three
hundred thousand entities at sixty frames a second.

*Every circuit is a seed. Type a friend's code, race their road.*

---

## 2. The three-minute experience

Judged offline, with three minutes. Every second is designed.

| Time | What the judge sees |
|---|---|
| **0:00 – 0:06** | Cold open. A slow camera sweep along the cliff edge, sea below, sun low. Title card fades in with the circuit's seed. **The frame is already converged** — the temporal accumulator is pre-warmed during the splash, so there is no noise on the first presented frame. |
| **0:06 – 0:12** | The camera dives to the grid. Five cars. A countdown: 3 · 2 · 1 · GO. Engine sounds idle, then rev as the flag drops. |
| **0:12 – 1:00** | Racing. The road rises and falls along the headland. Shadows rake across the tarmac. The sea flashes past on the right. **HUD: position, lap, speed, and the live entity count.** |
| **1:00 – 1:45** | The vista beat. The circuit crests a headland and the world opens — ocean to the horizon, the sun path on the water, the far side of the bay visible. This is the shot the demo video exists for. |
| **1:45 – 2:25** | The weather turns. Fog thickens over the sea, the light cools, rain starts on the road. The world is alive and it changed while you were driving. |
| **2:25 – 2:55** | Final lap. The field is tight. Checkered flag, results panel with lap times and sector splits. |
| **2:55 – 3:00** | End card: the seed, prominent and copyable. |

**Design rule:** the app must be *playable within five seconds of launch*. No
loading screens longer than a breath, no tutorials, no menus in the way. The judge
should be driving before they have finished reading the title card.

---

## 3. Game design

### 3.1 The circuit

**Setting:** a coastal headland. Ocean on one side, cliff face on the other, with
the road cut into the rock between them.

**Layout:** generated from a seed, but within a fixed vocabulary — so every circuit
is recognisably the same *kind* of place while being individually different.

- A closed loop of ~7 km, generated from a seeded set of control points.
- **Mostly straight, gently curving sections** with a handful of real corners. The
  brief calls for more straights than curves: straights give the camera room to
  show speed, they give the path tracer a chance to show the sky, and they make the
  circuit drivable for a first-time judge.
- Elevation is deliberately present — a race that is flat is a race that reads as
  "on a plane". Two crests and one descent.
- The road is a proper ribbon: banked slightly into corners, with a centre line,
  edge lines, and a verge that transitions into terrain.
- **Deterministic from the seed.** The same seed always produces the same circuit,
  on every machine, at every frame rate.

**The racing line** is computed at load: the centreline is iteratively smoothed
toward the shortest path within the track limits, then a curvature-based maximum
speed is assigned to every point.

### 3.2 The cars

**Four to five deeply modelled cars**, each with its own handling character:

| | Feel |
|---|---|
| Balanced | The default. Forgiving, good everywhere, unremarkable. |
| Grip | High lateral limit, low power. Understeers when pushed. Fast on the straights, slow out of corners. |
| Power | Heavy, torquey, tail-happy. Fast everywhere, terrifying everywhere. |
| Light | Low mass, quick to change direction, oversteers on entry. |

Each has a distinct engine note — synthesised, not sampled — and a distinct
exhaust and tyre character.

*(The models are already sourced. See §8 for the licensing check.)*

### 3.3 Race format

**A two-lap race against four AI opponents.**

The full race is ~2 minutes 20 seconds, which fits the three-minute window with
room for the cold open and the results panel.

- **Grid:** five cars, staggered.
- **Countdown:** three seconds, with the engine audible on idle.
- **Live position:** 1st through 5th, from progress along the racing line.
- **Timing:** current lap, best lap, last lap, and three sector splits.
- **Off-track:** slower grip, more drag, dust particles. Not a reset — a penalty
  you feel.
- **Results panel:** finishing order, total time, best lap, and the gap to the
  winner.

### 3.4 AI opponents

Each AI car runs **the same vehicle physics** as the player, driven by a
controller:

1. Follow a **lookahead point** on the racing line, with the lookahead distance
   scaling with speed.
2. Steer toward it, with a corrective term for lateral error.
3. **Target speed** from the line's local curvature and the grip limit, with
   braking distance accounted for so they brake *before* the corner, not in it.
4. A small **lateral offset** to overtake, and a re-entry when the track is clear.
5. **Rubber-banding is deliberately absent.** They race honestly. A judge who
   watches a full lap can tell, and dishonest AI reads as cheap.

They are not perfect: they run wide occasionally, they make mistakes, and they can
be caught. That is what makes them feel like drivers rather than rails.

### 3.5 Camera

A **chase camera** with critically-damped spring on position and a slower spring on
look-at, so the camera lags into corners and settles smoothly. Field of view
widens with speed (a subtle 60° → 78°), which is the cheapest and most effective
way to convey velocity.

Two alternates: a **bumper camera** (low, no car visible, maximum speed sensation)
and a **photo mode** with a free orbit camera, depth of field, and a screenshot
button.

### 3.6 HUD

Deliberately sparse, in the style of a race telemetry overlay:

- **Speed** — large, centred lower-right, with a gear indicator.
- **Rev counter** — an arc that redlines.
- **Lap** — current / total, plus a delta to best lap.
- **Position** — 1st–5th.
- **Timing panel** — last lap, best lap, sector splits.
- **The entity counter** — a small line, bottom-left: `312,847 entities · 58 fps`.
  This is the lead message, on screen, live. It updates as the world streams in and
  it never stops.
- **Minimap** — the circuit outline, the five car positions, the racing line.

### 3.7 The world is alive

**Time of day** advances during the session. The sun starts low and warm — golden
hour — and drops toward dusk over the race. Because the lighting is ray traced,
this is a change in the *traced* lighting, not a tint. Shadows lengthen, the sky
reddens, the sea goes from gold to deep blue.

**Weather** has three states, transitioning over ~20 seconds:

| State | What changes |
|---|---|
| **Clear** | Full sun, sharp shadows, low haze. |
| **Overcast** | Cloud cover increases, the sun softens into a broad source, shadows blur and lighten, ambient rises. |
| **Rain** | Fog thickens over the sea, rain particles fall, the road darkens and gains specular reflectivity, spray comes off the tyres. |

Weather is driven by the **particle system** and by the atmosphere parameters in
the ray pass — one system, three visible outcomes.

---

## 4. Technical design

### 4.1 The frame

```
 ┌───────────────────────────────────────────────────────────────────┐
 │ SIMULATE   fixed 120 Hz sub-step, vehicle physics, AI, race state │
 ├───────────────────────────────────────────────────────────────────┤
 │ CULL       frustum + distance LOD over 300k ECS entities          │
 ├───────────────────────────────────────────────────────────────────┤
 │ G-BUFFER   raster (0.6× internal)                                 │
 │            albedo · normal+rough · material · depth · motion      │
 ├───────────────────────────────────────────────────────────────────┤
 │ SHADOWS    3 cascades, trackside objects (not the terrain)        │
 ├───────────────────────────────────────────────────────────────────┤
 │ RAY PASS   compute, half of the G-buffer res, checkerboard        │
 │            · sun shadow ray marched vs analytic heightfield        │
 │            · sky + sun BSDF sampling (atmospheric model)           │
 │            · one bounce screen-space indirect                      │
 ├───────────────────────────────────────────────────────────────────┤
 │ POLARIS    temporal accumulate (motion-vector reprojection)      │
 │            → À-Trous denoise (G-buffer guided)                     │
 │            → edge-aware spatial upscale + sharpen                  │
 ├───────────────────────────────────────────────────────────────────┤
 │ POST       AgX tonemap · bloom · motion blur · vignette           │
 ├───────────────────────────────────────────────────────────────────┤
 │ UI         HUD, minimap, menus                                    │
 └───────────────────────────────────────────────────────────────────┘
```

Full rationale: [ADR-0009](../adr/0009-ray-tracing-architecture.md).

### 4.2 The simulation

**ECS** — archetype storage, columnar components, 256-entity chunks, per-chunk
change detection. 300,000 entities are `Transform` + `InstanceData` + a tag.
Because the instance buffer is rebuilt only for chunks that changed, streaming a
new chunk costs a partial upload, not a full one.

**Job system** — work-stealing pool across the 4 performance cores with the
efficiency cores as spillover, sized from `hw.perflevel0.physicalcpu`. Used for
terrain generation, mesh building, instance scattering, and the racing-line
optimisation.

**Vehicle physics** — four-wheel raycast vehicle, documented in
[ADR-0010](../adr/0010-vehicle-physics.md).

### 4.3 World generation

Seeded and deterministic, in this order:

1. **Circuit spline** — seeded control points, smoothed, closed.
2. **Heightfield** — analytic function of world XZ. Coastal shape: sea level to
   one side, cliff rising to the other, shaped by the spline's distance field.
3. **Road mesh** — extruded along the spline with banking, width, and markings.
4. **Racing line** — iterative smoothing, then curvature-based speed limits.
5. **Scattering** — rocks, shrubs, grass, trees, guardrails, marker posts,
   determined by surface type, slope, and distance from the road. Poisson-ish
   distribution with per-species density.

All of it generated in parallel across the job system, in well under a second.

### 4.4 Particles

A GPU compute particle system, written from scratch:

- **Rain** — GPU-simulated, camera-relative wrapping box, stretched billboards.
- **Sea spray** — emitted where the road meets the cliff, blown by the wind.
- **Tyre dust and smoke** — emitted at the contact patch when slip exceeds a
  threshold, colour and rate driven by the surface type.
- **Exhaust** — from the car's tailpipe, rate tied to throttle.

One buffer, one compute kernel, one draw call per particle type.

### 4.5 Audio

Everything synthesised at runtime — no audio files, which keeps the submission
small and lets the engine sound respond continuously to the engine state.

- **Engine** — additive synthesis: a stack of sawtooth harmonics at the firing
  frequency, plus filtered noise for induction and exhaust. The harmonic
  amplitudes shift with load, so it sounds different at idle, on power, and
  overrun. This is how a good engine sound is actually made.
- **Tyres** — filtered noise, band-passed by slip and surface.
- **Wind** — filtered noise, cutoff and gain driven by speed.
- **Sea** — a slow, wide noise bed with slow amplitude modulation.
- **Rain** — dense high-frequency noise, gated by the weather state.

### 4.6 What was cut from the original architecture

| Cut | Why |
|---|---|
| General rigid-body solver | [ADR-0010](../adr/0010-vehicle-physics.md) |
| glTF asset pipeline with offline cooking | Assets are a fixed, small set. A runtime importer is enough. |
| Deferred render graph with transient aliasing | The pipeline is a fixed sequence of passes. The graph is over-engineering for one frame structure. |
| Editor, runtime UI framework, iOS host, audio buses | Not needed for a three-minute desktop demo. |

---

## 5. What makes this a competition entry

Judged on **innovation, creativity, social impact, or inclusivity**.

- **Innovation** — a path-traced racing game with a custom upscaler, from scratch,
  in Swift, on a platform with no hardware ray tracing. That last part is the
  interesting bit: there is no RT hardware on Apple silicon and no Metal RT API, so
  every ray is computed by us.
- **Creativity** — the seed system. Every circuit is shareable, and sharing is
  built into the HUD.
- **A real entry, not a demo** — it is a complete racing game: a circuit, four
  cars with distinct handling, four AI opponents that race honestly, full timing
  and sector splits, weather that changes, and a results screen.

### Deliberately deferred

Things that would strengthen *inclusivity* or *social impact*, if time allows and
only if time allows:

- **Photo mode** with shareable screenshots — cheapest possible win.
- **Driving assists** (steering, traction, ABS) — a genuine accessibility feature,
  and honest to call it one.
- **Reduced-motion and colourblind-safe palettes** — small, and they map onto
  Apple's accessibility values.
- **A "relaxed" race mode** with no timer.

---

## 6. Risks

| Risk | Likelihood | Mitigation |
|---|---|---|
| The car doesn't feel good | **High** | First playable car is a milestone in week 9, not a late step. Tuning sessions are scheduled explicitly. This risk needs your hands, not mine. |
| The ray pass is too slow at 60 fps | Medium | Internal resolution is adaptive (0.5×–0.75×). If it isn't converging by 1 Feb, the raster fallback ships. |
| Temporal smearing during fast motion | Medium | Motion-vector reprojection, history clamping on large reprojection error. |
| Asset licensing | **Unknown** | Verify the cars' provenance *now*. See §8. |
| Model import | Medium | A glTF 2.0 loader is needed regardless. Budget it, don't assume it. |
| Scope creep into AI sophistication | Medium | AI is line-following by decision ([ADR-0010](#)). No learning, no personalities. |
| The demo video isn't ready | Medium | Video is scheduled in week 14, with the final feature freeze before it. |
| Team of one | **High** | The engine is the user's own; the AI assistant accelerates coding but cannot judge feel, art, or sound. |

---

## 7. Success criteria

The submission is successful if, on 28 February:

1. The app builds from a clean checkout with **Xcode 27**, on a Mac that is not the
   developer's, with no network.
2. It launches to a rendered frame in **under 3 seconds** on an M-series Mac.
3. It holds **60 fps** at 1440p on an M4 with the full 300k-entity world.
4. A judge can drive it for **30 seconds** without instructions.
5. A judge can complete a **two-lap race** and see a result.
6. The **entity counter** is visibly climbing or holding at 300k+, with the frame
   rate unaffected.
7. The circuit **seed is on screen** and copyable.
8. There is a **90-second demo video** showing the cold open, a lap, the vista,
   the weather change, and the results.
9. The writeup explains the ray-tracing architecture, Polaris, the ECS, and is
   honest about the screen-space limitation.

---

## 8. Assets and licensing

The submission rules state the app must be the individual's own work; third-party
open-source-licensed code and public-domain images and sounds are permitted with
credit and an explanation.

| Asset | Source | Status |
|---|---|---|
| 4–5 car models | Already on the developer's machine | **Licence must be verified.** Commercial game assets cannot ship. |
| Circuit / terrain | Procedural, generated by the engine | Clean. |
| Textures and materials | Procedural or sourced | Licence to verify. |
| Audio | Synthesised at runtime | Clean. |
| Fonts | System fonts or an open-source family | Clean. |
| Sky model | Analytic, written by the engine | Clean. |

**Action required:** confirm the provenance of the car models. If they are
self-made, or from a CC0 / CC-BY source, or from an asset store licence that
permits redistribution, they can ship with a credit line. If they came from a
commercial title, they cannot — and we will need a different plan for the cars,
which is a large enough problem that it needs to be resolved before week 4.
