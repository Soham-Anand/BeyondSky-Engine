/// The Details panel: edit whatever is selected. During Test Drive it shows the
/// vehicle tuning instead.

import BeyondSky
import SwiftUI

struct DetailsPanel: View {
    @Environment(EditorState.self) private var state
    let controller: ViewportController?

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: state.isTestDriving ? "Vehicle Tuning" : "Details",
                        symbol: state.isTestDriving ? "gauge.with.dots.needle.67percent" : "slider.horizontal.3")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if state.isTestDriving {
                        VehicleTuningPanel()
                    } else if let item = state.primarySelection {
                        details(for: item)
                        if state.selection.count > 1 {
                            Text("\(state.selection.count) items selected. Showing the last one.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Select something in the viewport or the Outliner to edit it here.")
                            .font(.callout).foregroundStyle(.secondary)
                        MapSummary()
                    }
                }
                .padding(10)
            }
        }
    }

    @ViewBuilder
    private func details(for item: SelectionItem) -> some View {
        switch item {
        case .prop(let id): PropDetails(id: id)
        case .road(let id): RoadDetails(id: id)
        case .roadPoint(let road, let point): RoadPointDetails(roadID: road, pointID: point)
        case .spawn(let id): SpawnDetails(id: id)
        case .checkpoint(let id): CheckpointDetails(id: id)
        case .camera(let id): CameraDetails(id: id, controller: controller)
        case .trigger(let id): TriggerDetails(id: id)
        case .racingLine(let id): RacingLineDetails(id: id, controller: controller)
        }
    }
}

private struct MapSummary: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        let document = state.document
        PanelSection(title: "Map") {
            TextField("Name", text: state.binding("Rename Map", key: "map.name",
                                                  get: { $0.name }, set: { $0.name = $1 }))
            Text("\(document.roads.count) roads · \(document.props.count) props · \(document.spawnPoints.count) spawns · \(document.checkpoints.count) checkpoints")
                .font(.caption).foregroundStyle(.secondary)
        }
        TestCarPanel()
    }
}

private struct TestCarPanel: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        @Bindable var state = state
        PanelSection(title: "Test Car") {
            LabeledContent("Model") {
                Text(ProceduralAssets.displayName(state.carAsset))
                    .lineLimit(1).truncationMode(.middle)
            }
            if !ProceduralAssets.isBuiltin(state.carAsset) {
                Toggle("Auto-fit 4.4 m", isOn: Binding(
                    get: { state.carScale == nil },
                    set: { autoFit in state.carScale = autoFit ? nil : 0.02 }))
                if let scale = state.carScale {
                    NumberField(title: "Scale", value: Binding(
                        get: { scale },
                        set: { state.carScale = max(0.001, $0) }))
                }
                Picker("Facing", selection: $state.carYawDegrees) {
                    Text("0° (-Z)").tag(Float(0))
                    Text("180° (+Z)").tag(Float(180))
                }
                .pickerStyle(.segmented)
            }
            HStack {
                Button("Save as Project Default Car") {
                    state.saveDefaultCarToProject()
                }
                Button("Animator…") {
                    state.openInAnimator(state.carAsset)
                }
            }
            .controlSize(.small)
        }
    }
}

// MARK: - Helpers

/// Bindings to one object in a list inside the map, found by id.
@MainActor
private struct ObjectBinder<Object: Identifiable> where Object.ID == UUID {
    let state: EditorState
    let id: UUID
    let list: WritableKeyPath<MapDocument, [Object]>
    let label: String

    var object: Object? { state.document[keyPath: list].first { $0.id == id } }

    func bind<T>(_ path: WritableKeyPath<Object, T>, _ name: String, fallback: T) -> Binding<T> {
        state.binding("\(label) \(name)", key: "\(id).\(name)",
                      get: { $0[keyPath: list].first { $0.id == id }?[keyPath: path] ?? fallback },
                      set: { doc, value in
                          if let index = doc[keyPath: list].firstIndex(where: { $0.id == id }) {
                              doc[keyPath: list][index][keyPath: path] = value
                          }
                      })
    }
}

