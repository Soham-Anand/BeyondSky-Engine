# Rendering

> **Requirement:** the renderer is Metal-only for v1, tuned for Apple silicon, and built
> around a deferred render graph so that passes, resources, and GPU memory are explicit.

---

## 1. Principles

1. **Explicit resource lifetimes.** Every texture and buffer is owned by the
   `ResourceRegistry`, has a declared lifetime, and lives either in a resident heap or in a
   transient arena.
2. **Automatic pass dependency resolution.** The engine declares *what* each pass reads and
   writes; the graph computes *when* each pass runs and where barriers go.
3. **Transient resource aliasing.** Render targets that are written and then discarded are
   allocated from a shared heap and their memory is reused for the next pass that needs it.
   This is the single biggest memory win in a deferred renderer.
4. **Batching by pipeline and material.** Draw calls are sorted by pipeline state so the
   GPU's state-change cost is amortized.
5. **CPU/GPU concurrency.** The CPU encodes frame N+1 while the GPU renders frame N. Target
   two frames of latency.

---

## 2. Module Contents

```
BSRendering/
├── Context/
│   ├── RenderContext.swift          device, queue, swapchain, capabilities
│   ├── RenderCapabilities.swift     feature-level, family, MSAA, HDR, barycentrics…
│   └── RenderTargetDescriptor.swift
├── Graph/
│   ├── RenderGraph.swift            compile + execute
│   ├── RenderPass.swift             pass description (reads/writes/side effects)
│   ├── ResourceRegistry.swift       texture/buffer ownership + residency
│   ├── TransientAllocator.swift     aliasing analysis + heap sub-allocation
│   └── PassCompiler.swift           topological sort, culling, barrier insertion
├── Pipelines/
│   ├── PipelineCache.swift          MTLRenderPipelineState cache
│   ├── PipelineKey.swift            canonical descriptor / hashing
│   └── PipelineStateBuilder.swift
├── Resources/
│   ├── MeshPool.swift               vertex/index buffer management
│   ├── TexturePool.swift            texture creation, mips, compression
│   ├── BufferPool.swift             uniform/storage/indirect buffers
│   └── SamplerCache.swift
├── Scene/
│   ├── Camera.swift                 projection, frustum, view, jitter
│   ├── VisibilityBuilder.swift      ECS → draw list
│   ├── DrawList.swift / DrawBatch.swift
│   ├── FrustumCuller.swift
│   ├── OcclusionCuller.swift        Hi-Z
│   └── LODSelector.swift
├── Lighting/
│   ├── ClusteredLightGrid.swift
│   ├── ShadowAtlas.swift            cascaded shadow maps
│   └── IBL.swift                    prefiltered environment maps
├── Passes/
│   ├── ShadowPass.swift
│   ├── GBufferPass.swift
│   ├── ForwardPass.swift
│   ├── TransparentPass.swift
│   ├── SkinningPass.swift           compute
│   └── PostProcessingPass.swift
└── Post/
    ├── TonemapPass.swift            AgX
    ├── BloomPass.swift
    ├── TAAPass.swift
    └── CompositePass.swift
```

---

## 3. The Render Graph

### 3.1 Declaring a pass

```swift
graph.addPass(
    RenderPass(
        name: "GBuffer",
        reads:  [.depth, .lightingBuffer],
        writes: [.gbufferAlbedo, .gbufferNormal, .gbufferMaterial],
        sideEffects: false
    )
) { ctx in
    ctx.draw(gbufferPipeline, with: drawList.opaque)
}
```

### 3.2 Compilation

`PassCompiler` runs once per frame (or is cached if the graph is static — see §3.5):

1. **Build the dependency graph.** A pass producing resource *R* depends on the pass that
   produces *R* and on every pass that last wrote *R* (WAR) or will read it (RAW).
2. **Topologically sort.** Deterministic ordering; ties broken by insertion order, so the
   compiled order is stable frame to frame.
3. **Cull dead passes.** A pass whose outputs are never read and which has no side effects
   is removed. If the final framebuffer isn't consumed by the present, the present pass
   survives because it *does* have a side effect.
4. **Compute resource lifetimes.** For each resource, find the interval
   `[firstWrite, lastRead]`.
5. **Allocate transient resources.** Any resource whose lifetime is entirely within the
   frame and which is not externally visible is assigned a **transient** slot. Slots are
   sub-allocated from a shared `MTLHeap`, reusing the memory of a dead resource for a new
   one of compatible size/format. Aliasing is only allowed when the intervals do not
   overlap and the formats are compatible (or a copy is inserted).
6. **Insert barriers.** Where two passes touch the same resource, a barrier is inserted
   with the correct scope (`.texture` / `.buffer` / `.sampleBuffer`) and
   `before`/`after` access flags. On Apple silicon with unified memory, the required scope
   is usually `.texture`; on discrete GPUs (future) `.device` would be needed for a
   buffer→texture hazard.

