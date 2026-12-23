import BeyondSky
import Foundation
import Testing

/// A fresh empty folder that is removed again when the test ends.
final class TempFolder {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("bs-editor-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

private func documentWithStuff() -> MapDocument {
    var document = MapDocument(name: "Test")
    document.terrain = TerrainField(size: 200, resolution: 41)
    document.props = [PropObject(assetID: ProceduralAssets.rock, transform: Transform(position: Vec3(10, 0, 10)))]
    document.roads = [RoadObject(points: [RoadPoint(position: Vec3(-50, 0, 0)), RoadPoint(position: Vec3(50, 0, 0))])]
    document.spawnPoints = [SpawnPoint(position: Vec3(0, 0, 5))]
    return document
}

// MARK: - Project files

@Suite("Project files")
struct ProjectFileTests {
    @Test func projectFileRoundTrips() throws {
        let folder = TempFolder()
        let file = ProjectFile(name: "Racer", bundleIdentifier: "com.me.racer", engineVersion: "0.2.0")
        #expect(file.save(toProjectFolder: folder.url).isSuccess)
        #expect(ProjectFile.load(fromProjectFolder: folder.url).value == file)
    }

    @Test func aFolderWithoutAProjectFileIsNotAProject() {
        let folder = TempFolder()
        #expect(EditorProject.open(folder.url).error?.kind == .notFound)
    }

    @Test func theFixtureProjectOpens() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/SampleProject")
        let project = try #require(EditorProject.open(fixture).value)
        #expect(project.file.name == "Sample Project")
        #expect(project.defaultMapURL.lastPathComponent == "Main.bsmap")
        // Opening via the project JSON file or .xcodeproj resolves to the same project folder.
        let viaJSON = try #require(EditorProject.open(fixture.appendingPathComponent(ProjectFile.fileName)).value)
        #expect(viaJSON == project)
    }

    @Test func modelAssetIDsAreRelativeToContent() {
        let project = EditorProject(folder: URL(fileURLWithPath: "/tmp/Game"),
                                    file: ProjectFile(name: "Game", bundleIdentifier: "a.b", engineVersion: "1"))
        let model = URL(fileURLWithPath: "/tmp/Game/Content/Models/Cars/red.usdz")
        let id = project.assetID(forModel: model)
        #expect(id == "model:Models/Cars/red.usdz")
        #expect(project.modelURL(forAssetID: id)?.standardizedFileURL == model.standardizedFileURL)
        #expect(project.modelURL(forAssetID: "builtin:rock") == nil)
    }

    @Test func recentProjectsKeepTheNewestFirstWithoutRepeats() {
        var recent = RecentProjects()
        recent.add(URL(fileURLWithPath: "/a"))
        recent.add(URL(fileURLWithPath: "/b"))
        recent.add(URL(fileURLWithPath: "/a"))
        #expect(recent.paths == ["/a", "/b"])

        for index in 0..<20 { recent.add(URL(fileURLWithPath: "/p\(index)")) }
        #expect(recent.paths.count == RecentProjects.limit)
        #expect(recent.paths.first == "/p19")

        recent.prune { $0 != "/p19" }
        #expect(!recent.paths.contains("/p19"))
    }

    @Test func recentProjectsAreStoredInUserDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "bs-test-\(UUID().uuidString)"))
        var recent = RecentProjects()
        recent.add(URL(fileURLWithPath: "/x"))
        recent.save(to: defaults)
        #expect(RecentProjects.load(from: defaults) == recent)
    }
}

// MARK: - Undo and unsaved changes

@Suite("Undo and redo")
struct UndoTests {
    @Test func undoAndRedoRestoreTheMapExactly() {
        let session = EditorSession(document: documentWithStuff())
        let original = session.document

        session.edit("Move") { $0.props[0].transform.position.x = 99 }
        let moved = session.document
        #expect(session.canUndo)

        session.undo()
        #expect(session.document == original)
        session.redo()
        #expect(session.document == moved)
    }

