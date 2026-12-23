import Foundation
import Testing
@testable import BeyondSky

private func loopRoad(radius: Float = 80, width: Float = 12) -> RoadObject {
    let points = (0..<12).map { index -> RoadPoint in
        let angle = Float(index) / 12 * 2 * .pi
        return RoadPoint(position: Vec3(cos(angle) * radius, 0, sin(angle) * radius), width: width)
    }
    return RoadObject(points: points, closed: true)
}

@Suite("Racing lines")
struct RacingLineTests {
    @Test func theLineStaysOnTheRoad() {
        let road = RoadGeometry(road: loopRoad())
        let points = RacingLineBuilder.build(road: road, line: RacingLine(roadID: UUID()))
        #expect(points.count > 50)
        for point in points {
            let hit = road.nearest(to: point.position)
            #expect(hit.map { abs($0.lateral) <= $0.frame.width * 0.5 } ?? false)
        }
    }

    @Test func theLineCutsToTheInsideOfALoop() {
        let road = RoadGeometry(road: loopRoad())
        let points = RacingLineBuilder.build(road: road, line: RacingLine(roadID: UUID()))
        // A circle's shortest line hugs the inside, so the average radius is smaller.
        let average = points.reduce(0) { $0 + $1.position.horizontal.length } / Float(points.count)
        #expect(average < 80 - 2)
    }

    @Test func widerCornersAreFaster() {
        let tight = RacingLineBuilder.build(road: RoadGeometry(road: loopRoad(radius: 40)),
                                            line: RacingLine(roadID: UUID()))
        let wide = RacingLineBuilder.build(road: RoadGeometry(road: loopRoad(radius: 160)),
                                           line: RacingLine(roadID: UUID()))
        let tightSpeed = tight.map(\.targetSpeed).reduce(0, +) / Float(tight.count)
        let wideSpeed = wide.map(\.targetSpeed).reduce(0, +) / Float(wide.count)
        #expect(wideSpeed > tightSpeed * 1.5)
    }

    @Test func straightRoadsAllowTopSpeed() {
        let road = RoadGeometry(road: RoadObject(points: [
            RoadPoint(position: Vec3(0, 0, 0)), RoadPoint(position: Vec3(0, 0, -400)),
        ]))
        let points = RacingLineBuilder.build(road: road, line: RacingLine(roadID: UUID()), maximumSpeed: 50)
        #expect(points.allSatisfy { $0.targetSpeed > 49 })
    }

    @Test func manualOffsetsAreClampedToTheRoad() {
        let road = RoadGeometry(road: loopRoad())
        let automatic = RacingLineBuilder.build(road: road, line: RacingLine(roadID: UUID()))
        let manual = RacingLine(roadID: UUID(), offsets: [Float](repeating: 50, count: automatic.count))
        let points = RacingLineBuilder.build(road: road, line: manual)
        let limit = 12 * 0.5 - RacingLineBuilder.edgeMargin
        #expect(points.allSatisfy { approxEqual($0.offset, limit, tolerance: 0.01) })
    }
}

@Suite("Markers and validation")
struct MarkerTests {
    @Test func theGridSitsOnTheRoadBehindTheStart() {
        let road = RoadGeometry(road: loopRoad())
        let grid = MarkerTools.spawnGrid(on: road, count: 5)
        #expect(grid.count == 5)
        for spawn in grid {
            let hit = road.nearest(to: spawn.position)
            #expect(hit?.isOnRoad == true)
        }
        // Each later slot is further back along the road.
        let distances = grid.compactMap { road.nearest(to: $0.position)?.distanceAlong }
        for index in 2..<distances.count {
            let back = road.spline.normalizedDistance(distances[index - 2] - distances[index])
            #expect(back > 4)
        }
        // Slots alternate sides.
        let laterals = grid.compactMap { road.nearest(to: $0.position)?.lateral }
        #expect(laterals[0] < 0 && laterals[1] > 0)
    }

