# Asset Pipeline

> **Requirement:** zero runtime dependency on third-party importers, fast loading, and a
> content-addressed store so that identical assets are stored once.

---

## 1. Two Halves

The pipeline is split into an **offline import** phase and an **online load** phase.

```
  SOURCE ASSETS                IMPORT (offline)              COOKED (runtime)
  ─────────────                ─────────────────              ────────────────
  model.gltf        ─┐                                  ┌─▶   mesh.bsmesh
  albedo.png         ├──▶  [BSAssetImporter]  ──────────▶ ├──▶   texture.bsimage
  normal.exr        ─┤        (BSAssets, CLI)           ├──▶   material.bsmat
  sound.wav        ─┘                                  └──▶   audio.bssnd
```

- **Import** runs as a command-line tool (`bsassetc`) and in the editor. It reads source
  formats, bakes them into an engine-native container, and writes a `.bsasset` file plus a
  manifest entry.
- **Load** happens at runtime via `BSAssets`. The runtime never parses PNG, glTF, or WAV —
  it only reads engine containers. This keeps the shipped binary small and the load path
  fast and predictable.

---

## 2. Container Format: `.bsasset`

A custom binary container. Design goals: memory-map friendly, GPU-upload friendly,
version tolerant, and self-describing.

```
┌────────────────────────────────────────────────────────────┐
│  Header (64 bytes)                                         │
│  ┌──────────┬──────────┬──────────┬────────┬─────────────┐ │
│  │ magic    │ version  │ flags    │ crc32  │ chunkCount  │ │
│  │ 'BSAS'   │ u32      │ u32      │ u32    │ u32         │ │
│  └──────────┴──────────┴──────────┴────────┴─────────────┘ │
├────────────────────────────────────────────────────────────┤
│  Chunk table: chunkCount × { typeID u32, offset u64,      │
│                              size u64, crc32 u32 }        │
├────────────────────────────────────────────────────────────┤
│  Payload (each chunk 256-byte aligned)                     │
│    ├─ MESH     vertex/index buffers, LOD chain, bounds      │
│    ├─ IMAGE    mip chain, GPU format, sizes                │
│    ├─ MATERIAL shader permutation bits, texture refs       │
│    ├─ AUDIO    PCM samples, channel layout, loop points    │
│    ├─ ANIM     compressed keyframe tracks                  │
│    └─ SCENE    entity hierarchy, component defaults        │
└────────────────────────────────────────────────────────────┘
```

**Key properties:**
- **256-byte aligned chunks** — matches Metal's optimal buffer alignment and lets a chunk
  be uploaded directly with `didModifyRange` without a copy.
- **Per-chunk CRC32** — corruption is detected per chunk, not per file.
- **Version-tolerant** — a reader can skip unknown chunk types, so a newer cooked asset
  still loads in an older engine build (with missing features).
- **Memory-mappable** — `Data(contentsOf:options: .mappedIfSafe)` means the file lives in
  the page cache and is shared, not copied.

---

## 3. Content Addressing

Every asset is identified by the **SHA-256 hash of its source bytes plus the hash of its
importer settings**.

```
StableID(asset) = SHA256( sourceBytes || canonicalImporterSettings )[0..16]
```

Consequences:
- The same PNG imported twice is stored once.
- Changing an importer setting (e.g. compression quality) produces a different ID, so both
  versions can coexist and the manifest decides which is used.
- The ID is stable across machines and checkouts — it becomes a content-addressed key in
  the asset registry, and can be used for delta patching and CDN delivery.

`StableID` is a 128-bit value (truncated SHA-256) stored as two `UInt64`s.

---

## 4. Importers

| Source | Importer | Output |
|---|---|---|
| `.png`, `.jpg`, `.tiff`, `.exr` | `TextureImporter` | `.bsasset` (IMAGE) |
| `.gltf`, `.glb` | `ModelImporter` | `.bsasset` (MESH) + (ANIM) |
| `.wav`, `.aiff`, `.caf` | `AudioImporter` | `.bsasset` (AUDIO) |
| `.ttf`, `.otf` | `FontImporter` | `.bsasset` (FONT) |
| `.json` (custom) | `JSONImporter` | `.bsasset` (SCENE) |

### 4.1 Texture import

Pipeline:
1. Decode to a linear-space float or half-float buffer.
2. Apply sRGB → linear if the source is sRGB.
3. Generate mip chains with a box/linear filter (correct for the platform).
4. Compress: **ASTC 6×6** on Apple silicon (fast to decode, good quality), **BC7** for
   Intel Macs, `RGBA8Unorm` fallback for unsupported.
