import Foundation
import Testing
@testable import BeyondSky

@Suite("Scattering")
struct ScatterTests {
    @Test func pointsKeepTheirDistance() {
        let points = Scatter.points(center: Vec2(0, 0), radius: 30, count: 60, minimumSpacing: 3, seed: 5)
        #expect(points.count > 20)
        for (i, a) in points.enumerated() {
            for b in points[(i + 1)...] {
                #expect(Vec2.distance(a, b) >= 3 - 1e-4)
            }
        }
    }

    @Test func pointsStayInsideTheDisc() {
        let points = Scatter.points(center: Vec2(10, -20), radius: 15, count: 80, minimumSpacing: 1, seed: 8)
        for point in points {
            #expect(Vec2.distance(point, Vec2(10, -20)) <= 15 + 1e-4)
        }
    }

    @Test func sameSeedGivesTheSamePoints() {
        let a = Scatter.points(center: .zero, radius: 20, count: 30, minimumSpacing: 2, seed: 99)
        let b = Scatter.points(center: .zero, radius: 20, count: 30, minimumSpacing: 2, seed: 99)
        let c = Scatter.points(center: .zero, radius: 20, count: 30, minimumSpacing: 2, seed: 100)
        #expect(a == b)
        #expect(a != c)
    }

    @Test func existingPointsAreRespected() {
        let existing = [Vec2(0, 0), Vec2(5, 5)]
        let points = Scatter.points(center: .zero, radius: 20, count: 50, minimumSpacing: 4,
                                    existing: existing, seed: 3)
        for point in points {
            for other in existing {
                #expect(Vec2.distance(point, other) >= 4 - 1e-4)
            }
        }
    }

    @Test func crowdedAreasReturnFewerPoints() {
        let points = Scatter.points(center: .zero, radius: 2, count: 100, minimumSpacing: 3, seed: 1)
        #expect(points.count <= 2)
    }

    @Test func rejectedAreasStayEmpty() {
        let points = Scatter.points(center: .zero, radius: 30, count: 50, minimumSpacing: 1, seed: 4) {
            $0.x > 0
        }
        #expect(!points.isEmpty)
        #expect(points.allSatisfy { $0.x > 0 })
    }

    private func foliageDocument(waterLevel: Float) -> (MapDocument, [RoadGeometry]) {
        var document = MapDocument()
        document.terrain = TerrainField(size: 200, resolution: 65, baseHeight: 5)
        document.environment.waterLevel = waterLevel
        let road = RoadObject(points: [
            RoadPoint(position: Vec3(0, 5, -80), width: 10),
            RoadPoint(position: Vec3(0, 5, 80), width: 10),
        ])
        document.roads = [road]
        return (document, [RoadGeometry(road: road)])
    }

    @Test func foliageStaysOffTheRoad() {
        let (document, roads) = foliageDocument(waterLevel: 0)
        let layer = ScatterLayer(assetID: ProceduralAssets.pine, density: 30, minimumSpacing: 2)
        let props = FoliageScatter.generate(center: Vec2(0, 0), radius: 40, layer: layer,
                                            document: document, roads: roads, seed: 12)
        #expect(props.count > 10)
        for prop in props {
            #expect(abs(prop.transform.position.x) >= 5 + 3.5 - 0.01)
        }
    }

    @Test func foliageStaysOutOfTheWater() {
        let (document, roads) = foliageDocument(waterLevel: 20) // terrain is at 5, under water
        let layer = ScatterLayer(assetID: ProceduralAssets.rock, density: 30)
        let props = FoliageScatter.generate(center: Vec2(50, 0), radius: 30, layer: layer,
                                            document: document, roads: roads, seed: 12)
        #expect(props.isEmpty)
    }

    @Test func foliageSitsOnTheGroundWithVariedScale() {
        let (document, roads) = foliageDocument(waterLevel: 0)
        let layer = ScatterLayer(assetID: ProceduralAssets.rock, density: 20,
                                 minimumScale: 0.5, maximumScale: 2)
        let props = FoliageScatter.generate(center: Vec2(60, 0), radius: 30, layer: layer,
                                            document: document, roads: roads, seed: 77)
        #expect(!props.isEmpty)
        for prop in props {
            #expect(approxEqual(prop.transform.position.y, 5, tolerance: 1e-4))
            #expect(prop.transform.scale.x >= 0.5 && prop.transform.scale.x <= 2)
        }
        #expect(Set(props.map(\.seed)).count == props.count)
    }

    @Test func foliageIsRepeatable() {
        let (document, roads) = foliageDocument(waterLevel: 0)
        let layer = ScatterLayer(assetID: ProceduralAssets.rock)
        let a = FoliageScatter.generate(center: Vec2(60, 0), radius: 20, layer: layer,
                                        document: document, roads: roads, seed: 5)
        let b = FoliageScatter.generate(center: Vec2(60, 0), radius: 20, layer: layer,
                                        document: document, roads: roads, seed: 5)
        #expect(a.map(\.transform) == b.map(\.transform))
    }
}
