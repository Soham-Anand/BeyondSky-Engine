# BeyondSky Racing

A coastal cliff racing game, built on **BeyondSky Engine** — an original 3D
engine written entirely in Swift for macOS.

The engine is compiled into the self-contained `BeyondSky.xcframework` next to this
project, so this project builds without any other source on your machine.

## Opening

1. Open `BeyondSky-Racing.xcodeproj`.
2. Select the `BeyondSky Racing` scheme.
3. Press Run (⌘R).

The app opens in a borderless window with a sky, a race HUD, and an engine
telemetry window. The telemetry window can be dragged to a second display.

## Requirements

- macOS 14 or later
- Xcode 27 or later (the app is built with Xcode 27.2)
- A Metal-capable GPU — any Apple silicon Mac qualifies

## What's inside

| Folder | Contents |
|---|---|
| `Sources/` | The game: the app shell, the HUD, the race logic, the world generator |
| `Engine/BeyondSky.xcframework` | The engine, prebuilt, universal (arm64 + x86_64) |
| `Engine/Source/` | The engine source, for reading |
| `Engine/Shaders/` | The Metal shaders, compiled into the app's metallib |
| `Scenes/` | Scene files |
| `Assets/` | Cars, textures, materials |
| `Resources/` | Bundled resources |
| `docs/` | Architecture and design documents |

## Controls

| Key | Action |
|---|---|
| W / S | Throttle / brake |
| A / D | Steer |
| Space | Handbrake |
| C | Cycle camera |
| P | Photo mode |
| ⌘I | Toggle the engine telemetry window |
| ⌘R | Start race |
| ⌘R | Restart race |
| ⌘N | New seed |
| ⌘F | Full screen |
| ⌘Q | Quit |

## The engine

The engine is a first-class artifact, not a pile of code behind the game. Open the
telemetry window (⌘I) and you are looking at a real ECS: the archetype table, the
column layouts, the chunk counts, and the per-frame timing. Press F3 in the game
window to overlay the engine internals on top of the race.

The architecture is documented in `docs/`:

- `docs/design/beyondsky-racing.md` — the game and technical design
- `docs/roadmap.md` — the 15-week schedule
- `docs/adr/` — the architecture decision records
- `docs/architecture/` — module map, ECS, rendering, concurrency, assets

## Building the engine (optional)

The engine source is included under `Engine/Source/`. To rebuild the framework
from source, run `./Scripts/build-engine.sh` from the *engine* repository. The
resulting `BeyondSky.xcframework` is dropped into `Engine/` and replaces the
prebuilt one.

## Notes for the Swift Student Challenge

- The app is fully offline. All assets are bundled.
- The app is an Xcode app, built with Xcode 27.
- The app can be experienced within three minutes: launch, drive, race.
- All content is in English.