### 3.3 Execution

```swift
let compiled = graph.compile()
compiled.execute(in: context.commandBuffer)
```

Each pass maps to a `MTLRenderCommandEncoder` or `MTLComputeCommandEncoder`. The graph
requests encoders lazily and returns them to a pool, so the number of encoder allocations
per frame is bounded by the pass count, not the draw count.

### 3.4 Transient aliasing in practice

A typical frame's transient set:

| Resource | Format | Size | Lifetime | Reused by |
|---|---|---|---|---|
| `gbufferAlbedo` | `RGBA8Unorm` | 1920×1080×4 | GBuffer → Lighting | — |
| `gbufferNormal` | `RGBA16Float` | 1920×1080×8 | GBuffer → Lighting | — |
| `depth` | `Depth32Float` | 1920×1080×4 | GBuffer → Transparent | shadow atlas |
| `lightingBuffer` | `RGBA16Float` | 1920×1080×8 | Lighting → Post | — |
| `bloomMip0` | `RGBA16Float` | 1/2 res | Bloom chain | — |
| `bloomMip1` | `RGBA16Float` | 1/4 res | Bloom chain | `bloomMip0` (different format size) |

The lighting buffer and the bloom chain's first mip are the usual winners: both are
written, read once, and discarded, so they can share one transient allocation.

Expected saving versus non-transient allocation: **30–45%** of per-frame render target
memory.

### 3.5 Static vs. dynamic graph

The graph structure is usually stable across frames — only the *contents* change. So:

- The **structure** (passes, dependencies, resource lifetimes) is compiled once and cached,
  keyed by a graph signature.
- The **transient allocation** is re-derived each frame only if sizes changed (e.g. window
  resize).
- Any change to the pass set invalidates the cached structure and triggers a recompile.

---

## 4. Pipelines

`MTLRenderPipelineState` creation is expensive (hundreds of microseconds). The
`PipelineCache` keys pipelines by a canonical `PipelineKey`:

```swift
public struct PipelineKey: Hashable {
    public var shaderFunction: String
    public var vertexDescriptor: VertexDescriptor
    public var pixelFormat: MTLPixelFormat
    public var depthFormat: MTLPixelFormat
    public var sampleCount: Int
    public var blendState: BlendState
    public var cullMode: MTLCullMode
    public var windingOrder: MTLWindingOrder
    public var depthCompare: MTLCompareFunction
    public var depthWriteEnabled: Bool
}
```

`PipelineKey` is `Hashable` with a hand-written `hash(into:)` that hashes the raw bytes of
the underlying Metal enums, so hashing is a few nanoseconds.

Pipelines are created **asynchronously** ahead of use (a background task compiles the
pipeline for the next frame while the current frame renders) so the first frame using a
material never stalls.

---

## 5. Resources & Residency

### 5.1 The ResourceRegistry

Every GPU resource is registered with:

- A `ResourceID`.
- Its `MTLResource` handle.
- Its size in bytes and its `MTLPixelFormat`/usage.
- Its **visibility**: `persistent` (survives the frame) or `transient` (frame-scoped).

### 5.2 Residency

On Apple silicon, GPU memory is unified, so the classic VRAM budget problem mostly
disappears — but residency management still matters for:

- Avoiding unbounded growth of transient allocations.
- Keeping the working set in cache.
- Predictable memory usage for the player.

The registry maintains a budget (default: 25% of physical memory, configurable). When the
budget is exceeded, it evicts:

1. Unused transient allocations (reset per frame anyway).
2. Persistent resources not referenced this frame, oldest-evicted first.
3. Streamed-in mip levels of textures (keeping the highest-resolution mip resident).

Eviction is reported through `DiagnosticHub` so the editor can show it.

### 5.3 Textures

- Mip chains generated on the GPU where possible (`generateMipmaps`).
- ASTC compression for Apple silicon (`ASTC 6x6` / `8x8`) with BC7 fallback for Intel
  Macs.
- `SRGB` formats for colour data, `Linear` for data textures (normal maps, masks).
- Texture atlases for UI, generated at import time.

---

## 6. Visibility & Culling

### 6.1 Visibility build

The `VisibilityBuilder` runs during the prepare phase and pulls from the ECS:

```
BSECS entities
   │  (Transform, MeshInstance, MaterialTag)
   ▼
VisibilityBuilder
   │  1. Resolve world transforms for visible entities
   │  2. Frustum test against the camera frustum
   │  3. Hi-Z occlusion test
   │  4. LOD selection
   │  5. Sort by (pipeline, material, mesh)
   ▼
DrawList  →  DrawBatch[]  →  render passes
```

The draw list is allocated from the **frame arena**, so producing it does not allocate
from the system heap.

### 6.2 Culling

