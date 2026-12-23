/// The 3D viewport: draws the map, flies the camera, and runs the tools.

import AppKit
import BeyondSky
import Metal

@MainActor
final class ViewportController {
    let view: BSMetalView
    private weak var state: EditorState?

    private var context: RenderContext?
    private var renderer: SceneRenderer?
    private var scene: MapScene?
    private(set) var setupError: String?

    var fly = FlyCamera()
    private var navigationPivot = Vec3.zero
    private var keysDown: Set<KeyCode> = []
    private var modifiers: KeyModifiers = []
    private var cursor = SIMD2<Float>(-1, -1)
    private var isLooking = false
    private var isPanning = false
    private var isOrbiting = false
    private var time: Double = 0

    // An interaction in progress.
    private enum Interaction {
        case none
        case gizmo(GizmoDrag, item: SelectionItem)
        case brush(flattenHeight: Float)
        case foliage(lastDab: Double)
        case roadPoint(road: UUID, point: UUID, lift: Float)
    }
    private var interaction: Interaction = .none
    private var hoveredAxis: GizmoAxis?

    // Test Drive & Audio
    private var drive: TestDriveSession?
    private let audioSystem = AudioSystem()
    private var pendingShiftUp = false
    private var pendingShiftDown = false
    /// Holds the throttle down during the self-test.
    var selfTestThrottle = false
    private var savedCamera: FlyCamera?

    // Caches
    private var assetBounds: [String: AABB] = [:]
    private var assetModels: [String: ImportedModel] = [:]
    private var loadedModels: Set<String> = []
    private var loadedCarKey: String?
    private var racingLineCache: [UUID: (line: RacingLine, road: RoadObject, points: [RacingLinePoint])] = [:]
    private var statsCounter = 0

    init(state: EditorState) {
        self.state = state
        view = BSMetalView(frame: NSRect(x: 0, y: 0, width: 960, height: 600))

        do {
            guard let context = try RenderContext(device: view.metalDevice) else {
                throw BSError(.deviceFailure, "No Metal device")
            }
            self.context = context
            let renderer = try SceneRenderer(context: context)
            self.renderer = renderer
            scene = MapScene(renderer: renderer, document: state.document)
        } catch let error as BSError {
            setupError = error.message
            DiagnosticHub.shared.error("Viewport", "Renderer setup failed: \(error.message)")
        } catch {
            setupError = "\(error)"
        }

        view.onFrame = { [weak self] info in self?.frame(info) }
        view.onMouse = { [weak self] event in self?.mouse(event) }
        view.onKey = { [weak self] event in self?.key(event) ?? false }

        state.onDocumentChange = { [weak self] changes, chunks in self?.documentChanged(changes, chunks: chunks) }
        state.onFocus = { [weak self] point, radius in self?.focusCamera(on: point, radius: radius) }
        state.onTestDriveChange = { [weak self] driving in
            if driving { self?.startDrive() } else { self?.stopDrive() }
        }
        placeObserver = NotificationCenter.default.addObserver(forName: .placeAsset, object: nil, queue: .main) {
            [weak self] note in
            let asset = note.object as? String
            MainActor.assumeIsolated {
                if let asset { self?.placeAsset(asset) }
            }
        }
    }

    private var placeObserver: NSObjectProtocol?

    /// Puts an asset on the ground where the camera is looking.
    private func placeAsset(_ asset: String) {
        guard let state else { return }
        let hit = groundHit(at: viewSize * 0.5) ?? (fly.position + fly.forward * 20)
        let prop = PropObject(assetID: asset,
                              transform: Transform(position: hit, rotation: .heading(fly.yaw + .pi)),
                              seed: UInt64.random(in: 1...UInt64.max))
        state.edit("Place \(ProceduralAssets.displayName(asset))") { $0.props.append(prop) }
        state.select(.prop(prop.id))
        state.mode = .select
    }

    // MARK: - Map changes

    /// Rebuilds the whole scene from the current map.
    func reload() {
        guard let state else { return }
        documentChanged(.all, chunks: nil)
        if let terrain = state.session.document.terrain {
            focusCamera(on: Vec3(0, terrain.heightRange.upperBound * 0.5, 0), radius: terrain.size * 0.32)
        }
    }

    /// Focuses the camera and establishes the orbit pivot used by trackpad gestures.
    func focusCamera(on point: Vec3, radius: Float) {
        navigationPivot = point
        fly.focus(on: point, radius: radius)
    }

    private func documentChanged(_ changes: MapScene.Change, chunks: [TerrainChunkID]?) {
        guard let state, let scene else { return }
        let document = state.session.document
        if changes.contains(.props) || changes == .all { loadModels(for: document) }
        scene.apply(document, changes: changes, terrainChunks: chunks)
    }

    /// Imports `.usdz` models the map uses, before their props are drawn.
    private func loadModels(for document: MapDocument) {
        guard let state, let project = state.project, let renderer else { return }
        let carTargetLength: Float? = state.carScale == nil ? 4.4 : nil
        let carKey = "\(state.carAsset)|\(carTargetLength ?? -1)"
        let carNeedsReload = !ProceduralAssets.isBuiltin(state.carAsset) && loadedCarKey != carKey

        var ids = Set(document.props.map(\.assetID).filter { !ProceduralAssets.isBuiltin($0) })
        if !ProceduralAssets.isBuiltin(state.carAsset) { ids.insert(state.carAsset) }
        for id in ids where !loadedModels.contains(id) || (id == state.carAsset && carNeedsReload) {
            guard let url = project.modelURL(forAssetID: id) else { continue }
            let isCar = id == state.carAsset
            let targetLength: Float? = isCar ? carTargetLength : nil
            switch ModelImporter.load(url, targetLength: targetLength) {
            case .success(let model):
                renderer.registerImportedModel(model, forAsset: id)
                assetBounds[id] = model.bounds
                assetModels[id] = model
                loadedModels.insert(id)
                if isCar {
                    loadedCarKey = carKey
                    _ = state.resolvedWheelRig(for: id, model: model, yawDegrees: state.carYawDegrees)
                }
            case .failure(let error):
                DiagnosticHub.shared.warning("Assets", "\(url.lastPathComponent): \(error.message)")
                loadedModels.insert(id) // don't retry every frame; a placeholder box is drawn
            }
        }
        if state.carAsset == ProceduralAssets.car {
            let builtin = ProceduralAssets.importedCarModel()
            assetModels[ProceduralAssets.car] = builtin
            _ = state.resolvedWheelRig(for: ProceduralAssets.car, model: builtin, yawDegrees: state.carYawDegrees)
        }
    }