5. Pack normal maps into `RGBA8` with the standard (x, y, z) reconstruction in the shader,
   or use `RGBA8_SNorm`+z where available.

Quality settings (max size, compression, sRGB flag, mip mode) are part of the importer
settings hash, so changing them invalidates the derived ID.

### 4.2 Model import

- Parses glTF 2.0 (core + `KHR_materials_*`, `KHR_texture_transform`, `KHR_draco_mesh_compression`).
- Produces a **vertex buffer in a canonical layout**: position, normal, tangent (optional),
  UV0, UV1 (optional), colors, joint indices, joint weights — interleaved and aligned.
- Generates **LOD chains** by decimating with quadric error metrics, splitting at
  material boundaries, and preserving silhouette edges.
- Produces an **AABB and a bounding sphere** per LOD for culling.
- Produces a **skeleton** with inverse bind matrices and a joint hierarchy.

Vertex layout is canonical across all meshes so that a single `MTLVertexDescriptor` and a
single pipeline variant serve every mesh. This is what keeps the pipeline cache at a
dozen entries rather than hundreds.

### 4.3 Audio import

- Decodes to PCM at a target sample rate (48 kHz default, matching typical game output).
- Supports mono and stereo; multi-channel is downmixed or kept for surround.
- Computes a **loop point** for seamless music looping (cross-fade aligned).
- Optionally encodes to IMA4 or AAC for size, with a PCM fallback.

---

## 5. Runtime Loading

### 5.1 The registry

```swift
public final class AssetRegistry: Sendable {
    public func descriptor(for id: StableID) -> AssetDescriptor?
    public func load(_ id: StableID) async throws -> Asset
}
```

`AssetDescriptor` holds the location, type, size, dependencies, and a `Weak` reference to
the loaded object. The registry is the authority on **what exists**; it never holds
strong references to loaded assets (that would leak the whole graph).

### 5.2 Reference counting & residency

`AssetCache` holds loaded assets with a strong refcount and an eviction policy:

- Assets referenced by a live entity are pinned.
- Unreferenced assets are evicted when the memory budget is exceeded (LRU).
- Eviction order is computed from the dependency graph so that a material is evicted before
  the textures it references.

### 5.3 Batch loading

```swift
let scene = try await assets.loadBatch(sceneID)
```

The dependency graph is walked topologically; all leaves load concurrently, then parents.
A `BSAssetBundle` describes a pre-warmed set (e.g. "everything needed for level 3") so a
level load is one call.

### 5.4 Asynchronous decode

Decoding (PNG decompression, glTF parse, mesh building) happens on the I/O actor, off the
game thread. The result is a CPU-side representation that the render actor then uploads to
the GPU.

---

## 6. Hot Reload (Editor Only)

In the editor, `HotReload` watches the source tree with a filesystem watcher (`DispatchSource`
on the directory). When a file changes:

1. Re-run the importer for that file.
2. Compute the new `StableID`.
3. Replace the loaded asset in the registry, **preserving in-place references** where the
   type allows, so running systems keep working.

Shader hot reload recompiles the affected Metal functions and rebuilds the affected
pipeline states, without an app restart.

---

## 7. Manifest

The project manifest maps logical paths (`/textures/hero/albedo.png`) to `StableID`s and
records the importer settings and dependencies.

```json
{
  "version": 3,
  "assets": {
    "a3f1...c2": {
      "path": "/textures/hero/albedo",
      "type": "texture",
      "source": "textures/hero/albedo.png",
      "settings": { "maxSize": 2048, "compression": "astc6x6", "srgb": true },
      "deps": []
    }
  }
}
```

The manifest is a committed artifact (generated by the importer, checked in like a
lockfile). Binary `.bsasset` files live in a git-ignored content-addressed store
(`Assets/Store/<first-2-hex>/<id>.bsasset`) so the repository stores only text.

---

## 8. Performance Targets

| Operation | Target |
|---|---|
| Load a 4K compressed texture (mmap + copy to GPU) | < 8 ms |
| Load a 50k-triangle mesh with 3 LODs | < 25 ms |
| Load a 60s stereo music track | < 15 ms (streamed) |
| Registry lookup by `StableID` | < 100 ns |
| Dependency graph walk for a bundle of 500 assets | < 2 ms |

---

## 9. Known Limitations (Accepted)

1. **Cooked assets are platform-specific.** Accepted; the manifest records the platform.
2. **No runtime glTF loading.** Accepted; it keeps the binary small and the load path
   deterministic. A future "load user mods" feature would add a runtime importer.
3. **Texture compression is lossy.** Accepted; 6×6 ASTC is visually near-lossless for
   game textures. A "lossless" import option preserves PNG data for UI atlases.
