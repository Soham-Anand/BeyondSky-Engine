/// Everything the editor window shows, and every action it can take.
///
/// Panels read from this object and call its methods; the viewport controller listens
/// for map changes and keeps the 3D view in step.

import AppKit
import BeyondSky
import Observation
import SwiftUI

enum EditorMode: String, CaseIterable, Identifiable {
    case select, landscape, road, foliage, markers, environment

    var id: String { rawValue }

    var label: String {
        switch self {
        case .select: "Select"
        case .landscape: "Landscape"
        case .road: "Road"
        case .foliage: "Foliage"
        case .markers: "Markers"
        case .environment: "Environment"
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .landscape: "mountain.2"
        case .road: "road.lanes"
        case .foliage: "tree"
        case .markers: "flag.checkered"
        case .environment: "sun.max"
        }
    }

    var hint: String {
        switch self {
        case .select: "Click to select. Drag the coloured handles to move, rotate or scale. Hold the right mouse button and use WASD to fly."
        case .landscape: "Drag on the ground to sculpt or paint. Hold Shift to do the opposite (lower instead of raise)."
        case .road: "Click the ground to add points to the selected road. Option-click to insert a point into the road. Drag points to move them."
        case .foliage: "Drag on the ground to paint scenery. Hold Shift to erase."
        case .markers: "Choose a marker type, then click the ground to place it. Click a marker to select it."
        case .environment: "Change the sun, sky, fog and water. The view updates as you go."
        }
    }
}

enum MarkerTool: String, CaseIterable, Identifiable {
    case spawn, checkpoint, camera, trigger
    var id: String { rawValue }
    var label: String {
        switch self {
        case .spawn: "Spawn Point"
        case .checkpoint: "Checkpoint"
        case .camera: "Camera Point"
        case .trigger: "Trigger Zone"
        }
    }
}

/// Live numbers from Test Drive.
struct DriveTelemetry: Equatable {
    var speedKPH: Float = 0
    var rpm: Float = 0
    var gear = 1
    var manualTransmission = false
    var wheels: [WheelState] = []
    var grounded = true
}

@MainActor
@Observable
final class EditorState {
    // MARK: Project and map

    private(set) var project: EditorProject?
    private(set) var mapURL: URL?
    @ObservationIgnored let session = EditorSession(document: MapDocument())
    /// Bumped whenever the map changes, so views refresh.
    private(set) var documentRevision = 0
    private(set) var selectionRevision = 0
    var recent = RecentProjects.load(from: .standard)

    var document: MapDocument {
        _ = documentRevision
        return session.document
    }

    var selection: [SelectionItem] {
        _ = selectionRevision
        return session.selection
    }

    var primarySelection: SelectionItem? { selection.last }
    var isDirty: Bool { _ = documentRevision; return session.isDirty }
    var canUndo: Bool { _ = documentRevision; return session.canUndo }
    var canRedo: Bool { _ = documentRevision; return session.canRedo }

    /// Called when the map changes, with what changed and (for terrain) which chunks.
    @ObservationIgnored var onDocumentChange: ((MapScene.Change, [TerrainChunkID]?) -> Void)?
    /// Asks the viewport to move the camera to a point.
    @ObservationIgnored var onFocus: ((Vec3, Float) -> Void)?

    // MARK: Tools

    var mode: EditorMode = .select
    var gizmoMode: GizmoMode = .move
    var gizmoLocal = false
    var snapEnabled = false
    var moveSnap: Float = 1
    var rotateSnapDegrees: Float = 15

    var brush = TerrainBrush(kind: .raise, radius: 18, strength: 0.5, falloff: 0.6)
    var activeRoadID: UUID?
    var foliageLayerID: UUID?
    var foliageRadius: Float = 14
    var foliageErase = false
    var markerTool: MarkerTool = .spawn
    var gridCount = 5
    var checkpointCount = 8
    var showRacingLines = true

    var selectedAsset: String = ProceduralAssets.rock
    private(set) var models: [URL] = []

    // MARK: Test Drive & Animator

    private(set) var isTestDriving = false
    var vehicleConfiguration = VehicleConfiguration()
    var carAsset: String = ProceduralAssets.car
    var carScale: Float? = nil
    var carYawDegrees: Float = 0
    var spawnAtCamera = false
    var manualTransmission = false
    var audioMix = AudioMixSettings()
    var audioProfileOverride: VehicleAudioProfile.Preset? = nil
    var telemetry = DriveTelemetry()
    @ObservationIgnored var onTestDriveChange: ((Bool) -> Void)?

