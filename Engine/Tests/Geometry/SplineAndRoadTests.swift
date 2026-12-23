import Foundation
import Testing
@testable import BeyondSky

private func close(_ a: Vec3, _ b: Vec3, _ tolerance: Float = 1e-3) -> Bool {
    Vec3.distance(a, b) <= tolerance
}

private let wigglyPoints = [
    Vec3(0, 0, 0), Vec3(30, 2, -20), Vec3(70, 5, 10), Vec3(110, 3, 60), Vec3(80, 1, 110),
]

@Suite("Splines")
struct SplineTests {
    @Test func passesThroughEveryControlPoint() {
        for closed in [false, true] {
            let spline = Spline(points: wigglyPoints, closed: closed)
            for (index, point) in wigglyPoints.enumerated() {
                let sample = spline.position(atDistance: spline.distanceOfControlPoint(index))
                #expect(close(sample, point), "point \(index), closed: \(closed)")
            }
        }
    }

    @Test func distancesOnlyIncrease() {
        let spline = Spline(points: wigglyPoints, closed: true)
        for index in 1..<spline.sampleCount {
            #expect(spline.distances[index] > spline.distances[index - 1])
        }
        #expect(spline.length > spline.distances[spline.sampleCount - 1])
    }

    @Test func straightLineHasTheRightLength() {
        let spline = Spline(points: [Vec3(0, 0, 0), Vec3(10, 0, 0), Vec3(20, 0, 0)], closed: false)
        #expect(approxEqual(spline.length, 20, tolerance: 0.01))
        #expect(close(spline.position(atDistance: 5), Vec3(5, 0, 0), 0.01))
    }

    @Test func closedLoopJoinsSmoothly() {
        let spline = Spline(points: wigglyPoints, closed: true)
        #expect(spline.closed)
        let start = spline.position(atDistance: 0)
        let end = spline.position(atDistance: spline.length)
        #expect(close(start, end, 0.01))

        // Walking past the end wraps back to the start.
        #expect(close(spline.position(atDistance: spline.length + 3), spline.position(atDistance: 3), 0.01))

        let before = spline.tangent(atDistance: spline.length - 0.2)
        let after = spline.tangent(atDistance: 0.2)
        #expect(Vec3.dot(before, after) > 0.98)
    }

    @Test func openCurveStopsAtItsEnds() {
        let spline = Spline(points: wigglyPoints, closed: false)
        #expect(close(spline.position(atDistance: -50), wigglyPoints[0], 0.01))
        #expect(close(spline.position(atDistance: spline.length + 50), wigglyPoints[wigglyPoints.count - 1], 0.01))
    }

    @Test func tooFewPointsDoNotCrash() {
        #expect(Spline(points: [], closed: false).sampleCount == 0)
        #expect(Spline(points: [Vec3(1, 2, 3)], closed: false).sampleCount == 1)
        let two = Spline(points: [Vec3(0, 0, 0), Vec3(5, 0, 0)], closed: true)
        #expect(!two.closed)
        #expect(approxEqual(two.length, 5, tolerance: 0.01))
    }

    @Test func repeatedPointsDoNotProduceNaN() {
        let spline = Spline(points: [Vec3(0, 0, 0), Vec3(0, 0, 0), Vec3(10, 0, 0), Vec3(20, 0, 5)], closed: false)
        #expect(spline.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        #expect(spline.length.isFinite)
    }
}

private func straightRoad(bank: Float = 0, width: Float = 9) -> RoadGeometry {
    RoadGeometry(road: RoadObject(points: [
        RoadPoint(position: Vec3(0, 0, 0), width: width, bank: bank),
        RoadPoint(position: Vec3(0, 0, -100), width: width, bank: bank),
    ]))
}

@Suite("Road geometry")
struct RoadGeometryTests {
    @Test func rightSideIsPositive() throws {
        let road = straightRoad()
        let hit = try #require(road.nearest(to: Vec3(3, 0, -50)))
        #expect(approxEqual(hit.lateral, 3, tolerance: 0.01))
        #expect(approxEqual(hit.distanceAlong, 50, tolerance: 0.5))
        #expect(hit.isOnRoad)

        let left = try #require(road.nearest(to: Vec3(-6, 0, -20)))
        #expect(approxEqual(left.lateral, -6, tolerance: 0.01))
        #expect(!left.isOnRoad)
    }

    @Test func pointsFarAwayStillFindTheRoad() throws {
        let road = straightRoad()
        let hit = try #require(road.nearest(to: Vec3(500, 0, -40)))
        #expect(approxEqual(hit.lateral, 500, tolerance: 0.1))
        #expect(approxEqual(hit.distanceAlong, 40, tolerance: 0.5))
    }

    @Test func bankingTiltsTheSurface() throws {
        let bank: Float = 0.2
        let road = straightRoad(bank: bank)
        let frame = road.frame(atDistance: 50)
        // Positive banking lowers the right edge.
        #expect(frame.right.y < 0)
        #expect(approxEqual(Vec3.dot(frame.right, frame.up), 0, tolerance: 1e-4))

        let hit = try #require(road.nearest(to: Vec3(2, 0, -50)))
        #expect(approxEqual(hit.surfaceHeight, -2 * tan(bank), tolerance: 0.01))
    }

