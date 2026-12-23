# ADR-0006: Content-Addressed, Offline-Cooked Asset Pipeline

**Status:** Accepted
**Date:** 2026-11-11

## Context

Assets reach a game in one of two ways: raw, or processed. Unity and Unreal both
process assets offline into engine-specific binary formats, and load only those at
runtime. The alternative — parsing PNG and glTF at runtime — is convenient for
prototyping but costs startup time, ships third-party parsers in the binary, and makes
load-time performance unpredictable.

The engine also needs to know *what* content exists, what depends on what, and how to
reload it during development.

## Decision

The asset pipeline is **offline-cooked** and **content-addressed**.

1. **Import phase (offline).** `bsassetc`, a command-line tool built from `BSAssets`,
   reads source files (PNG, glTF, WAV, TTF), bakes them into engine-native `.bsasset`
   containers, and updates a project manifest.
2. **Cooked format.** `.bsasset` is a custom binary container: a 64-byte header, a chunk
   table, and 256-byte-aligned payload chunks. Each chunk carries its own CRC32.
3. **Content addressing.** An asset's identity is
   `SHA256(sourceBytes || canonicalImporterSettings)`, truncated to 128 bits. Identical
   inputs always produce the same ID, regardless of machine or checkout order.
4. **Runtime loads only cooked assets.** The runtime never parses PNG, glTF, or WAV.
5. **Manifest.** A committed text file maps logical paths to IDs and records importer
   settings and dependencies. Binary assets live in a git-ignored content-addressed store.
6. **Dependency graph.** Assets declare dependencies (texture → material → mesh → prefab),
   enabling topological batch loading and ordered eviction.

## Consequences

### Positive
- **Fast, predictable loading.** No runtime parsing; the load path is a memory map plus
  a GPU upload.
- **Deduplication.** The same source imported twice is stored once.
- **Reproducible builds.** The content store is a pure function of the sources and the
  importer settings.
- **Small binary.** No third-party parsers ship in the app.
- **Offline work.** Import cost is paid once, not at load time; the import tool can use
  all cores.
- **Delta-friendly.** Because the store is content-addressed, a changed asset produces a
  new file rather than modifying one, which keeps caching and incremental sync trivial.

### Negative
- **Source files must be re-imported after every change.** Mitigated by the editor's hot
  reload and by the CLI tool's watch mode.
- **Two representations on disk** (source and cooked). Mitigated by a clear directory
  convention and a git-ignored store.
- **Runtime-only assets** (e.g. user-generated content) have no place in this pipeline.
  Accepted for v1; a runtime importer could be added later behind the same `AssetLoader`
  protocol.

### Risks
- **Container format version drift.** If the format changes incompatibly, every cooked
  asset must be re-cooked. Mitigated by a version field, per-chunk versioning, and a
  `bsassetc --verify` mode in CI that fails when a stale asset is detected.

## Alternatives Considered

- **Runtime parsing of PNG/glTF.** Rejected: slower loads, larger binary, unpredictable
  frame hitches, and it contradicts the "no third-party runtime dependency" principle.
- **Path-based asset identity** (`/textures/hero/albedo`). Rejected: renaming a file
  breaks every reference, and changing importer settings silently changes the content
  without changing the path — the exact bug content addressing prevents.
- **Loading assets directly from source with no cooking.** Rejected for the same reasons
  as runtime parsing.
