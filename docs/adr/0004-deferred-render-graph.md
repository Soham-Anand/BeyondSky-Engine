# ADR-0004: Deferred Render Graph with Transient Resource Aliasing

**Status:** Accepted
**Date:** 2026-11-11

## Context

A modern renderer juggles many render targets: G-buffers, depth, lighting buffers,
shadow atlases, bloom chains, TAA history, and the composite output. Written naively —
each target allocated on creation and kept alive — this consumes a lot of memory that is
sitting idle most of the frame.

Additionally, managing barriers by hand across a growing pass list is error-prone: a
missing barrier produces a frame that renders correctly 90% of the time and flickers
under motion. That class of bug is expensive to find.

## Decision

The renderer uses a **deferred render graph**:

1. **Passes declare their resource reads and writes.** The engine does not expose raw
   Metal encoder calls to pass authors; it exposes a `RenderPass` with an access
   declaration.
2. **The graph computes the schedule.** A pass compiler builds the dependency graph,
   topologically sorts it, culls dead passes, computes resource lifetimes, inserts
   barriers, and allocates transient resources.
3. **Transient resource aliasing.** A render target whose lifetime is entirely within the
   frame and which is not externally visible is allocated from a shared `MTLHeap` and its
   memory is reused by a later, non-overlapping pass with a compatible format.
4. **The graph structure is cached.** Pass dependencies do not change frame to frame, so
   the compiled structure is cached and only invalidated when the pass set changes.

## Consequences

### Positive
- **30–45% less render target memory.** Transient aliasing is the single largest memory
  win available to a deferred renderer.
- **Barriers are correct by construction.** No manual barrier management, no missing
  barrier bugs.
- **Dead passes are eliminated automatically.** A pass whose output is unused costs
  nothing.
- **The graph is inspectable.** The editor can display the pass schedule, resource
  lifetimes, and the aliasing plan — which is invaluable for understanding GPU cost.
- **Reordering for free.** Because the schedule is computed, passes can be re-sorted to
  improve overlap without touching pass code.

### Negative
- **Compile time.** Compiling the graph takes time on the order of tens of microseconds.
  Mitigated by caching the compiled structure across frames.
- **An indirection layer** between pass authors and Metal. Pass authors cannot call
  arbitrary Metal encoder methods; only what the abstraction exposes.
- **Aliasing analysis is subtle.** Format compatibility, array slices, and
  texture-vs-buffer hazards all need care. Mitigated by conservative rules: when in
  doubt, no aliasing.
- **Debugging is harder.** "Which pass wrote this pixel?" requires tooling. Mitigated by
  the editor's graph inspector.

### Risks
- A bug in the aliasing analysis could produce cross-frame corruption that is very hard
  to diagnose. Mitigation: a `BSRendering` validation mode that disables aliasing and
  compares the output against the aliased path, run in CI on a golden scene.

## Alternatives Considered

- **Manual render targets and barriers.** Rejected: the correctness risk and the
  maintenance cost scale badly with pass count.
- **Immediate-mode rendering.** Rejected: it makes the memory story worse (targets live
  for the whole frame) and forfeits graph-level optimisations.
- **Automatic aliasing without a graph** (e.g. Metal's `MTLHeap` reuse by hand).
  Rejected: it is the same complexity as manual barrier management, with less structure.
- **Forward rendering only.** Rejected: no G-buffer means no deferred light clustering
  and a harder time meeting the GPU budget with many lights.
