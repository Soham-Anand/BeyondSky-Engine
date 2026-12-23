/// A self-test: `--snapshot <folder>` opens the project given with `--open`, takes
/// pictures of the editor window and the 3D view (in each mode, and while test
/// driving), writes them as PNG files, and quits. It needs no screen-recording
/// permission because the editor draws the pictures itself.

import AppKit
import BeyondSky

@MainActor
enum SelfTest {
    static var folder: URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1])
    }

    static func run(state: EditorState, controller: ViewportController) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        Task { @MainActor in
            func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
            await wait(2)

            @MainActor func snap(_ name: String) {
                if let window = controller.view.window, let content = window.contentView,
                   let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
                    content.cacheDisplay(in: content.bounds, to: bitmap)
                    if let data = bitmap.representation(using: .png, properties: [:]) {
                        try? data.write(to: folder.appendingPathComponent("\(name)-window.png"))
                    }
                }
                if let pixels = controller.snapshotPixels(width: 960, height: 540) {
                    ImageExport.writePNG(bgra: pixels, width: 960, height: 540,
                                         to: folder.appendingPathComponent("\(name)-viewport.png"))
                }
                print("snapshot \(name)")
            }

            // Select something so the gizmo and Details panel have content.
            if let road = state.document.roads.first {
                state.select(.road(road.id))
                state.focusSelection()
            }
            await wait(0.5)
            snap("select")

            if let prop = state.document.props.first(where: { $0.assetID == ProceduralAssets.pine }) {
                state.select(.prop(prop.id))
                state.focusSelection()
            }
            await wait(0.5)
            snap("prop")

            for mode in [EditorMode.landscape, .road, .markers, .environment] {
                state.mode = mode
                await wait(0.6)
                snap(mode.rawValue)
            }
            state.mode = .select

            state.startTestDrive()
            controller.selfTestThrottle = true
            await wait(4)
            snap("testdrive")
            let telemetry = state.telemetry
            print(String(format: "testdrive speed=%.1f km/h gear=%d grounded=%@", telemetry.speedKPH, telemetry.gear,
                         telemetry.grounded ? "yes" : "no"))
            controller.selfTestThrottle = false
            state.stopTestDrive()

            print("frames rendered: \(controller.framesRendered), window visible: \(controller.view.window?.isVisible ?? false), occlusion visible: \(controller.view.window?.occlusionState.contains(.visible) ?? false)")
            print("undo available: \(state.canUndo), dirty: \(state.isDirty)")
            for entry in DiagnosticHub.shared.recent where entry.level >= .warning {
                print("log: \(entry.formatted)")
            }
            NSApp.terminate(nil)
        }
    }
}
