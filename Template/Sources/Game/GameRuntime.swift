import AppKit
import BeyondSky
import Combine
import Foundation
import Metal

/// Loads the project's `.bsmap` scene, steps the ECS world and physics at 60 Hz,
/// invokes `GameScript`, and renders through `SceneRenderer`.
@MainActor
final class GameRuntime: ObservableObject {
    /// The ECS world for the running scene.
    let world = World()

    /// Custom gameplay logic for this project.
    let script = GameScript()

    // Published HUD state
    @Published var isHUDVisible = true
    @Published var isAudioMuted = false {
        didSet {
            var mix = audioSystem.mixSettings
            mix.isMuted = isAudioMuted
            audioSystem.mixSettings = mix
        }
    }
    @Published var isManualTransmission = false
    @Published private(set) var sceneName = "Main"
    @Published private(set) var speedKPH: Float = 0
    @Published private(set) var rpm: Float = 900
    @Published private(set) var gear: Int = 1
    @Published private(set) var currentLap: Int = 1
    @Published private(set) var nextCheckpoint: Int = 0
    @Published private(set) var totalCheckpoints: Int = 0
    @Published private(set) var lapTime: Double = 0
    @Published private(set) var bannerMessage = ""

    private weak var view: BSMetalView?
    private var context: RenderContext?
    private var renderer: SceneRenderer?
    private var mapScene: MapScene?
    private var document = MapDocument(name: "Main")
    private var surface: MapSurface = MapSurface(terrain: nil, roads: [])
    private var barriers: [PhysicsBodyEntry] = []
    private var barrierRoads: [RoadGeometry] = []
    private var playerCar: Entity?
    private var startPose: (position: Vec3, heading: Float) = (.zero, 0)
    private var chaseCamera = ChaseCamera()
    private var activeCameraIndex: Int = -1 // -1 = chase camera, >=0 = map camera point
    private var keysDown: Set<KeyCode> = []
    private var accumulator: Float = 0
    private var previousVehicleStates: [Entity: VehiclePoseSnapshot] = [:]
    private var loadedModels: Set<String> = []
    private var carAsset: String = ProceduralAssets.car
    private var carScale: Float?
    private var carYawDegrees: Float = 0
    private var vehicleConfiguration = VehicleConfiguration()
    private var carWheelRig: VehicleWheelRig?
    private var projectRoot: URL?
    private let audioSystem = AudioSystem()
    private var pendingShiftUp = false
    private var pendingShiftDown = false
    private var framePhysicsEvents: [PhysicsEvent] = []

    // MARK: - Setup

    func attach(to view: BSMetalView) {
        self.view = view
        projectRoot = Self.locateProjectRoot()

        do {
            guard let context = try RenderContext(device: view.metalDevice) else {
                bannerMessage = "No Metal device available."
                return
            }
            self.context = context
            let renderer = try SceneRenderer(context: context)
            self.renderer = renderer
            self.mapScene = MapScene(renderer: renderer, document: document)
        } catch {
            bannerMessage = "Renderer setup failed: \(error)"
            return
        }

        view.onFrame = { [weak self] info in self?.frame(info) }
        view.onKey = { [weak self] event in self?.handleKey(event) ?? false }

        audioSystem.start()
        reloadScene()
    }

