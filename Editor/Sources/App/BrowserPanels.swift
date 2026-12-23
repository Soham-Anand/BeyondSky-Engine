/// The Outliner, Content Browser and Output Log.

import BeyondSky
import SwiftUI

// MARK: - Outliner

struct OutlinerPanel: View {
    @Environment(EditorState.self) private var state
    @State private var filter = ""

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Outliner", symbol: "list.bullet.indent")
            TextField("Search", text: $filter).textFieldStyle(.roundedBorder).padding(6)
            List {
                let document = state.document
                Section("Roads") {
                    ForEach(document.roads.filter(matches)) { road in
                        DisclosureGroup {
                            ForEach(Array(road.points.enumerated()), id: \.element.id) { index, point in
                                row("Point \(index + 1)", symbol: "smallcircle.filled.circle",
                                    item: .roadPoint(road: road.id, point: point.id))
                            }
                        } label: {
                            row(road.name, symbol: "road.lanes", item: .road(road.id))
                        }
                    }
                }
                Section("Markers") {
                    ForEach(document.spawnPoints) { row($0.name, symbol: "car", item: .spawn($0.id)) }
                    ForEach(Array(document.checkpoints.enumerated()), id: \.element.id) { index, checkpoint in
                        row("Checkpoint \(index + 1)", symbol: "flag", item: .checkpoint(checkpoint.id))
                    }
                    ForEach(document.cameraPoints) { row($0.name, symbol: "video", item: .camera($0.id)) }
                    ForEach(document.triggerZones) { row($0.name, symbol: "square.dashed", item: .trigger($0.id)) }
                    ForEach(document.racingLines) { row($0.name, symbol: "point.topleft.down.to.point.bottomright.curvepath", item: .racingLine($0.id)) }
                }
                Section("Props (\(document.props.count))") {
                    let groups = Dictionary(grouping: document.props, by: \.assetID)
                    ForEach(groups.keys.sorted(), id: \.self) { asset in
                        let props = groups[asset] ?? []
                        DisclosureGroup("\(ProceduralAssets.displayName(asset)) (\(props.count))") {
                            ForEach(props.prefix(150)) { prop in
                                row(String(format: "%@ at %.0f, %.0f", ProceduralAssets.displayName(asset),
                                           prop.transform.position.x, prop.transform.position.z),
                                    symbol: "cube", item: .prop(prop.id))
                            }
                            if props.count > 150 {
                                Text("…and \(props.count - 150) more. Click them in the viewport.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func matches(_ road: RoadObject) -> Bool {
        filter.isEmpty || road.name.localizedCaseInsensitiveContains(filter)
    }

    private func row(_ title: String, symbol: String, item: SelectionItem) -> some View {
        Button {
            state.select(item, additive: NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift))
        } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 1)
        .background(state.isSelected(item) ? Color.accentColor.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 4))
        .simultaneousGesture(TapGesture(count: 2).onEnded { state.select(item); state.focusSelection() })
    }
}

// MARK: - Content Browser

struct ContentBrowserPanel: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PanelHeader(title: "Content Browser", symbol: "square.grid.2x2")
                Button("Import…") { state.importModel() }.padding(.trailing, 8)
                Button { state.refreshModels() } label: { Image(systemName: "arrow.clockwise") }.padding(.trailing, 8)
            }
            .background(.bar)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                    ForEach(ProceduralAssets.all, id: \.self) { asset in
                        tile(asset, name: ProceduralAssets.displayName(asset), symbol: symbol(for: asset), builtin: true)
                    }
                    ForEach(state.models, id: \.self) { url in
                        let asset = state.project?.assetID(forModel: url) ?? url.lastPathComponent
                        tile(asset, name: url.deletingPathExtension().lastPathComponent, symbol: "shippingbox", builtin: false)
                    }
                }
                .padding(8)
                if state.models.isEmpty {
                    Text("Put .usdz models in the project's Content/Models folder, or click Import.")
                        .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
                }
            }
        }
    }

    private func tile(_ asset: String, name: String, symbol: String, builtin: Bool) -> some View {
        let selected = state.selectedAsset == asset
        return VStack(spacing: 4) {
            Image(systemName: symbol).font(.title)
            Text(name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
            Text(builtin ? "built in" : "model").font(.caption2).foregroundStyle(.secondary)
        }
        .frame(width: 96, height: 80)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.3) : Color(nsColor: .controlBackgroundColor)))
        .onTapGesture { state.selectedAsset = asset }
        .contextMenu {
            Button("Place in Front of Camera") { place(asset) }
            Button("Use as Test Drive Car") { state.useTestDriveCar(asset) }
            Button("Open in Animator…") { state.openInAnimator(asset) }
            Button("New Foliage Layer") {
                state.selectedAsset = asset
                state.addScatterLayer()
                state.mode = .foliage
            }
        }
        .onTapGesture(count: 2) { place(asset) }
        .help("Double-click to place it. Right-click for more.")
    }

    private func place(_ asset: String) {
        state.selectedAsset = asset
        NotificationCenter.default.post(name: .placeAsset, object: asset)
    }

    private func symbol(for asset: String) -> String {
        switch asset {
        case ProceduralAssets.rock: "mountain.2"
        case ProceduralAssets.pine: "tree"
        case ProceduralAssets.palm: "leaf"
        case ProceduralAssets.barrier: "rectangle.split.3x1"
        case ProceduralAssets.cone: "cone"
        case ProceduralAssets.sign: "signpost.right"
        case ProceduralAssets.arch: "flag.checkered"
        case ProceduralAssets.car: "car"
        default: "cube"
        }
    }
}

extension Notification.Name {
    /// Asks the viewport to place an asset where the camera is looking.
    static let placeAsset = Notification.Name("BeyondSkyEditor.placeAsset")
    /// Opens or focuses the Mesh Animator window for the chosen asset.
    static let openAnimatorWindow = Notification.Name("BeyondSkyEditor.openAnimatorWindow")
}

// MARK: - Output Log

struct OutputLogPanel: View {
    @Environment(EditorState.self) private var state
    @State private var showDebug = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PanelHeader(title: "Output Log", symbol: "text.alignleft")
                Toggle("Debug", isOn: $showDebug).toggleStyle(.checkbox).padding(.trailing, 6)
                Button("Clear") {
                    DiagnosticHub.shared.clear()
                    state.logEntries = []
                }
                .padding(.trailing, 8)
            }
            .background(.bar)
            ScrollViewReader { proxy in
                List(state.logEntries.filter { showDebug || $0.level != .debug }) { entry in
                    Text(entry.formatted)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(color(entry.level))
                        .textSelection(.enabled)
                        .id(entry.id)
                }
                .listStyle(.plain)
                .onChange(of: state.logEntries.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private func color(_ level: BSLogLevel) -> Color {
        switch level {
        case .debug: .secondary
        case .info: .primary
        case .warning: .orange
        case .error: .red
        }
    }
}
