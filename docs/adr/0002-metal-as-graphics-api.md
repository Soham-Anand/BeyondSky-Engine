# ADR-0002: Metal Is the Only Graphics API in v1

**Status:** Accepted
**Date:** 2026-11-11

## Context

Every engine eventually faces the "which backends do I support?" question. Supporting
several means an abstraction layer, which costs performance (indirection, dispatch),
complexity, and testing surface.

The user requirement is explicit: **the engine is tied to the Apple ecosystem.** Metal is
the only graphics API on every Apple platform, it is the most mature modern API available
on any platform (explicit barriers, residency control, function specialization), and it
is the only one that can be used from Swift without a C++ bridge.

## Decision

`BSRendering` targets Metal exclusively. There is no `GraphicsBackend` enum, no
`IGraphicsDevice` protocol, and no `OtherRenderer` implementation.

This does **not** mean the engine is written as raw Metal calls everywhere. The engine
introduces:

- A **render graph** abstraction (`RenderGraph`, `RenderPass`) — but it compiles directly
  to Metal command encoders, with no virtual dispatch in the hot path.
- **Value-typed capability descriptions** (`RenderCapabilities`, `PipelineKey`) so that
  behaviour differences across devices are *data*, not branching on a backend type.
- Direct, unwrapped use of Metal types (`MTLTexture`, `MTLBuffer`, `MTLRenderCommandEncoder`)
  in the resource and pass layers, because wrapping them would add a pointer hop for no
  benefit.

Feature-level branching (`MTLDevice.supportsFamily`) drives capability flags that the
engine reads as data.

## Consequences

### Positive
- No abstraction tax. Command encoding writes directly into Metal's structures.
- Full access to Metal 3/4 features: `MTLBarrier`, function specialization,
  `MTLRenderPipelineState` acceleration structures, mesh shaders on M4.
- Swift-native: no C++ interop, no bridging headers, no wrapper library.
- The engine can target every current Apple platform from one codebase.

### Negative
- No Windows/Linux/Web support, ever, unless a second backend is added later.
- Metal API churn (deprecated methods, renamed types between major versions) is felt
  directly. Mitigation: a thin `BSRendering/MetalCompat` layer isolates version-specific
  calls behind small shims.

### Risks
- If a future platform (e.g. a non-Apple target) becomes a requirement, a real backend
  abstraction must be introduced then. Accepted: it is cheaper to add an abstraction at
  the boundary than to pay for one every day from day one.

## Alternatives Considered

- **A `GraphicsBackend` protocol with a Metal implementation.** Rejected: this is
  speculative generality with a permanent performance and clarity cost, for a platform
  that will never ship.
- **Abstract everything behind an immediate-mode renderer API.** Rejected: hides the
  hardware, prevents the render-graph work that the performance targets depend on, and
  makes it impossible to use Metal-specific features.
- **Vulkan/Metal cross-compilation layer (MoltenVK).** Rejected: adds a C++ dependency,
  contradicts the Apple-only constraint, and Metal is the better API on Apple hardware.