    /// Loads `BeyondSky.project.json` and the default `.bsmap` scene from either the
    /// project folder (during live editing) or the app bundle's `Contents/Resources`
    /// (when distributed as a standalone `.app`).
    func reloadScene() {
        let root = projectRoot ?? Bundle.main.resourceURL
        var mapPath = "Content/Maps/Main.bsmap"

        if let root,
           let data = try? Data(contentsOf: root.appendingPathComponent("BeyondSky.project.json")),
           let meta = try? JSONDecoder().decode(ProjectManifest.self, from: data) {
            mapPath = meta.defaultMap
            carAsset = meta.defaultCarAsset ?? ProceduralAssets.car
            carScale = meta.defaultCarScale
            carYawDegrees = meta.defaultCarYawDegrees ?? 0
            if let presetName = meta.defaultVehiclePreset,
               let preset = VehiclePreset(rawValue: presetName) {
                vehicleConfiguration = .preset(preset)
            } else {
                vehicleConfiguration = VehicleConfiguration()
            }
        } else {
            carAsset = ProceduralAssets.car
            carScale = nil
            carYawDegrees = 0
            vehicleConfiguration = VehicleConfiguration()
        }

        var loadedDocument: MapDocument?
        if let root {
            let mapURL = root.appendingPathComponent(mapPath)
            if case .success(let doc) = MapStore.load(from: mapURL) {
                loadedDocument = doc
            }
        }
        if loadedDocument == nil, let resourceURL = Bundle.main.resourceURL {
            let bundledURL = resourceURL.appendingPathComponent(mapPath)
            if case .success(let doc) = MapStore.load(from: bundledURL) {
                loadedDocument = doc
            }
        }

        document = loadedDocument ?? MapDocument.sample()
        sceneName = document.name

        guard let mapScene else { return }
        loadCustomModels(for: document)
        mapScene.load(document)

        let roads = Array(mapScene.roadGeometries.values)
        surface = MapSurface(document: document, roads: roads)
        barriers = PhysicsSystem.barrierEntries(for: document, roads: mapScene.roadGeometries)
        barrierRoads = PhysicsSystem.barrierRoadGeometries(for: document, roads: mapScene.roadGeometries)
        startPose = MapInstantiator.startPose(for: document, roads: roads)

        world.removeAll()
        previousVehicleStates.removeAll()
        let carRotation = Quat.heading(carYawDegrees.degreesToRadians)
        playerCar = MapInstantiator.instantiate(
            document,
            roads: roads,
            into: world,
            spawnPlayer: true,
            configuration: vehicleConfiguration,
            carAsset: carAsset,
            carScale: carScale.map { Vec3($0, $0, $0) } ?? .one,
            carRotation: carRotation,
            wheelRig: carWheelRig
        )
        chaseCamera.snap()
        accumulator = 0

        script.onSceneLoaded(world: world, document: document, roads: roads, surface: surface, playerCar: playerCar)
        syncHUDFromScript()
    }

    func respawnPlayer() {
        guard let playerCar, var component = world.get(VehicleComponent.self, for: playerCar) else { return }
        component.vehicle.reset(position: startPose.position, heading: startPose.heading, surface: surface)
        world.set(component, for: playerCar)
        previousVehicleStates.removeAll()
        chaseCamera.snap()
    }

    // MARK: - Frame loop

