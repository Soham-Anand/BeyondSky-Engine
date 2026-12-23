/// The left panel: one set of tools per editing mode.

import BeyondSky
import SwiftUI

struct ModesPanel: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "\(state.mode.label) Mode", symbol: state.mode.symbol)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(state.mode.hint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    switch state.mode {
                    case .select: SelectTools()
                    case .landscape: LandscapeTools()
                    case .road: RoadTools()
                    case .foliage: FoliageTools()
                    case .markers: MarkerTools_()
                    case .environment: EnvironmentTools()
                    }
                }
                .padding(10)
            }
        }
    }
}

// MARK: - Select

private struct SelectTools: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        @Bindable var state = state
        PanelSection(title: "Gizmo") {
            Picker("Tool", selection: $state.gizmoMode) {
                ForEach(GizmoMode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Toggle("Use local axes", isOn: $state.gizmoLocal)
        }
        PanelSection(title: "Snapping") {
            Toggle("Snap while dragging", isOn: $state.snapEnabled)
            NumberField(title: "Move step (m)", value: $state.moveSnap)
            NumberField(title: "Rotate step (°)", value: $state.rotateSnapDegrees)
        }
        PanelSection(title: "Selection") {
            Text("\(state.selection.count) selected").font(.callout)
            HStack {
                Button("Focus (F)") { state.focusSelection() }
                Button("Duplicate") { state.duplicateSelection() }
                Button("Delete") { state.deleteSelection() }
            }
            .disabled(state.selection.isEmpty)
        }
    }
}

// MARK: - Landscape

