import Foundation
import Testing
@testable import BeyondSky

/// A fresh empty folder that is removed again when the test ends.
private final class TempFolder {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("beyondsky-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func map(_ name: String = "Test") -> URL {
        url.appendingPathComponent("\(name).bsmap")
    }
}

private func sampleDocument() -> MapDocument {
    var document = MapDocument(name: "Sample")
    var terrain = TerrainField(size: 100, resolution: 9, baseHeight: 2)
    terrain.heights[10] = 7.5
    terrain.splat[4 * 10] = 10
    terrain.splat[4 * 10 + 1] = 245
    document.terrain = terrain

    let road = RoadObject(
        name: "Main",
        points: [
            RoadPoint(position: Vec3(0, 1, 0), width: 9, bank: 0.1),
            RoadPoint(position: Vec3(20, 1, 10), width: 10, bank: -0.1),
        ],
        closed: false, barriers: true)
    document.roads = [road]
    document.props = [PropObject(assetID: "builtin:rock",
                                 transform: Transform(position: Vec3(1, 2, 3),
                                                      rotation: Quat.heading(0.5),
                                                      scale: Vec3(1, 2, 1)),
                                 seed: 99)]
    document.scatterLayers = [ScatterLayer(name: "Rocks")]
    document.spawnPoints = [SpawnPoint(name: "P1", position: Vec3(0, 1, 5), heading: 1)]
    document.checkpoints = [Checkpoint(position: Vec3(5, 1, 5))]
    document.cameraPoints = [CameraPoint(name: "Hero")]
    document.triggerZones = [TriggerZone(name: "Tunnel", tag: "tunnel")]
    document.racingLines = [RacingLine(roadID: road.id, offsets: [0, 1, -1])]
    document.environment.sunElevationDegrees = 33
    return document
}

@Suite("Map files")
struct MapStoreTests {
    @Test func saveThenLoadGivesTheSameMap() throws {
        let folder = TempFolder()
        let document = sampleDocument()

        #expect(MapStore.save(document, to: folder.map()).isSuccess)
        let loaded = try #require(MapStore.load(from: folder.map()).value)

        #expect(loaded == document)
    }

    @Test func aMapWithoutTerrainRoundTrips() throws {
        let folder = TempFolder()
        let document = MapDocument(name: "Empty")
        #expect(MapStore.save(document, to: folder.map()).isSuccess)
        #expect(MapStore.load(from: folder.map()).value == document)
    }

    @Test func mapJSONIsReadableText() throws {
        let folder = TempFolder()
        #expect(MapStore.save(sampleDocument(), to: folder.map()).isSuccess)
        let text = try String(contentsOf: folder.map().appendingPathComponent("map.json"), encoding: .utf8)
        #expect(text.contains("\"name\" : \"Sample\""))
        #expect(text.contains("\"formatVersion\" : 1"))
    }

    @Test func missingMapIsReported() {
        let folder = TempFolder()
        #expect(MapStore.load(from: folder.map("Nope")).error?.kind == .notFound)
    }

    @Test func newerFormatIsRefused() throws {
        let folder = TempFolder()
        var document = sampleDocument()
        document.formatVersion = MapDocument.currentVersion + 5
        #expect(MapStore.save(document, to: folder.map()).isSuccess)
        #expect(MapStore.load(from: folder.map()).error?.kind == .unsupported)
    }

    @Test func damagedTerrainFileIsRejected() throws {
        let folder = TempFolder()
        #expect(MapStore.save(sampleDocument(), to: folder.map()).isSuccess)

        let heightFile = folder.map().appendingPathComponent("terrain.height")
        var data = try Data(contentsOf: heightFile)
        data[GridFile.headerSize + 1] ^= 0xFF
        try data.write(to: heightFile)

        #expect(MapStore.load(from: folder.map()).error?.kind == .corruptData)
    }

    @Test func missingTerrainFileIsRejected() throws {
        let folder = TempFolder()
        #expect(MapStore.save(sampleDocument(), to: folder.map()).isSuccess)
        try FileManager.default.removeItem(at: folder.map().appendingPathComponent("terrain.splat"))
        #expect(MapStore.load(from: folder.map()).error != nil)
    }

    @Test func aFailedSaveLeavesTheOldMapUntouched() throws {
        let folder = TempFolder()
        let original = sampleDocument()
        #expect(MapStore.save(original, to: folder.map()).isSuccess)

        // A terrain whose arrays do not match its size cannot be written.
        var broken = original
        broken.name = "Broken"
        broken.terrain?.heights.removeLast()
        #expect(MapStore.save(broken, to: folder.map()).error != nil)

        #expect(MapStore.load(from: folder.map()).value == original)

        // And no half-written temporary folders are left behind.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        #expect(leftovers.filter { $0.contains("saving") }.isEmpty)
    }

    @Test func savingOverAnExistingMapReplacesIt() throws {
        let folder = TempFolder()
        var document = sampleDocument()
        #expect(MapStore.save(document, to: folder.map()).isSuccess)

        document.name = "Renamed"
        document.props.removeAll()
        #expect(MapStore.save(document, to: folder.map()).isSuccess)

        let loaded = try #require(MapStore.load(from: folder.map()).value)
        #expect(loaded.name == "Renamed")
        #expect(loaded.props.isEmpty)
    }

    @Test func terrainSamplingIsBilinear() {
        var terrain = TerrainField(size: 10, resolution: 3, baseHeight: 0)
        // Raise the centre vertex to 4 metres.
        terrain.heights[terrain.index(x: 1, z: 1)] = 4
        #expect(approxEqual(terrain.height(x: 0, z: 0), 4))
        #expect(approxEqual(terrain.height(x: -5, z: -5), 0))
        #expect(approxEqual(terrain.height(x: 2.5, z: 0), 2))
        // Outside the terrain the nearest edge height is used.
        #expect(approxEqual(terrain.height(x: 500, z: 500), 0))
    }

    @Test func flatTerrainNormalPointsUp() {
        let terrain = TerrainField(size: 100, resolution: 17, baseHeight: 3)
        let normal = terrain.normal(x: 4, z: -7)
        #expect(approxEqual(normal.y, 1, tolerance: 1e-4))
    }

    @Test func newTerrainIsAllGrass() {
        let terrain = TerrainField(size: 50, resolution: 5)
        #expect(terrain.dominantLayer(x: 0, z: 0) == .grass)
        let weights = terrain.surfaceWeights(x: 3, z: 3)
        #expect(approxEqual(weights.x + weights.y + weights.z + weights.w, 1))
    }
}