    private func frame(_ info: BSFrameInfo) {
        guard let view, let context, let renderer else { return }
        let dt = info.deltaTime

        // Fixed 60 Hz simulation step
        let fixedStep: Float = 1.0 / 60.0
        accumulator = min(accumulator + dt, fixedStep * 6)
        framePhysicsEvents.removeAll(keepingCapacity: true)
        while accumulator >= fixedStep {
            previousVehicleStates = VehicleSystem.captureSnapshots(world: world)
            stepSimulation(dt: fixedStep)
            accumulator -= fixedStep
        }
        let alpha = accumulator / fixedStep

        updateCamera(dt: dt, alpha: alpha)
        syncHUDFromScript()

        guard let drawable = view.nextDrawable(),
              let commandBuffer = context.makeCommandBuffer() else { return }

        let size = view.pixelSize
        let aspect = size.height > 0 ? Float(size.width / size.height) : 1.6
        let camera = makeRenderCamera(aspect: aspect)

        audioSystem.update(
            world: world,
            events: framePhysicsEvents,
            listenerPosition: camera.position,
            listenerForward: camera.forward,
            deltaTime: dt
        )

        renderer.dynamicObjects = VehicleSystem.renderObjects(
            world: world,
            previous: previousVehicleStates,
            alpha: alpha
        )
        renderer.encode(
            into: commandBuffer,
            camera: camera,
            target: drawable.texture,
            time: Float(info.time)
        )
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func stepSimulation(dt: Float) {
        if let playerCar, var component = world.get(VehicleComponent.self, for: playerCar) {
            var input = VehicleInput()
            if keysDown.contains(.w) || keysDown.contains(.upArrow) { input.throttle = 1 }
            if keysDown.contains(.s) || keysDown.contains(.downArrow) { input.brake = 1 }
            if keysDown.contains(.a) || keysDown.contains(.leftArrow) { input.steering -= 1 }
            if keysDown.contains(.d) || keysDown.contains(.rightArrow) { input.steering += 1 }
            input.handbrake = keysDown.contains(.space)
            input.manualTransmission = isManualTransmission
            input.shiftUp = pendingShiftUp
            input.shiftDown = pendingShiftDown
            pendingShiftUp = false
            pendingShiftDown = false
            component.input = input

            if component.vehicle.state.position.y < -60 || !component.vehicle.state.isFinite {
                component.vehicle.reset(position: startPose.position, heading: startPose.heading, surface: surface)
                chaseCamera.snap()
            }
            world.set(component, for: playerCar)
        }

        script.onFixedUpdate(
            world: world,
            document: document,
            surface: surface,
            playerCar: playerCar,
            deltaTime: dt
        )
        VehicleSystem.step(world: world, surface: surface, deltaTime: dt)
        framePhysicsEvents.append(contentsOf: PhysicsSystem.step(
            world: world, surface: surface, barriers: barriers, barrierRoads: barrierRoads, deltaTime: dt
        ))
    }

    private func updateCamera(dt: Float, alpha: Float) {
        guard let playerCar,
              let state = world.get(VehicleComponent.self, for: playerCar)?.vehicle.state,
              let interp = VehicleSystem.interpolatedState(for: playerCar, in: world, previous: previousVehicleStates, alpha: alpha) else { return }
        let terrain = document.terrain
        chaseCamera.update(
            carPosition: interp.centerPosition,
            carForward: interp.forward,
            velocity: interp.velocity,
            deltaTime: dt
        ) { x, z in
            terrain?.height(x: x, z: z) ?? -.infinity
        }
        speedKPH = abs(state.forwardSpeed) * 3.6
        rpm = state.rpm
        gear = state.gear
    }

    private func makeRenderCamera(aspect: Float) -> Camera {
        if activeCameraIndex >= 0, activeCameraIndex < document.cameraPoints.count {
            let point = document.cameraPoints[activeCameraIndex]
            let target: Vec3
            if let playerCar, let state = world.get(VehicleComponent.self, for: playerCar)?.vehicle.state {
                target = state.position + Vec3(0, 1.0, 0)
            } else {
                target = point.target
            }
            return Camera(
                position: point.position,
                target: target,
                up: .up,
                fieldOfViewY: Float(58).degreesToRadians,
                near: 0.3,
                far: 4000,
                aspect: aspect
            )
        }
        return Camera(
            position: chaseCamera.position,
            target: chaseCamera.target,
            up: .up,
            fieldOfViewY: Float(62).degreesToRadians,
            near: 0.3,
            far: 4000,
            aspect: aspect
        )
    }

    private func syncHUDFromScript() {
        currentLap = script.currentLap
        nextCheckpoint = script.nextCheckpointIndex + 1
        totalCheckpoints = document.checkpoints.count
        lapTime = script.currentLapTime
        bannerMessage = script.bannerMessage
    }

    // MARK: - Input

    private func handleKey(_ event: BSKeyEvent) -> Bool {
        if let key = event.key {
            if event.isDown { keysDown.insert(key) } else { keysDown.remove(key) }
        }
        guard event.isDown, !event.isRepeat else { return false }
        if event.modifiers.contains(.command) { return false }

        switch event.key {
        case .e:
            pendingShiftUp = true
            return true
        case .q:
            pendingShiftDown = true
            return true
        case .x:
            isManualTransmission.toggle()
            bannerMessage = isManualTransmission ? "Transmission: Manual (Q/E)" : "Transmission: Automatic"
            return true
        case .m:
            isAudioMuted.toggle()
            bannerMessage = isAudioMuted ? "Audio Muted" : "Audio Unmuted"
            return true
        case .r:
            respawnPlayer()
            return true
        case .`1`:
            applyPreset(.roadCar)
            return true
        case .`2`:
            applyPreset(.coastalGT)
            return true
        case .`3`:
            applyPreset(.rallyAWD)
            return true
        case .`4`:
            applyPreset(.driftSpec)
            return true
        case .c:
            if document.cameraPoints.isEmpty {
                activeCameraIndex = -1
            } else {
                activeCameraIndex += 1
                if activeCameraIndex >= document.cameraPoints.count {
                    activeCameraIndex = -1
                }
            }
            return true
        default:
            return true
        }
    }

    private func applyPreset(_ preset: VehiclePreset) {
        guard let playerCar, var component = world.get(VehicleComponent.self, for: playerCar) else { return }
        component.vehicle.configuration = .preset(preset)
        world.set(component, for: playerCar)
        bannerMessage = "Vehicle: \(preset.rawValue)"
    }

    // MARK: - Assets & paths

    private func loadCustomModels(for document: MapDocument) {
        guard let renderer else { return }
        let roots = [projectRoot, Bundle.main.resourceURL].compactMap { $0 }
        let carRotation = Quat.heading(carYawDegrees.degreesToRadians)
        carWheelRig = nil
        if carAsset == ProceduralAssets.car {
            carWheelRig = loadSavedWheelRig(for: carAsset, roots: roots)
                ?? VehicleWheelRig.autoDetect(model: ProceduralAssets.importedCarModel(), assetRotation: carRotation)
        }
        var ids = Set(document.props.map(\.assetID).filter { $0.hasPrefix("model:") })
        if carAsset.hasPrefix("model:") { ids.insert(carAsset) }
        for id in ids where !loadedModels.contains(id) {
            let relative = "Content/" + String(id.dropFirst(6))
            let targetLength: Float? = (id == carAsset && carScale == nil) ? 4.4 : nil
            for root in roots {
                let url = root.appendingPathComponent(relative)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                if case .success(let model) = ModelImporter.load(url, targetLength: targetLength) {
                    renderer.registerImportedModel(model, forAsset: id)
                    if id == carAsset {
                        carWheelRig = loadSavedWheelRig(for: id, roots: roots)
                            ?? VehicleWheelRig.autoDetect(model: model, assetRotation: carRotation)
                    }
                }
                loadedModels.insert(id)
                break
            }
        }
    }

    private func loadSavedWheelRig(for assetID: String, roots: [URL]) -> VehicleWheelRig? {
        let baseName = ProceduralAssets.displayName(assetID).replacingOccurrences(of: "/", with: "_")
        let candidates = ["Content/Animations/\(baseName).bsanim.json"]
        for root in roots {
            for rel in candidates {
                let url = root.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: url.path),
                   case .success(let clip) = MeshAnimationStore.load(from: url),
                   let rig = clip.wheelRig {
                    return rig
                }
            }
        }
        return nil
    }

    /// Finds the project folder on disk during development, falling back to `nil` when
    /// running as a standalone archived app bundle.
    private static func locateProjectRoot() -> URL? {
        if let env = ProcessInfo.processInfo.environment["BEYONDSKY_PROJECT_ROOT"], !env.isEmpty {
            let url = URL(fileURLWithPath: env)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("BeyondSky.project.json").path) {
                return url
            }
        }
        // Source file path fallback during local Xcode builds:
        // <ProjectRoot>/Sources/Game/GameRuntime.swift
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: sourceRoot.appendingPathComponent("BeyondSky.project.json").path) {
            return sourceRoot
        }
        return nil
    }
}

private struct ProjectManifest: Decodable {
    var name: String
    var defaultMap: String
    var defaultCarAsset: String?
    var defaultCarScale: Float?
    var defaultCarYawDegrees: Float?
    var defaultVehiclePreset: String?
}
