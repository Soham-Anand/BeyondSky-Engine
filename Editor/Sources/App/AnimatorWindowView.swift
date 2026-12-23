/// Dedicated Animator Window: animate meshes & submeshes with keyframes or curve/formula graphs,
/// and inspect or customize live car wheel rotation & steering rigs.

import BeyondSky
import SwiftUI

struct AnimatorWindowView: View {
    @Environment(EditorState.self) private var state
    @State private var controller: AnimatorController?
    @State private var sidebarTab: SidebarTab = .partsAndWheels

    private enum SidebarTab: String, CaseIterable, Identifiable {
        case partsAndWheels = "Parts & Wheels"
        case tracks = "Tracks"
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if let controller {
                VStack(spacing: 0) {
                    AnimatorTransportBar(controller: controller)
                    Divider()
                    HSplitView {
                        leftSidebar(controller: controller)
                            .frame(minWidth: 280, idealWidth: 315, maxWidth: 400)
                        VSplitView {
                            AnimatorViewportPane(controller: controller)
                                .frame(minHeight: 260)
                            AnimatorDeckPane(controller: controller)
                                .frame(minHeight: 220, idealHeight: 270, maxHeight: 420)
                        }
                        .frame(minWidth: 520)
                    }
                }
            } else {
                ProgressView("Starting Mesh Animator…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 960, minHeight: 640)
        .onAppear {
            if controller == nil {
                controller = AnimatorController(state: state)
            }
        }
        .onChange(of: state.animatorAssetID) { _, newID in
            if let controller, controller.assetID != newID {
                controller.loadAsset(newID, from: state)
            }
        }
        .onChange(of: state.project?.folder) { _, _ in
            controller?.loadAsset(state.animatorAssetID, from: state)
        }
    }

    private func leftSidebar(controller: AnimatorController) -> some View {
        VStack(spacing: 0) {
            Picker("Sidebar", selection: $sidebarTab) {
                ForEach(SidebarTab.allCases) { tab in
                    Text(tab == .tracks ? "Tracks (\(controller.clip.tracks.count))" : tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(8)
            .background(.bar)
            Divider()
            switch sidebarTab {
            case .partsAndWheels:
                AnimatorPartsSidebar(controller: controller, onAddTrack: { sidebarTab = .tracks })
            case .tracks:
                AnimatorTracksSidebar(controller: controller)
            }
        }
    }
}

// MARK: - Top Transport Bar

private struct AnimatorTransportBar: View {
    @Environment(EditorState.self) private var state
    @Bindable var controller: AnimatorController

    var body: some View {
        HStack(spacing: 10) {
            assetPicker
            scaleAndFacingControls
            Divider().frame(height: 22)
            playbackControls
            Spacer(minLength: 8)
            presetsMenu
            Button("Apply Wheels") {
                controller.applyWheelRigToTestDrive()
            }
            .help("Sync wheel rig & car scale/facing into Test Drive and save animation clip")
            Button {
                controller.saveClip()
            } label: {
                Label("Save", systemImage: "square.and.arrow.down")
            }
            .help("Save animation clip to Content/Animations")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.bar)
    }

    private var assetPicker: some View {
        Picker("Mesh", selection: Binding(
            get: { controller.assetID },
            set: { newID in
                state.animatorAssetID = newID
                controller.loadAsset(newID, from: state)
            }
        )) {
            ForEach(ProceduralAssets.all, id: \.self) { id in
                Text(ProceduralAssets.displayName(id)).tag(id)
            }
            if !state.models.isEmpty {
                Divider()
                ForEach(state.models, id: \.self) { url in
                    let asset = state.project?.assetID(forModel: url) ?? url.lastPathComponent
                    Text(url.deletingPathExtension().lastPathComponent).tag(asset)
                }
            }
        }
        .frame(width: 210)
    }

    private var scaleAndFacingControls: some View {
        HStack(spacing: 6) {
            if !ProceduralAssets.isBuiltin(controller.assetID) {
                Toggle("Auto", isOn: Binding(
                    get: { controller.autoFit },
                    set: { auto in
                        controller.autoFit = auto
                        controller.reloadModel(preserveClip: true, editor: state)
                    }
                ))
                .toggleStyle(.checkbox)
                .help("Auto-fit longest dimension to 4.4 m")

                if !controller.autoFit {
                    TextField("Scale", value: $controller.explicitScale,
                              format: .number.precision(.fractionLength(0...3)))
                        .frame(width: 56)
                        .textFieldStyle(.roundedBorder)
                        .help("Visual scale")
                }
            }

            Picker("Facing", selection: $controller.yawDegrees) {
                Text("0°").tag(Float(0))
                Text("180°").tag(Float(180))
            }
            .pickerStyle(.segmented)
            .frame(width: 92)
            .help("Model forward orientation")
        }
    }

    private var playbackControls: some View {
        HStack(spacing: 6) {
            Button {
                controller.playheadTime = 0
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .help("Jump to 0.00s")

            Button {
                controller.isPlaying.toggle()
            } label: {
                Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
            }
            .help("Play / Pause (Space)")

            Toggle(isOn: $controller.clip.isLooping) {
                Image(systemName: "repeat")
            }
            .toggleStyle(.button)
            .help("Loop playback")

            Slider(value: $controller.playheadTime, in: 0...max(0.1, controller.clip.duration))
                .frame(width: 110)

            Text(String(format: "%.2f / %.2fs", controller.playheadTime, controller.clip.duration))
                .font(.caption.monospacedDigit())
                .frame(width: 82, alignment: .leading)

            TextField("Dur", value: Binding(
                get: { controller.clip.duration },
                set: { controller.clip.duration = max(0.2, $0) }
            ), format: .number.precision(.fractionLength(0...2)))
            .frame(width: 46)
            .textFieldStyle(.roundedBorder)
            .help("Clip duration (seconds)")

            Picker("Speed", selection: $controller.playbackSpeed) {
                Text("0.5×").tag(Float(0.5))
                Text("1×").tag(Float(1))
                Text("2×").tag(Float(2))
            }
            .frame(width: 64)
        }
    }

    private var presetsMenu: some View {
        Menu("Presets") {
            ForEach(AnimatorPreset.allCases) { preset in
                Button(preset.rawValue) {
                    controller.applyPreset(preset)
                }
            }
        }
        .frame(width: 90)
    }
}

// MARK: - Viewport Pane

private struct AnimatorViewportPane: View {
    @Bindable var controller: AnimatorController

    var body: some View {
        ZStack(alignment: .topLeading) {
            AnimatorMetalRepresentable(controller: controller)
            if let error = controller.setupError {
                ContentUnavailableView("Animator viewport couldn't start",
                                       systemImage: "exclamationmark.triangle",
                                       description: Text(error))
                    .background(.black.opacity(0.6))
            }

            HStack(spacing: 6) {
                ForEach(AnimatorCameraPreset.allCases) { preset in
                    Button(preset.rawValue) {
                        controller.setCameraPreset(preset)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Text("Drag: Orbit · Shift+Drag: Pan · Scroll: Zoom")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .padding(10)
        }
    }
}

private struct AnimatorMetalRepresentable: NSViewRepresentable {
    let controller: AnimatorController

    func makeNSView(context: Context) -> BSMetalView { controller.view }
    func updateNSView(_ nsView: BSMetalView, context: Context) {}
}

// MARK: - Left Sidebar: Parts & Wheel Rig

private struct AnimatorPartsSidebar: View {
    @Bindable var controller: AnimatorController
    let onAddTrack: () -> Void
    @State private var partFilter = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                wheelRigSection
                meshPartsSection
            }
            .padding(10)
        }
    }

    private var wheelRigSection: some View {
        let rig = controller.activeWheelRig
        return PanelSection(title: "Wheel Animator Rig") {
            HStack {
                Toggle("Live Wheel Preview", isOn: $controller.previewWheelsEnabled)
                Spacer()
                Button("Auto-Detect") { controller.autoDetectWheels() }
                    .controlSize(.small)
            }

            if controller.previewWheelsEnabled {
                ValueSlider(title: "Drive Speed", value: $controller.wheelPreviewSpeedKPH,
                            range: -60...140, format: "%.0f km/h")
                ValueSlider(title: "Front Steer", value: $controller.wheelPreviewSteerDegrees,
                            range: -35...35, format: "%.0f°")
                ValueSlider(title: "Suspension", value: $controller.wheelPreviewBounceMM,
                            range: -35...35, format: "%.0f mm")
            }

            Toggle("Enable in Test Drive", isOn: Binding(
                get: { rig.enabled },
                set: { v in
                    var updated = rig
                    updated.enabled = v
                    controller.activeWheelRig = updated
                }
            ))

            HStack {
                Toggle("Flip Spin", isOn: Binding(
                    get: { rig.spinDirection < 0 },
                    set: { flipped in
                        var updated = rig
                        updated.spinDirection = flipped ? -1 : 1
                        controller.activeWheelRig = updated
                    }
                ))
                Toggle("Flip Steer", isOn: Binding(
                    get: { rig.steerDirection < 0 },
                    set: { flipped in
                        var updated = rig
                        updated.steerDirection = flipped ? -1 : 1
                        controller.activeWheelRig = updated
                    }
                ))
            }
            .font(.caption)

            ForEach(WheelSlot.allCases) { slot in
                let count = rig[slot].submeshIndices.count
                let isSelected = controller.selectedWheelSlot == slot
                HStack(spacing: 6) {
                    Button {
                        controller.selectedWheelSlot = isSelected ? nil : slot
                    } label: {
                        HStack {
                            Text(slot.shortLabel).bold().frame(width: 24, alignment: .leading)
                            Text(count == 0 ? "none" : "\(count) part\(count == 1 ? "" : "s")")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .cyan : nil)
                    .controlSize(.small)

                    Button("Assign") {
                        controller.assignSelectedSubmesh(to: slot)
                    }
                    .controlSize(.small)
                    .disabled(controller.selectedSubmeshIndex == nil)
                    .help("Assign currently selected mesh part below to \(slot.label)")

                    if count > 0 {
                        Button {
                            controller.clearWheelSlot(slot)
                        } label: {
                            Image(systemName: "xmark.circle")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    private var meshPartsSection: some View {
        let submeshes = controller.model?.submeshes ?? []
        return PanelSection(title: "Mesh Hierarchy (\(submeshes.count))") {
            TextField("Filter parts…", text: $partFilter)
                .textFieldStyle(.roundedBorder)

            HStack {
                Button {
                    controller.selectedSubmeshIndex = nil
                    controller.selectedWheelSlot = nil
                } label: {
                    Label("Whole Mesh", systemImage: "cube")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .tint(controller.selectedSubmeshIndex == nil && controller.selectedWheelSlot == nil ? .accentColor : nil)
                .controlSize(.small)

                Button("+ Track") {
                    controller.addTrack(target: .wholeMesh, property: .rotationY, mode: .keyframes)
                    onAddTrack()
                }
                .controlSize(.small)
            }

            ForEach(Array(submeshes.enumerated()), id: \.offset) { index, sub in
                let title = sub.name.isEmpty ? "Part \(index)" : sub.name
                let label = sub.material.name.isEmpty ? title : "\(title) · \(sub.material.name)"
                if partFilter.isEmpty || label.localizedCaseInsensitiveContains(partFilter) || sub.nodePath.localizedCaseInsensitiveContains(partFilter) {
                    HStack(spacing: 4) {
                        Button {
                            controller.selectedSubmeshIndex = index
                            controller.selectedWheelSlot = nil
                        } label: {
                            Text("\(index): \(label)")
                                .font(.caption)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            controller.selectedSubmeshIndex == index
                                ? Color.accentColor.opacity(0.28)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 4)
                        )

                        Button("+ Key") {
                            controller.selectedSubmeshIndex = index
                            controller.addTrack(
                                target: .submesh(index: index, name: label),
                                property: .rotationX,
                                mode: .keyframes
                            )
                            onAddTrack()
                        }
                        .controlSize(.mini)

                        Button("+ Graph") {
                            controller.selectedSubmeshIndex = index
                            controller.addTrack(
                                target: .submesh(index: index, name: label),
                                property: .rotationX,
                                mode: .graph
                            )
                            onAddTrack()
                        }
                        .controlSize(.mini)
                    }
                }
            }
        }
    }
}

// MARK: - Left Sidebar: Tracks

private struct AnimatorTracksSidebar: View {
    @Bindable var controller: AnimatorController
    @State private var targetChoice: TargetChoice = .wholeMesh
    @State private var newProperty: AnimationProperty = .rotationY
    @State private var newMode: AnimationTrackMode = .keyframes

    private enum TargetChoice: Hashable {
        case wholeMesh
        case selectedPart
        case wheel(WheelSlot)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                PanelSection(title: "Add Animation Track") {
                    Picker("Target", selection: $targetChoice) {
                        Text("Whole Mesh").tag(TargetChoice.wholeMesh)
                        if controller.selectedSubmeshIndex != nil {
                            Text("Selected Part").tag(TargetChoice.selectedPart)
                        }
                        ForEach(WheelSlot.allCases) { slot in
                            if !controller.activeWheelRig[slot].submeshIndices.isEmpty {
                                Text("Wheel \(slot.shortLabel)").tag(TargetChoice.wheel(slot))
                            }
                        }
                    }
                    Picker("Property", selection: $newProperty) {
                        ForEach(AnimationProperty.allCases) { prop in
                            Text(prop.label).tag(prop)
                        }
                    }
                    Picker("Mode", selection: $newMode) {
                        ForEach(AnimationTrackMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)

                    Button("Add Track") {
                        controller.addTrack(target: resolvedTarget(), property: newProperty, mode: newMode)
                    }
                    .frame(maxWidth: .infinity)
                }

                PanelSection(title: "Clip Tracks (\(controller.clip.tracks.count))") {
                    if controller.clip.tracks.isEmpty {
                        Text("No tracks yet. Add a Keyframe or Graph track above, or pick a Preset in the toolbar.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach($controller.clip.tracks) { $track in
                        let selected = controller.selectedTrackID == track.id
                        HStack(spacing: 6) {
                            Toggle("", isOn: $track.isEnabled)
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                            Button {
                                controller.selectedTrackID = track.id
                                controller.selectedKeyframeID = track.keyframes.first?.id
                                controller.selectedGraphPointID = track.graph.points.first?.id
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.target.displayName)
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                    Text("\(track.property.shortLabel) · \(track.mode.rawValue)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)

                            Button {
                                controller.deleteTrack(id: track.id)
                            } label: {
                                Image(systemName: "trash").font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(6)
                        .background(
                            selected ? Color.accentColor.opacity(0.25) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                    }
                }
            }
            .padding(10)
        }
    }

    private func resolvedTarget() -> AnimationTarget {
        switch targetChoice {
        case .wholeMesh:
            return .wholeMesh
        case .selectedPart:
            if let idx = controller.selectedSubmeshIndex,
               let sub = controller.model?.submeshes[safe: idx] {
                return .submesh(index: idx, name: sub.name.isEmpty ? "Part \(idx)" : sub.name)
            }
            return .wholeMesh
        case .wheel(let slot):
            let binding = controller.activeWheelRig[slot]
            if binding.submeshIndices.isEmpty { return .wholeMesh }
            return .submeshGroup(name: "Wheel \(slot.shortLabel)", indices: binding.submeshIndices, pivot: binding.pivot)
        }
    }
}

// MARK: - Bottom Editor Deck: Keyframes Timeline & Curve Graph Editor

private struct AnimatorDeckPane: View {
    @Bindable var controller: AnimatorController

    var body: some View {
        VStack(spacing: 0) {
            deckHeader
            Divider()
            if let trackIdx = controller.selectedTrackIndex,
               controller.clip.tracks.indices.contains(trackIdx) {
                switch controller.clip.tracks[trackIdx].mode {
                case .keyframes:
                    KeyframeTimelineView(controller: controller, trackIndex: trackIdx)
                case .graph:
                    CurveGraphEditorView(controller: controller, trackIndex: trackIdx)
                }
            } else {
                ContentUnavailableView(
                    "Select or Add an Animation Track",
                    systemImage: "waveform.path.ecg",
                    description: Text("Animate any mesh or part with Keyframes on a timeline, or drive it directly with mathematical / custom Curve Graphs.")
                )
            }
        }
    }

    private var deckHeader: some View {
        HStack(spacing: 10) {
            if let idx = controller.selectedTrackIndex,
               controller.clip.tracks.indices.contains(idx) {
                let track = controller.clip.tracks[idx]
                Label("\(track.target.displayName) — \(track.property.label)", systemImage: "slider.horizontal.3")
                    .font(.callout.bold())
                Picker("Track Mode", selection: $controller.clip.tracks[idx].mode) {
                    ForEach(AnimationTrackMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 190)

                Text(String(format: "Value: %.2f%@", track.evaluate(at: controller.playheadTime), track.property.unit))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Label("Timeline & Graph Editor", systemImage: "waveform.path.ecg")
                    .font(.callout.bold())
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - Keyframe Timeline Editor

private struct KeyframeTimelineView: View {
    @Bindable var controller: AnimatorController
    let trackIndex: Int

    var body: some View {
        let track = controller.clip.tracks[trackIndex]
        VStack(spacing: 0) {
            keyframeToolbar(track: track)
            Divider()
            TimelineRulerAndTracks(controller: controller, selectedTrackIndex: trackIndex)
        }
    }

    private func keyframeToolbar(track: AnimationTrack) -> some View {
        let keyIdx = controller.selectedKeyframeID.flatMap { id in
            track.keyframes.firstIndex { $0.id == id }
        }

        return HStack(spacing: 10) {
            Button {
                controller.addKeyframeAtPlayhead()
            } label: {
                Label("+ Keyframe", systemImage: "plus.diamond.fill")
            }

            Button(role: .destructive) {
                controller.deleteSelectedKeyframe()
            } label: {
                Label("Delete Key", systemImage: "trash")
            }
            .disabled(keyIdx == nil)

            Divider().frame(height: 18)

            if let keyIdx {
                let binding = $controller.clip.tracks[trackIndex].keyframes[keyIdx]
                HStack(spacing: 6) {
                    Text("Time").font(.caption).foregroundStyle(.secondary)
                    TextField("Time", value: Binding(
                        get: { binding.wrappedValue.time },
                        set: { newT in
                            binding.wrappedValue.time = clamp(newT, 0, controller.clip.duration)
                            controller.clip.tracks[trackIndex].keyframes.sort { $0.time < $1.time }
                        }
                    ), format: .number.precision(.fractionLength(0...2)))
                    .frame(width: 54).textFieldStyle(.roundedBorder)

                    Text("Value (\(track.property.unit))").font(.caption).foregroundStyle(.secondary)
                    TextField("Value", value: binding.value, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 68).textFieldStyle(.roundedBorder)

                    Picker("Ease", selection: binding.interpolation) {
                        ForEach(KeyframeInterpolation.allCases) { interp in
                            Text(interp.rawValue).tag(interp)
                        }
                    }
                    .frame(width: 96)

                    if binding.wrappedValue.interpolation == .bezier {
                        Text("In").font(.caption).foregroundStyle(.secondary)
                        TextField("In", value: binding.inTangent, format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 48).textFieldStyle(.roundedBorder)
                        Text("Out").font(.caption).foregroundStyle(.secondary)
                        TextField("Out", value: binding.outTangent, format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 48).textFieldStyle(.roundedBorder)
                    }
                }
            } else {
                Text("Click or drag ◆ keyframes on the timeline, or scrub and click + Keyframe.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}

private struct TimelineRulerAndTracks: View {
    @Bindable var controller: AnimatorController
    let selectedTrackIndex: Int

    private let labelColumnWidth: CGFloat = 175

    var body: some View {
        let duration = max(0.1, controller.clip.duration)
        let keyframeTracks = Array(controller.clip.tracks.enumerated()).filter { $0.element.mode == .keyframes }

        GeometryReader { geo in
            let laneWidth = max(200, geo.size.width - labelColumnWidth)
            let playX = labelColumnWidth + CGFloat(clamp(controller.playheadTime / duration, 0, 1)) * laneWidth

            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    // Time ruler
                    Canvas { ctx, size in
                        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(nsColor: .underPageBackgroundColor)))
                        let steps = 10
                        for i in 0...steps {
                            let frac = CGFloat(i) / CGFloat(steps)
                            let x = labelColumnWidth + frac * (size.width - labelColumnWidth)
                            let tickRect = CGRect(x: x - 0.5, y: size.height - 9, width: 1, height: 9)
                            ctx.fill(Path(tickRect), with: .color(.secondary.opacity(0.6)))
                            let label = String(format: "%.1fs", Float(frac) * duration)
                            ctx.draw(Text(label).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                                     at: CGPoint(x: x, y: 8), anchor: .center)
                        }
                    }
                    .frame(height: 26)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let rel = Float((value.location.x - labelColumnWidth) / laneWidth)
                                controller.isPlaying = false
                                controller.playheadTime = clamp(rel, 0, 1) * duration
                            }
                    )

                    Divider()

                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(keyframeTracks, id: \.element.id) { trackIdx, track in
                                timelineRow(trackIdx: trackIdx, track: track, duration: duration, laneWidth: laneWidth)
                                Divider()
                            }
                        }
                    }
                }

                // Continuous vertical playhead needle
                Rectangle()
                    .fill(Color.red)
                    .frame(width: 1.5, height: geo.size.height)
                    .offset(x: playX)
                    .allowsHitTesting(false)
            }
        }
    }

    private func timelineRow(trackIdx: Int, track: AnimationTrack, duration: Float, laneWidth: CGFloat) -> some View {
        let isSelected = trackIdx == selectedTrackIndex
        return HStack(spacing: 0) {
            Button {
                controller.selectedTrackID = track.id
            } label: {
                Text("\(track.target.displayName) · \(track.property.shortLabel)")
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(width: labelColumnWidth, height: 30, alignment: .leading)
                    .background(isSelected ? Color.accentColor.opacity(0.22) : Color.clear)
            }
            .buttonStyle(.plain)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(isSelected ? Color.accentColor.opacity(0.06) : Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { location in
                        let t = clamp(Float(location.x / laneWidth), 0, 1) * duration
                        controller.selectedTrackID = track.id
                        controller.playheadTime = t
                        controller.addKeyframeAtPlayhead()
                    }

                ForEach(Array(track.keyframes.enumerated()), id: \.element.id) { kIdx, kf in
                    let x = CGFloat(clamp(kf.time / duration, 0, 1)) * laneWidth
                    let isKeySel = controller.selectedKeyframeID == kf.id && isSelected
                    Image(systemName: "diamond.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(isKeySel ? .yellow : .orange)
                        .position(x: x, y: 15)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { drag in
                                    controller.selectedTrackID = track.id
                                    controller.selectedKeyframeID = kf.id
                                    let newT = clamp(Float(drag.location.x / laneWidth), 0, 1) * duration
                                    controller.isPlaying = false
                                    controller.playheadTime = newT
                                    if controller.clip.tracks[trackIdx].keyframes.indices.contains(kIdx) {
                                        controller.clip.tracks[trackIdx].keyframes[kIdx].time = newT
                                    }
                                }
                                .onEnded { _ in
                                    controller.clip.tracks[trackIdx].keyframes.sort { $0.time < $1.time }
                                }
                        )
                }
            }
            .frame(width: laneWidth, height: 30)
        }
    }
}

// MARK: - Curve / Procedural Graph Editor ("just graphs")

private struct CurveGraphEditorView: View {
    @Bindable var controller: AnimatorController
    let trackIndex: Int

    var body: some View {
        let track = controller.clip.tracks[trackIndex]
        VStack(spacing: 0) {
            graphControls(track: track)
            Divider()
            CurveGraphCanvas(controller: controller, trackIndex: trackIndex)
        }
    }

    private func graphControls(track: AnimationTrack) -> some View {
        let graph = $controller.clip.tracks[trackIndex].graph
        return HStack(spacing: 10) {
            Picker("Graph", selection: graph.kind) {
                ForEach(AnimationGraphKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .frame(width: 160)

            switch track.graph.kind {
            case .customCurve:
                Button {
                    let t = clamp(controller.playheadTime, 0, controller.clip.duration)
                    let v = track.evaluate(at: t)
                    let pt = GraphControlPoint(time: t, value: v)
                    controller.clip.tracks[trackIndex].graph.points.append(pt)
                    controller.clip.tracks[trackIndex].graph.points.sort { $0.time < $1.time }
                    controller.selectedGraphPointID = pt.id
                } label: {
                    Label("+ Point", systemImage: "plus.circle")
                }

                Button(role: .destructive) {
                    if let pid = controller.selectedGraphPointID {
                        controller.clip.tracks[trackIndex].graph.points.removeAll { $0.id == pid }
                        controller.selectedGraphPointID = controller.clip.tracks[trackIndex].graph.points.first?.id
                    }
                } label: {
                    Label("Delete Point", systemImage: "trash")
                }
                .disabled(controller.selectedGraphPointID == nil || track.graph.points.count <= 1)

                if let pid = controller.selectedGraphPointID,
                   let pIdx = track.graph.points.firstIndex(where: { $0.id == pid }) {
                    let ptBinding = $controller.clip.tracks[trackIndex].graph.points[pIdx]
                    Text("T").font(.caption).foregroundStyle(.secondary)
                    TextField("T", value: ptBinding.time, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 52).textFieldStyle(.roundedBorder)
                    Text("V").font(.caption).foregroundStyle(.secondary)
                    TextField("V", value: ptBinding.value, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 62).textFieldStyle(.roundedBorder)
                } else {
                    Text("Click canvas to add points · Drag points in 2D to shape the curve")
                        .font(.caption).foregroundStyle(.secondary)
                }

            case .linear:
                numericParam("Slope /s", graph.slope)
                numericParam("Offset", graph.offset)

            case .sine, .cosine, .triangle, .sawtooth, .bounce:
                numericParam("Amp", graph.amplitude)
                numericParam("Freq Hz", graph.frequency)
                numericParam("Phase", graph.phase)
                numericParam("Offset", graph.offset)

            case .formula:
                HStack(spacing: 4) {
                    Text("f(t) =").font(.caption.monospaced())
                    TextField("sin(t * 2 * pi) * 45", text: graph.formula)
                        .font(.system(.caption, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180, maxWidth: 280)
                    let valid = MathExpression.evaluate(track.graph.formula, t: Double(controller.playheadTime)) != nil
                    Image(systemName: valid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(valid ? .green : .orange)
                }
            }

            Spacer()

            Button("Bake → Keyframes") {
                controller.bakeSelectedGraphToKeyframes(samples: 14)
            }
            .controlSize(.small)
            .help("Sample this graph into editable timeline keyframes")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func numericParam(_ title: String, _ binding: Binding<Float>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, value: binding, format: .number.precision(.fractionLength(0...2)))
                .frame(width: 58)
                .textFieldStyle(.roundedBorder)
        }
    }
}

private struct GraphPlotFrame {
    let inset = EdgeInsets(top: 14, leading: 46, bottom: 22, trailing: 16)
    let duration: Float
    let yMin: Float
    let yMax: Float
    let plotW: CGFloat
    let plotH: CGFloat

    init(size: CGSize, duration: Float, yMin: Float, yMax: Float) {
        self.duration = max(0.1, duration)
        self.yMin = yMin
        self.yMax = yMax
        self.plotW = max(80, size.width - inset.leading - inset.trailing)
        self.plotH = max(60, size.height - inset.top - inset.bottom)
    }

    func x(for t: Float) -> CGFloat {
        inset.leading + CGFloat(clamp(t / duration, 0, 1)) * plotW
    }

    func y(for v: Float) -> CGFloat {
        let norm = (v - yMin) / max(yMax - yMin, 1e-4)
        return inset.top + (1 - CGFloat(norm)) * plotH
    }

    func t(for x: CGFloat) -> Float {
        clamp(Float((x - inset.leading) / plotW), 0, 1) * duration
    }

    func v(for y: CGFloat) -> Float {
        let norm = 1 - Float((y - inset.top) / plotH)
        return yMin + norm * (yMax - yMin)
    }
}

private struct CurveGraphCanvas: View {
    @Bindable var controller: AnimatorController
    let trackIndex: Int

    var body: some View {
        let track = controller.clip.tracks[trackIndex]
        let data = sampledData(track: track)

        GeometryReader { geo in
            let plot = GraphPlotFrame(size: geo.size, duration: data.duration, yMin: data.yMin, yMax: data.yMax)
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    drawPlot(ctx: ctx, size: size, track: track, samples: data.samples, plot: plot)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            controller.isPlaying = false
                            controller.playheadTime = plot.t(for: value.location.x)
                        }
                )
                .onTapGesture(count: 2) { location in
                    addCustomPoint(at: location, plot: plot, track: track)
                }

                if track.graph.kind == .customCurve {
                    ForEach(Array(track.graph.points.enumerated()), id: \.element.id) { pIdx, pt in
                        controlNode(index: pIdx, point: pt, plot: plot)
                    }
                }
            }
        }
    }

    private func sampledData(track: AnimationTrack) -> (duration: Float, yMin: Float, yMax: Float, samples: [(t: Float, v: Float)]) {
        let duration = max(0.1, controller.clip.duration)
        let samples = (0...160).map { i -> (t: Float, v: Float) in
            let t = Float(i) / 160.0 * duration
            return (t, track.graph.evaluate(at: t))
        }
        var allValues = samples.map(\.v)
        if track.graph.kind == .customCurve {
            allValues.append(contentsOf: track.graph.points.map(\.value))
        }
        let minRaw = min(allValues.min() ?? -10, 0)
        let maxRaw = max(allValues.max() ?? 10, 0)
        let span = max(maxRaw - minRaw, 10)
        return (duration, minRaw - span * 0.12, maxRaw + span * 0.12, samples)
    }

    private func addCustomPoint(at location: CGPoint, plot: GraphPlotFrame, track: AnimationTrack) {
        guard track.graph.kind == .customCurve else { return }
        let newPt = GraphControlPoint(time: plot.t(for: location.x), value: plot.v(for: location.y))
        controller.clip.tracks[trackIndex].graph.points.append(newPt)
        controller.clip.tracks[trackIndex].graph.points.sort { $0.time < $1.time }
        controller.selectedGraphPointID = newPt.id
    }

    private func controlNode(index pIdx: Int, point pt: GraphControlPoint, plot: GraphPlotFrame) -> some View {
        let isSel = controller.selectedGraphPointID == pt.id
        return Circle()
            .fill(isSel ? Color.yellow : Color.white)
            .overlay(Circle().stroke(Color.cyan, lineWidth: 2))
            .frame(width: 12, height: 12)
            .position(x: plot.x(for: pt.time), y: plot.y(for: pt.value))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        controller.selectedGraphPointID = pt.id
                        controller.isPlaying = false
                        let newT = plot.t(for: drag.location.x)
                        let newV = plot.v(for: drag.location.y)
                        controller.playheadTime = newT
                        if controller.clip.tracks[trackIndex].graph.points.indices.contains(pIdx) {
                            controller.clip.tracks[trackIndex].graph.points[pIdx].time = newT
                            controller.clip.tracks[trackIndex].graph.points[pIdx].value = newV
                        }
                    }
                    .onEnded { _ in
                        controller.clip.tracks[trackIndex].graph.points.sort { $0.time < $1.time }
                    }
            )
    }

    private func drawPlot(
        ctx: GraphicsContext,
        size: CGSize,
        track: AnimationTrack,
        samples: [(t: Float, v: Float)],
        plot: GraphPlotFrame
    ) {
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.09, green: 0.10, blue: 0.12)))

        for i in 0...4 {
            let v = lerp(plot.yMin, plot.yMax, Float(i) / 4.0)
            let y = plot.y(for: v)
            var grid = Path()
            grid.move(to: CGPoint(x: plot.inset.leading, y: y))
            grid.addLine(to: CGPoint(x: plot.inset.leading + plot.plotW, y: y))
            ctx.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 1)
            ctx.draw(Text(String(format: "%.1f", v)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                     at: CGPoint(x: plot.inset.leading - 6, y: y), anchor: .trailing)
        }

        if plot.yMin <= 0 && plot.yMax >= 0 {
            let zy = plot.y(for: 0)
            var zeroPath = Path()
            zeroPath.move(to: CGPoint(x: plot.inset.leading, y: zy))
            zeroPath.addLine(to: CGPoint(x: plot.inset.leading + plot.plotW, y: zy))
            ctx.stroke(zeroPath, with: .color(.white.opacity(0.24)), lineWidth: 1)
        }

        for i in 0...8 {
            let t = Float(i) / 8.0 * plot.duration
            let x = plot.x(for: t)
            var grid = Path()
            grid.move(to: CGPoint(x: x, y: plot.inset.top))
            grid.addLine(to: CGPoint(x: x, y: plot.inset.top + plot.plotH))
            ctx.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 1)
            ctx.draw(Text(String(format: "%.1fs", t)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary),
                     at: CGPoint(x: x, y: plot.inset.top + plot.plotH + 11), anchor: .center)
        }

        var curve = Path()
        for (idx, pt) in samples.enumerated() {
            let p = CGPoint(x: plot.x(for: pt.t), y: plot.y(for: pt.v))
            if idx == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
        }
        ctx.stroke(curve, with: .color(.cyan), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

        let curT = clamp(controller.playheadTime, 0, plot.duration)
        let curV = track.graph.evaluate(at: curT)
        let px = plot.x(for: curT)
        let py = plot.y(for: curV)
        var head = Path()
        head.move(to: CGPoint(x: px, y: plot.inset.top))
        head.addLine(to: CGPoint(x: px, y: plot.inset.top + plot.plotH))
        ctx.stroke(head, with: .color(.red.opacity(0.85)), lineWidth: 1.5)
        ctx.fill(Path(ellipseIn: CGRect(x: px - 5, y: py - 5, width: 10, height: 10)), with: .color(.red))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