    // MARK: - Frame

    private var viewSize: SIMD2<Float> {
        SIMD2<Float>(Float(view.bounds.width), Float(view.bounds.height))
    }

    private func currentCamera() -> Camera {
        let size = view.pixelSize
        let aspect = size.height > 0 ? Float(size.width / size.height) : 1.6
        if let drive {
            return Camera(position: drive.chase.position, target: drive.chase.target, up: .up,
                          fieldOfViewY: Float(62).degreesToRadians, near: 0.3, far: 4000, aspect: aspect)
        }
        return fly.camera(aspect: aspect)
    }

    /// How many frames have been drawn (for the self-test).
    private(set) var framesRendered = 0

    private func frame(_ info: BSFrameInfo) {
        time = info.time
        framesRendered += 1
        guard let state, let renderer, let context else { return }
        let dt = info.deltaTime

        if drive != nil {
            stepDrive(dt: dt)
        } else {
            updateFlyCamera(dt: dt)
            continueInteraction(dt: dt)
        }

        guard let drawable = view.nextDrawable(), let commandBuffer = context.makeCommandBuffer() else { return }
        let camera = currentCamera()
        var debug = DebugDraw()
        if drive == nil { drawOverlays(into: &debug, camera: camera, state: state) }
        renderer.dynamicObjects = drive.map {
            VehicleSystem.renderObjects(world: $0.world, previous: $0.previousSnapshots, alpha: $0.interpolationAlpha)
        } ?? []
        renderer.encode(into: commandBuffer, camera: camera, target: drawable.texture, time: Float(time), debug: debug)
        commandBuffer.present(drawable)
        commandBuffer.commit()

        statsCounter += 1
        if statsCounter % 15 == 0 {
            state.renderStats = renderer.stats
            if let drive { state.telemetry = drive.telemetry }
        }
    }

    private func updateFlyCamera(dt: Float) {
        guard isLooking else { return }
        var move = SIMD3<Float>(0, 0, 0)
        if keysDown.contains(.w) || keysDown.contains(.upArrow) { move.z += 1 }
        if keysDown.contains(.s) || keysDown.contains(.downArrow) { move.z -= 1 }
        if keysDown.contains(.d) || keysDown.contains(.rightArrow) { move.x += 1 }
        if keysDown.contains(.a) || keysDown.contains(.leftArrow) { move.x -= 1 }
        if keysDown.contains(.e) { move.y += 1 }
        if keysDown.contains(.q) { move.y -= 1 }
        let pivotDistance = max(Vec3.distance(fly.position, navigationPivot), 15)
        fly.fly(move: move, deltaTime: dt, fast: modifiers.contains(.shift))
        navigationPivot = fly.position + fly.forward * pivotDistance
    }

    // MARK: - Mouse

    private func ray(at point: SIMD2<Float>) -> Ray? {
        ViewportRay.make(camera: currentCamera(), point: point, size: viewSize)
    }

    /// Where the mouse points on the ground (roads count as ground too).
    private func groundHit(at point: SIMD2<Float>) -> Vec3? {
        guard let state, let ray = ray(at: point) else { return nil }
        let document = state.session.document
        if let terrain = document.terrain, let hit = terrain.raycast(ray) {
            // If a road surface is above the terrain here, use the road.
            for geometry in (scene?.roadGeometries.values).map(Array.init) ?? [] {
                if let road = geometry.nearest(to: hit), road.isOnRoad, road.surfaceHeight > hit.y - 0.5 {
                    if let onRoad = ray.intersectHorizontalPlane(y: road.surfaceHeight) { return onRoad }
                }
            }
            return hit
        }
        return ray.intersectHorizontalPlane(y: 0)
    }