private struct ObjectActions: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        HStack {
            Button("Focus") { state.focusSelection() }
            Button("Duplicate") { state.duplicateSelection() }
            Button("Delete", role: .destructive) { state.deleteSelection() }
        }
    }
}

// MARK: - Props

private struct PropDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.props, label: "Prop")
        if let prop = binder.object {
            PanelSection(title: ProceduralAssets.displayName(prop.assetID)) {
                Text(prop.assetID).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                VectorField(title: "Position", value: binder.bind(\.transform.position, "Position", fallback: .zero))
                RotationFields(rotation: binder.bind(\.transform.rotation, "Rotation", fallback: .identity))
                VectorField(title: "Scale", value: binder.bind(\.transform.scale, "Scale", fallback: .one))
                Stepper("Variant seed: \(prop.seed % 1000)",
                        onIncrement: { state.edit("Prop Variant") { doc in
                            if let i = doc.props.firstIndex(where: { $0.id == id }) { doc.props[i].seed &+= 1 } } },
                        onDecrement: { state.edit("Prop Variant") { doc in
                            if let i = doc.props.firstIndex(where: { $0.id == id }) { doc.props[i].seed &-= 1 } } })
                Button("Drop to Ground") {
                    state.edit("Drop to Ground") { doc in
                        guard let i = doc.props.firstIndex(where: { $0.id == id }), let terrain = doc.terrain else { return }
                        let p = doc.props[i].transform.position
                        doc.props[i].transform.position.y = terrain.height(x: p.x, z: p.z)
                    }
                }
                Button("Open in Mesh Animator…") {
                    state.openInAnimator(prop.assetID)
                }
                ObjectActions()
            }
        }
    }
}

/// Yaw, pitch and roll in degrees for a rotation.
private struct RotationFields: View {
    @Binding var rotation: Quat

    var body: some View {
        let angles = Self.angles(of: rotation)
        VStack(alignment: .leading, spacing: 3) {
            Text("Rotation (°)").font(.callout)
            HStack(spacing: 4) {
                field("Yaw", angles.yaw) { rotation = Quat(yaw: $0, pitch: angles.pitch, roll: angles.roll) }
                field("Pitch", angles.pitch) { rotation = Quat(yaw: angles.yaw, pitch: $0, roll: angles.roll) }
                field("Roll", angles.roll) { rotation = Quat(yaw: angles.yaw, pitch: angles.pitch, roll: $0) }
            }
        }
    }

    private func field(_ label: String, _ radians: Float, set: @escaping (Float) -> Void) -> some View {
        TextField(label, value: Binding(get: { (radians.radiansToDegrees * 10).rounded() / 10 },
                                        set: { set($0.degreesToRadians) }),
                  format: .number.precision(.fractionLength(0...1)))
            .textFieldStyle(.roundedBorder)
            .help(label)
    }

    /// Recovers yaw, pitch and roll from a rotation built with `Quat(yaw:pitch:roll:)`.
    static func angles(of q: Quat) -> (yaw: Float, pitch: Float, roll: Float) {
        let forward = q.rotate(.forward)
        let up = q.rotate(.up)
        let yaw = forward.heading
        let pitch = asin(clamp(forward.y, -1, 1))
        // Roll: how far the up vector leans around the forward axis.
        let flatRight = Vec3.cross(forward, .up).normalized
        let level = Vec3.cross(flatRight, forward).normalized
        let roll = atan2(Vec3.dot(Vec3.cross(level, up), forward), Vec3.dot(level, up))
        return (yaw, pitch, flatRight == .zero ? 0 : roll)
    }
}

// MARK: - Roads