    @Test func checkpointsAreEvenlySpaced() {
        let road = RoadGeometry(road: loopRoad())
        let checkpoints = MarkerTools.checkpoints(along: road, count: 8)
        #expect(checkpoints.count == 8)
        for index in 1..<8 {
            let gap = Vec3.distance(checkpoints[index].position, checkpoints[index - 1].position)
            #expect(approxEqual(gap, road.length / 8, tolerance: road.length / 8 * 0.1))
        }
    }

    private func readyMap() -> (MapDocument, [UUID: RoadGeometry]) {
        var document = MapDocument()
        document.terrain = TerrainField(size: 400, resolution: 41)
        let road = loopRoad()
        document.roads = [road]
        let geometry = RoadGeometry(road: road)
        document.spawnPoints = MarkerTools.spawnGrid(on: geometry, count: 2)
        document.checkpoints = MarkerTools.checkpoints(along: geometry, count: 6)
        document.racingLines = [RacingLine(roadID: road.id)]
        return (document, [road.id: geometry])
    }

    @Test func aReadyMapHasNoProblems() {
        let (document, roads) = readyMap()
        #expect(MapValidator.validate(document, roads: roads).isEmpty)
    }

    @Test func aMissingSpawnIsAnError() {
        var (document, roads) = readyMap()
        document.spawnPoints.removeAll()
        let issues = MapValidator.validate(document, roads: roads)
        #expect(issues.contains { $0.severity == .error && $0.message.contains("spawn") })
    }

    @Test func checkpointsOutOfOrderAreReported() {
        var (document, roads) = readyMap()
        document.checkpoints.swapAt(1, 3)
        let issues = MapValidator.validate(document, roads: roads)
        #expect(issues.contains { $0.message.contains("order") })
    }

    @Test func aCheckpointOffTheRoadIsReported() {
        var (document, roads) = readyMap()
        document.checkpoints[0].position = Vec3(0, 0, 0) // the middle of the loop
        #expect(MapValidator.validate(document, roads: roads).contains { $0.message.contains("not on a road") })
    }

    @Test func aRacingLineWithoutItsRoadIsAnError() {
        var (document, roads) = readyMap()
        document.racingLines = [RacingLine(roadID: UUID())]
        #expect(MapValidator.validate(document, roads: roads).contains { $0.severity == .error })
    }

    @Test func aSpawnOutsideTheTerrainIsAnError() {
        var (document, roads) = readyMap()
        document.spawnPoints[0].position = Vec3(900, 0, 0)
        #expect(MapValidator.validate(document, roads: roads).contains { $0.message.contains("outside") })
    }
}

@Suite("Scene systems")
struct SceneSystemTests {
    @Test func instantiatingAMapCreatesMarkersAndACar() throws {
        var document = MapDocument()
        let road = loopRoad()
        document.roads = [road]
        let geometry = RoadGeometry(road: road)
        document.spawnPoints = MarkerTools.spawnGrid(on: geometry, count: 3)
        document.checkpoints = MarkerTools.checkpoints(along: geometry, count: 4)

        let world = World()
        let car = try #require(MapInstantiator.instantiate(document, roads: [geometry], into: world, spawnPlayer: true))
        #expect(world.has(PlayerControlledTag.self, for: car))
        #expect(world.query(MarkerComponent.self).matchCount == 7)
        #expect(world.query(VehicleComponent.self).matchCount == 1)

        let start = try #require(world.get(VehicleComponent.self, for: car)).vehicle.state.position
        #expect(Vec3.distance(start.horizontal, document.spawnPoints[0].position.horizontal) < 0.01)
    }

    @Test func theVehicleSystemMovesCarsAndTheirTransforms() throws {
        let world = World()
        let car = world.createEntity()
        var component = VehicleComponent()
        component.input = VehicleInput(throttle: 1)
        world.set(component, for: car)
        world.set(TransformComponent(), for: car)

        for _ in 0..<120 {
            VehicleSystem.step(world: world, surface: FlatSurface(), deltaTime: 1.0 / 60)
        }
        let vehicle = try #require(world.get(VehicleComponent.self, for: car)).vehicle
        let transform = try #require(world.get(TransformComponent.self, for: car)).transform
        #expect(vehicle.state.forwardSpeed > 5)
        #expect(transform.position.z < -3)
        #expect(approxEqual(transform.position.y, 0, tolerance: 0.1)) // drawn on the ground
        #expect(VehicleSystem.renderObjects(world: world).count == 1)
    }