    private func mouse(_ event: BSMouseEvent) {
        guard let state else { return }
        cursor = event.location
        modifiers = event.modifiers

        if drive != nil { return }

        switch (event.kind, event.button) {
        case (.down, .right):
            isLooking = true
            view.setMouseCaptured(true)
        case (.up, .right):
            isLooking = false
            view.setMouseCaptured(false)
        case (.dragged, .right):
            let pivotDistance = max(Vec3.distance(fly.position, navigationPivot), 15)
            fly.look(delta: event.delta)
            navigationPivot = fly.position + fly.forward * pivotDistance
        case (.down, .other(2)):
            // Middle-button drag pans, matching the usual DCC/editor convention.
            isPanning = true
        case (.up, .other(2)):
            isPanning = false
        case (.dragged, .other(2)):
            panViewport(by: event.delta)
        case (.scrolled, _):
            if isLooking {
                let step = event.hasPreciseScrollingDeltas ? event.scroll.y * 0.08 : event.scroll.y * 0.5
                fly.adjustSpeed(scroll: step)
            } else if event.modifiers.contains(.shift) {
                panViewport(by: event.scroll)
            } else if event.modifiers.contains(.option) {
                fly.orbit(around: navigationPivot, yawDelta: -event.scroll.x * 0.006, pitchDelta: event.scroll.y * 0.006)
            } else {
                // Trackpad two-finger scroll or mouse wheel: horizontal orbits, vertical zooms.
                let wheelScale: Float = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
                if abs(event.scroll.x) > 0.01 {
                    fly.orbit(around: navigationPivot, yawDelta: -event.scroll.x * 0.006 * wheelScale, pitchDelta: 0)
                }
                if abs(event.scroll.y) > 0.01 {
                    let scale = max(Vec3.distance(fly.position, navigationPivot) * 0.08, 0.25)
                    fly.dolly(event.scroll.y * scale * 0.02 * wheelScale)
                }
            }
        case (.magnified, _):
            let scale = max(Vec3.distance(fly.position, navigationPivot), 1)
            fly.dolly(event.magnification * scale * 1.8)
        case (.rotated, _):
            fly.orbit(around: navigationPivot, yawDelta: event.rotation, pitchDelta: 0)
        case (.swiped, _):
            // Swipe pans; holding Option turns it into a gentle orbit.
            if event.modifiers.contains(.option) {
                fly.orbit(around: navigationPivot, yawDelta: -event.delta.x * 0.008,
                          pitchDelta: event.delta.y * 0.008)
            } else {
                panViewport(by: event.delta)
            }
        case (.down, .left):
            if event.modifiers.contains(.control) {
                isLooking = true
                view.setMouseCaptured(true)
            } else if event.modifiers.contains(.option) && event.modifiers.contains(.shift) {
                isPanning = true
            } else if event.modifiers.contains(.option) {
                isOrbiting = true
            } else {
                leftMouseDown(event, state: state)
            }
        case (.up, .left):
            if isLooking {
                isLooking = false
                view.setMouseCaptured(false)
            } else if isPanning {
                isPanning = false
            } else if isOrbiting {
                isOrbiting = false
            } else {
                leftMouseUp(state: state)
            }
        case (.dragged, .left):
            if isLooking {
                let pivotDistance = max(Vec3.distance(fly.position, navigationPivot), 15)
                fly.look(delta: event.delta)
                navigationPivot = fly.position + fly.forward * pivotDistance
            } else if isPanning {
                panViewport(by: event.delta)
            } else if isOrbiting {
                fly.orbit(around: navigationPivot, yawDelta: -event.delta.x * 0.006, pitchDelta: event.delta.y * 0.006)
            } else {
                leftMouseDragged(state: state)
            }
        case (.moved, _):
            updateHover(state: state)
        default:
            break
        }
    }

    private func panViewport(by delta: SIMD2<Float>) {
        let distance = max(Vec3.distance(fly.position, navigationPivot), 1)
        fly.pan(by: SIMD2<Float>(-delta.x, delta.y), scale: distance * 0.0012)
        navigationPivot += fly.right * (-delta.x * distance * 0.0012)
        navigationPivot += Vec3.up * (delta.y * distance * 0.0012)
    }

    private func updateHover(state: EditorState) {
        hoveredAxis = nil
        guard gizmoModeAvailable(state), let item = state.primarySelection,
              let transform = state.session.document.transform(of: item), let ray = ray(at: cursor) else { return }
        let length = GizmoMath.handleLength(cameraPosition: fly.position, center: transform.position,
                                            fieldOfView: fly.fieldOfView)
        hoveredAxis = GizmoMath.pickAxis(ray: ray, center: transform.position, rotation: transform.rotation,
                                         local: state.gizmoLocal, length: length, mode: effectiveGizmoMode(state, item))
    }

    private func gizmoModeAvailable(_ state: EditorState) -> Bool {
        state.mode == .select || state.mode == .markers || state.mode == .environment
    }

    /// Items without rotation or scale can only be moved.
    private func effectiveGizmoMode(_ state: EditorState, _ item: SelectionItem) -> GizmoMode {
        switch item {
        case .prop: return state.gizmoMode
        case .spawn, .checkpoint, .trigger: return state.gizmoMode
        default: return .move
        }
    }

    private func leftMouseDown(_ event: BSMouseEvent, state: EditorState) {
        let document = state.session.document
        guard let ray = ray(at: event.location) else { return }
        let additive = event.modifiers.contains(.shift) || event.modifiers.contains(.command)

        // 1. A gizmo handle on the selection.
        if gizmoModeAvailable(state), let item = state.primarySelection, let transform = document.transform(of: item) {
            let mode = effectiveGizmoMode(state, item)
            let length = GizmoMath.handleLength(cameraPosition: fly.position, center: transform.position,
                                                fieldOfView: fly.fieldOfView)
            if let axis = GizmoMath.pickAxis(ray: ray, center: transform.position, rotation: transform.rotation,
                                             local: state.gizmoLocal, length: length, mode: mode),
               let drag = GizmoDrag(mode: mode, axis: axis, ray: ray, start: transform, local: state.gizmoLocal) {
                state.beginStroke("\(mode.label.split(separator: " ").first ?? "Move")")
                interaction = .gizmo(drag, item: item)
                return
            }
        }

        switch state.mode {
        case .select, .environment:
            let picked = Picking.pick(ray: ray, document: document, roads: scene?.roadGeometries ?? [:])
            state.select(picked, additive: additive)

        case .landscape:
            guard document.terrain != nil else {
                state.log("This map has no terrain yet. Click New Terrain in the Landscape panel.", level: .warning)
                return
            }
            let flatten = groundHit(at: event.location).map { document.terrain?.height(x: $0.x, z: $0.z) ?? 0 } ?? 0
            state.beginStroke(state.brush.kind.name)
            interaction = .brush(flattenHeight: flatten)
            applyBrush(dt: 1.0 / 60, state: state)

        case .road:
            roadMouseDown(ray: ray, event: event, state: state)

        case .foliage:
            guard document.terrain != nil else { return }
            state.beginStroke(state.foliageErase || event.modifiers.contains(.shift) ? "Erase Foliage" : "Paint Foliage")
            interaction = .foliage(lastDab: 0)
            paintFoliage(state: state)

        case .markers:
            if let picked = Picking.pick(ray: ray, document: document, roads: [:],
                                         options: Picking.Options(props: false, markers: true, roadPoints: false, roads: false)) {
                state.select(picked, additive: additive)
            } else if let hit = groundHit(at: event.location) {
                placeMarker(at: hit, state: state)
            }
        }
    }