private struct RoadDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.roads, label: "Road")
        if let road = binder.object {
            PanelSection(title: "Road") {
                TextField("Name", text: binder.bind(\.name, "Name", fallback: ""))
                Picker("Surface", selection: binder.bind(\.surface, "Surface", fallback: .road)) {
                    Text("Tarmac").tag(SurfaceKind.road)
                    Text("Gravel / Dirt").tag(SurfaceKind.dirt)
                    Text("Mountain Rock").tag(SurfaceKind.rock)
                }
                Toggle("Closed loop", isOn: binder.bind(\.closed, "Closed", fallback: false))
                    .disabled(road.points.count < 3)
                Toggle("Guard rails", isOn: binder.bind(\.barriers, "Barriers", fallback: false))
                NumberField(title: "Shoulder (m)", value: binder.bind(\.shoulder, "Shoulder", fallback: 3))
                Text(String(format: "%d points · %.0f m long", road.points.count, RoadGeometry(road: road).length))
                    .font(.caption).foregroundStyle(.secondary)
                Button("Conform Terrain to Road") { state.conformTerrain(toRoad: id) }
                    .disabled(state.document.terrain == nil)
                Button("Edit in Road Mode") {
                    state.activeRoadID = id
                    state.mode = .road
                }
                ObjectActions()
            }
        }
    }
}

private struct RoadPointDetails: View {
    @Environment(EditorState.self) private var state
    let roadID: UUID
    let pointID: UUID

    var body: some View {
        if let index = state.document.roadPointIndex(road: roadID, point: pointID) {
            let road = state.document.roads[index.road]
            PanelSection(title: "\(road.name), point \(index.point + 1)") {
                VectorField(title: "Position", value: pointBinding(\.position, "Position", .zero))
                ValueSlider(title: "Width", value: pointBinding(\.width, "Width", 9), range: 3...30, format: "%.1f m")
                ValueSlider(title: "Banking", value: Binding(
                    get: { pointBinding(\.bank, "Bank", 0).wrappedValue.radiansToDegrees },
                    set: { pointBinding(\.bank, "Bank", 0).wrappedValue = $0.degreesToRadians }),
                    range: -25...25, format: "%.0f°")
                Text("Positive banking tilts the road down to the right.").font(.caption).foregroundStyle(.secondary)
                ObjectActions()
            }
        }
    }

    private func pointBinding<T>(_ path: WritableKeyPath<RoadPoint, T>, _ name: String, _ fallback: T) -> Binding<T> {
        state.binding("Road Point \(name)", key: "\(pointID).\(name)",
                      get: { doc in
                          guard let i = doc.roadPointIndex(road: roadID, point: pointID) else { return fallback }
                          return doc.roads[i.road].points[i.point][keyPath: path]
                      },
                      set: { doc, value in
                          guard let i = doc.roadPointIndex(road: roadID, point: pointID) else { return }
                          doc.roads[i.road].points[i.point][keyPath: path] = value
                      })
    }
}

// MARK: - Markers

private struct SpawnDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.spawnPoints, label: "Spawn")
        if binder.object != nil {
            PanelSection(title: "Spawn Point") {
                TextField("Name", text: binder.bind(\.name, "Name", fallback: ""))
                VectorField(title: "Position", value: binder.bind(\.position, "Position", fallback: .zero))
                AngleField(title: "Facing", radians: binder.bind(\.heading, "Heading", fallback: 0))
                ObjectActions()
            }
        }
    }
}

private struct CheckpointDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.checkpoints, label: "Checkpoint")
        if binder.object != nil {
            let index = state.document.checkpoints.firstIndex { $0.id == id } ?? 0
            PanelSection(title: "Checkpoint \(index + 1)") {
                VectorField(title: "Position", value: binder.bind(\.position, "Position", fallback: .zero))
                AngleField(title: "Facing", radians: binder.bind(\.heading, "Heading", fallback: 0))
                ValueSlider(title: "Width", value: binder.bind(\.width, "Width", fallback: 12), range: 2...50, format: "%.1f m")
                HStack {
                    Button("Move Earlier") { move(-1) }.disabled(index == 0)
                    Button("Move Later") { move(1) }.disabled(index >= state.document.checkpoints.count - 1)
                }
                Text("Cars pass checkpoints in this order. Checkpoint 1 is the start and finish.")
                    .font(.caption).foregroundStyle(.secondary)
                ObjectActions()
            }
        }
    }

    private func move(_ offset: Int) {
        state.edit("Reorder Checkpoint") { doc in
            guard let index = doc.checkpoints.firstIndex(where: { $0.id == id }) else { return }
            let target = index + offset
            guard doc.checkpoints.indices.contains(target) else { return }
            doc.checkpoints.swapAt(index, target)
        }
        state.validate()
    }
}