    @Test func undoReportsWhatChanged() {
        let session = EditorSession(document: documentWithStuff())
        session.edit("Sun") { $0.environment.sunElevationDegrees = 60 }
        #expect(session.undo() == .environment)
        session.edit("Rock") { $0.props.removeAll() }
        #expect(session.undo() == .props)
    }

    @Test func aNewEditClearsRedo() {
        let session = EditorSession(document: documentWithStuff())
        session.edit("A") { $0.name = "A" }
        session.undo()
        #expect(session.canRedo)
        session.edit("B") { $0.name = "B" }
        #expect(!session.canRedo)
    }

    @Test func editsThatChangeNothingAreNotRecorded() {
        let session = EditorSession(document: documentWithStuff())
        session.edit("Nothing") { _ in }
        #expect(!session.canUndo)
        #expect(!session.isDirty)
    }

    @Test func quickEditsWithTheSameKeyMergeIntoOneStep() {
        let session = EditorSession(document: documentWithStuff())
        var clock = Date(timeIntervalSince1970: 1000)
        session.now = { clock }
        let original = session.document

        for value in 1...5 {
            clock += 0.2
            session.edit("Width", mergeKey: "width") { $0.roads[0].points[0].width = Float(value) }
        }
        session.undo()
        #expect(session.document == original)
        #expect(!session.canUndo)
    }

    @Test func slowEditsDoNotMerge() {
        let session = EditorSession(document: documentWithStuff())
        var clock = Date(timeIntervalSince1970: 1000)
        session.now = { clock }
        session.edit("Width", mergeKey: "width") { $0.roads[0].points[0].width = 5 }
        clock += 5
        session.edit("Width", mergeKey: "width") { $0.roads[0].points[0].width = 6 }
        session.undo()
        #expect(session.document.roads[0].points[0].width == 5)
    }

    @Test func aStrokeIsOneStep() {
        let session = EditorSession(document: documentWithStuff())
        let original = session.document
        session.beginStroke("Sculpt")
        for _ in 0..<30 {
            session.strokeEdit { document in
                document.terrain?.apply(TerrainBrush(kind: .raise, radius: 20), atX: 0, z: 0, deltaTime: 0.05)
            }
        }
        #expect(!session.canUndo) // nothing recorded until the stroke ends
        session.endStroke()
        #expect(session.document != original)
        session.undo()
        #expect(session.document == original)
        #expect(!session.canUndo)
    }

    @Test func cancellingAStrokeRestoresTheMap() {
        let session = EditorSession(document: documentWithStuff())
        let original = session.document
        session.beginStroke("Drag")
        session.strokeEdit { $0.move(.prop($0.props[0].id), by: Vec3(5, 0, 0)) }
        session.cancelStroke()
        #expect(session.document == original)
        #expect(!session.canUndo)
    }

    @Test func unsavedChangesAreTracked() {
        let session = EditorSession(document: documentWithStuff())
        #expect(!session.isDirty)
        session.edit("A") { $0.name = "A" }
        #expect(session.isDirty)
        session.markSaved()
        #expect(!session.isDirty)
        session.edit("B") { $0.name = "B" }
        #expect(session.isDirty)
        session.undo()
        #expect(!session.isDirty) // back to the saved state
        session.undo()
        #expect(session.isDirty)
        session.redo()
        #expect(!session.isDirty)
    }

    @Test func losingTheSavedStateKeepsTheMapDirty() {
        let session = EditorSession(document: documentWithStuff())
        session.edit("A") { $0.name = "A" }
        session.markSaved()
        session.undo()
        session.edit("C") { $0.name = "C" } // the saved "A" can no longer be reached
        session.undo()
        #expect(session.isDirty)
    }

    @Test func historyIsLimited() {
        let session = EditorSession(document: documentWithStuff())
        for index in 0..<(EditorSession.historyLimit + 20) {
            session.edit("Step") { $0.name = "\(index)" }
        }
        var count = 0
        while session.canUndo { session.undo(); count += 1 }
        #expect(count == EditorSession.historyLimit)
    }