    private func leftMouseDragged(state: EditorState) {
        switch interaction {
        case .gizmo(let drag, let item):
            guard let ray = ray(at: cursor) else { return }
            let snapMove = state.snapEnabled ? state.moveSnap : 0
            let snapAngle = state.snapEnabled ? state.rotateSnapDegrees.degreesToRadians : 0
            let transform = drag.update(ray: ray, snapMove: snapMove, snapAngle: snapAngle)
            state.strokeEdit { $0.setTransform(item, transform) }
        case .roadPoint(let road, let point, let lift):
            guard let hit = groundHit(at: cursor) else { return }
            state.strokeEdit { document in
                guard let index = document.roadPointIndex(road: road, point: point) else { return }
                document.roads[index.road].points[index.point].position = hit + Vec3(0, lift, 0)
            }
        default:
            break // brushes update every frame in continueInteraction
        }
    }

    private func leftMouseUp(state: EditorState) {
        switch interaction {
        case .none: break
        default: state.endStroke()
        }
        if case .roadPoint = interaction { state.validate() }
        interaction = .none
    }

    /// Brushes keep working while the mouse is held still.
    private func continueInteraction(dt: Float) {
        guard let state else { return }
        switch interaction {
        case .brush:
            applyBrush(dt: dt, state: state)
        case .foliage(let last):
            if time - last > 0.1 { paintFoliage(state: state) }
        default:
            break
        }
    }

    // MARK: - Brushes

    private func applyBrush(dt: Float, state: EditorState) {
        guard case .brush(let flattenHeight) = interaction, let hit = groundHit(at: cursor),
              let terrain = state.session.document.terrain else { return }
        var brush = state.brush
        if modifiers.contains(.shift) {
            if brush.kind == .raise { brush.kind = .lower } else if brush.kind == .lower { brush.kind = .raise }
        }
        var chunks: [TerrainChunkID] = []
        state.strokeEdit(notify: false) { document in
            guard let range = document.terrain?.apply(brush, atX: hit.x, z: hit.z, deltaTime: dt,
                                                      flattenHeight: flattenHeight) else { return }
            chunks = TerrainMeshBuilder.chunks(touching: range.columns, rows: range.rows, in: terrain)
        }
        // Rebuild only the chunks the brush touched.
        if !chunks.isEmpty { scene?.apply(state.session.document, changes: .terrain, terrainChunks: chunks) }
    }

    private func paintFoliage(state: EditorState) {
        interaction = .foliage(lastDab: time)
        guard let hit = groundHit(at: cursor) else { return }
        let erase = state.foliageErase || modifiers.contains(.shift)
        let radius = state.foliageRadius
        let center = Vec2(hit.x, hit.z)

        if erase {
            let assetID = state.activeScatterLayer?.assetID
            state.strokeEdit { document in
                document.props.removeAll { prop in
                    let position = Vec2(prop.transform.position.x, prop.transform.position.z)
                    return Vec2.distance(position, center) <= radius && (assetID == nil || prop.assetID == assetID)
                }
            }
            return
        }

        let layer = state.activeScatterLayer ?? ScatterLayer(assetID: state.selectedAsset)
        let document = state.session.document
        let roads = Array((scene?.roadGeometries ?? [:]).values)
        let seed = UInt64(time * 1000) &* 2_654_435_761
        let props = FoliageScatter.generate(center: center, radius: radius, layer: layer, document: document,
                                            roads: roads, seed: seed)
        guard !props.isEmpty else { return }
        state.strokeEdit { $0.props.append(contentsOf: props) }
    }

    // MARK: - Roads

    private func roadMouseDown(ray: Ray, event: BSMouseEvent, state: EditorState) {
        let document = state.session.document
        // Grab an existing point.
        if let picked = Picking.pick(ray: ray, document: document, roads: [:],
                                     options: Picking.Options(props: false, markers: false, roadPoints: true, roads: false)),
           case .roadPoint(let road, let point) = picked {
            state.select(picked)
            let position = document.position(of: picked) ?? .zero
            let ground = document.terrain?.height(x: position.x, z: position.z) ?? 0
            state.beginStroke("Move Road Point")
            interaction = .roadPoint(road: road, point: point, lift: max(0.2, position.y - ground))
            return
        }

        guard let hit = groundHit(at: event.location) else { return }
        let lifted = hit + Vec3(0, 0.25, 0)

        guard let roadID = state.activeRoadID, document.road(withID: roadID) != nil else {
            let road = RoadObject(name: "Road \(document.roads.count + 1)", points: [RoadPoint(position: lifted)])
            state.edit("New Road") { $0.roads.append(road) }
            state.activeRoadID = road.id
            state.select(.roadPoint(road: road.id, point: road.points[0].id))
            return
        }

        let point = RoadPoint(position: lifted, width: lastWidth(of: roadID, document: document))
        let insertIndex: Int
        if event.modifiers.contains(.option) {
            insertIndex = document.roadInsertionIndex(for: hit, roadID: roadID) ?? 0
        } else {
            insertIndex = document.road(withID: roadID)?.points.count ?? 0
        }
        state.edit("Add Road Point") { document in
            guard let index = document.roads.firstIndex(where: { $0.id == roadID }) else { return }
            document.roads[index].points.insert(point, at: min(insertIndex, document.roads[index].points.count))
        }
        state.select(.roadPoint(road: roadID, point: point.id))
        state.validate()
    }