private struct CameraDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID
    let controller: ViewportController?

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.cameraPoints, label: "Camera")
        if let camera = binder.object {
            PanelSection(title: "Camera Point") {
                TextField("Name", text: binder.bind(\.name, "Name", fallback: ""))
                VectorField(title: "Position", value: binder.bind(\.position, "Position", fallback: .zero))
                VectorField(title: "Looks at", value: binder.bind(\.target, "Target", fallback: .zero))
                HStack {
                    Button("Set From View") {
                        guard let fly = controller?.fly else { return }
                        state.edit("Set Camera From View") { doc in
                            guard let i = doc.cameraPoints.firstIndex(where: { $0.id == id }) else { return }
                            doc.cameraPoints[i].position = fly.position
                            doc.cameraPoints[i].target = fly.position + fly.forward * 20
                        }
                    }
                    Button("Look Through") {
                        guard let controller else { return }
                        controller.fly.position = camera.position
                        let direction = (camera.target - camera.position).normalized
                        controller.fly.yaw = direction.heading
                        controller.fly.pitch = asin(clamp(direction.y, -1, 1))
                    }
                }
                ObjectActions()
            }
        }
    }
}

private struct TriggerDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.triggerZones, label: "Trigger")
        if binder.object != nil {
            PanelSection(title: "Trigger Zone") {
                TextField("Name", text: binder.bind(\.name, "Name", fallback: ""))
                TextField("Tag (your game reads this)", text: binder.bind(\.tag, "Tag", fallback: ""))
                VectorField(title: "Position", value: binder.bind(\.position, "Position", fallback: .zero))
                AngleField(title: "Facing", radians: binder.bind(\.heading, "Heading", fallback: 0))
                VectorField(title: "Size", value: binder.bind(\.size, "Size", fallback: Vec3(10, 6, 10)))
                ObjectActions()
            }
        }
    }
}

private struct RacingLineDetails: View {
    @Environment(EditorState.self) private var state
    let id: UUID
    let controller: ViewportController?
    @State private var sample = 0