    var animatorAssetID: String = ProceduralAssets.car
    var wheelRigs: [String: VehicleWheelRig] = [:]
    var animationClips: [String: MeshAnimationClip] = [:]

    // MARK: Messages

    var logEntries: [BSLogEntry] = []
    var issues: [MapIssue] = []
    var statusMessage = ""
    var showNewProjectSheet = false
    var showNewTerrainSheet = false
    var isBuildingSDK = false
    var sdkRevision = 0
    var renderStats = SceneRenderStats()
    @ObservationIgnored private var logTimer: Timer?

    init() {
        recent.prune { FileManager.default.fileExists(atPath: $0) }
        logTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLog() }
        }
    }

    func refreshLog() {
        let entries = DiagnosticHub.shared.recent
        if entries.last?.id != logEntries.last?.id { logEntries = entries }
    }

    func log(_ message: String, level: BSLogLevel = .info) {
        DiagnosticHub.shared.log(level, "Editor", message)
        statusMessage = message
        refreshLog()
    }

    // MARK: - Projects

    func openProject(at folder: URL) {
        guard confirmDiscardChanges() else { return }
        let resolved = EditorProject.resolveProjectFolder(folder)
        switch EditorProject.open(resolved) {
        case .failure(let error):
            showError("Couldn't open the project", error)
        case .success(let project):
            self.project = project
            recent.add(project.folder)
            recent.save(to: .standard)
            refreshModels()
            carAsset = project.file.defaultCarAsset ?? ProceduralAssets.car
            carScale = project.file.defaultCarScale
            carYawDegrees = project.file.defaultCarYawDegrees ?? 0
            if let presetName = project.file.defaultVehiclePreset,
               let preset = VehiclePreset(rawValue: presetName) {
                vehicleConfiguration = .preset(preset)
            } else {
                vehicleConfiguration = VehicleConfiguration()
            }
            animatorAssetID = carAsset
            wheelRigs.removeAll()
            animationClips.removeAll()
            loadSavedAnimations()
            let mapURL = project.defaultMapURL
            if FileManager.default.fileExists(atPath: mapURL.path) {
                openMap(at: mapURL, askFirst: false)
            } else {
                // A project without its map (like the fixture): start from the sample island.
                loadDocument(ProjectGenerator.starterDocument(.sampleIsland), url: mapURL)
                session.edit("Create map") { $0.name = "Main" }
                saveMap()
            }
            log("Opened \(project.file.name)")
        }
    }

    func chooseAndOpenProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "Choose a BeyondSky project folder (or its BeyondSky.project.json)."
        panel.prompt = "Open Project"
        if panel.runModal() == .OK, let url = panel.url {
            openProject(at: EditorProject.resolveProjectFolder(url))
        }
    }

    func closeProject() {
        guard confirmDiscardChanges() else { return }
        if isTestDriving { stopTestDrive() }
        project = nil
        mapURL = nil
        session.replaceDocument(MapDocument())
        documentRevision += 1
        selectionRevision += 1
        onDocumentChange?(.all, nil)
    }

    func createProject(_ request: NewProjectRequest, openInXcodeAfterCreate: Bool = false) -> String? {
        switch ProjectGenerator.create(request, sdk: SDKLocator.sdk) {
        case .failure(let error):
            return error.message
        case .success(let project):
            log("Created \(project.file.name) at \(project.folder.path)")
            openProject(at: project.folder)
            if openInXcodeAfterCreate {
                openInXcode()
            }
            return nil
        }
    }

    func buildSDK() {
        guard !isBuildingSDK else { return }
        let script = SDKLocator.repositoryRoot.appendingPathComponent("Scripts/build-sdk.sh")
        guard FileManager.default.fileExists(atPath: script.path) else {
            log("Scripts/build-sdk.sh not found at \(script.path)", level: .error)
            return
        }
        isBuildingSDK = true
        log("Building BeyondSky SDK…")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path]
        process.currentDirectoryURL = SDKLocator.repositoryRoot
        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                self.isBuildingSDK = false
                self.sdkRevision += 1
                if status == 0 {
                    self.log("BeyondSky SDK is ready.")
                } else {
                    self.log("Building the SDK failed (exit \(status)).", level: .error)
                }
            }
        }
        do {
            try process.run()
        } catch {
            isBuildingSDK = false
            log("Could not start build-sdk.sh: \(error.localizedDescription)", level: .error)
        }
    }

    func updateEngine() {
        guard let project else { return }
        let alert = NSAlert()
        alert.messageText = "Update the engine in \(project.file.name)?"
        alert.informativeText = "This replaces the project's Engine and Optional folders with the newest SDK. Your Sources and Content folders are not touched."
        alert.addButton(withTitle: "Update Engine")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        switch ProjectGenerator.updateEngine(in: project, sdk: SDKLocator.sdk) {
        case .success(let updated):
            self.project = updated
            log("Engine updated to \(updated.file.engineVersion)")
        case .failure(let error):
            showError("Couldn't update the engine", error)
        }
    }

    func openInXcode() {
        guard let project else { return }
        let xcodeproj = project.xcodeprojURL
        guard FileManager.default.fileExists(atPath: xcodeproj.path) else {
            log("This project has no \(project.file.name).xcodeproj", level: .warning)
            return
        }
        NSWorkspace.shared.open(xcodeproj)
    }

    func refreshModels() {
        models = project?.models() ?? []
    }

    func importModel() {
        guard let project else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsMultipleSelection = true
        panel.message = "Choose .usdz models to copy into the project's Content/Models folder."
        guard panel.runModal() == .OK else { return }
        try? FileManager.default.createDirectory(at: project.modelsFolder, withIntermediateDirectories: true)
        for url in panel.urls where ModelImporter.canImport(url) {
            let destination = project.modelsFolder.appendingPathComponent(url.lastPathComponent)
            if !FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.copyItem(at: url, to: destination)
            }
            log("Imported \(url.lastPathComponent)")
        }
        refreshModels()
    }

    // MARK: - Maps

    func openMap(at url: URL, askFirst: Bool = true) {
        if askFirst { guard confirmDiscardChanges() else { return } }
        switch MapStore.load(from: url) {
        case .failure(let error): showError("Couldn't open the map", error)
        case .success(let document): loadDocument(document, url: url)
        }
    }

    private func loadDocument(_ document: MapDocument, url: URL) {
        if isTestDriving { stopTestDrive() }
        session.replaceDocument(document)
        mapURL = url
        activeRoadID = document.roads.first?.id
        foliageLayerID = document.scatterLayers.first?.id
        documentRevision += 1
        selectionRevision += 1
        onDocumentChange?(.all, nil)
        validate()
        if let terrain = document.terrain {
            onFocus?(Vec3(0, terrain.heightRange.upperBound * 0.5, 0), terrain.size * 0.32)
        }
    }

    func newMap() {
        guard let project, confirmDiscardChanges() else { return }
        guard let name = askForName(title: "New Map", message: "Name the new map.", initial: "Untitled") else { return }
        let url = project.mapsFolder.appendingPathComponent("\(name).\(MapStore.fileExtension)")
        guard !FileManager.default.fileExists(atPath: url.path) else {
            log("A map named \(name) already exists.", level: .warning)
            return
        }
        var document = ProjectGenerator.starterDocument(.empty)
        document.name = name
        loadDocument(document, url: url)
        session.edit("New map") { $0.name = name }
        saveMap()
    }

    @discardableResult
    func saveMap() -> Bool {
        guard let mapURL else { return false }
        try? FileManager.default.createDirectory(at: mapURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        switch MapStore.save(session.document, to: mapURL) {
        case .success:
            session.markSaved()
            documentRevision += 1
            log("Saved \(mapURL.lastPathComponent)")
            validate()
            return true
        case .failure(let error):
            showError("Couldn't save the map", error)
            return false
        }
    }

    func saveMapAs() {
        guard let project else { return }
        guard let name = askForName(title: "Save Map As", message: "Name for the copy of this map.",
                                    initial: (mapURL?.deletingPathExtension().lastPathComponent ?? "Map") + " Copy") else { return }
        let url = project.mapsFolder.appendingPathComponent("\(name).\(MapStore.fileExtension)")
        if FileManager.default.fileExists(atPath: url.path) {
            let alert = NSAlert()
            alert.messageText = "Replace \(name)?"
            alert.informativeText = "A map with that name already exists."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        mapURL = url
        session.edit("Rename map") { $0.name = name }
        saveMap()
    }

    func revertMap() {
        guard let mapURL, session.isDirty else { return }
        let alert = NSAlert()
        alert.messageText = "Revert to the last saved version?"
        alert.informativeText = "All changes since you last saved will be lost."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        openMap(at: mapURL, askFirst: false)
    }

    /// Asks what to do about unsaved changes. Returns false if the user cancelled.
    func confirmDiscardChanges() -> Bool {
        guard session.isDirty, let mapURL else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to \(mapURL.deletingPathExtension().lastPathComponent)?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveMap()
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    // MARK: - Editing

    /// Makes a recorded change to the map.
    func edit(_ name: String, mergeKey: String? = nil, _ change: (inout MapDocument) -> Void) {
        let changes = session.edit(name, mergeKey: mergeKey, change)
        documentRevision += 1
        if !changes.isEmpty { onDocumentChange?(changes, nil) }
    }

    /// A change during a stroke. Views refresh when the stroke ends.
    ///
    /// - Parameter notify: pass false when the caller updates the viewport itself
    ///   (terrain brushes send only the chunks they touched).
    @discardableResult
    func strokeEdit(notify: Bool = true, _ change: (inout MapDocument) -> Void) -> MapScene.Change {
        let changes = session.strokeEdit(change)
        if notify, !changes.isEmpty { onDocumentChange?(changes, nil) }
        return changes
    }

    func beginStroke(_ name: String) { session.beginStroke(name) }

    func endStroke() {
        session.endStroke()
        documentRevision += 1
    }

    func cancelStroke() {
        let changes = session.cancelStroke()
        documentRevision += 1
        if !changes.isEmpty { onDocumentChange?(changes, nil) }
    }

    func undo() {
        guard session.canUndo else { return }
        let name = session.undoName ?? "change"
        let changes = session.undo()
        documentRevision += 1
        selectionRevision += 1
        onDocumentChange?(changes, nil)
        statusMessage = "Undid \(name)"
    }

    func redo() {
        guard session.canRedo else { return }
        let name = session.redoName ?? "change"
        let changes = session.redo()
        documentRevision += 1
        selectionRevision += 1
        onDocumentChange?(changes, nil)
        statusMessage = "Redid \(name)"
    }

    /// A two-way connection between a control and a value in the map.
    func binding<T>(_ name: String, key: String, get: @escaping (MapDocument) -> T,
                    set: @escaping (inout MapDocument, T) -> Void) -> Binding<T> {
        Binding(
            get: { [unowned self] in get(self.document) },
            set: { [unowned self] value in self.edit(name, mergeKey: key) { set(&$0, value) } })
    }

    // MARK: - Selection

    func select(_ item: SelectionItem?, additive: Bool = false) {
        if let item {
            if additive {
                if let index = session.selection.firstIndex(of: item) {
                    session.selection.remove(at: index)
                } else {
                    session.selection.append(item)
                }
            } else {
                session.selection = [item]
            }
            if case .road(let id) = item { activeRoadID = id }
            if case .roadPoint(let road, _) = item { activeRoadID = road }
        } else if !additive {
            session.selection = []
        }
        selectionRevision += 1
    }

    func isSelected(_ item: SelectionItem) -> Bool { selection.contains(item) }

    func deleteSelection() {
        let items = session.selection
        guard !items.isEmpty else { return }
        edit("Delete") { $0.delete(items) }
        session.selection = []
        selectionRevision += 1
    }

    func duplicateSelection() {
        let items = session.selection
        guard !items.isEmpty else { return }
        var created: [SelectionItem] = []
        edit("Duplicate") { created = $0.duplicate(items) }
        session.selection = created
        selectionRevision += 1
    }

    func focusSelection() {
        guard let item = primarySelection, let position = document.position(of: item) else { return }
        var radius: Float = 6
        if case .road(let id) = item, let road = document.road(withID: id) {
            let geometry = RoadGeometry(road: road)
            radius = max(20, geometry.length / 6)
        }
        onFocus?(position, radius)
    }

    // MARK: - Landscape

    func createTerrain(size: Float, resolution: Int, baseHeight: Float) {
        edit("New Terrain") { $0.terrain = TerrainField(size: size, resolution: resolution, baseHeight: baseHeight) }
        log("Created a \(Int(size)) m terrain")
    }

    func conformTerrain(toRoad id: UUID) {
        guard let road = document.road(withID: id), document.terrain != nil else { return }
        let geometry = RoadGeometry(road: road)
        guard geometry.isUsable else {
            log("The road needs at least two points first.", level: .warning)
            return
        }
        edit("Conform Terrain to Road") { $0.terrain?.conform(to: geometry, shoulder: road.shoulder, blend: 18) }
        log("Shaped the ground under \(road.name)")
    }

    // MARK: - Roads

    func newRoad() {
        let road = RoadObject(name: "Road \(document.roads.count + 1)")
        edit("New Road") { $0.roads.append(road) }
        activeRoadID = road.id
        select(.road(road.id))
        mode = .road
    }

    // MARK: - Foliage

    func addScatterLayer() {
        let layer = ScatterLayer(name: ProceduralAssets.displayName(selectedAsset), assetID: selectedAsset)
        edit("Add Foliage Layer") { $0.scatterLayers.append(layer) }
        foliageLayerID = layer.id
    }

    var activeScatterLayer: ScatterLayer? {
        document.scatterLayers.first { $0.id == foliageLayerID } ?? document.scatterLayers.first
    }

    // MARK: - Markers

    func generateGrid() {
        guard let road = activeRoad, case let geometry = RoadGeometry(road: road), geometry.isUsable else {
            log("Select a road with at least two points first.", level: .warning)
            return
        }
        let count = gridCount
        edit("Generate Grid") { $0.spawnPoints = MarkerTools.spawnGrid(on: geometry, count: count) }
        validate()
    }

    func generateCheckpoints() {
        guard let road = activeRoad, case let geometry = RoadGeometry(road: road), geometry.isUsable else {
            log("Select a road with at least two points first.", level: .warning)
            return
        }
        let count = checkpointCount
        edit("Generate Checkpoints") { $0.checkpoints = MarkerTools.checkpoints(along: geometry, count: count) }
        validate()
    }

    func addRacingLine() {
        guard let road = activeRoad else {
            log("Select a road first.", level: .warning)
            return
        }
        let line = RacingLine(name: "\(road.name) Line", roadID: road.id)
        edit("Add Racing Line") { $0.racingLines.append(line) }
        select(.racingLine(line.id))
        validate()
    }

    var activeRoad: RoadObject? {
        if let activeRoadID, let road = document.road(withID: activeRoadID) { return road }
        return document.roads.first
    }

    func roadGeometries() -> [UUID: RoadGeometry] {
        Dictionary(uniqueKeysWithValues: document.roads.map { ($0.id, RoadGeometry(road: $0)) })
    }

    func validate() {
        issues = MapValidator.validate(session.document, roads: roadGeometries())
    }

    // MARK: - Test Drive & Animator

    func useTestDriveCar(_ asset: String) {
        carAsset = asset
        if asset == project?.file.defaultCarAsset {
            carScale = project?.file.defaultCarScale
            carYawDegrees = project?.file.defaultCarYawDegrees ?? 0
        } else {
            carScale = nil
            carYawDegrees = 0
        }
        animatorAssetID = asset
        log("Test Drive Car: \(ProceduralAssets.displayName(asset))")
    }

    func animationClipURL(for assetID: String) -> URL? {
        guard let project else { return nil }
        let safe = ProceduralAssets.displayName(assetID).replacingOccurrences(of: "/", with: "_")
        return project.folder
            .appendingPathComponent("Content/Animations", isDirectory: true)
            .appendingPathComponent("\(safe).\(MeshAnimationStore.fileExtension)")
    }

    func loadSavedAnimations() {
        guard let project else { return }
        let dir = project.folder.appendingPathComponent("Content/Animations", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for url in files where url.lastPathComponent.hasSuffix(".\(MeshAnimationStore.fileExtension)") {
            if case .success(let clip) = MeshAnimationStore.load(from: url) {
                animationClips[clip.assetID] = clip
                if let rig = clip.wheelRig {
                    wheelRigs[clip.assetID] = rig
                }
            }
        }
    }

    func loadModelForAnimator(assetID: String, targetLength: Float? = nil) -> ImportedModel? {
        if assetID == ProceduralAssets.car {
            return ProceduralAssets.importedCarModel()
        }
        if let url = project?.modelURL(forAssetID: assetID),
           case .success(let model) = ModelImporter.load(url, targetLength: targetLength) {
            return model
        }
        if ProceduralAssets.isBuiltin(assetID), let mesh = ProceduralAssets.mesh(for: assetID, variant: 0) {
            let material = ImportedMaterial(name: "VertexColor", baseColor: SIMD4<Float>(1, 1, 1, 1),
                                            roughness: 0.7, metallic: 0)
            let sub = ImportedSubmesh(name: ProceduralAssets.displayName(assetID), nodePath: assetID,
                                      mesh: mesh, material: material, bounds: mesh.bounds, pivot: mesh.bounds.center)
            return ImportedModel(mesh: mesh, submeshes: [sub], partNames: [sub.name],
                                 materials: [material], bounds: mesh.bounds)
        }
        return nil
    }

    func resolvedWheelRig(for assetID: String, model: ImportedModel?, yawDegrees: Float) -> VehicleWheelRig? {
        if let existing = wheelRigs[assetID] { return existing }
        if let clipRig = animationClips[assetID]?.wheelRig {
            wheelRigs[assetID] = clipRig
            return clipRig
        }
        guard let model else { return nil }
        let detected = VehicleWheelRig.autoDetect(model: model, assetRotation: .heading(yawDegrees.degreesToRadians))
        guard !detected.isEmpty else { return nil }
        wheelRigs[assetID] = detected
        return detected
    }

    func saveAnimationClip(_ clip: MeshAnimationClip) {
        animationClips[clip.assetID] = clip
        if let rig = clip.wheelRig {
            wheelRigs[clip.assetID] = rig
        }
        guard let url = animationClipURL(for: clip.assetID) else { return }
        switch MeshAnimationStore.save(clip, to: url) {
        case .success:
            log("Saved animation \(url.lastPathComponent)")
        case .failure(let error):
            showError("Couldn't save animation clip", error)
        }
    }

    func openInAnimator(_ assetID: String) {
        animatorAssetID = assetID
        NotificationCenter.default.post(name: .openAnimatorWindow, object: assetID)
    }

    func saveDefaultCarToProject() {
        guard var project else { return }
        project.file.defaultCarAsset = carAsset
        project.file.defaultCarScale = carScale
        project.file.defaultCarYawDegrees = carYawDegrees
        switch project.file.save(toProjectFolder: project.folder) {
        case .success:
            self.project = project
            log("Saved \(ProceduralAssets.displayName(carAsset)) as default project car")
        case .failure(let error):
            showError("Couldn't save project car settings", error)
        }
    }

    func startTestDrive() {
        guard project != nil, !isTestDriving else { return }
        if session.isInStroke { session.endStroke() }
        isTestDriving = true
        onTestDriveChange?(true)
        log("Test Drive: W/S or arrows to drive, A/D to steer, Space for handbrake, R to reset, Esc to stop.")
    }

    func stopTestDrive() {
        guard isTestDriving else { return }
        isTestDriving = false
        onTestDriveChange?(false)
        log("Test Drive stopped")
    }

    func toggleTestDrive() {
        if isTestDriving { stopTestDrive() } else { startTestDrive() }
    }

    func saveVehiclePreset() {
        guard let project else { return }
        try? FileManager.default.createDirectory(at: project.vehiclesFolder, withIntermediateDirectories: true)
        let panel = NSSavePanel()
        panel.directoryURL = project.vehiclesFolder
        panel.nameFieldStringValue = "\(vehicleConfiguration.name).bsvehicle"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try vehicleConfiguration.encoded().write(to: url, options: .atomic)
            log("Saved vehicle preset \(url.lastPathComponent)")
        } catch {
            log("Couldn't save the preset: \(error.localizedDescription)", level: .error)
        }
    }

    func loadVehiclePreset() {
        let panel = NSOpenPanel()
        panel.directoryURL = project?.vehiclesFolder
        panel.message = "Choose a .bsvehicle preset."
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        switch VehicleConfiguration.decode(data) {
        case .success(let configuration):
            vehicleConfiguration = configuration
            log("Loaded vehicle preset \(url.lastPathComponent)")
        case .failure(let error):
            showError("Couldn't load the preset", error)
        }
    }

    // MARK: - Dialogs

    func showError(_ title: String, _ error: BSError) {
        DiagnosticHub.shared.error("Editor", "\(title): \(error.message)")
        refreshLog()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.message
        alert.runModal()
    }

    func askForName(title: String, message: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        let forbidden = CharacterSet(charactersIn: "/:\\")
        guard !name.isEmpty, name.rangeOfCharacter(from: forbidden) == nil else {
            log("That name can't be used.", level: .warning)
            return nil
        }
        return name
    }
}