    @Test func anAIDriverLapsALoop() {
        let road = RoadGeometry(road: loopRoad(radius: 70, width: 12))
        let points = RacingLineBuilder.build(road: road, line: RacingLine(roadID: UUID()))
        let surface = MapSurface(terrain: nil, roads: [road])
        let start = road.frame(atDistance: 0)
        var car = RaycastVehicle(configuration: VehicleConfiguration(), position: start.position,
                                 heading: start.forward.heading, surface: surface)
        var driver = RacingLineFollower(points: points, closed: true)

        var travelled: Float = 0
        var previous = car.state.position
        var worstOffset: Float = 0
        for _ in 0..<(60 * 60) {
            car.step(input: driver.drive(car.state), surface: surface, deltaTime: 1.0 / 60)
            travelled += Vec3.distance(previous.horizontal, car.state.position.horizontal)
            previous = car.state.position
            if let hit = road.nearest(to: car.state.position) {
                worstOffset = max(worstOffset, abs(hit.lateral) - hit.frame.width * 0.5)
            }
            if travelled > road.length * 1.05 { break }
        }
        #expect(travelled > road.length, "completes a lap within a minute")
        #expect(worstOffset < 2, "stays close to the road")
    }

    @Test func theChaseCameraEndsUpBehindAndAbove() {
        var camera = ChaseCamera()
        for _ in 0..<120 {
            camera.update(carPosition: .zero, carForward: .forward, velocity: Vec3(0, 0, -10), deltaTime: 1.0 / 60)
        }
        #expect(camera.position.z > 5) // behind a car facing -Z
        #expect(camera.position.y > 1)
        let camera_ = camera
        #expect(camera_.target.z < 1)
    }

    @Test func vehicleVisualScaleAndRotationApplyToRenderObjects() {
        let world = World()
        let document = MapDocument.sample()
        let roads = document.roads.map { RoadGeometry(road: $0) }
        let car = MapInstantiator.instantiate(
            document,
            roads: roads,
            into: world,
            spawnPlayer: true,
            carAsset: "model:Models/CustomCar.usdz",
            carScale: Vec3(0.02, 0.02, 0.02),
            carRotation: .heading(.pi)
        )
        #expect(car != nil)
        let objects = VehicleSystem.renderObjects(world: world)
        #expect(objects.count == 1)
        let rendered = objects[0]
        #expect(rendered.assetID == "model:Models/CustomCar.usdz")
        let xAxisLength = Vec3(rendered.transform.columns.0.x, rendered.transform.columns.0.y, rendered.transform.columns.0.z).length
        #expect(approxEqual(xAxisLength, 0.02, tolerance: 1e-4))
    }

    @Test func wheelRigAutoDetectsBuiltinCarAndSpinsWheels() {
        let carModel = ProceduralAssets.importedCarModel()
        let rig = VehicleWheelRig.autoDetect(model: carModel, assetRotation: .identity)
        #expect(!rig.isEmpty)
        #expect(rig.frontLeft.submeshIndices == [1])
        #expect(rig.frontRight.submeshIndices == [2])
        #expect(rig.rearLeft.submeshIndices == [3])
        #expect(rig.rearRight.submeshIndices == [4])

        var wheels = Array(repeating: WheelState(), count: 4)
        for i in 0..<4 { wheels[i].spin = 1.25 }
        wheels[0].steerAngle = 0.35
        wheels[1].steerAngle = 0.32

        let transforms = rig.submeshTransforms(wheels: wheels, assetRotation: .identity, assetScale: .one)
        #expect(transforms[0] == nil) // body does not rotate
        #expect(transforms[1] != nil && transforms[1] != .identity)
        #expect(transforms[2] != nil && transforms[2] != .identity)
        #expect(transforms[3] != nil && transforms[3] != .identity)
        #expect(transforms[4] != nil && transforms[4] != .identity)
    }

