# ADR-0005: An Apple-Only Toolchain

**Status:** Accepted
**Date:** 2026-11-11

## Context

The engine is built for the Apple ecosystem and is meant to feel like a first-party Apple
framework in quality and integration. That goal extends beyond runtime dependencies into
the build and project tooling.

Modern Xcode project files are notoriously hostile to source control: the `project.pbxproj`
is a plist with opaque 24-hex-character object identifiers, and merging conflicts in it are
painful and frequent. This has produced a small ecosystem of project generators — XcodeGen
(Tuist/YAML), Tuist (Swift), and others — that express the project in a text format and
generate the `.xcodeproj`.

The requirement is explicit: **the project must be fully Xcode and Swift, tied to the
Apple ecosystem.**

## Decision

The Xcode project is a **first-class, hand-authored `.xcodeproj`** committed to the
repository. No third-party project generator is used, and no external build system
(CMake, Meson, Bazel, Tuist) is involved.

Concretely:

- `BeyondSky.xcodeproj` is the source of truth for targets, build settings, and schemes.
- Targets are added and modified through Xcode's own UI, and the result is committed.
- The build is driven by `xcodebuild` using the standard schemes.
- Every target is a **static library** except `BSApp`, which is the application.
- `project.yml` / `Package.swift` / `CMakeLists.txt` do **not** exist. There is no
  duplicate source of truth.

The only auxiliary tooling is a small set of shell scripts under `Scripts/` that
*validate* the project (`check-layering.sh`, `check-concurrency.sh`). They are checks, not
generators — the project remains fully editable in Xcode.

## Consequences

### Positive
- The repository contains only Apple-native artefacts. Anyone with Xcode can open the
  project and build it with no extra tooling, no package manager, no global install.
- The project is genuinely "just Xcode": no indirection between the source of truth and
  what the developer sees.
- Build settings, signing, entitlements, and scheme configuration are managed by Xcode
  itself, so they stay consistent with Apple's tooling and current best practice.
- No dependency on a third-party tool's release cadence or syntax.

### Negative
- **Adding a module requires editing the `.xcodeproj`**, which means Xcode (or careful
  manual `pbxproj` editing). This is slower than editing a YAML file.
- **Merge conflicts in `project.pbxproj`** are possible when two branches add targets
  concurrently. Mitigated by the convention that target/folder additions are done in
  dedicated, small commits and rebased before editing.
- **No automated project validation beyond compilation.** Mitigated by CI building every
  target and running the `Scripts/` checks.

### Risks
- As the project grows to 15+ targets, `project.pbxproj` becomes large (thousands of
  lines). This is the same burden every native Xcode project carries; it is accepted
  because the alternative — a generator — violates the stated constraint.

## Alternatives Considered

- **XcodeGen (`project.yml`).** Rejected: introduces a third-party global tool and a
  YAML schema the developer must learn, for a requirement that explicitly asks for a
  fully-Xcode project.
- **Tuist.** Rejected: heavier than XcodeGen, still third-party, and adds a Swift
  manifest that duplicates the build system.
- **Swift Package Manager for the engine + Xcode project for the app.** Rejected: it
  creates two build systems with different semantics (SPM can't express app targets,
  Info.plists, entitlements, or Metal shader compilation the same way), and the
  duplicate manifest is a divergence risk.
- **CMake / Meson / Bazel.** Rejected: not Apple-native, and Xcode's build system is
  perfectly capable at this scale.
