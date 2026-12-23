import Foundation
import Testing
@testable import BeyondSky

@Suite("Terrain brushes")
struct TerrainBrushTests {
    private func flat() -> TerrainField { TerrainField(size: 200, resolution: 101, baseHeight: 5) }

    @Test func raiseLiftsTheCentreAndLeavesTheOutsideAlone() {
        var terrain = flat()
        let brush = TerrainBrush(kind: .raise, radius: 20, strength: 1, falloff: 0.5)
        terrain.apply(brush, atX: 0, z: 0, deltaTime: 0.5)
        #expect(terrain.height(x: 0, z: 0) > 5.5)
        #expect(terrain.height(x: 30, z: 0) == 5)
        #expect(terrain.height(x: 0, z: -30) == 5)
    }

    @Test func lowerDigsAndStrengthScalesTheEffect() {
        var weak = flat()
        var strong = flat()
        weak.apply(TerrainBrush(kind: .lower, radius: 20, strength: 0.2), atX: 0, z: 0, deltaTime: 0.5)
        strong.apply(TerrainBrush(kind: .lower, radius: 20, strength: 1), atX: 0, z: 0, deltaTime: 0.5)
        #expect(weak.height(x: 0, z: 0) < 5)
        #expect(strong.height(x: 0, z: 0) < weak.height(x: 0, z: 0))
    }

    @Test func theEffectGrowsWithTimeNotWithFrameRate() {
        var oneBigStep = flat()
        var manySmallSteps = flat()
        let brush = TerrainBrush(kind: .raise, radius: 20, strength: 0.5)
        oneBigStep.apply(brush, atX: 0, z: 0, deltaTime: 1)
        for _ in 0..<60 { manySmallSteps.apply(brush, atX: 0, z: 0, deltaTime: 1.0 / 60) }
        #expect(approxEqual(oneBigStep.height(x: 0, z: 0), manySmallSteps.height(x: 0, z: 0), tolerance: 0.01))
    }

    @Test func theEdgeIsSofterThanTheCentre() {
        var terrain = flat()
        terrain.apply(TerrainBrush(kind: .raise, radius: 30, strength: 1, falloff: 1), atX: 0, z: 0, deltaTime: 0.5)
        let centre = terrain.height(x: 0, z: 0) - 5
        let middle = terrain.height(x: 15, z: 0) - 5
        let edge = terrain.height(x: 28, z: 0) - 5
        #expect(centre > middle)
        #expect(middle > edge)
        #expect(edge >= 0)
    }

    @Test func smoothFlattensASpike() {
        var terrain = flat()
        terrain.heights[terrain.index(x: 50, z: 50)] = 25
        let before = terrain.heights[terrain.index(x: 50, z: 50)]
        terrain.apply(TerrainBrush(kind: .smooth, radius: 12, strength: 1), atX: 0, z: 0, deltaTime: 0.3)
        #expect(terrain.heights[terrain.index(x: 50, z: 50)] < before - 3)
    }

    @Test func flattenMovesTowardsTheTarget() {
        var terrain = flat()
        terrain.apply(TerrainBrush(kind: .raise, radius: 20, strength: 1), atX: 0, z: 0, deltaTime: 1)
        let raised = terrain.height(x: 0, z: 0)
        for _ in 0..<30 {
            terrain.apply(TerrainBrush(kind: .flatten, radius: 20, strength: 1), atX: 0, z: 0,
                          deltaTime: 0.1, flattenHeight: 5)
        }
        #expect(raised > 10)
        #expect(approxEqual(terrain.height(x: 0, z: 0), 5, tolerance: 0.05))
    }

    @Test func noiseRoughensTheGroundRepeatably() {
        var a = flat()
        var b = flat()
        let brush = TerrainBrush(kind: .noise, radius: 25, strength: 1, seed: 3)
        a.apply(brush, atX: 0, z: 0, deltaTime: 0.5)
        b.apply(brush, atX: 0, z: 0, deltaTime: 0.5)
        #expect(a == b)
        #expect(a.heights != flat().heights)
    }

    @Test func paintMovesWeightToTheChosenLayerAndKeepsTheTotal() {
        var terrain = flat()
        let brush = TerrainBrush(kind: .paint, radius: 20, strength: 1, layer: .sand)
        for _ in 0..<20 { terrain.apply(brush, atX: 0, z: 0, deltaTime: 0.1) }

        #expect(terrain.dominantLayer(x: 0, z: 0) == .sand)
        #expect(terrain.dominantLayer(x: 60, z: 0) == .grass)
        for vertex in 0..<terrain.vertexCount {
            let sum = (0..<4).reduce(0) { $0 + Int(terrain.splat[vertex * 4 + $1]) }
            #expect(sum == 255)
        }
    }

    @Test func paintingEveryLayerWorks() {
        for layer in TerrainLayer.allCases {
            var terrain = flat()
            for _ in 0..<30 {
                terrain.apply(TerrainBrush(kind: .paint, radius: 10, strength: 1, layer: layer),
                              atX: 0, z: 0, deltaTime: 0.1)
            }
            #expect(terrain.dominantLayer(x: 0, z: 0) == layer)
        }
    }

    @Test func reportsTheTouchedVertices() throws {
        var terrain = flat()
        let touched = terrain.apply(TerrainBrush(kind: .raise, radius: 10), atX: 0, z: 0, deltaTime: 0.1)
        let range = try #require(touched)
        #expect(range.columns.contains(50))
        #expect(range.rows.contains(50))
        #expect(range.columns.count <= 12)
    }

    @Test func dabsOffTheEdgeAreSafe() {
        var terrain = flat()
        #expect(terrain.apply(TerrainBrush(kind: .raise, radius: 10), atX: 500, z: 0, deltaTime: 0.1) == nil)
        let corner = terrain.apply(TerrainBrush(kind: .raise, radius: 10), atX: -100, z: -100, deltaTime: 0.1)
        #expect(corner != nil)
        #expect(terrain.isConsistent)
    }

    @Test func aZeroTimeStepDoesNothing() {
        var terrain = flat()
        #expect(terrain.apply(TerrainBrush(kind: .raise), atX: 0, z: 0, deltaTime: 0) == nil)
        #expect(terrain == flat())
    }
}