    @Test func wheelRigRespects180DegreeCarYawOnAutoDetect() {
        func makePart(name: String, center: Vec3) -> ImportedSubmesh {
            var builder = MeshBuilder()
            builder.addBox(center: center, size: Vec3(0.3, 0.6, 0.6), color: SIMD4<Float>(0.1, 0.1, 0.1, 1))
            return ImportedSubmesh(name: name, nodePath: name, mesh: builder.mesh,
                                   material: ImportedMaterial(name: "TIRE", baseColor: SIMD4<Float>(1, 1, 1, 1),
                                                              roughness: 0.8, metallic: 0))
        }
        // Raw model faces +Z (front hubs at z = +1.4, right side at x = -0.9 before 180 deg yaw).
        let parts = [
            makePart(name: "tire_a", center: Vec3(0.9, 0.35, 1.4)),
            makePart(name: "tire_b", center: Vec3(-0.9, 0.35, 1.4)),
            makePart(name: "tire_c", center: Vec3(0.9, 0.35, -1.4)),
            makePart(name: "tire_d", center: Vec3(-0.9, 0.35, -1.4)),
        ]
        var combined = MeshData()
        for p in parts { combined.append(p.mesh) }
        let model = ImportedModel(mesh: combined, submeshes: parts, partNames: parts.map(\.name),
                                  materials: parts.map(\.material), bounds: combined.bounds)

        let rig = VehicleWheelRig.autoDetect(model: model, assetRotation: .heading(.pi))
        #expect(rig.frontLeft.submeshIndices == [0])  // (+0.9, +1.4) rotated pi -> (-0.9, -1.4) = FL
        #expect(rig.frontRight.submeshIndices == [1]) // (-0.9, +1.4) rotated pi -> (+0.9, -1.4) = FR
        #expect(rig.rearLeft.submeshIndices == [2])   // (+0.9, -1.4) rotated pi -> (-0.9, +1.4) = RL
        #expect(rig.rearRight.submeshIndices == [3])  // (-0.9, -1.4) rotated pi -> (+0.9, +1.4) = RR
    }

    @Test func vehiclePoseInterpolationBlendsSmoothlyAndProducesSpinningWheels() {
        let world = World()
        let document = MapDocument.sample()
        let roads = document.roads.map { RoadGeometry(road: $0) }
        guard let car = MapInstantiator.instantiate(document, roads: roads, into: world, spawnPlayer: true) else {
            Issue.record("Failed to instantiate car")
            return
        }
        let surface = MapSurface(document: document, roads: roads)
        if var comp = world.get(VehicleComponent.self, for: car) {
            comp.input = VehicleInput(throttle: 1, brake: 0, steering: 0.4, handbrake: false)
            comp.vehicle.setVelocity(comp.vehicle.state.forward * 14)
            world.set(comp, for: car)
        }
        let before = VehicleSystem.captureSnapshots(world: world)
        VehicleSystem.step(world: world, surface: surface, deltaTime: 1.0 / 60)

        let startPos = before[car]!.centerPosition
        let endPos = world.get(VehicleComponent.self, for: car)!.vehicle.state.position
        let midState = VehicleSystem.interpolatedState(for: car, in: world, previous: before, alpha: 0.5)
        #expect(midState != nil)
        let expectedMid = Vec3.lerp(startPos, endPos, 0.5)
        #expect(Vec3.distance(midState!.centerPosition, expectedMid) < 1e-4)

        let rendered = VehicleSystem.renderObjects(world: world, previous: before, alpha: 0.5)
        #expect(rendered.count == 1)
        #expect(!rendered[0].submeshTransforms.isEmpty)
    }