- **Frustum culling** — AABB vs. 6 planes, SIMD4 dot products, branchless. ~1 ns per entity.
- **Occlusion culling** — a Hi-Z (hierarchical depth) pyramid built from the previous
  frame's depth buffer; entity AABBs are rasterized into a reduced-resolution depth buffer
  and compared. Conservative: an entity is culled only when it is *fully* behind
  previously-written depth. Uses the previous frame's data (one-frame latency), which is
  standard.
- **LOD** — screen-space-error driven selection between mesh LODs.

### 6.3 Sorting

Draws are sorted by `(pipelineID, materialID, meshID)`. The comparator is a radix/partition
sort on precomputed `UInt32` keys rather than a comparison sort — O(n) and cache-friendly.
This is the classic "sort by pipeline" trick that turns thousands of draw calls into
dozens of state changes.

---

## 7. Lighting

### 7.1 Model

A **clustered forward** lighting model:

- A 2D screen-space grid (e.g. 16×9 clusters) with a 3D depth slice (e.g. 24 slices)
  partitions the view frustum.
- Each cluster stores a light index list, built by testing each light's sphere against
  cluster AABBs on the CPU and packing into a GPU buffer.
- The fragment shader looks up its cluster and iterates the lights.

This gives the flexibility of forward rendering (any number of lights, MSAA-friendly) with
the cost control of deferred (bounded per-pixel light count).

### 7.2 Shadows

- Cascaded shadow maps (3–4 cascades) for directional lights, with a blend region to avoid
  seams.
- Stable cascade fitting (rounded to texel increments) to eliminate shimmer under camera
  motion.

### 7.3 IBL

- Pre-filtered environment maps (GGX prefiltering at import time) for specular.
- Brushed/LUT irradiance for diffuse.
- Irradiance volumes for local lighting changes, baked offline.

### 7.4 Tone mapping

**AgX** is the default (Apple's tone-mapping curve, available through
`Camera`/`CoreImage` support), with ACES and Reinhard available as alternatives. AgX
handles saturated highlights (e.g. a sun) without the hue-shifting that Reinhard causes.

---

## 8. Post-Processing

| Pass | Purpose |
|---|---|
| Bloom | Threshold + progressive downsample/upsample (13-tap down, 9-tap tent up) |
| TAA | Temporal reprojection with jittered projection + velocity buffer |
| Tonemap | AgX / ACES / Reinhard → sRGB |
| Color grade | Lift/Gamma/Gain, saturation, contrast |
| Vignette | Optional, cheap |
| Composite | Final resolve to the swapchain, optional upscaling (FSR-style) |

Post-processing runs on a **fullscreen triangle** — three vertices, no vertex buffer,
generated in the vertex shader from `vertex_id`.

---

## 9. Skinning

- **GPU skinning** via a compute shader: one thread group per mesh, reads the joint matrix
  palette from a buffer, writes skinned positions/normals.
- Joint matrices are uploaded once per frame for all animated entities into a single
  palette buffer (offset per entity).
- **CPU fallback** when the entity count is below a threshold (avoid dispatch overhead) or
  when the device lacks the required compute support.
- Vertex format supports 4 and 8 influences per vertex; a 12-byte index buffer selects
  between 4-bone and 8-bone vertex variants to avoid a universal 8-bone layout.

---

## 10. Frame Graph Summary (v1 Target)

```
 [Shadow]     4 cascades × 2048² depth          → shadowAtlas
 [Skinning]   compute, all animated meshes       → skinnedVerts
 [GBuffer]    opaque geometry                    → gbufferAlbedo/Normal/Material, depth
 [Lighting]   clustered forward, shadow lookup   → lightingBuffer
 [Transparent] sorted back-to-front, depth test  → swapchain
 [Bloom]      threshold + down/up chain          → bloomTexture
 [TAA]        temporal resolve                   → resolved
 [Tonemap]    AgX                               → LDR
 [Composite]  grade + vignette + upscale        → swapchain
 [UI]         BSUI draw commands                → swapchain
```

---

## 11. Performance Targets

1920×1080, Apple M4, Deferred clustered-forward:

| Metric | Target |
|---|---|
| CPU frame time (visibility + record) | < 4.5 ms |
| Draw calls (typical scene) | < 1,200 |
| GPU frame time | < 10 ms |
| Pipeline cache hit rate | > 99% |
| Transient render target memory | < 120 MB |

---

## 12. Known Limitations (Accepted)

1. **Occlusion culling is one frame late.** Accepted; standard practice, avoids the
   depth-prepass dependency.
2. **Clustered lighting breaks down with extreme light counts** (> ~256 per cluster).
   Accepted: such scenes should use a light culling volume or the deferred path.
3. **Two frames of latency.** Accepted for throughput; a "low latency" mode trades
   throughput for a one-frame pipeline and is planned for Phase 7.
4. **MSAA and deferred lighting** interact: the current plan is to resolve to a
   non-MSAA target for the lighting pass. Edge-aware AA in TAA mitigates the rest.