    @Test func undoDropsSelectionOfThingsThatNoLongerExist() {
        let session = EditorSession(document: documentWithStuff())
        var created: [SelectionItem] = []
        session.edit("Duplicate") { created = $0.duplicate([.prop($0.props[0].id)]) }
        session.selection = created
        session.undo()
        #expect(session.selection.isEmpty)
    }
}

// MARK: - Editing objects

@Suite("Editing objects")
struct MapEditingTests {
    @Test func duplicatesGetNewIDs() {
        var document = documentWithStuff()
        let prop = document.props[0]
        let road = document.roads[0]
        let created = document.duplicate([.prop(prop.id), .road(road.id), .spawn(document.spawnPoints[0].id)])
        #expect(created.count == 3)
        #expect(document.props.count == 2)
        #expect(document.props[1].id != prop.id)
        #expect(document.roads[1].id != road.id)
        #expect(Set(document.roads[1].points.map(\.id)).isDisjoint(with: road.points.map(\.id)))
        #expect(Vec3.distance(document.props[1].transform.position, prop.transform.position) > 1)
    }

    @Test func deletingARoadRemovesItsRacingLines() {
        var document = documentWithStuff()
        let road = document.roads[0]
        document.racingLines = [RacingLine(roadID: road.id)]
        document.delete([.road(road.id)])
        #expect(document.roads.isEmpty)
        #expect(document.racingLines.isEmpty)
    }

    @Test func movingARoadMovesAllItsPoints() {
        var document = documentWithStuff()
        let road = document.roads[0]
        document.move(.road(road.id), by: Vec3(0, 3, 0))
        #expect(document.roads[0].points.allSatisfy { $0.position.y == 3 })
    }

    @Test func gizmoTransformsApplyToMarkers() {
        var document = documentWithStuff()
        let spawn = document.spawnPoints[0]
        document.setTransform(.spawn(spawn.id), Transform(position: Vec3(1, 2, 3), rotation: .heading(1.2)))
        #expect(document.spawnPoints[0].position == Vec3(1, 2, 3))
        #expect(approxEqual(document.spawnPoints[0].heading, 1.2, tolerance: 1e-4))
    }

    @Test func clickingBetweenTwoPointsInsertsBetweenThem() {
        var document = MapDocument()
        let road = RoadObject(points: [
            RoadPoint(position: Vec3(0, 0, 0)), RoadPoint(position: Vec3(50, 0, 0)), RoadPoint(position: Vec3(100, 0, 0)),
        ])
        document.roads = [road]
        #expect(document.roadInsertionIndex(for: Vec3(25, 0, 3), roadID: road.id) == 1)
        #expect(document.roadInsertionIndex(for: Vec3(75, 0, -3), roadID: road.id) == 2)
        // Past the ends of an open road the road is extended.
        #expect(document.roadInsertionIndex(for: Vec3(-30, 0, 0), roadID: road.id) == 0)
        #expect(document.roadInsertionIndex(for: Vec3(140, 0, 0), roadID: road.id) == 3)
    }

    @Test func deletingPointsOpensAClosedRoadThatGetsTooShort() {
        var document = MapDocument()
        let points = (0..<3).map { RoadPoint(position: Vec3(Float($0) * 10, 0, Float($0 % 2) * 10)) }
        document.roads = [RoadObject(points: points, closed: true)]
        document.delete([.roadPoint(road: document.roads[0].id, point: points[0].id)])
        #expect(!document.roads[0].closed)
    }
}

// MARK: - Viewport maths

@Suite("Viewport maths")
struct ViewportMathTests {
    @Test func theFlyCameraMovesWhereItLooks() {
        var camera = FlyCamera(position: .zero, yaw: 0, pitch: 0)
        camera.speed = 10
        camera.fly(move: SIMD3<Float>(0, 0, 1), deltaTime: 1)
        #expect(Vec3.distance(camera.position, Vec3(0, 0, -10)) < 1e-4)
        camera.fly(move: SIMD3<Float>(1, 0, 0), deltaTime: 1)
        #expect(Vec3.distance(camera.position, Vec3(10, 0, -10)) < 1e-4)
        camera.fly(move: SIMD3<Float>(0, 1, 0), deltaTime: 0.5)
        #expect(approxEqual(camera.position.y, 5, tolerance: 1e-4))
    }

