/// The editor window, laid out like Unreal Engine:
///
///     ┌──────────────────── toolbar ────────────────────┐
///     │ Modes    │        Viewport        │ Outliner     │
///     │ & tools  │                        ├──────────────┤
///     │          ├────────────┬───────────┤ Details      │
///     │          │ Content    │ Output Log│              │
///     └──────────┴────────────┴───────────┴──────────────┘

import BeyondSky
import SwiftUI

struct EditorWindowView: View {
    @Environment(EditorState.self) private var state
    @State private var controller: ViewportController?

    var body: some View {
        HSplitView {
            ModesPanel()
                .frame(minWidth: 250, idealWidth: 280, maxWidth: 380)

            VSplitView {
                ZStack(alignment: .topLeading) {
                    if let controller {
                        ViewportView(controller: controller)
                        if let error = controller.setupError {
                            ContentUnavailableView("The 3D view couldn't start", systemImage: "exclamationmark.triangle",
                                                   description: Text(error))
                                .background(.black.opacity(0.6))
                        }
                    }
                    ViewportOverlay()
                }
                .frame(minHeight: 320)

                HSplitView {
                    ContentBrowserPanel().frame(minWidth: 300)
                    OutputLogPanel().frame(minWidth: 260)
                }
                .frame(minHeight: 140, idealHeight: 190, maxHeight: 360)
            }
            .frame(minWidth: 520)

            VSplitView {
                OutlinerPanel().frame(minHeight: 180)
                DetailsPanel(controller: controller).frame(minHeight: 240)
            }
            .frame(minWidth: 270, idealWidth: 310, maxWidth: 440)
        }
        .toolbar { toolbar }
        .navigationTitle(title)
        .onAppear {
            if controller == nil {
                let made = ViewportController(state: state)
                controller = made
                // Load the open map into the new viewport.
                made.reload()
                SelfTest.run(state: state, controller: made)
            }
        }
        .sheet(isPresented: Binding(get: { state.showNewTerrainSheet }, set: { state.showNewTerrainSheet = $0 })) {
            NewTerrainSheet().environment(state)
        }
    }

    private var title: String {
        let project = state.project?.file.name ?? "BeyondSky Editor"
        let map = state.mapURL?.deletingPathExtension().lastPathComponent ?? ""
        return "\(project) — \(map)\(state.isDirty ? " •" : "")"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { state.closeProject() } label: { Label("Projects", systemImage: "square.grid.2x2") }
                .help("Return to Project Browser (⇧⌘W)")
            Button { state.saveMap() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .help("Save the map (⌘S)")
            Button { state.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!state.canUndo).help("Undo (⌘Z)")
            Button { state.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!state.canRedo).help("Redo (⇧⌘Z)")
        }
        ToolbarItemGroup(placement: .principal) {
            Picker("Mode", selection: Binding(get: { state.mode }, set: { state.mode = $0 })) {
                ForEach(EditorMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Editing mode")

            Picker("Gizmo", selection: Binding(get: { state.gizmoMode }, set: { state.gizmoMode = $0 })) {
                Image(systemName: "arrow.up.and.down.and.arrow.left.and.right").tag(GizmoMode.move).help("Move (W)")
                Image(systemName: "arrow.triangle.2.circlepath").tag(GizmoMode.rotate).help("Rotate (E)")
                Image(systemName: "arrow.up.left.and.arrow.down.right").tag(GizmoMode.scale).help("Scale (R)")
            }
            .pickerStyle(.segmented)
            .help("Gizmo: move, rotate or scale")

            Toggle(isOn: Binding(get: { state.gizmoLocal }, set: { state.gizmoLocal = $0 })) {
                Image(systemName: state.gizmoLocal ? "cube" : "globe")
            }
            .help(state.gizmoLocal ? "Local axes" : "World axes")
            Toggle(isOn: Binding(get: { state.snapEnabled }, set: { state.snapEnabled = $0 })) {
                Image(systemName: "squareshape.split.3x3")
            }
            .help("Snap to grid")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                state.toggleTestDrive()
            } label: {
                Label(state.isTestDriving ? "Stop" : "Test Drive",
                      systemImage: state.isTestDriving ? "stop.fill" : "play.fill")
            }
            .tint(state.isTestDriving ? .red : .green)
            .help("Drive the map (⌥P). Esc stops.")
            Toggle(isOn: Binding(get: { !state.audioMix.isMuted }, set: { state.audioMix.isMuted = !$0 })) {
                Image(systemName: state.audioMix.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            }
            .help(state.audioMix.isMuted ? "Unmute Engine & World Audio (M)" : "Mute Engine & World Audio (M)")
            Button {
                state.openInAnimator(state.carAsset)
            } label: {
                Label("Animator", systemImage: "waveform.path.ecg")
            }
            .help("Open the Mesh Animator window (⌥⌘A)")
            Button { state.openInXcode() } label: { Label("Open in Xcode", systemImage: "hammer") }
                .help("Open the game project in Xcode")
        }
    }
}

/// Hosts the Metal view inside SwiftUI.
struct ViewportView: NSViewRepresentable {
    let controller: ViewportController

    func makeNSView(context: Context) -> BSMetalView { controller.view }
    func updateNSView(_ nsView: BSMetalView, context: Context) {}
}

/// Hints, camera speed and the Test Drive telemetry on top of the 3D view.
struct ViewportOverlay: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.isTestDriving {
                TelemetryView(telemetry: state.telemetry)
                Text("W/S drive · A/D steer · Space handbrake · Q/E shift · X auto/manual · 1–4 preset · M mute · R reset · Esc stop")
                    .font(.caption)
                    .padding(6)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white)
            } else {
                Text(state.mode.hint)
                    .font(.caption)
                    .padding(6)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white)
                    .frame(maxWidth: 520, alignment: .leading)
            }
            Spacer()
            HStack(spacing: 10) {
                Text("\(state.renderStats.drawCalls) draws · \(state.renderStats.triangles / 1000)k triangles · \(state.document.props.count) props")
                if !state.statusMessage.isEmpty { Text("· \(state.statusMessage)").lineLimit(1) }
            }
            .font(.caption.monospacedDigit())
            .padding(5)
            .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(.white.opacity(0.9))
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}

