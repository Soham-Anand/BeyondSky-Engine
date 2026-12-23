import Foundation
import Testing
@testable import BeyondSky

@Suite("Terrain noise")
struct TerrainNoiseTests {
    @Test func noiseIsRepeatableAndInRange() {
        for index in 0..<200 {
            let x = Float(index) * 0.37
            let z = Float(index) * -0.91
            let a = TerrainNoise.fractal(x: x, z: z, seed: 4)
            #expect(a == TerrainNoise.fractal(x: x, z: z, seed: 4))
            #expect(a >= 0 && a <= 1)
        }
    }

    @Test func differentSeedsGiveDifferentNoise() {
        #expect(TerrainNoise.fractal(x: 3.3, z: 1.1, seed: 1) != TerrainNoise.fractal(x: 3.3, z: 1.1, seed: 2))
    }

    @Test func noiseVariesSmoothly() {
        let a = TerrainNoise.value(x: 5.00, z: 5.0, seed: 3)
        let b = TerrainNoise.value(x: 5.01, z: 5.0, seed: 3)
        #expect(abs(a - b) < 0.05)
    }
}

@Suite("Terrain conforms to roads")
struct TerrainConformTests {
    private func hillyTerrain() -> TerrainField {
        var terrain = TerrainField(size: 400, resolution: 101, baseHeight: 0)
        for row in 0..<101 {
            for column in 0..<101 {
                terrain.heights[terrain.index(x: column, z: row)] =
                    Float(10 + 6 * sin(Double(column) * 0.4) * cos(Double(row) * 0.3))
            }
        }
        return terrain
    }

    private let road = RoadObject(points: [
        RoadPoint(position: Vec3(-150, 12, 0), width: 10),
        RoadPoint(position: Vec3(0, 12, 0), width: 10),
        RoadPoint(position: Vec3(150, 12, 0), width: 10),
    ], shoulder: 3)

    @Test func groundUnderTheRoadMatchesItsHeight() {
        var terrain = hillyTerrain()
        let geometry = RoadGeometry(road: road)
        let touched = terrain.conform(to: geometry, shoulder: 3, blend: 15)
        #expect(touched != nil)

        for x in stride(from: Float(-140), through: 140, by: 7) {
            let ground = terrain.height(x: x, z: 0)
            #expect(ground < 12, "ground stays under the road")
            #expect(ground > 11.5, "ground follows the road closely")
        }
    }

    @Test func groundFarFromTheRoadIsUntouched() {
        let original = hillyTerrain()
        var terrain = original
        terrain.conform(to: RoadGeometry(road: road), shoulder: 3, blend: 15)
        // 60 m from the road is well outside shoulder + blend.
        let column = 70
        let row = 100 - 15
        #expect(terrain.heights[terrain.index(x: column, z: row)] == original.heights[original.index(x: column, z: row)])
    }

    @Test func theBlendEasesBackToTheOriginalGround() {
        // Over flat ground the change is just the blend weight, so it must shrink
        // steadily as we walk away from the road.
        let original = TerrainField(size: 400, resolution: 101, baseHeight: 0)
        var terrain = original
        terrain.conform(to: RoadGeometry(road: road), shoulder: 3, blend: 15)

        var previous = Float.greatestFiniteMagnitude
        for offset in stride(from: Float(0), through: 30, by: 1) {
            let change = abs(terrain.height(x: 20, z: offset) - original.height(x: 20, z: offset))
            #expect(change <= previous + 0.05)
            previous = change
        }
        #expect(abs(terrain.height(x: 20, z: 30)) < 0.001)
        #expect(abs(terrain.height(x: 20, z: 0)) > 11)
    }

    @Test func reportsWhichVerticesChanged() throws {
        var terrain = hillyTerrain()
        let touched = terrain.conform(to: RoadGeometry(road: road), shoulder: 3, blend: 15)
        let range = try #require(touched)
        #expect(range.columns.lowerBound <= 15)
        #expect(range.columns.upperBound >= 85)
        #expect(range.rows.contains(50))
        #expect(range.rows.count < 20)
    }

