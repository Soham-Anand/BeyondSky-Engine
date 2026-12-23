# BeyondSky Engine

A native macOS 3D game engine and Unreal-style world editor written in **Swift 6** and **Metal** with zero third-party runtime dependencies — powered strictly by Apple frameworks (`Metal`, `AppKit`, `SwiftUI`, `AVFoundation`, `ModelIO`, `Accelerate`, `GameController`).

---

## Highlights (`v0.2.0`)

- **7-Layer Strict DAG Architecture** (`Core → Math → Platform/Serialization → Assets/Map/Geometry/Shaders → ECS/Physics/Audio → Rendering/Scene/UI → App/Editor`): enforced by [check-layering.sh](Scripts/check-layering.sh) and Swift 6 `complete` strict concurrency via [check-concurrency.sh](Scripts/check-concurrency.sh).
- **Archetype Columnar ECS**: 8-byte generational `Entity` handles grouped into cache-friendly 256-entity `ContiguousArray` chunks (`Engine/Sources/ECS/`).
- **Metal 4× MSAA Forward Renderer** (`SceneRenderer` + `SceneShaders`): texel-snapped `2048×2048` directional shadow mapping, alpha-cutout foliage shadows, procedural terrain splat blending, extruded tarmac/gravel splines, 4-octave Gerstner water with depth foam & Fresnel reflection, `LOD0/LOD1/LOD2` spatial vertex clustering, 6-plane frustum culling, and a 4-slot shared `MTLBuffer` instance ring.
- **4-Substep Simarcade Vehicle Physics** (`RaycastVehicle`): 240 Hz suspension spring-dampers, front/rear anti-roll bars, Ackermann geometry, limited-slip differential torque split, Pacejka slip curves, friction circle clamping, and manual/automatic sequential transmission (`Q`/`E` paddles, `X` toggle).
- **Real-Time Procedural Vehicle & Spatial Audio** (`AVAudioEngine` + allocation-free DSP): crank-order combustion harmonics, 24 dB/oct dynamic muffler filtering, damped tailpipe cavity resonance, turbo spool & lift-off compressor flutter, sequential shift spark-cut/clunk/downshift blip, stereo gravel pebble spray, tire squeal, and Doppler spatialization.
- **External `.xcframework` Game Projects**: BeyondSky Editor creates and manages independent standalone Xcode projects linked against `BeyondSky.xcframework`, featuring live Terrain sculpting/painting, Spline roads, Foliage scatter, **Test Drive**, and a dedicated **Mesh Animator** window (keyframes + math formula curve graphs + wheel rig detection).

---

## Requirements

- macOS 14.0+ (Apple silicon recommended)
- Xcode with Swift 6 support (`Scripts/gen-projects.py` targets `MACOSX_DEPLOYMENT_TARGET = 14.0`)

---

## Quick Start

```bash
# 1. Regenerate Xcode projects & workspace cleanly from source folders
python3 Scripts/gen-projects.py

# 2. Validate module layering & Swift 6 strict concurrency rules
./Scripts/check-layering.sh
./Scripts/check-concurrency.sh

# 3. Build the universal BeyondSky.xcframework + SDK bundle (into ./SDK)
./Scripts/build-sdk.sh Release

# 4. Run Engine (199 tests) and Editor (53 tests) suites
xcodebuild test -workspace BeyondSky.xcworkspace -scheme BeyondSky -destination 'platform=macOS'
xcodebuild test -workspace BeyondSky.xcworkspace -scheme BeyondSkyEditor -destination 'platform=macOS'
```

Open `BeyondSky.xcworkspace` in Xcode and run the **`BeyondSkyEditor`** scheme (or download the prebuilt `BeyondSky-SDK-v0.2.0.zip` and `BeyondSky-Editor-v0.2.0-macOS.zip` from [GitHub Releases](https://github.com/Soham-Anand/BeyondSky-Engine/releases)).

---

## Repository Structure

| Path | Contents |
|---|---|
| `Engine/` | Core 7-layer framework source, Metal shaders, `BeyondSky.xcodeproj`, and `BeyondSkyTests` |
| `Editor/` | SwiftUI + AppKit + Metal visual editor (`BeyondSkyEditor`), Mesh Animator, Project Generator, and `EditorTests` |
| `Template/` | Standalone Xcode game project template (`GameRuntime`, `AppDelegate`, `GameScript`) instantiated by the Editor |
| `Scripts/` | `gen-projects.py`, `build-sdk.sh`, `build-engine.sh`, `check-layering.sh`, `check-concurrency.sh` |
| `docs/` | Architecture design notes (`docs/architecture/`) and Architecture Decision Records (`docs/adr/`) |
| `BeyondSky-Racing/` | Companion standalone racing app shell linking staged `BeyondSky.xcframework` |

---

## Documentation

- [Architecture Overview](docs/architecture/overview.md)
- [Module Map](docs/architecture/module-map.md)
- [ECS Design](docs/architecture/ecs.md)
- [Rendering](docs/architecture/rendering.md)
- [Concurrency Model](docs/architecture/concurrency.md)
- [Asset Pipeline](docs/architecture/assets.md)
- [Performance](docs/architecture/performance.md)
- [Architecture Decision Records](docs/adr/)