    private func lastWidth(of roadID: UUID, document: MapDocument) -> Float {
        document.road(withID: roadID)?.points.last?.width ?? 9
    }

    // MARK: - Markers

    private func placeMarker(at hit: Vec3, state: EditorState) {
        // Face along a road if the marker lands on one.
        var heading = fly.yaw
        var width: Float = 12
        for geometry in (scene?.roadGeometries ?? [:]).values {
            if let road = geometry.nearest(to: hit), road.horizontalDistance < road.frame.width {
                heading = road.frame.forward.heading
                width = road.frame.width + 4
                break
            }
        }
        let item: SelectionItem
        switch state.markerTool {
        case .spawn:
            let spawn = SpawnPoint(name: "Spawn \(state.document.spawnPoints.count + 1)", position: hit, heading: heading)
            state.edit("Add Spawn Point") { $0.spawnPoints.append(spawn) }
            item = .spawn(spawn.id)
        case .checkpoint:
            let checkpoint = Checkpoint(position: hit, heading: heading, width: width)
            state.edit("Add Checkpoint") { $0.checkpoints.append(checkpoint) }
            item = .checkpoint(checkpoint.id)
        case .camera:
            let camera = CameraPoint(name: "Camera \(state.document.cameraPoints.count + 1)",
                                     position: hit + Vec3(0, 6, 0), target: hit)
            state.edit("Add Camera Point") { $0.cameraPoints.append(camera) }
            item = .camera(camera.id)
        case .trigger:
            let zone = TriggerZone(name: "Trigger \(state.document.triggerZones.count + 1)", position: hit, heading: heading)
            state.edit("Add Trigger Zone") { $0.triggerZones.append(zone) }
            item = .trigger(zone.id)
        }
        state.select(item)
        state.validate()
    }

    // MARK: - Keyboard

    private func key(_ event: BSKeyEvent) -> Bool {
        guard let state else { return false }
        modifiers = event.modifiers
        if let key = event.key {
            if event.isDown { keysDown.insert(key) } else { keysDown.remove(key) }
        }
        guard event.isDown else { return true }

        if drive != nil {
            if !event.isRepeat {
                switch event.key {
                case .escape: state.stopTestDrive()
                case .r: drive?.respawn()
                case .e: pendingShiftUp = true
                case .q: pendingShiftDown = true
                case .x:
                    state.manualTransmission.toggle()
                    state.statusMessage = state.manualTransmission ? "Transmission: Manual (Q/E)" : "Transmission: Automatic"
                case .m:
                    state.audioMix.isMuted.toggle()
                    state.statusMessage = state.audioMix.isMuted ? "Audio Muted" : "Audio Unmuted"
                case .`1`: applyVehiclePreset(.roadCar, state: state)
                case .`2`: applyVehiclePreset(.coastalGT, state: state)
                case .`3`: applyVehiclePreset(.rallyAWD, state: state)
                case .`4`: applyVehiclePreset(.driftSpec, state: state)
                default: break
                }
            }
            return true
        }

        // Command shortcuts belong to the menus.
        if event.modifiers.contains(.command) { return false }
        if isLooking { return true } // WASD/QE fly the camera

        switch event.key {
        case .w: state.gizmoMode = .move
        case .e: state.gizmoMode = .rotate
        case .r: state.gizmoMode = .scale
        case .f: state.focusSelection()
        case .escape:
            if case .none = interaction { state.select(nil) } else { state.cancelStroke(); interaction = .none }
        default:
            // Delete (0x33) and forward delete (0x75).
            if event.macKeyCode == 0x33 || event.macKeyCode == 0x75 {
                state.deleteSelection()
                return true
            }
            return false
        }
        return true
    }

    // MARK: - Test Drive

    private func applyVehiclePreset(_ preset: VehiclePreset, state: EditorState) {
        state.vehicleConfiguration = .preset(preset)
        state.statusMessage = "Vehicle: \(preset.rawValue)"
    }

    private func startDrive() {
        guard let state, let scene else { return }
        savedCamera = fly
        let document = state.session.document
        let roads = Array(scene.roadGeometries.values)
        loadModels(for: document)
        var pose = MapInstantiator.startPose(for: document, roads: roads)
        if state.spawnAtCamera, let ground = groundHit(at: viewSize * 0.5) {
            pose = (ground, fly.yaw)
        }
        let scale = state.carScale.map { Vec3($0, $0, $0) } ?? .one
        let rotation = Quat.heading(state.carYawDegrees.degreesToRadians)
        let model = assetModels[state.carAsset] ?? state.loadModelForAnimator(
            assetID: state.carAsset, targetLength: state.carScale == nil ? 4.4 : nil
        )
        let wheelRig = state.resolvedWheelRig(for: state.carAsset, model: model, yawDegrees: state.carYawDegrees)
        drive = TestDriveSession(document: document, roads: roads, start: pose,
                                 configuration: state.vehicleConfiguration, carAsset: state.carAsset,
                                 carScale: scale, carRotation: rotation, wheelRig: wheelRig)
        keysDown.removeAll()
        pendingShiftUp = false
        pendingShiftDown = false
        audioSystem.mixSettings = state.audioMix
        audioSystem.profileOverride = state.audioProfileOverride
        audioSystem.start()
        view.window?.makeFirstResponder(view)
    }

    private func stopDrive() {
        audioSystem.stop()
        drive = nil
        if let savedCamera { fly = savedCamera }
        keysDown.removeAll()
        pendingShiftUp = false
        pendingShiftDown = false
    }