    @Test func animationKeyframesAndGraphsEvaluateAndBakeCleanly() throws {
        // Keyframes: linear + easeInOut + bezier
        var keyTrack = AnimationTrack(
            target: .wholeMesh,
            property: .rotationY,
            mode: .keyframes,
            keyframes: [
                AnimationKeyframe(time: 0, value: 0, interpolation: .linear),
                AnimationKeyframe(time: 2, value: 180, interpolation: .linear),
            ]
        )
        #expect(approxEqual(keyTrack.evaluate(at: 1.0), 90, tolerance: 1e-3))
        keyTrack.setKeyframe(at: 1.0, value: 45, interpolation: .step)
        #expect(approxEqual(keyTrack.evaluate(at: 1.5), 45, tolerance: 1e-3))

        // Graph: sine wave + math formula + curve points + bake
        let sineGraph = AnimationGraphSpec(kind: .sine, amplitude: 30, frequency: 1, phase: 0, offset: 5)
        #expect(approxEqual(sineGraph.evaluate(at: 0.25), 35, tolerance: 1e-3))

        let formulaGraph = AnimationGraphSpec(kind: .formula, formula: "sin(t * 2 * pi) * 20 + t * 10")
        #expect(approxEqual(formulaGraph.evaluate(at: 0.25), 22.5, tolerance: 1e-3))

        let linearGraph = AnimationGraphSpec(kind: .linear, offset: 0, slope: 360)
        let baked = linearGraph.bakeToKeyframes(sampleCount: 5, duration: 2.0)
        #expect(baked.count == 5)
        #expect(approxEqual(baked.last!.value, 720, tolerance: 1e-3))

        // Clip evaluation and JSON persistence round-trip
        let rig = VehicleWheelRig.autoDetect(model: ProceduralAssets.importedCarModel(), assetRotation: .identity)
        let clip = MeshAnimationClip(
            name: "SpinTest",
            assetID: ProceduralAssets.car,
            duration: 2.0,
            isLooping: true,
            tracks: [
                AnimationTrack(target: .wholeMesh, property: .positionY, mode: .graph,
                               graph: AnimationGraphSpec(kind: .linear, offset: 0, slope: 1.0)),
                AnimationTrack(target: .submeshGroup(name: "Wheel FL", indices: [1], pivot: Vec3(-0.95, 0.36, -1.35)),
                               property: .rotationX, mode: .keyframes,
                               keyframes: [AnimationKeyframe(time: 0, value: 0), AnimationKeyframe(time: 1, value: 90, interpolation: .linear)]),
            ],
            wheelRig: rig
        )
        let pose = clip.evaluate(at: 0.5, model: ProceduralAssets.importedCarModel())
        #expect(pose.rootDelta != .identity)
        #expect(pose.submeshTransforms[1] != nil)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).bsanim.json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(MeshAnimationStore.save(clip, to: url).value != nil)
        let loaded = try #require(MeshAnimationStore.load(from: url).value)
        #expect(loaded == clip)
    }
}

@Suite("Model import")
struct ModelImportTests {
    private var fixture: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/box.usda")
    }

    @Test func aUSDFileImportsAsAValidMesh() throws {
        let model = try #require(ModelImporter.load(fixture).value)
        #expect(model.mesh.isValid)
        #expect(model.mesh.triangleCount >= 12)
        #expect(model.materials.count >= 1)
        #expect(approxEqual(model.bounds.min.y, 0, tolerance: 1e-3)) // sits on the ground
        #expect(approxEqual(model.bounds.center.x, 0, tolerance: 0.2))
        #expect(model.partNames.contains("Wheel_FL"))
    }

    @Test func modelsCanBeScaledToALength() throws {
        let model = try #require(ModelImporter.load(fixture, targetLength: 8).value)
        #expect(approxEqual(max(model.bounds.size.x, model.bounds.size.y, model.bounds.size.z), 8, tolerance: 0.01))
    }

    @Test func missingAndUnsupportedFilesAreReported() {
        #expect(ModelImporter.load(URL(fileURLWithPath: "/nope/car.usdz")).error?.kind == .notFound)
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("model-\(UUID().uuidString).fbx")
        FileManager.default.createFile(atPath: text.path, contents: Data("x".utf8))
        defer { try? FileManager.default.removeItem(at: text) }
        #expect(ModelImporter.load(text).error?.kind == .unsupported)
    }
}