    @Test func diagonalMovementIsNotFaster() {
        var camera = FlyCamera(position: .zero, yaw: 0, pitch: 0)
        camera.speed = 10
        camera.fly(move: SIMD3<Float>(1, 0, 1), deltaTime: 1)
        #expect(approxEqual(camera.position.length, 10, tolerance: 1e-3))
    }

    @Test func lookingIsClampedSoTheCameraNeverFlips() {
        var camera = FlyCamera()
        camera.look(delta: SIMD2<Float>(0, -100_000))
        #expect(camera.pitch <= FlyCamera.pitchLimit)
        camera.look(delta: SIMD2<Float>(0, 100_000))
        #expect(camera.pitch >= -FlyCamera.pitchLimit)
    }

    @Test func scrollingChangesSpeedWithinLimits() {
        var camera = FlyCamera()
        let start = camera.speed
        camera.adjustSpeed(scroll: 3)
        #expect(camera.speed > start)
        camera.adjustSpeed(scroll: -1000)
        #expect(camera.speed == FlyCamera.speedRange.lowerBound)
    }

    @Test func focusingPutsThePointInFront() {
        var camera = FlyCamera()
        camera.focus(on: Vec3(100, 0, 50), radius: 5)
        let toPoint = (Vec3(100, 0, 50) - camera.position).normalized
        #expect(Vec3.dot(toPoint, camera.forward) > 0.999)
    }

    @Test func theCentreRayLooksStraightAhead() throws {
        let camera = FlyCamera(position: Vec3(0, 10, 0), yaw: 0.7, pitch: -0.2).camera(aspect: 1.6)
        let ray = try #require(ViewportRay.make(camera: camera, point: SIMD2<Float>(800, 500), size: SIMD2<Float>(1600, 1000)))
        let expected = FlyCamera(position: Vec3(0, 10, 0), yaw: 0.7, pitch: -0.2).forward
        #expect(Vec3.dot(ray.direction, expected) > 0.9999)
        #expect(Vec3.distance(ray.origin, Vec3(0, 10, 0)) < 0.5)
    }

    @Test func projectingAndCastingAgree() throws {
        let camera = FlyCamera(position: Vec3(5, 20, 40), yaw: 0.2, pitch: -0.4).camera(aspect: 1.5)
        let size = SIMD2<Float>(1200, 800)
        let point = Vec3(3, 2, -10)
        let screen = try #require(ViewportRay.project(camera: camera, point: point, size: size))
        let ray = try #require(ViewportRay.make(camera: camera, point: screen, size: size))
        let toPoint = (point - ray.origin).normalized
        #expect(Vec3.dot(toPoint, ray.direction) > 0.99999)
    }

    @Test func raysHitTheTerrain() throws {
        var terrain = TerrainField(size: 200, resolution: 41, baseHeight: 5)
        terrain.heights[terrain.index(x: 20, z: 20)] = 15
        let down = Ray(origin: Vec3(3, 100, -7), direction: Vec3(0, -1, 0))
        let hit = try #require(terrain.raycast(down))
        #expect(approxEqual(hit.y, terrain.height(x: 3, z: -7), tolerance: 0.01))
        #expect(approxEqual(hit.x, 3, tolerance: 0.01))

        let slanted = Ray(origin: Vec3(-90, 40, 0), direction: Vec3(1, -0.4, 0))
        let slantedHit = try #require(terrain.raycast(slanted))
        #expect(abs(slantedHit.y - terrain.height(x: slantedHit.x, z: slantedHit.z)) < 0.05)

        #expect(terrain.raycast(Ray(origin: Vec3(0, 50, 0), direction: Vec3(0, 1, 0))) == nil)
    }

