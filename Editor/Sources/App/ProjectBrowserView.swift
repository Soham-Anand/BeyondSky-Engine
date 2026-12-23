/// The first window: recent projects, open, and new.

import BeyondSky
import SwiftUI

struct ProjectBrowserView: View {
    @Environment(EditorState.self) private var state

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("BeyondSky Editor").font(.largeTitle.bold())
                    Text("Create standalone Xcode game projects, edit 3D maps, and test-drive scenes.")
                        .foregroundStyle(.secondary)
                }
                Button {
                    state.showNewProjectSheet = true
                } label: {
                    Label("New Project…", systemImage: "plus.square")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .controlSize(.large)
                Button {
                    state.chooseAndOpenProject()
                } label: {
                    Label("Open Project…", systemImage: "folder")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .controlSize(.large)
                Button {
                    state.openProject(at: SDKLocator.sampleProject)
                } label: {
                    Label("Open Sample Project", systemImage: "map")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .controlSize(.large)
                Spacer()
                sdkStatus
            }
            .padding(28)
            .frame(width: 320)
            .background(.bar)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Recent Projects").font(.title3.bold())
                if state.recent.paths.isEmpty {
                    ContentUnavailableView("No recent projects", systemImage: "clock",
                                           description: Text("Projects you create or open appear here."))
                } else {
                    List {
                        ForEach(state.recent.paths, id: \.self) { path in
                            RecentProjectRow(path: path)
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var sdkStatus: some View {
        let _ = state.sdkRevision
        return VStack(alignment: .leading, spacing: 8) {
            if state.isBuildingSDK {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Building Engine SDK…").foregroundStyle(.secondary)
                }
            } else {
                switch SDKLocator.sdk.validate() {
                case .success(let version):
                    Label("SDK \(version.engineVersion) ready", systemImage: "checkmark.seal")
                        .foregroundStyle(.green)
                    Button("Rebuild SDK") { state.buildSDK() }
                        .controlSize(.small)
                case .failure:
                    VStack(alignment: .leading, spacing: 6) {
                        Label("SDK not built yet", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Text("Build the SDK to bundle BeyondSky.xcframework into new standalone projects.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Build SDK Now") { state.buildSDK() }
                            .controlSize(.small)
                    }
                }
            }
        }
        .font(.callout)
    }
}

private struct RecentProjectRow: View {
    @Environment(EditorState.self) private var state
    let path: String

    private var folderURL: URL { URL(fileURLWithPath: path) }
    private var xcodeprojURL: URL {
        folderURL.appendingPathComponent("\(folderURL.lastPathComponent).xcodeproj")
    }

    var body: some View {
        Button {
            state.openProject(at: folderURL)
        } label: {
            HStack {
                Image(systemName: "shippingbox").font(.title2).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text(folderURL.lastPathComponent).font(.headline)
                    Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
        .contextMenu {
            Button("Open in BeyondSky Editor") {
                state.openProject(at: folderURL)
            }
            if FileManager.default.fileExists(atPath: xcodeprojURL.path) {
                Button("Open in Xcode") {
                    NSWorkspace.shared.open(xcodeprojURL)
                }
            }
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([folderURL])
            }
            Divider()
            Button("Remove from List") {
                state.recent.remove(path)
                state.recent.save(to: .standard)
            }
        }
    }
}

struct NewProjectSheet: View {
    @Environment(EditorState.self) private var state
    @Environment(\.dismiss) private var dismiss

    @State private var name = "My Game"
    @State private var bundleIdentifier = ProjectGenerator.suggestedBundleIdentifier(for: "My Game")
    @State private var editedBundleID = false
    @State private var location = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory())
    @State private var starter: StarterMap = .sampleIsland
    @State private var openInXcodeAfterCreate = false
    @State private var error: String?

    private var problem: String? {
        ProjectGenerator.problem(withName: name) ?? ProjectGenerator.problem(withBundleIdentifier: bundleIdentifier)
    }

    private var sdkValidation: BSResult<SDKLocation.Version, BSError> {
        _ = state.sdkRevision
        return SDKLocator.sdk.validate()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New BeyondSky Project").font(.title2.bold())

            Form {
                TextField("Project Name", text: $name)
                    .onChange(of: name) { _, newValue in
                        if !editedBundleID { bundleIdentifier = ProjectGenerator.suggestedBundleIdentifier(for: newValue) }
                    }
                TextField("Bundle Identifier", text: Binding(get: { bundleIdentifier },
                                                             set: { bundleIdentifier = $0; editedBundleID = true }))
                LabeledContent("Location") {
                    HStack {
                        Text(location.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…") { chooseLocation() }
                    }
                }
                Picker("Starter Scene", selection: $starter) {
                    ForEach(StarterMap.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.radioGroup)
                Toggle("Open project in Xcode after creating", isOn: $openInXcodeAfterCreate)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Destination: \(location.appendingPathComponent(name).path)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text("Generates \(name).xcodeproj, Content/Maps/Main.bsmap, Sources/Scripts/GameScript.swift, and bundles Engine/BeyondSky.xcframework so the project compiles on any Mac without the engine repository.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let message = error ?? problem {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            }
            if case .failure(let sdkError) = sdkValidation {
                HStack {
                    Label(sdkError.message, systemImage: "xmark.octagon").foregroundStyle(.red).font(.callout)
                    Spacer()
                    if state.isBuildingSDK {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Build SDK Now") { state.buildSDK() }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Project") {
                    let request = NewProjectRequest(name: name, location: location,
                                                    bundleIdentifier: bundleIdentifier, starterMap: starter)
                    if let message = state.createProject(request, openInXcodeAfterCreate: openInXcodeAfterCreate) {
                        error = message
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil || state.isBuildingSDK || sdkValidation.error != nil)
            }
        }
        .padding(24)
        .frame(width: 580)
    }

    private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { location = url }
    }
}