    @Test func widthAndBankBlendBetweenPoints() {
        let road = RoadGeometry(road: RoadObject(points: [
            RoadPoint(position: Vec3(0, 0, 0), width: 8, bank: 0),
            RoadPoint(position: Vec3(0, 0, -100), width: 12, bank: 0.4),
        ]))
        #expect(approxEqual(road.frame(atDistance: 0).width, 8, tolerance: 0.05))
        #expect(approxEqual(road.frame(atDistance: 50).width, 10, tolerance: 0.2))
        #expect(approxEqual(road.frame(atDistance: 100).width, 12, tolerance: 0.05))
        #expect(approxEqual(road.frame(atDistance: 100).bank, 0.4, tolerance: 0.01))
    }

    @Test func closedRoadWrapsAround() throws {
        let radius: Float = 60
        let points = (0..<8).map { index -> RoadPoint in
            let angle = Float(index) / 8 * 2 * .pi
            return RoadPoint(position: Vec3(cos(angle) * radius, 0, sin(angle) * radius))
        }
        let road = RoadGeometry(road: RoadObject(points: points, closed: true))
        #expect(road.closed)
        #expect(approxEqual(road.length, 2 * .pi * radius, tolerance: 6))

        // A point just outside the loop is about 5 m to one side of the centre line.
        let hit = try #require(road.nearest(to: Vec3(radius + 5, 0, 0)))
        #expect(approxEqual(abs(hit.lateral), 5, tolerance: 0.8))
        #expect(approxEqual(hit.horizontalDistance, 5, tolerance: 0.8))
    }

    @Test func roadWithOnePointHasNoGeometry() {
        let road = RoadGeometry(road: RoadObject(points: [RoadPoint(position: .zero)]))
        #expect(!road.isUsable)
        #expect(road.nearest(to: .zero) == nil)
    }
}

@Suite("Road meshes")
struct RoadMeshTests {
    @Test func openRoadHasTheExpectedTriangles() {
        let road = straightRoad()
        let mesh = RoadMeshBuilder.build(road)
        let rings = road.spline.sampleCount
        #expect(mesh.isValid)
        #expect(mesh.vertices.count == rings * 2)
        #expect(mesh.triangleCount == (rings - 1) * 2)
    }

    @Test func closedRoadAddsAClosingRing() {
        let points = (0..<6).map { index -> RoadPoint in
            let angle = Float(index) / 6 * 2 * .pi
            return RoadPoint(position: Vec3(cos(angle) * 40, 0, sin(angle) * 40))
        }
        let road = RoadGeometry(road: RoadObject(points: points, closed: true))
        let mesh = RoadMeshBuilder.build(road)
        #expect(mesh.isValid)
        #expect(mesh.vertices.count == (road.spline.sampleCount + 1) * 2)
    }

    @Test func flatRoadFacesUpAndWindsCounterClockwise() {
        let mesh = RoadMeshBuilder.build(straightRoad())
        for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Vec3(mesh.vertices[Int(mesh.indices[triangle])].position)
            let b = Vec3(mesh.vertices[Int(mesh.indices[triangle + 1])].position)
            let c = Vec3(mesh.vertices[Int(mesh.indices[triangle + 2])].position)
            #expect(Vec3.cross(b - a, c - a).normalized.y > 0.99)
        }
        #expect(mesh.vertices.allSatisfy { $0.normal.y > 0.99 })
    }

    @Test func textureCoordinatesRunAcrossAndAlong() {
        let mesh = RoadMeshBuilder.build(straightRoad())
        #expect(mesh.vertices[0].uv.x == 0)
        #expect(mesh.vertices[1].uv.x == 1)
        #expect(approxEqual(mesh.vertices[mesh.vertices.count - 1].uv.y, 100, tolerance: 0.5))
    }

    @Test func roadWidthMatchesTheRoad() {
        let mesh = RoadMeshBuilder.build(straightRoad(width: 12))
        let left = Vec3(mesh.vertices[0].position)
        let right = Vec3(mesh.vertices[1].position)
        #expect(approxEqual(Vec3.distance(left, right), 12, tolerance: 0.01))
    }

    @Test func barriersAreBuiltAlongBothEdges() {
        let mesh = RoadMeshBuilder.buildBarriers(straightRoad())
        #expect(mesh.isValid)
        #expect(!mesh.isEmpty)
        let box = mesh.bounds
        #expect(box.min.x < -4.5)
        #expect(box.max.x > 4.5)
    }

    @Test func unusableRoadGivesAnEmptyMesh() {
        let road = RoadGeometry(road: RoadObject(points: []))
        #expect(RoadMeshBuilder.build(road).isEmpty)
        #expect(RoadMeshBuilder.buildBarriers(road).isEmpty)
    }
}