    @Test func dragPointsAlongAnAxis() throws {
        let start = Transform(position: Vec3(0, 0, 0))
        let camera = FlyCamera(position: Vec3(0, 5, 20), yaw: 0, pitch: -0.25).camera(aspect: 1)
        let size = SIMD2<Float>(1000, 1000)
        let grab = try #require(ViewportRay.project(camera: camera, point: Vec3(0.5, 0, 0), size: size))
        let release = try #require(ViewportRay.project(camera: camera, point: Vec3(4.5, 0, 0), size: size))

        let grabRay = try #require(ViewportRay.make(camera: camera, point: grab, size: size))
        let releaseRay = try #require(ViewportRay.make(camera: camera, point: release, size: size))
        let drag = try #require(GizmoDrag(mode: .move, axis: .x, ray: grabRay, start: start, local: false))
        let result = drag.update(ray: releaseRay)
        #expect(approxEqual(result.position.x, 4, tolerance: 0.01))
        #expect(approxEqual(result.position.y, 0, tolerance: 1e-4))
        #expect(approxEqual(result.position.z, 0, tolerance: 1e-4))

        let snapped = drag.update(ray: releaseRay, snapMove: 2.5)
        #expect(approxEqual(snapped.position.x, 5, tolerance: 1e-4))
    }

    @Test func rotationDragsTurnAboutTheAxis() throws {
        let start = Transform(position: .zero)
        let above = Ray(origin: Vec3(5, 50, 0), direction: Vec3(0, -1, 0)) // hits the plane at (5, 0, 0)
        let drag = try #require(GizmoDrag(mode: .rotate, axis: .y, ray: above, start: start, local: false))
        let quarter = Ray(origin: Vec3(0, 50, -5), direction: Vec3(0, -1, 0)) // 90 degrees round
        let result = drag.update(ray: quarter)
        #expect(approxEqual(abs(result.forward.heading - start.forward.heading), .pi / 2, tolerance: 0.01))
    }

    @Test func scaleDragsGrowAlongTheAxis() throws {
        let start = Transform(position: .zero)
        let grab = Ray(origin: Vec3(1, 30, 1), direction: Vec3(0, -1, -0.01))
        let drag = try #require(GizmoDrag(mode: .scale, axis: .x, ray: grab, start: start, local: false))
        let result = drag.update(ray: Ray(origin: Vec3(2, 30, 1), direction: Vec3(0, -1, -0.01)))
        #expect(result.scale.x > 1.5)
        #expect(result.scale.y == 1 && result.scale.z == 1)
    }

    @Test func handlesArePickedByTheirAxis() {
        let ray = Ray(origin: Vec3(1.5, 0, 10), direction: Vec3(0, 0, -1)) // crosses the X handle
        #expect(GizmoMath.pickAxis(ray: ray, center: .zero, rotation: .identity, local: false, length: 2,
                                   mode: .move) == .x)
        let miss = Ray(origin: Vec3(10, 10, 10), direction: Vec3(0, 0, -1))
        #expect(GizmoMath.pickAxis(ray: miss, center: .zero, rotation: .identity, local: false, length: 2,
                                   mode: .move) == nil)
    }
}

// MARK: - Picking

@Suite("Picking")
struct PickingTests {
    @Test func clickingAPropSelectsIt() {
        let document = documentWithStuff()
        let prop = document.props[0]
        let ray = Ray(origin: prop.transform.position + Vec3(0, 1, 30), direction: Vec3(0, 0, -1))
        #expect(Picking.pick(ray: ray, document: document, roads: [:]) == .prop(prop.id))
    }

    @Test func roadPointsWinOverThingsBehindThem() {
        var document = documentWithStuff()
        let point = document.roads[0].points[0]
        document.props.append(PropObject(assetID: ProceduralAssets.rock,
                                         transform: Transform(position: point.position + Vec3(0, -0.5, -3))))
        let ray = Ray(origin: point.position + Vec3(0, 0, 30), direction: Vec3(0, 0, -1))
        #expect(Picking.pick(ray: ray, document: document, roads: [:]) == .roadPoint(road: document.roads[0].id, point: point.id))
    }

