/// Scattering objects naturally, for painting trees and rocks.
///
/// Objects are placed by "dart throwing": pick a random spot, keep it only if it is
/// far enough from everything already placed. That gives an even but irregular look,
/// without the rows of a grid or the clumps of pure randomness. A seed makes the result
/// repeatable.

import Foundation

public enum Scatter {
    /// Random points inside a disc, no two closer than `minimumSpacing`, and none
    /// closer than that to a point in `existing`.
    ///
    /// - Parameters:
    ///   - center: the disc centre on the ground (x, z).
    ///   - count: how many points to try to place. Fewer are returned if the area is full.
    public static func points(
        center: Vec2, radius: Float, count: Int, minimumSpacing: Float,
        existing: [Vec2] = [], seed: UInt64,
        accept: (Vec2) -> Bool = { _ in true }
    ) -> [Vec2] {
        guard count > 0, radius > 0 else { return [] }
        var random = DeterministicRandom(seed: seed)
        let spacing = max(minimumSpacing, 0.01)
        let spacingSquared = spacing * spacing

        // A grid of cells as big as the spacing makes "is anything too close?" cheap.
        var grid: [Int64: [Vec2]] = [:]
        func cell(_ point: Vec2) -> (Int, Int) {
            (Int((point.x / spacing).rounded(.down)), Int((point.y / spacing).rounded(.down)))
        }
        func key(_ x: Int, _ z: Int) -> Int64 {
            (Int64(x) << 32) ^ Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: z)))
        }
        func isFree(_ point: Vec2) -> Bool {
            let (cx, cz) = cell(point)
            for dz in -1...1 {
                for dx in -1...1 {
                    guard let neighbours = grid[key(cx + dx, cz + dz)] else { continue }
                    for other in neighbours {
                        let delta = other - point
                        if delta.lengthSquared < spacingSquared { return false }
                    }
                }
            }
            return true
        }
        func insert(_ point: Vec2) {
            let (cx, cz) = cell(point)
            grid[key(cx, cz), default: []].append(point)
        }

        for point in existing { insert(point) }

        var placed: [Vec2] = []
        var attempts = 0
        let maximumAttempts = count * 24
        while placed.count < count && attempts < maximumAttempts {
            attempts += 1
            // Uniform over the disc: the square root keeps points from piling up in the middle.
            let distance = radius * random.nextFloat().squareRoot()
            let angle = random.nextFloat(in: 0...(2 * .pi))
            let candidate = Vec2(center.x + cos(angle) * distance, center.y + sin(angle) * distance)
            guard accept(candidate), isFree(candidate) else { continue }
            insert(candidate)
            placed.append(candidate)
        }
        return placed
    }
}

/// Builds the props a foliage brush stroke would place.
public enum FoliageScatter {
    /// - Parameters:
    ///   - center: where the brush is on the ground (x, z).
    ///   - roads: the geometry of the map's roads, so props stay off the tarmac.
    public static func generate(
        center: Vec2, radius: Float, layer: ScatterLayer, document: MapDocument,
        roads: [RoadGeometry], seed: UInt64
    ) -> [PropObject] {
        guard let terrain = document.terrain, radius > 0 else { return [] }

        let area = Float.pi * radius * radius
        let count = max(1, Int((layer.density * area / 100).rounded()))

        // Keep clear of props that are already there.
        var existing: [Vec2] = []
        for prop in document.props where prop.assetID == layer.assetID {
            let position = Vec2(prop.transform.position.x, prop.transform.position.z)
            if Vec2.distance(position, center) <= radius + layer.minimumSpacing {
                existing.append(position)
            }
        }

        let maximumSlope = cos(layer.maximumSlopeDegrees.degreesToRadians)
        let waterLevel = document.environment.waterEnabled ? document.environment.waterLevel : -Float.infinity

        let points = Scatter.points(
            center: center, radius: radius, count: count, minimumSpacing: layer.minimumSpacing,
            existing: existing, seed: seed
        ) { point in
            guard terrain.contains(x: point.x, z: point.y) else { return false }
            let height = terrain.height(x: point.x, z: point.y)
            if height < waterLevel + 0.4 { return false }
            if terrain.normal(x: point.x, z: point.y).y < maximumSlope { return false }
            for road in roads {
                guard let hit = road.nearest(to: Vec3(point.x, height, point.y)) else { continue }
                let clearance = hit.frame.width * 0.5 + 3.5
                if abs(hit.lateral) < clearance { return false }
            }
            return true
        }

        var random = DeterministicRandom(seed: seed &+ 0x9E37)
        return points.map { point in
            let height = terrain.height(x: point.x, z: point.y)
            let scale = random.nextFloat(in: min(layer.minimumScale, layer.maximumScale)...max(layer.minimumScale, layer.maximumScale))
            var rotation = Quat.heading(random.nextFloat(in: 0...(2 * .pi)))
            if layer.alignToSlope {
                let normal = terrain.normal(x: point.x, z: point.y)
                let axis = Vec3.cross(.up, normal)
                let angle = acos(clamp(normal.y, -1, 1))
                if axis.lengthSquared > 1e-8 {
                    rotation = Quat(axis: axis, angle: angle) * rotation
                }
            }
            return PropObject(
                id: random.nextUUID(),
                assetID: layer.assetID,
                transform: Transform(position: Vec3(point.x, height, point.y), rotation: rotation,
                                     scale: Vec3(scale, scale, scale)),
                seed: random.next())
        }
    }
}