private struct LandscapeTools: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        @Bindable var state = state
        if let terrain = state.document.terrain {
            PanelSection(title: "Terrain") {
                Text("\(Int(terrain.size)) m wide · \(terrain.resolution) × \(terrain.resolution) points")
                    .font(.callout)
                Button("New Terrain…") { state.showNewTerrainSheet = true }
            }
        } else {
            PanelSection(title: "Terrain") {
                Text("This map has no terrain yet.").font(.callout)
                Button("New Terrain…") { state.showNewTerrainSheet = true }.buttonStyle(.borderedProminent)
            }
        }
        PanelSection(title: "Brush") {
            Picker("Brush", selection: $state.brush.kind) {
                ForEach(TerrainBrushKind.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.menu)
            ValueSlider(title: "Size", value: $state.brush.radius, range: 2...120, format: "%.0f m")
            ValueSlider(title: "Strength", value: $state.brush.strength, range: 0.02...1, format: "%.2f")
            ValueSlider(title: "Soft edge", value: $state.brush.falloff, range: 0...1, format: "%.2f")
            if state.brush.kind == .paint {
                Picker("Paint", selection: $state.brush.layer) {
                    ForEach(TerrainLayer.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if state.brush.kind == .flatten {
                Text("Flatten levels to the height where you start dragging.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Road

private struct RoadTools: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        PanelSection(title: "Roads") {
            if state.document.roads.isEmpty {
                Text("No roads yet. Click the ground to start one.").font(.callout)
            }
            ForEach(state.document.roads) { road in
                Button {
                    state.activeRoadID = road.id
                    state.select(.road(road.id))
                } label: {
                    HStack {
                        Image(systemName: road.id == state.activeRoadID ? "largecircle.fill.circle" : "circle")
                        Text(road.name)
                        Spacer()
                        Text("\(road.points.count) pts").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button("New Road") { state.newRoad() }
        }
        if let road = state.activeRoad {
            PanelSection(title: road.name) {
                Toggle("Closed loop", isOn: state.binding("Closed Loop", key: "closed.\(road.id)",
                    get: { $0.road(withID: road.id)?.closed ?? false },
                    set: { doc, value in
                        if let index = doc.roads.firstIndex(where: { $0.id == road.id }) {
                            doc.roads[index].closed = value && doc.roads[index].points.count >= 3
                        }
                    }))
                Toggle("Guard rails", isOn: state.binding("Guard Rails", key: "barriers.\(road.id)",
                    get: { $0.road(withID: road.id)?.barriers ?? false },
                    set: { doc, value in
                        if let index = doc.roads.firstIndex(where: { $0.id == road.id }) { doc.roads[index].barriers = value }
                    }))
                ValueSlider(title: "Shoulder", value: state.binding("Shoulder", key: "shoulder.\(road.id)",
                    get: { $0.road(withID: road.id)?.shoulder ?? 3 },
                    set: { doc, value in
                        if let index = doc.roads.firstIndex(where: { $0.id == road.id }) { doc.roads[index].shoulder = value }
                    }), range: 0...15, format: "%.1f m")
                ValueSlider(title: "Width (all points)", value: state.binding("Road Width", key: "width.\(road.id)",
                    get: { $0.road(withID: road.id)?.points.first?.width ?? 9 },
                    set: { doc, value in
                        if let index = doc.roads.firstIndex(where: { $0.id == road.id }) {
                            for p in doc.roads[index].points.indices { doc.roads[index].points[p].width = value }
                        }
                    }), range: 4...30, format: "%.1f m")
                Button("Conform Terrain to Road") { state.conformTerrain(toRoad: road.id) }
                    .disabled(state.document.terrain == nil || road.points.count < 2)
                    .help("Levels the ground under the road and blends it into the land around.")
                if let length = Optional(RoadGeometry(road: road).length), length > 0 {
                    Text(String(format: "Length: %.0f m", length)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Foliage

private struct FoliageTools: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        @Bindable var state = state
        PanelSection(title: "Brush") {
            ValueSlider(title: "Size", value: $state.foliageRadius, range: 2...80, format: "%.0f m")
            Toggle("Erase", isOn: $state.foliageErase)
        }
        PanelSection(title: "Layers") {
            if state.document.scatterLayers.isEmpty {
                Text("Add a layer to choose what to paint.").font(.callout)
            }
            ForEach(state.document.scatterLayers) { layer in
                Button {
                    state.foliageLayerID = layer.id
                } label: {
                    HStack {
                        Image(systemName: layer.id == state.activeScatterLayer?.id ? "largecircle.fill.circle" : "circle")
                        Text(layer.name)
                        Spacer()
                        Text(ProceduralAssets.displayName(layer.assetID)).foregroundStyle(.secondary).font(.caption)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Button("Add Layer for \(ProceduralAssets.displayName(state.selectedAsset))") { state.addScatterLayer() }
            Text("Pick an asset in the Content Browser first.").font(.caption).foregroundStyle(.secondary)
        }
        if let layer = state.activeScatterLayer {
            PanelSection(title: layer.name) {
                layerSlider("Density", \.density, 0.2...40, "%.1f / 100 m²", layer)
                layerSlider("Spacing", \.minimumSpacing, 0.5...20, "%.1f m", layer)
                layerSlider("Smallest", \.minimumScale, 0.2...3, "%.2f×", layer)
                layerSlider("Largest", \.maximumScale, 0.2...4, "%.2f×", layer)
                layerSlider("Steepest slope", \.maximumSlopeDegrees, 5...80, "%.0f°", layer)
                Toggle("Tilt to match the ground", isOn: state.binding("Layer", key: "layer.align.\(layer.id)",
                    get: { $0.scatterLayers.first { $0.id == layer.id }?.alignToSlope ?? false },
                    set: { doc, value in
                        if let index = doc.scatterLayers.firstIndex(where: { $0.id == layer.id }) {
                            doc.scatterLayers[index].alignToSlope = value
                        }
                    }))
                Button("Remove Layer") {
                    state.edit("Remove Layer") { $0.scatterLayers.removeAll { $0.id == layer.id } }
                }
            }
        }
    }

    private func layerSlider(_ title: String, _ path: WritableKeyPath<ScatterLayer, Float>,
                             _ range: ClosedRange<Float>, _ format: String, _ layer: ScatterLayer) -> some View {
        ValueSlider(title: title, value: state.binding(title, key: "layer.\(title).\(layer.id)",
            get: { $0.scatterLayers.first { $0.id == layer.id }?[keyPath: path] ?? range.lowerBound },
            set: { doc, value in
                if let index = doc.scatterLayers.firstIndex(where: { $0.id == layer.id }) {
                    doc.scatterLayers[index][keyPath: path] = value
                }
            }), range: range, format: format)
    }
}

// MARK: - Markers

private struct MarkerTools_: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        @Bindable var state = state
        PanelSection(title: "Place") {
            Picker("Marker", selection: $state.markerTool) {
                ForEach(MarkerTool.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.radioGroup)
        }
        PanelSection(title: "Generate on \(state.activeRoad?.name ?? "a road")") {
            Stepper("Grid slots: \(state.gridCount)", value: $state.gridCount, in: 1...24)
            Button("Generate Start Grid") { state.generateGrid() }
            Stepper("Checkpoints: \(state.checkpointCount)", value: $state.checkpointCount, in: 2...64)
            Button("Generate Checkpoints") { state.generateCheckpoints() }
            Button("Add Racing Line") { state.addRacingLine() }
            Toggle("Show racing lines in every mode", isOn: $state.showRacingLines)
        }
        .disabled(state.document.roads.isEmpty)
        ValidationSection()
    }
}

struct ValidationSection: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        PanelSection(title: "Map Check") {
            if state.issues.isEmpty {
                Label("Ready to play", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
            ForEach(state.issues) { issue in
                Button {
                    if let id = issue.objectID { selectObject(id) }
                } label: {
                    Label(issue.message, systemImage: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(issue.severity == .error ? .red : .orange)
                        .font(.callout)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
            }
            Button("Check Again") { state.validate() }
        }
        .onAppear { state.validate() }
    }

    private func selectObject(_ id: UUID) {
        let document = state.document
        let candidates: [SelectionItem] = [.prop(id), .road(id), .spawn(id), .checkpoint(id), .camera(id),
                                           .trigger(id), .racingLine(id)]
        if let item = candidates.first(where: document.contains) {
            state.select(item)
            state.focusSelection()
        }
    }
}

// MARK: - Environment

private struct EnvironmentTools: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        PanelSection(title: "Sun") {
            slider("Direction", \.sunYawDegrees, 0...360, "%.0f°")
            slider("Height", \.sunElevationDegrees, -5...90, "%.0f°")
            slider("Brightness", \.sunIntensity, 0...8, "%.1f")
            color("Colour", \.sunColor)
        }
        PanelSection(title: "Sky and Light") {
            color("Sky (top)", \.skyZenithColor)
            color("Sky (horizon)", \.skyHorizonColor)
            slider("Ambient light", \.ambientIntensity, 0...2, "%.2f")
            slider("Exposure", \.exposure, 0.2...3, "%.2f")
            Toggle("Sun shadows", isOn: state.binding("Sun Shadows", key: "env.shadows",
                                                      get: { $0.environment.shadowsEnabled },
                                                      set: { $0.environment.shadowsEnabled = $1 }))
            slider("Shadow strength", \.shadowStrength, 0...1, "%.2f")
        }
        PanelSection(title: "Fog") {
            color("Fog colour", \.fogColor)
            slider("Fog", \.fogDensity, 0...0.004, "%.4f")
        }
        PanelSection(title: "Water") {
            Toggle("Water", isOn: state.binding("Water", key: "env.water",
                                                get: { $0.environment.waterEnabled },
                                                set: { $0.environment.waterEnabled = $1 }))
            slider("Water level", \.waterLevel, -20...40, "%.1f m")
            ColorField(title: "Deep water", value: state.binding("Deep Water", key: "env.deepWater",
                                                              get: { $0.environment.waterColor },
                                                              set: { $0.environment.waterColor = $1 }))
            ColorField(title: "Shallow water", value: state.binding("Shallow Water", key: "env.shallowWater",
                                                                  get: { $0.environment.shallowWaterColor },
                                                                  set: { $0.environment.shallowWaterColor = $1 }))
            ValueSlider(title: "Wave height", value: state.binding("Wave Height", key: "env.waveHeight",
                                                                    get: { $0.environment.waterWaveAmplitude },
                                                                    set: { $0.environment.waterWaveAmplitude = $1 }),
                        range: 0...1, format: "%.2f m")
            ValueSlider(title: "Wave scale", value: state.binding("Wave Scale", key: "env.waveScale",
                                                                   get: { $0.environment.waterWaveScale },
                                                                   set: { $0.environment.waterWaveScale = $1 }),
                        range: 0.05...2, format: "%.2f")
            ValueSlider(title: "Wave speed", value: state.binding("Wave Speed", key: "env.waveSpeed",
                                                                  get: { $0.environment.waterWaveSpeed },
                                                                  set: { $0.environment.waterWaveSpeed = $1 }),
                        range: 0...4, format: "%.2f")
            ValueSlider(title: "Shore foam", value: state.binding("Shore Foam", key: "env.shoreFoam",
                                                                   get: { $0.environment.waterFoamWidth },
                                                                   set: { $0.environment.waterFoamWidth = $1 }),
                        range: 0.1...8, format: "%.1f m")
        }
        PanelSection(title: "Presets") {
            HStack {
                Button("Golden Hour") { preset(yaw: 215, elevation: 14, sun: Vec3(1, 0.78, 0.55), zenith: Vec3(0.1, 0.22, 0.48), horizon: Vec3(0.96, 0.62, 0.4)) }
                Button("Midday") { preset(yaw: 160, elevation: 62, sun: Vec3(1, 0.97, 0.92), zenith: Vec3(0.12, 0.32, 0.7), horizon: Vec3(0.7, 0.8, 0.92)) }
                Button("Dusk") { preset(yaw: 260, elevation: 3, sun: Vec3(1, 0.5, 0.3), zenith: Vec3(0.05, 0.07, 0.2), horizon: Vec3(0.85, 0.35, 0.3)) }
            }
        }
    }

    private func preset(yaw: Float, elevation: Float, sun: Vec3, zenith: Vec3, horizon: Vec3) {
        state.edit("Sky Preset") { doc in
            doc.environment.sunYawDegrees = yaw
            doc.environment.sunElevationDegrees = elevation
            doc.environment.sunColor = sun
            doc.environment.skyZenithColor = zenith
            doc.environment.skyHorizonColor = horizon
            doc.environment.fogColor = Vec3.lerp(horizon, zenith, 0.25)
        }
    }

    private func slider(_ title: String, _ path: WritableKeyPath<EnvironmentSettings, Float>,
                        _ range: ClosedRange<Float>, _ format: String) -> some View {
        ValueSlider(title: title, value: state.binding(title, key: "env.\(title)",
                                                      get: { $0.environment[keyPath: path] },
                                                      set: { $0.environment[keyPath: path] = $1 }),
                    range: range, format: format)
    }

    private func color(_ title: String, _ path: WritableKeyPath<EnvironmentSettings, Vec3>) -> some View {
        ColorField(title: title, value: state.binding(title, key: "env.\(title)",
                                                      get: { $0.environment[keyPath: path] },
                                                      set: { $0.environment[keyPath: path] = $1 }))
    }
}