    @Test func clickingTheTarmacSelectsTheRoad() {
        let document = documentWithStuff()
        let road = document.roads[0]
        let geometry = RoadGeometry(road: road)
        let ray = Ray(origin: Vec3(20, 30, 1), direction: Vec3(0, -1, 0))
        #expect(Picking.pick(ray: ray, document: document, roads: [road.id: geometry]) == .road(road.id))
    }

    @Test func clickingNothingSelectsNothing() {
        let ray = Ray(origin: Vec3(0, 100, 0), direction: Vec3(0, 1, 0))
        #expect(Picking.pick(ray: ray, document: documentWithStuff(), roads: [:]) == nil)
    }
}

// MARK: - New projects

/// A fake SDK, so project creation can be tested without building the engine.
private func makeFakeSDK(in folder: URL) throws -> SDKLocation {
    let fileManager = FileManager.default
    let sdk = SDKLocation(root: folder.appendingPathComponent("SDK"))
    let framework = sdk.xcframeworkURL.appendingPathComponent("macos-arm64_x86_64/BeyondSky.framework")
    try fileManager.createDirectory(at: framework, withIntermediateDirectories: true)
    try Data([0x00, 0x01, 0xFF]).write(to: framework.appendingPathComponent("BeyondSky"))
    try "<plist/>".write(to: sdk.xcframeworkURL.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
    try fileManager.createDirectory(at: sdk.optionalFolder.appendingPathComponent("Engine/Sources"),
                                    withIntermediateDirectories: true)
    try "// engine".write(to: sdk.optionalFolder.appendingPathComponent("Engine/Sources/World.swift"),
                          atomically: true, encoding: .utf8)

    let template = sdk.templateFolder
    let xcodeproj = template.appendingPathComponent("__PROJECT_NAME__.xcodeproj")
    try fileManager.createDirectory(at: xcodeproj, withIntermediateDirectories: true)
    try "name = __PROJECT_NAME__; id = __BUNDLE_ID__; module = __MODULE_NAME__;"
        .write(to: xcodeproj.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
    try fileManager.createDirectory(at: template.appendingPathComponent("Sources"), withIntermediateDirectories: true)
    try "let title = \"__PROJECT_NAME__\" // engine __ENGINE_VERSION__"
        .write(to: template.appendingPathComponent("Sources/Game.swift"), atomically: true, encoding: .utf8)
    // A binary file that happens to contain the placeholder bytes must be left alone.
    try Data("__PROJECT_NAME__".utf8).write(to: template.appendingPathComponent("Sources/blob.bin"))

    try BSJSON.encode(SDKLocation.Version(engineVersion: "9.9.9", built: "today")).write(to: sdk.versionFile)
    return sdk
}

@Suite("New projects")
struct ProjectGeneratorTests {
    @Test func namesAreChecked() {
        #expect(ProjectGenerator.problem(withName: "BeyondSky Racing") == nil)
        #expect(ProjectGenerator.problem(withName: "Racer-2") == nil)
        #expect(ProjectGenerator.problem(withName: "") != nil)
        #expect(ProjectGenerator.problem(withName: "2Fast") != nil)
        #expect(ProjectGenerator.problem(withName: "Bad/Name") != nil)
        #expect(ProjectGenerator.problem(withName: " Spaced") != nil)
        #expect(ProjectGenerator.problem(withName: "Café") != nil)
        #expect(ProjectGenerator.problem(withName: String(repeating: "a", count: 41)) != nil)
    }

    @Test func bundleIdentifiersAreChecked() {
        #expect(ProjectGenerator.problem(withBundleIdentifier: "com.beyondsky.racing") == nil)
        #expect(ProjectGenerator.problem(withBundleIdentifier: "racing") != nil)
        #expect(ProjectGenerator.problem(withBundleIdentifier: "com..racing") != nil)
        #expect(ProjectGenerator.problem(withBundleIdentifier: "com.my game") != nil)
    }

    @Test func moduleNamesDropSpacesAndHyphens() {
        #expect(ProjectGenerator.moduleName(for: "BeyondSky Racing") == "BeyondSkyRacing")
        #expect(ProjectGenerator.moduleName(for: "Racer-2") == "Racer2")
        #expect(ProjectGenerator.suggestedBundleIdentifier(for: "BeyondSky Racing") == "com.example.beyondskyracing")
    }

    @Test func aNewProjectHasEverythingAndNoPlaceholdersLeft() throws {
        let folder = TempFolder()
        let sdk = try makeFakeSDK(in: folder.url)
        let request = NewProjectRequest(name: "Test Drive Game", location: folder.url,
                                        bundleIdentifier: "com.me.testdrive", starterMap: .empty)
        let project = try #require(ProjectGenerator.create(request, sdk: sdk).value)
        let root = project.folder

        let fileManager = FileManager.default
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("Test Drive Game.xcodeproj/project.pbxproj").path))
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("Engine/BeyondSky.xcframework/macos-arm64_x86_64/BeyondSky.framework/BeyondSky").path))
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("Optional/Engine/Sources/World.swift").path))
        #expect(fileManager.fileExists(atPath: root.appendingPathComponent("Content/Models").path))
        #expect(MapStore.load(from: project.defaultMapURL).value != nil)

        let pbxproj = try String(contentsOf: root.appendingPathComponent("Test Drive Game.xcodeproj/project.pbxproj"),
                                 encoding: .utf8)
        #expect(pbxproj == "name = Test Drive Game; id = com.me.testdrive; module = TestDriveGame;")
        let swift = try String(contentsOf: root.appendingPathComponent("Sources/Game.swift"), encoding: .utf8)
        #expect(swift.contains("9.9.9"))
        #expect(ProjectGenerator.remainingPlaceholders(in: root).filter { !$0.hasSuffix(".bin") }.isEmpty)
        #expect(try Data(contentsOf: root.appendingPathComponent("Sources/blob.bin")) == Data("__PROJECT_NAME__".utf8))

        let reopened = try #require(EditorProject.open(root).value)
        #expect(reopened.file.engineVersion == "9.9.9")
        #expect(reopened.file.bundleIdentifier == "com.me.testdrive")
    }

    @Test func theSampleIslandStarterIsReadyToPlay() throws {
        let document = ProjectGenerator.starterDocument(.sampleIsland)
        #expect(document.spawnPoints.count == 5)
        #expect(document.checkpoints.count == 8)
        #expect(document.racingLines.count == 1)
        let roads = Dictionary(uniqueKeysWithValues: document.roads.map { ($0.id, RoadGeometry(road: $0)) })
        #expect(MapValidator.validate(document, roads: roads).filter { $0.severity == .error }.isEmpty)
    }

    @Test func invalidNamesAreRefused() throws {
        let folder = TempFolder()
        let sdk = try makeFakeSDK(in: folder.url)
        let request = NewProjectRequest(name: "9 Lives", location: folder.url, bundleIdentifier: "com.a.b")
        #expect(ProjectGenerator.create(request, sdk: sdk).error?.kind == .invalidArgument)
    }

    @Test func existingFoldersAreNeverOverwritten() throws {
        let folder = TempFolder()
        let sdk = try makeFakeSDK(in: folder.url)
        let existing = folder.url.appendingPathComponent("Mine")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        try "precious".write(to: existing.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let request = NewProjectRequest(name: "Mine", location: folder.url, bundleIdentifier: "com.a.mine")
        #expect(ProjectGenerator.create(request, sdk: sdk).error != nil)
        #expect(try String(contentsOf: existing.appendingPathComponent("notes.txt"), encoding: .utf8) == "precious")
    }

    @Test func aMissingSDKIsExplained() {
        let folder = TempFolder()
        let sdk = SDKLocation(root: folder.url.appendingPathComponent("NoSDK"))
        let request = NewProjectRequest(name: "Game", location: folder.url, bundleIdentifier: "com.a.game")
        let error = ProjectGenerator.create(request, sdk: sdk).error
        #expect(error?.kind == .notFound)
        #expect(error?.message.contains("build-sdk.sh") == true)
    }

    @Test func updatingTheEngineLeavesSourcesAndContentUntouched() throws {
        let folder = TempFolder()
        let sdk = try makeFakeSDK(in: folder.url)
        let request = NewProjectRequest(name: "Game", location: folder.url, bundleIdentifier: "com.a.game",
                                        starterMap: .empty)
        let project = try #require(ProjectGenerator.create(request, sdk: sdk).value)

        // The user changes their own code and content.
        let code = project.folder.appendingPathComponent("Sources/Game.swift")
        try "// my own game code".write(to: code, atomically: true, encoding: .utf8)
        let model = project.modelsFolder.appendingPathComponent("car.usdz")
        try Data([1, 2, 3, 4]).write(to: model)
        let snapshot = try snapshotFiles(in: [project.folder.appendingPathComponent("Sources"),
                                              project.folder.appendingPathComponent("Content")])

        // A newer SDK arrives.
        try Data([9, 9, 9]).write(to: sdk.xcframeworkURL.appendingPathComponent("macos-arm64_x86_64/BeyondSky.framework/BeyondSky"))
        try BSJSON.encode(SDKLocation.Version(engineVersion: "10.0.0", built: "later")).write(to: sdk.versionFile)

        let updated = try #require(ProjectGenerator.updateEngine(in: project, sdk: sdk).value)
        #expect(updated.file.engineVersion == "10.0.0")
        #expect(try Data(contentsOf: project.folder.appendingPathComponent("Engine/BeyondSky.xcframework/macos-arm64_x86_64/BeyondSky.framework/BeyondSky"))
                == Data([9, 9, 9]))
        #expect(try snapshotFiles(in: [project.folder.appendingPathComponent("Sources"),
                                       project.folder.appendingPathComponent("Content")]) == snapshot)
    }

    private func snapshotFiles(in folders: [URL]) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for folder in folders {
            guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
            else { continue }
            for case let url as URL in enumerator
            where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                result[url.path] = try Data(contentsOf: url)
            }
        }
        return result
    }
}