    @Test func aRoadWithoutGeometryChangesNothing() {
        var terrain = hillyTerrain()
        let original = terrain
        let empty = RoadGeometry(road: RoadObject(points: []))
        #expect(terrain.conform(to: empty, shoulder: 3, blend: 10) == nil)
        #expect(terrain == original)
    }
}

@Suite("Sample map")
struct SampleMapTests {
    @Test func itIsTheSameEveryTime() {
        #expect(MapDocument.sample(seed: 7) == MapDocument.sample(seed: 7))
        #expect(MapDocument.sample(seed: 7) != MapDocument.sample(seed: 8))
    }

    @Test func itHasLandSeaRoadAndScenery() throws {
        let map = MapDocument.sample()
        let terrain = try #require(map.terrain)
        #expect(terrain.isConsistent)
        #expect(terrain.heightRange.lowerBound < -3)
        #expect(terrain.heightRange.upperBound > 10)
        #expect(map.roads.count == 1)
        #expect(map.roads[0].closed)
        #expect(map.props.count > 100)
        #expect(Set(map.props.map(\.assetID)).count >= 3)
    }

    @Test func paintWeightsAlwaysAddUpToFull() throws {
        let terrain = try #require(MapDocument.sample().terrain)
        for vertex in 0..<terrain.vertexCount {
            let sum = (0..<4).reduce(0) { $0 + Int(terrain.splat[vertex * 4 + $1]) }
            #expect(sum == 255)
        }
    }

    @Test func theRoadSitsOnTheGround() throws {
        let map = MapDocument.sample()
        let terrain = try #require(map.terrain)
        let geometry = RoadGeometry(road: map.roads[0])
        var distance: Float = 0
        while distance < geometry.length {
            let frame = geometry.frame(atDistance: distance)
            let ground = terrain.height(x: frame.position.x, z: frame.position.z)
            #expect(ground <= frame.position.y, "ground is not above the road")
            #expect(frame.position.y - ground < 1.0, "road does not float")
            distance += 9
        }
    }

    @Test func nothingGrowsOnTheRoadOrInTheSea() throws {
        let map = MapDocument.sample()
        let terrain = try #require(map.terrain)
        let geometry = RoadGeometry(road: map.roads[0])
        for prop in map.props {
            let position = prop.transform.position
            #expect(terrain.height(x: position.x, z: position.z) > 0)
            if let hit = geometry.nearest(to: position) {
                #expect(abs(hit.lateral) > hit.frame.width * 0.5)
            }
        }
    }

    @Test func theMapSurvivesSavingAndLoading() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("beyondsky-sample-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let map = MapDocument.sample()
        let url = folder.appendingPathComponent("Sample.bsmap")
        #expect(MapStore.save(map, to: url).isSuccess)
        #expect(MapStore.load(from: url).value == map)
    }
}

@Suite("Key mapping")
struct KeyMappingTests {
    @Test func theDrivingKeysMapToTheRightKeys() {
        #expect(KeyMapping.key(forMacKeyCode: 0x0D) == .w)
        #expect(KeyMapping.key(forMacKeyCode: 0x00) == .a)
        #expect(KeyMapping.key(forMacKeyCode: 0x01) == .s)
        #expect(KeyMapping.key(forMacKeyCode: 0x02) == .d)
        #expect(KeyMapping.key(forMacKeyCode: 0x31) == .space)
        #expect(KeyMapping.key(forMacKeyCode: 0x35) == .escape)
        #expect(KeyMapping.key(forMacKeyCode: 0x0E) == .e)
        #expect(KeyMapping.key(forMacKeyCode: 0x0F) == .r)
        #expect(KeyMapping.key(forMacKeyCode: 0x7B) == .leftArrow)
    }

    @Test func noTwoMacKeysShareAnEngineKey() {
        #expect(Set(KeyMapping.macTable.values).count == KeyMapping.macTable.count)
    }

    @Test func unknownKeysMapToNothing() {
        #expect(KeyMapping.key(forMacKeyCode: 0x7F) == nil)
    }
}