    private func stepDrive(dt: Float) {
        guard let state, var drive else { return }
        var input = VehicleInput()
        if keysDown.contains(.w) || keysDown.contains(.upArrow) || selfTestThrottle { input.throttle = 1 }
        if keysDown.contains(.s) || keysDown.contains(.downArrow) { input.brake = 1 }
        if keysDown.contains(.a) || keysDown.contains(.leftArrow) { input.steering -= 1 }
        if keysDown.contains(.d) || keysDown.contains(.rightArrow) { input.steering += 1 }
        input.handbrake = keysDown.contains(.space)
        input.manualTransmission = state.manualTransmission
        input.shiftUp = pendingShiftUp
        input.shiftDown = pendingShiftDown
        pendingShiftUp = false
        pendingShiftDown = false

        let carScale = state.carScale.map { Vec3($0, $0, $0) } ?? .one
        let carRotation = Quat.heading(state.carYawDegrees.degreesToRadians)
        let wheelRig = state.wheelRigs[state.carAsset] ?? drive.wheelRig
        let events = drive.step(input: input, configuration: state.vehicleConfiguration,
                                carScale: carScale, carRotation: carRotation, wheelRig: wheelRig,
                                manualTransmission: state.manualTransmission, dt: dt)
        self.drive = drive

        audioSystem.mixSettings = state.audioMix
        audioSystem.profileOverride = state.audioProfileOverride
        let lookDir = (drive.chase.target - drive.chase.position)
        audioSystem.update(
            world: drive.world,
            events: events,
            listenerPosition: drive.chase.position,
            listenerForward: lookDir.lengthSquared > 1e-6 ? lookDir.normalized : .forward,
            deltaTime: dt
        )
    }

    // MARK: - Overlays

    private func drawOverlays(into debug: inout DebugDraw, camera: Camera, state: EditorState) {
        let document = state.session.document
        let selected = Set(state.session.selection)
        let white = SIMD4<Float>(1, 1, 1, 1)
        let highlight = SIMD4<Float>(1, 0.75, 0.2, 1)

        // Markers are always visible; they are what the editor is for.
        for spawn in document.spawnPoints {
            let isSelected = selected.contains(.spawn(spawn.id))
            let color = isSelected ? highlight : SIMD4<Float>(0.2, 0.85, 1, 1)
            let rotation = Quat.heading(spawn.heading)
            debug.box(center: spawn.position + Vec3(0, 0.75, 0), halfExtents: Vec3(0.95, 0.75, 2.15),
                      rotation: rotation, color: color)
            let tip = spawn.position + rotation.rotate(Vec3(0, 0.1, -3.4))
            let left = spawn.position + rotation.rotate(Vec3(-0.9, 0.1, -2.3))
            let right = spawn.position + rotation.rotate(Vec3(0.9, 0.1, -2.3))
            debug.triangle(left, right, tip, color: color)
            debug.triangle(right, left, tip, color: color)
        }
        for (index, checkpoint) in document.checkpoints.enumerated() {
            let isSelected = selected.contains(.checkpoint(checkpoint.id))
            let color = isSelected ? highlight : (index == 0 ? SIMD4<Float>(1, 1, 1, 1) : SIMD4<Float>(1, 0.9, 0.2, 1))
            let right = Quat.heading(checkpoint.heading).rotate(.right)
            let half = checkpoint.width * 0.5
            let a = checkpoint.position - right * half
            let b = checkpoint.position + right * half
            debug.line(a, a + Vec3(0, 5, 0), color: color)
            debug.line(b, b + Vec3(0, 5, 0), color: color)
            debug.line(a + Vec3(0, 5, 0), b + Vec3(0, 5, 0), color: color)
            debug.line(a + Vec3(0, 0.1, 0), b + Vec3(0, 0.1, 0), color: color)
        }
        for camera in document.cameraPoints {
            let color = selected.contains(.camera(camera.id)) ? highlight : SIMD4<Float>(0.75, 0.45, 1, 1)
            debug.box(AABB(center: camera.position, halfExtents: Vec3(0.6, 0.45, 0.6)), color: color)
            debug.line(camera.position, camera.target, color: color)
        }
        for zone in document.triggerZones {
            let color = selected.contains(.trigger(zone.id)) ? highlight : SIMD4<Float>(1, 0.5, 0.15, 1)
            debug.box(center: zone.position + Vec3(0, zone.size.y * 0.5, 0), halfExtents: zone.size * 0.5,
                      rotation: .heading(zone.heading), color: color)
        }

        // Racing lines, coloured from red (slow) to green (fast).
        if state.showRacingLines || state.mode == .markers {
            for line in document.racingLines {
                guard let road = document.road(withID: line.roadID) else { continue }
                let points = racingLinePoints(line, road: road)
                let isSelected = selected.contains(.racingLine(line.id))
                for index in points.indices {
                    let next = index + 1 < points.count ? index + 1 : (road.closed ? 0 : index)
                    guard next != index else { continue }
                    let t = saturate((points[index].targetSpeed - 10) / 45)
                    var color = SIMD4<Float>(1 - t, t, 0.15, 1)
                    if isSelected { color = SIMD4<Float>(color.x * 0.5 + 0.5, color.y * 0.5 + 0.5, 0.6, 1) }
                    debug.line(points[index].position + Vec3(0, 0.35, 0), points[next].position + Vec3(0, 0.35, 0),
                               color: color)
                }
            }
        }

        // Road points: always in Road mode, otherwise only for the selected road.
        for road in document.roads {
            let roadSelected = selected.contains(.road(road.id)) || road.points.contains { selected.contains(.roadPoint(road: road.id, point: $0.id)) }
            guard state.mode == .road || roadSelected else { continue }
            let active = road.id == state.activeRoadID
            for point in road.points {
                let isSelected = selected.contains(.roadPoint(road: road.id, point: point.id))
                let color = isSelected ? highlight : (active ? white : SIMD4<Float>(0.6, 0.6, 0.65, 1))
                debug.solidBox(center: point.position + Vec3(0, 0.6, 0), size: Vec3(1.2, 1.2, 1.2), color: color,
                               overlay: isSelected)
                debug.line(point.position, point.position + Vec3(0, 0.6, 0), color: color)
            }
            if roadSelected, let geometry = scene?.roadGeometries[road.id], geometry.isUsable {
                debug.polyline(geometry.spline.positions.map { $0 + Vec3(0, 0.3, 0) }, closed: road.closed,
                               color: SIMD4<Float>(1, 0.75, 0.2, 0.8))
            }
        }

        // Selected props.
        for item in state.session.selection {
            guard case .prop(let id) = item, let prop = document.props.first(where: { $0.id == id }) else { continue }
            let box = bounds(for: prop)
            let t = prop.transform
            let center = t.position + t.rotation.rotate(Vec3(box.center.x * t.scale.x, box.center.y * t.scale.y,
                                                             box.center.z * t.scale.z))
            let half = Vec3(box.halfExtents.x * t.scale.x, box.halfExtents.y * t.scale.y, box.halfExtents.z * t.scale.z)
            debug.box(center: center, halfExtents: half, rotation: t.rotation, color: highlight, overlay: true)
        }

        // Brush circle.
        if state.mode == .landscape || state.mode == .foliage, let hit = groundHit(at: cursor),
           let terrain = document.terrain {
            let radius = state.mode == .landscape ? state.brush.radius : state.foliageRadius
            var ring: [Vec3] = []
            for index in 0..<64 {
                let angle = Float(index) / 64 * 2 * .pi
                let x = hit.x + cos(angle) * radius
                let z = hit.z + sin(angle) * radius
                ring.append(Vec3(x, terrain.height(x: x, z: z) + 0.3, z))
            }
            let erase = state.mode == .foliage && (state.foliageErase || modifiers.contains(.shift))
            let color = erase ? SIMD4<Float>(1, 0.3, 0.3, 1) : SIMD4<Float>(1, 1, 1, 0.9)
            debug.polyline(ring, closed: true, color: color, overlay: true)
            if state.mode == .landscape {
                let inner = radius * (1 - saturate(state.brush.falloff))
                if inner > 0.5 {
                    debug.circle(center: hit + Vec3(0, 0.3, 0), normal: .up, radius: inner,
                                 color: SIMD4<Float>(1, 1, 1, 0.35), overlay: true)
                }
            }
        }

        // The gizmo on the main selection.
        if gizmoModeAvailable(state), let item = state.primarySelection, let transform = document.transform(of: item) {
            drawGizmo(into: &debug, transform: transform, mode: effectiveGizmoMode(state, item), state: state)
        }
    }