@Suite("Trackpad camera navigation")
struct TrackpadCameraTests {
    @Test func focusAimsAtTheRequestedPoint() {
        var camera = FlyCamera(position: Vec3(0, 20, 40), yaw: 0, pitch: 0)
        let target = Vec3(30, 4, -20)
        camera.focus(on: target, radius: 10)
        let direction = (target - camera.position).normalized
        #expect(Vec3.dot(camera.forward, direction) > 0.999)
    }

    @Test func orbitKeepsThePivotAtTheSameDistance() {
        var camera = FlyCamera(position: Vec3(0, 10, 30), yaw: 0, pitch: 0)
        let pivot = Vec3.zero
        let before = Vec3.distance(camera.position, pivot)
        camera.orbit(around: pivot, yawDelta: 0.7, pitchDelta: -0.2)
        let after = Vec3.distance(camera.position, pivot)
        #expect(approxEqual(before, after, tolerance: 1e-4))
        #expect(Vec3.dot(camera.forward, (pivot - camera.position).normalized) > 0.999)
    }

    @Test func panMovesOnlyTheCameraAndPivotFrame() {
        var camera = FlyCamera(position: Vec3(0, 10, 20), yaw: 0, pitch: 0)
        let before = camera.position
        camera.pan(by: SIMD2<Float>(10, -5), scale: 0.5)
        #expect(camera.position != before)
        #expect(approxEqual(camera.position.y, 7.5, tolerance: 1e-4))
    }

    @Test func dollyMovesAlongTheViewDirection() {
        var camera = FlyCamera(position: Vec3.zero, yaw: 0, pitch: 0)
        camera.dolly(10)
        #expect(approxEqual(camera.position.z, -10, tolerance: 1e-4))
    }
}