struct TelemetryView: View {
    let telemetry: DriveTelemetry

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading) {
                Text("\(Int(telemetry.speedKPH.rounded()))").font(.system(size: 34, weight: .bold).monospacedDigit())
                Text("km/h").font(.caption)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("Gear \(telemetry.gear < 0 ? "R" : "\(telemetry.gear)")").font(.headline)
                    Text(telemetry.manualTransmission ? "MAN" : "AUTO")
                        .font(.caption2.bold())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                }
                Text("\(Int(telemetry.rpm)) rpm").font(.callout.monospacedDigit())
                ProgressView(value: Double(min(1, telemetry.rpm / 7000))).frame(width: 110)
            }
            if telemetry.wheels.count == 4 {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
                    GridRow { Text("Wheel").bold(); Text("Load").bold(); Text("Slip").bold(); Text("Ground").bold() }
                    ForEach(0..<4, id: \.self) { index in
                        let wheel = telemetry.wheels[index]
                        GridRow {
                            Text(["FL", "FR", "RL", "RR"][index])
                            Text("\(Int(wheel.load)) N")
                            Text(String(format: "%.1f°", wheel.slipAngle.radiansToDegrees))
                            Text(wheel.isGrounded ? wheel.surface.name : "air")
                        }
                    }
                }
                .font(.caption.monospacedDigit())
            }
        }
        .padding(10)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(.white)
    }
}

struct NewTerrainSheet: View {
    @Environment(EditorState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var size: Float = 512
    @State private var resolution = 129
    @State private var baseHeight: Float = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Terrain").font(.title2.bold())
            if state.document.terrain != nil {
                Label("This replaces the current terrain. You can undo it.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout)
            }
            Form {
                NumberField(title: "Size (metres)", value: $size)
                Picker("Detail", selection: $resolution) {
                    Text("Low (65)").tag(65)
                    Text("Medium (129)").tag(129)
                    Text("High (257)").tag(257)
                    Text("Very high (513)").tag(513)
                }
                NumberField(title: "Starting height", value: $baseHeight)
            }
            Text("Detail is how many points each side has. More points means finer sculpting but slower editing.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    state.createTerrain(size: max(32, min(size, 8000)), resolution: resolution, baseHeight: baseHeight)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}
