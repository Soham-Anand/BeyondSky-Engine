# __PROJECT_NAME__

A standalone macOS game built with **BeyondSky Engine** (`__ENGINE_VERSION__`).

## Building & Running (No Engine Install Required)

This project is 100% self-contained and includes the prebuilt universal
`Engine/BeyondSky.xcframework`. It compiles on any Mac with Xcode without needing the
BeyondSky Engine repository installed:

1. Open `__PROJECT_NAME__.xcodeproj` in Xcode.
2. Press **Run** (`⌘R`).

## Project Layout

- `BeyondSky.project.json` — Project metadata and default map configuration.
- `Content/Maps/` — Scene files (`.bsmap` packages) edited in **BeyondSky Editor**.
- `Content/Models/` — Custom `.usdz` 3D assets.
- `Content/Vehicles/` — Vehicle physics presets (`.bsvehicle`).
- `Sources/Scripts/GameScript.swift` — Your game's custom logic, checkpoint/lap rules, AI spawning, and trigger callbacks.
- `Sources/Game/GameRuntime.swift` — Scene loader, 60 Hz physics loop, and Metal rendering bridge.
- `Sources/App/` — Native macOS window, menu bar, and HUD overlay.
- `Engine/BeyondSky.xcframework` — Prebuilt universal (`arm64` + `x86_64`) BeyondSky Engine XCFramework.
- `Optional/` — Full source code of BeyondSky Engine and BeyondSky Editor for reference.
