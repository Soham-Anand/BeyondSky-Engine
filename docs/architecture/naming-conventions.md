# Naming Conventions

Consistency is a performance feature as much as a readability feature: predictable names
mean predictable code, and predictable code means the compiler can specialise.

---

## 1. Types

| Kind | Convention | Example |
|---|---|---|
| Struct / class / enum | `UpperCamelCase` | `Transform`, `RenderGraph`, `AssetRegistry` |
| Protocol | `UpperCamelCase` + `Protocol` suffix | `WindowProtocol`, `ComponentProtocol` |
| Generic parameter | `UpperCamelCase`, short | `T`, `Element`, `Storage` |
| Closure / opaque type | descriptive | `Body`, `Handler` |

**No type-name suffixes.** Not `ComponentProtocol`, not `SystemStruct`, not `ConfigClass`.
Swift's type system already distinguishes these.

**Module prefixes.** Engine modules are prefixed `BS` only where a name would plausibly
collide with application code:

- Always prefixed: error and result types (`BSError`, `BSResult`), asset-facing types
  (`BSMaterial`, `BSMesh`, `BSAsset`), editor types (`BSInspector`).
- Never prefixed: ubiquitous domain types (`Vec3`, `Mat4`, `Transform`, `Entity`,
  `World`, `Camera`).

---

## 2. Functions & Properties

| Kind | Convention | Example |
|---|---|---|
| Function | `lowerCamelCase` | `update(world:context:)` |
| Method with a side effect | `lowerCamelCase`, verb-first | `insert(_:)`, `remove(_:)` |
| Pure computation | `lowerCamelCase`, noun or verb | `length`, `distance(to:)` |
| Property | `lowerCamelCase` | `position`, `childCount` |
| Constant | `lowerCamelCase` | `maxEntities` |
| Boolean | `is`/`has`/`can`/`should` prefix | `isVisible`, `hasChildren`, `canRender` |
| Mutating action | `verb` + `mutating` keyword | `mutating func translate(by:)` |

**No leading underscores** for privacy — use `private` / `fileprivate` / `internal`. The
only exception: `_ = ` for the intentionally-unused-parameter idiom in closures.

**Acronyms are capitalized as words:** `GPU`, `CPU`, `API`, `ECS`, `AABB`, `UI`, `ID`.
Not `Gpu`, not `GpuBuffer`, not `Id`.

---

## 3. Files

- One primary type per file; the file is named after the type.
  `RenderGraph.swift` contains `RenderGraph`.
- Extensions live in the primary type's file unless the extension is large and
  specifically grouped, in which case it gets its own file named
  `TypeName+Concern.swift` (e.g. `RenderGraph+Debug.swift`).
- Protocol conformances for a type that is only conformed to for one platform live in the
  platform module.
- Test files mirror source paths:
  `Tests/BSECSTests/WorldTests.swift`.

---

## 4. Modules

| Module | Prefix | Contents |
|---|---|---|
| `BSCore` | `BS` | Result, error, logging, clock, RNG, arena |
| `BSMath` | `BS` | Vectors, matrices, quaternions, bounds |
| `BSSerialization` | `BS` | Binary IO, versioning |
| `BSPlatform` | `BS` | OS surface protocols |
| `BSShaders` | `BS` | Metal library management |
| `BSAssets` | `BS` | Asset registry and loaders |
| `BSECS` | `BS` | Entities, components, systems |
| `BSPhysics` | `BS` | Collision and dynamics |
| `BSAnimation` | `BS` | Skeletal animation |
| `BSAudio` | `BS` | Audio engine |
| `BSRendering` | `BS` | Render graph and resources |
| `BSUI` | `BS` | Runtime UI |
| `BSEditor` | `BS` | Editor tooling |
| `BSApp` | `BS` | Host application |

---

## 5. Swift Language Rules

**Sendability.**
- `public` types in the simulation layer are `Sendable` unless they contain a class
  reference with mutable state.
- Mutable classes are either `actor`s or explicitly documented as thread-confined.
- `@unchecked Sendable` appears only on `ComponentSpan` and the `JobSystem`'s internal
  descriptors, with the invariant documented at the declaration.

**Concurrency keywords.**
- Use `async`/`await` for I/O-shaped work; use the job system for CPU-parallel work.
- `nonisolated(unsafe)` is banned by `Scripts/check-concurrency.sh`.

**Error handling.**
- `throws` only at I/O and platform boundaries.
- Everything else returns `BSResult<T, BSError>`.
- `fatalError` only for engine misconfiguration detected at startup.

**Access control.**
- `public` = the module's stable API.
- `package` = visible to other modules in the same package (used for tight engine-internal
  couplings that should not be public API).
- `internal` = module-private.
- No `open` — the engine has no subclassing contracts.

**Documentation.**
- Every `public` type gets a doc comment stating its responsibility and, where relevant,
  its thread-safety guarantee.
- `///` for API docs, `//` for implementation notes.

---

## 6. Metal Shaders

- File names match their primary function: `gbuffer.metal`, `lighting.metal`.
- Shader structs are prefixed by the pass that owns them: `GBufferOutput`, `ClusterLight`.
- Uniforms live in a single `struct Uniforms` per pass, matching Swift layout exactly.
- Swift↔Metal struct layout is verified by `Tests/BSShaderLayoutTests.swift`, which
  compares `MemoryLayout<T>.stride` against the `sizeof` reported by Metal reflection.
- Vertex attribute names match the Swift `VertexDescriptor` field names exactly.

---

## 7. Numbers & Units

- All engine-internal quantities are **Float32** unless stated otherwise. Storage uses
  Float32; math may use Float64 internally for accumulation.
- **Units are SI-ish and explicit in the name** when ambiguity is possible:
  `deltaTimeSeconds`, `distanceMeters`, `angleRadians`.
- Angles are **radians** everywhere; conversion helpers are named `degrees(_:)` /
  `radians(_:)`.
- Coordinates are **right-handed, Y-up, -Z forward** (OpenGL/Metal convention), with the
  engine's forward vector being `-Z` in view space.

---

## 8. Abbreviation Whitelist

Only these abbreviations are permitted in identifiers. Anything else must be spelled out.

`vec` `mat` `quat` `aabb` `sphere` `frustum` `gpu` `cpu` `api` `ecs` `ui` `io` `id` `uv`
`w` `h` `dt` `ms` `fps` `rt` `dir` `idx` `cfg` `tmp` `min` `max` `pos` `rot` `scale`
`tex` `shader` `vs` `fs` `cs`

---

## 9. Formatting

- 4-space indentation, no tabs.
- 120-column soft limit.
- Trailing commas in multi-line collections.
- A blank line between logical sections; no blank line at the top of a block.
- Braces on the same line for declarations; the "K&R" style used by the Swift API
  Design Guidelines.