    var body: some View {
        let binder = ObjectBinder(state: state, id: id, list: \MapDocument.racingLines, label: "Racing Line")
        if let line = binder.object {
            PanelSection(title: "Racing Line") {
                TextField("Name", text: binder.bind(\.name, "Name", fallback: ""))
                Picker("Road", selection: binder.bind(\.roadID, "Road", fallback: line.roadID)) {
                    ForEach(state.document.roads) { Text($0.name).tag($0.id) }
                }
                ValueSlider(title: "Sample spacing", value: binder.bind(\.spacing, "Spacing", fallback: 6),
                            range: 2...20, format: "%.0f m")
                if let road = state.document.road(withID: line.roadID) {
                    let points = controller?.racingLineSamples(line, road: road) ?? []
                    if !points.isEmpty {
                        let slowest = points.map(\.targetSpeed).min() ?? 0
                        let fastest = points.map(\.targetSpeed).max() ?? 0
                        Text(String(format: "%d samples · %.0f–%.0f km/h", points.count, slowest * 3.6, fastest * 3.6))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if line.offsets.isEmpty {
                        Text("The line is worked out automatically. Bake it to adjust it by hand.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Bake Offsets for Editing") {
                            let offsets = points.map(\.offset)
                            state.edit("Bake Racing Line") { doc in
                                if let i = doc.racingLines.firstIndex(where: { $0.id == id }) { doc.racingLines[i].offsets = offsets }
                            }
                        }
                    } else if line.offsets.count == points.count {
                        Stepper("Sample \(sample + 1) of \(line.offsets.count)", value: $sample, in: 0...(line.offsets.count - 1))
                        ValueSlider(title: "Sideways shift", value: Binding(
                            get: { line.offsets[min(sample, line.offsets.count - 1)] },
                            set: { value in
                                let index = sample
                                state.edit("Racing Line Offset", mergeKey: "\(id).offset.\(index)") { doc in
                                    guard let i = doc.racingLines.firstIndex(where: { $0.id == id }),
                                          doc.racingLines[i].offsets.indices.contains(index) else { return }
                                    // Move neighbouring samples too, so the line stays smooth.
                                    let old = doc.racingLines[i].offsets[index]
                                    let delta = value - old
                                    for k in -3...3 {
                                        let j = index + k
                                        guard doc.racingLines[i].offsets.indices.contains(j) else { continue }
                                        doc.racingLines[i].offsets[j] += delta * (1 - Float(abs(k)) / 4)
                                    }
                                }
                            }), range: -15...15, format: "%.1f m")
                        Button("Back to Automatic") {
                            state.edit("Reset Racing Line") { doc in
                                if let i = doc.racingLines.firstIndex(where: { $0.id == id }) { doc.racingLines[i].offsets = [] }
                            }
                        }
                    } else {
                        Text("The road changed since the line was baked, so the automatic line is used.")
                            .font(.caption).foregroundStyle(.orange)
                        Button("Bake Again") {
                            let offsets = RacingLineBuilder.build(road: RoadGeometry(road: road),
                                                                  line: RacingLine(roadID: road.id, spacing: line.spacing)).map(\.offset)
                            state.edit("Bake Racing Line") { doc in
                                if let i = doc.racingLines.firstIndex(where: { $0.id == id }) { doc.racingLines[i].offsets = offsets }
                            }
                        }
                    }
                }
                ObjectActions()
            }
            .onChange(of: line.id) { _, _ in sample = 0 }
        }
    }
}

// MARK: - Vehicle tuning

struct VehicleTuningPanel: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        @Bindable var state = state
        TestCarPanel()
        PanelSection(title: "Preset") {
            TextField("Name", text: $state.vehicleConfiguration.name)
            HStack {
                ForEach(VehiclePreset.allCases) { preset in
                    Button(preset.rawValue) {
                        state.vehicleConfiguration = .preset(preset)
                    }
                    .controlSize(.small)
                }
            }
            HStack {
                Button("Save Preset…") { state.saveVehiclePreset() }
                Button("Load…") { state.loadVehiclePreset() }
                Button("Reset") { state.vehicleConfiguration = VehicleConfiguration() }
            }
            Text("Changes apply straight away while you drive.").font(.caption).foregroundStyle(.secondary)
        }
        PanelSection(title: "Audio & Transmission") {
            Toggle("Manual sequential (Q / E)", isOn: $state.manualTransmission)
            Picker("Sound profile", selection: $state.audioProfileOverride) {
                Text("Auto (Match Car)").tag(VehicleAudioProfile.Preset?.none)
                ForEach(VehicleAudioProfile.Preset.allCases) { preset in
                    Text(preset.rawValue).tag(VehicleAudioProfile.Preset?.some(preset))
                }
            }
            Toggle("Mute audio (M)", isOn: $state.audioMix.isMuted)
            ValueSlider(title: "Master volume", value: $state.audioMix.masterVolume, range: 0...1.2, format: "%.2f")
            ValueSlider(title: "Engine & turbo", value: $state.audioMix.vehicleVolume, range: 0...1.3, format: "%.2f")
            ValueSlider(title: "Tires & gravel", value: $state.audioMix.surfaceVolume, range: 0...1.3, format: "%.2f")
            ValueSlider(title: "Shifts & impacts", value: $state.audioMix.sfxVolume, range: 0...1.3, format: "%.2f")
            ValueSlider(title: "Wind & reverb", value: $state.audioMix.environmentReverbMix, range: 0...0.35, format: "%.2f")
        }
        PanelSection(title: "Engine and Drivetrain") {
            ValueSlider(title: "Peak torque", value: $state.vehicleConfiguration.peakTorque, range: 80...900, format: "%.0f Nm")
            ValueSlider(title: "Redline", value: $state.vehicleConfiguration.redlineRPM, range: 4000...10000, format: "%.0f rpm")
            ValueSlider(title: "Shift up at", value: $state.vehicleConfiguration.upshiftRPM, range: 3000...9500, format: "%.0f rpm")
            ValueSlider(title: "Final drive", value: $state.vehicleConfiguration.finalDrive, range: 2...7, format: "%.2f")
            ValueSlider(title: "Front-wheel drive share", value: $state.vehicleConfiguration.frontDriveShare, range: 0...1, format: "%.2f")
            ValueSlider(title: "LSD lock", value: $state.vehicleConfiguration.differentialLock, range: 0...1, format: "%.2f")
        }
        PanelSection(title: "Body and Aero") {
            ValueSlider(title: "Mass", value: $state.vehicleConfiguration.mass, range: 500...3000, format: "%.0f kg")
            ValueSlider(title: "Drag", value: $state.vehicleConfiguration.dragFactor, range: 0.1...1.5, format: "%.2f")
            ValueSlider(title: "Downforce", value: $state.vehicleConfiguration.downforceFactor, range: 0...5, format: "%.2f")
            ValueSlider(title: "Brakes", value: $state.vehicleConfiguration.brakeForce, range: 1000...12000, format: "%.0f N")
            ValueSlider(title: "Front brake bias", value: $state.vehicleConfiguration.brakeBias, range: 0.35...0.80, format: "%.2f")
        }
        PanelSection(title: "Suspension and Anti-Roll") {
            ValueSlider(title: "Spring", value: $state.vehicleConfiguration.springRate, range: 15000...120000, format: "%.0f N/m")
            ValueSlider(title: "Damping", value: $state.vehicleConfiguration.damping, range: 1000...12000, format: "%.0f")
            ValueSlider(title: "Travel", value: $state.vehicleConfiguration.restLength, range: 0.2...0.58, format: "%.2f m")
            ValueSlider(title: "Front anti-roll", value: $state.vehicleConfiguration.frontAntiRollStiffness, range: 0...40000, format: "%.0f N/m")
            ValueSlider(title: "Rear anti-roll", value: $state.vehicleConfiguration.rearAntiRollStiffness, range: 0...40000, format: "%.0f N/m")
        }
        PanelSection(title: "Tyres, Steering and Assists") {
            ValueSlider(title: "Grip", value: $state.vehicleConfiguration.tireGrip, range: 0.5...2, format: "%.2f")
            ValueSlider(title: "Peak slip angle", value: Binding(
                get: { state.vehicleConfiguration.peakSlipAngle.radiansToDegrees },
                set: { state.vehicleConfiguration.peakSlipAngle = $0.degreesToRadians }), range: 3...20, format: "%.1f°")
            ValueSlider(title: "Grip when sliding", value: $state.vehicleConfiguration.slideGripFraction, range: 0.3...1, format: "%.2f")
            ValueSlider(title: "Handbrake rear grip", value: $state.vehicleConfiguration.handbrakeGripFactor, range: 0.1...1, format: "%.2f")
            ValueSlider(title: "Steering lock", value: Binding(
                get: { state.vehicleConfiguration.maxSteerAngle.radiansToDegrees },
                set: { state.vehicleConfiguration.maxSteerAngle = $0.degreesToRadians }), range: 10...45, format: "%.0f°")
            ValueSlider(title: "Ackermann", value: $state.vehicleConfiguration.ackermannFactor, range: 0...1, format: "%.2f")
            ValueSlider(title: "Drift counter-steer assist", value: $state.vehicleConfiguration.countersteerAssist, range: 0...1, format: "%.2f")
        }
    }
}