    private func drawGizmo(into debug: inout DebugDraw, transform: Transform, mode: GizmoMode, state: EditorState) {
        let center = transform.position
        let length = GizmoMath.handleLength(cameraPosition: fly.position, center: center, fieldOfView: fly.fieldOfView)
        var active: GizmoAxis?
        if case .gizmo(let drag, _) = interaction { active = drag.axis }

        for axis in GizmoAxis.allCases {
            let direction = GizmoMath.axisDirection(axis, rotation: transform.rotation,
                                                    local: state.gizmoLocal || mode == .scale)
            var color = axis.color
            if axis == active || (active == nil && axis == hoveredAxis) { color = SIMD4<Float>(1, 0.95, 0.3, 1) }
            switch mode {
            case .move:
                debug.arrow(from: center, to: center + direction * length, color: color, shaftRadius: length * 0.015,
                            headLength: length * 0.2, headRadius: length * 0.06)
            case .rotate:
                debug.circle(center: center, normal: direction, radius: length, color: color, segments: 64, overlay: true)
            case .scale:
                debug.line(center, center + direction * length, color: color, overlay: true)
                let u = GizmoMath.basis(direction)
                debug.solidBox(center: center + direction * length, size: Vec3(length * 0.09, length * 0.09, length * 0.09),
                               xAxis: u.0, yAxis: u.1, zAxis: direction, color: color, overlay: true)
            }
        }
    }

    private func bounds(for prop: PropObject) -> AABB {
        let variant = ProceduralAssets.isBuiltin(prop.assetID) ? ProceduralAssets.variant(forSeed: prop.seed) : 0
        let key = "\(prop.assetID)#\(variant)"
        if let cached = assetBounds[key] ?? assetBounds[prop.assetID] { return cached }
        let box = ProceduralAssets.mesh(for: prop.assetID, variant: variant)?.bounds
            ?? AABB(center: Vec3(0, 0.5, 0), halfExtents: Vec3(0.5, 0.5, 0.5))
        assetBounds[key] = box
        return box
    }

    private func racingLinePoints(_ line: RacingLine, road: RoadObject) -> [RacingLinePoint] {
        if let cached = racingLineCache[line.id], cached.line == line, cached.road == road { return cached.points }
        let points = RacingLineBuilder.build(road: RoadGeometry(road: road), line: line)
        racingLineCache[line.id] = (line, road, points)
        return points
    }

    /// The current view as pixels, overlays included (for the self-test).
    func snapshotPixels(width: Int, height: Int) -> [UInt8]? {
        guard let state, let renderer else { return nil }
        var camera = currentCamera()
        camera.aspect = Float(width) / Float(height)
        camera.update()
        var debug = DebugDraw()
        if drive == nil { drawOverlays(into: &debug, camera: camera, state: state) }
        renderer.dynamicObjects = drive.map {
            VehicleSystem.renderObjects(world: $0.world, previous: $0.previousSnapshots, alpha: $0.interpolationAlpha)
        } ?? []
        return renderer.renderToPixels(width: width, height: height, camera: camera, time: Float(time), debug: debug)
    }

