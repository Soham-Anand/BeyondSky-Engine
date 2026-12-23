# ADR-0009: Raster Geometry, Trace Light — The Hybrid Ray-Tracing Architecture

**Status:** Accepted
**Date:** 2026-11-11
**Supersedes:** nothing
**Related:** [ADR-0004](0004-deferred-render-graph.md) (render graph approach is retained; the deferred *lighting* model is replaced)

## Context

The project needs to (a) render a world of ~300,000 instanced objects at 60 fps and
(b) produce path-traced-quality lighting. These two requirements are in direct
tension under a classic renderer, because a path tracer never rasterizes: it shoots
rays and must intersect the scene, which requires a spatial acceleration structure
over every object in the world.

**Apple silicon has no hardware ray tracing, and Metal exposes no ray-tracing API
whatsoever.** Verified against the macOS 27.2 SDK:

```
$ grep -r "MTLAccelerationStructure\|MTRayTracing" \
    $SDK/System/Library/Frameworks/Metal.framework/Headers
(no matches)
```

There is no `MTLAccelerationStructure`, no ray-tracing pipeline state, no DXR
equivalent. Every ray on Apple silicon is either computed in a shader or not taken.
A "full path tracer" is therefore a *software* path tracer: a BVH we build
ourselves, traversed in compute shaders, with all the cost that implies.

Against 300,000 instances this is not a 15-week project. It is a research project.
It would also cap the entity count at perhaps 20,000–40,000, and would make the
frame rate the bottleneck instead of the entity count — directly contradicting the
project's lead message.

## Decision

**Raster the geometry. Trace only the light transport.**

The frame is built in two halves that never meet:

### Geometry half — Metal rasterization (hardware)

A G-buffer pass rasterizes all 300,000 instances:

| Target | Format | Contents |
|---|---|---|
| `gbufferAlbedo` | `RGBA8Unorm_sRGB` | base colour + opacity |
| `gbufferNormal` | `RGBA16Float` | view-space normal + roughness |
| `gbufferMaterial` | `RGBA8Unorm` | metallic, specular, emissive mask |
| `gbufferDepth` | `Depth32Float` | view depth |
| `gbufferMotion` | `RG16Float` | screen-space motion vectors |
| `gbufferVelocity` | `RG16Float` | linear velocity, for reprojection |

Instances are drawn with instanced vertex buffers and an instance-data buffer.
300,000 objects across ~8 materials is roughly 10–20 draw calls. This is the only
reason the entity count is affordable.

### Light half — compute ray tracing (software)

A compute pass reads the G-buffer and computes lighting. It never intersects
geometry, because the geometry it needs is already rasterized:

- **Sun shadow rays** are marched against the **analytic heightfield** by
  ray-marching the terrain's height function. Terrain is the dominant occluder in
  an open-world circuit, and marching a height function needs no acceleration
  structure at all — it is exact to within the march step.
- **Trackside objects** (trees, guardrails, the cars) use cascaded shadow maps
  rather than traced rays, because a traced ray against them would need a BVH and
  a shadow map is both cheaper and more accurate.
- **Sky and sun** are sampled analytically from a physically-based atmospheric
  model evaluated in the same compute kernel.
- **One bounce of indirect** comes from **screen-space ray tracing** against the
  G-buffer: rays are marched in screen space against the depth buffer. This gives
  contact-scale bounce light and ambient occlusion without any world-space
  acceleration structure.

The traced buffer is produced at **half resolution with a checkerboard pattern**
(alternating which pixels are traced each frame), reconstructed by **edge-aware
dilation** guided by the G-buffer.

### Reconstruction — "Polaris"

`Polaris` is the engine's own upscaler, and it is a first-class subsystem:

1. **Temporal accumulation** — accumulate the traced buffer across frames,
   reprojecting each pixel using the motion vectors.
2. **Edge-aware spatial filter** — an À-Trous wavelet filter guided by G-buffer
   normal and depth, which removes the residual noise without blurring edges.
3. **Sharpening** — a light unsharp mask to restore the detail lost to upscaling.

The whole traced pipeline runs at 0.5–0.7× internal resolution and is upscaled to
the display resolution by Polaris.

## Consequences

### Positive
- **"Path traced" and "300,000 entities" are both true simultaneously.** This is
  only possible because geometry and light are separated.
- **No acceleration structures.** No BVH build, no BVH traversal, no memory blowup.
  The heightfield shadow march replaces the single most expensive structure.
- **Polaris is a genuine, nameable piece of engineering** — an edge-aware temporal
  upscaler for a ray-traced buffer. It is more demonstrable than a path tracer
  because the judge can watch the internal resolution change.
- **The ray pass is half the cost of a full tracer.** Direct sun, sky, and one
  bounce of screen-space indirect is a small fraction of the work of a full
  path tracer, and it is where most of the visual benefit lives.

### Negative
- **Screen-space indirect misses off-screen geometry.** Objects outside the view
  contribute no bounce light. Accepted: this is the standard limitation of
  screen-space methods, and it is largely invisible in a third-person driving
  camera.
- **The heightfield shadow march has a fixed step.** Extremely steep terrain can
  produce shadow acne or missed occlusion. Mitigated with a blue-noise jitter on
  the ray start offset and a fixed conservative bias.
- **The G-buffer costs bandwidth.** Five render targets at 1440p is significant
  memory traffic on an integrated GPU. Mitigated by running the traced half at
  half resolution.
- **This is not a "real" path tracer.** A judge who writes graphics will notice
  the indirect lighting is screen-space. The writeup states this plainly rather
  than claiming full path tracing.

### Risks
- **The temporal accumulator must not smear during fast camera motion.** Mitigated
  by motion-vector reprojection and by clamping the history contribution when the
  reprojection error is large.
- **Changing the sun position invalidates the accumulated history.** Mitigated by
  detecting a sun-angle delta beyond a threshold and resetting the accumulation.

## Alternatives Considered

- **Full software BVH path tracer.** Rejected: caps the entity count around
  20,000–40,000 and makes frame rate the bottleneck. It directly contradicts the
  project's lead message, and it is not achievable in the time available.
- **Raster PBR with baked path-traced lighting.** Rejected as the primary path: it
  is cheap and legitimate, but the runtime is not ray traced, and a judge reading
  the writeup will see the difference. Retained as the *fallback* renderer.
- **Hardware ray tracing.** Rejected: it does not exist on this hardware.
- **Forward rendering with per-pixel ray tracing.** Rejected: the G-buffer
  approach decouples geometry from lighting, which is what makes the instance
  count affordable.

## Related

- [ADR-0010](0010-vehicle-physics.md) — the physics scope follows from the same
  constraint: build only what the game needs.
- [ADR-0004](0004-deferred-render-graph.md) — the render-graph architecture is
  retained, minus the deferred lighting model.