    /// The racing line samples, for the Details panel.
    func racingLineSamples(_ line: RacingLine, road: RoadObject) -> [RacingLinePoint] {
        racingLinePoints(line, road: road)
    }
}

/// A car being driven around the map.
struct TestDriveSession {
    let world = World()
    let car: Entity
    let surface: MapSurface
    let barriers: [PhysicsBodyEntry]
    let barrierRoads: [RoadGeometry]
    let start: (position: Vec3, heading: Float)
    var chase = ChaseCamera()
    var accumulator: Float = 0
    var interpolationAlpha: Float = 1
    var previousSnapshots: [Entity: VehiclePoseSnapshot] = [:]
    var wheelRig: VehicleWheelRig?
    var telemetry = DriveTelemetry()

    init(document: MapDocument, roads: [RoadGeometry], start: (position: Vec3, heading: Float),
         configuration: VehicleConfiguration, carAsset: String,
         carScale: Vec3 = .one, carRotation: Quat = .identity, wheelRig: VehicleWheelRig? = nil) {
        surface = MapSurface(document: document, roads: roads)
        let roadMap = Dictionary(uniqueKeysWithValues: zip(document.roads.map(\.id), roads))
        barriers = PhysicsSystem.barrierEntries(for: document, roads: roadMap)
        barrierRoads = PhysicsSystem.barrierRoadGeometries(for: document, roads: roadMap)
        self.start = start
        self.wheelRig = wheelRig
        _ = MapInstantiator.instantiate(document, roads: roads, into: world, spawnPlayer: false)
        let vehicle = RaycastVehicle(configuration: configuration, position: start.position, heading: start.heading,
                                     surface: surface, dropHeight: 0.3)
        car = world.createEntity()
        world.set(TransformComponent(Transform(position: vehicle.state.position, rotation: vehicle.state.orientation)), for: car)
        world.set(VehicleComponent(vehicle: vehicle, assetID: carAsset, assetScale: carScale,
                                   assetRotation: carRotation, wheelRig: wheelRig),
                  for: car)
        world.set(MapInstantiator.vehicleCollider(for: configuration), for: car)
        world.set(PlayerControlledTag(), for: car)
        if let terrain = document.terrain {
            chase.update(carPosition: vehicle.state.position, carForward: vehicle.state.forward, velocity: .zero,
                         deltaTime: 0.016) { terrain.height(x: $0, z: $1) }
        } else {
            chase.update(carPosition: vehicle.state.position, carForward: vehicle.state.forward, velocity: .zero,
                         deltaTime: 0.016)
        }
    }

    func respawn() {
        guard var component = world.get(VehicleComponent.self, for: car) else { return }
        component.vehicle.reset(position: start.position, heading: start.heading, surface: surface)
        world.set(component, for: car)
    }

    @discardableResult
    mutating func step(input: VehicleInput, configuration: VehicleConfiguration,
                       carScale: Vec3 = .one, carRotation: Quat = .identity,
                       wheelRig: VehicleWheelRig? = nil,
                       manualTransmission: Bool = false, dt: Float) -> [PhysicsEvent] {
        guard var component = world.get(VehicleComponent.self, for: car) else { return [] }
        component.input = input
        component.assetScale = carScale
        component.assetRotation = carRotation
        if let wheelRig {
            self.wheelRig = wheelRig
            component.wheelRig = wheelRig
        }
        if component.vehicle.configuration != configuration { component.vehicle.configuration = configuration }
        // Fell off the world (into the sea, or off the edge): put the car back.
        if component.vehicle.state.position.y < -60 || !component.vehicle.state.isFinite {
            component.vehicle.reset(position: start.position, heading: start.heading, surface: surface)
            previousSnapshots.removeAll()
        }
        world.set(component, for: car)

        let step: Float = 1.0 / 60
        accumulator = min(accumulator + dt, step * 6)
        var collectedEvents: [PhysicsEvent] = []
        var firstSubstep = true
        while accumulator >= step {
            // Only apply edge-triggered shift requests on the first fixed tick of this frame.
            if !firstSubstep, var comp = world.get(VehicleComponent.self, for: car) {
                comp.input.shiftUp = false
                comp.input.shiftDown = false
                world.set(comp, for: car)
            }
            firstSubstep = false
            previousSnapshots = VehicleSystem.captureSnapshots(world: world)
            VehicleSystem.step(world: world, surface: surface, deltaTime: step)
            collectedEvents.append(contentsOf: PhysicsSystem.step(
                world: world, surface: surface, barriers: barriers, barrierRoads: barrierRoads, deltaTime: step
            ))
            accumulator -= step
        }
        interpolationAlpha = accumulator / step

        guard let state = world.get(VehicleComponent.self, for: car)?.vehicle.state else { return collectedEvents }
        let interp = VehicleSystem.interpolatedState(for: car, in: world, previous: previousSnapshots, alpha: interpolationAlpha)
        let terrain = surface.terrain
        chase.update(
            carPosition: interp?.centerPosition ?? state.position,
            carForward: interp?.forward ?? state.forward,
            velocity: interp?.velocity ?? state.velocity,
            deltaTime: dt
        ) { x, z in terrain?.height(x: x, z: z) ?? -.infinity }

        telemetry = DriveTelemetry(speedKPH: abs(state.forwardSpeed) * 3.6, rpm: state.rpm, gear: state.gear,
                                   manualTransmission: manualTransmission, wheels: state.wheels, grounded: state.isGrounded)
        return collectedEvents
    }
}
