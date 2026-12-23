/// Levelling the ground under a road.

import Foundation

/// The range of terrain vertices that an edit changed.
public struct TerrainVertexRange: Sendable, Equatable {
    public var columns: ClosedRange<Int>
    public var rows: ClosedRange<Int>

    public init(columns: ClosedRange<Int>, rows: ClosedRange<Int>) {
        self.columns = columns
        self.rows = rows
    }

    /// The smallest range that contains both.
    public func union(_ other: TerrainVertexRange) -> TerrainVertexRange {
        TerrainVertexRange(
            columns: min(columns.lowerBound, other.columns.lowerBound)...max(columns.upperBound, other.columns.upperBound),
            rows: min(rows.lowerBound, other.rows.lowerBound)...max(rows.upperBound, other.rows.upperBound))
    }
}

public extension TerrainField {
    /// Shapes the ground to fit a road: flat under the road and its shoulders, then
    /// blending smoothly back into the surrounding land.
    ///
    /// - Parameters:
    ///   - shoulder: flat margin on each side of the driving surface, in metres.
    ///   - blend: width of the slope that eases back to the original terrain, in metres.
    /// - Returns: the vertices that were touched, or nil if the road is not usable.
    @discardableResult
    mutating func conform(to road: RoadGeometry, shoulder: Float, blend: Float) -> TerrainVertexRange? {
        guard road.isUsable else { return nil }

        // Only look at vertices near the road: the road's bounding box plus the reach.
        var box = AABB.empty
        var widest: Float = 0
        for (index, position) in road.spline.positions.enumerated() {
            box.expand(toInclude: position)
            widest = max(widest, road.widths[index])
        }
        let reach = widest * 0.5 + shoulder + blend
        let minColumn = max(0, Int(((box.min.x - reach + halfSize) / cellSize).rounded(.down)))
        let maxColumn = min(resolution - 1, Int(((box.max.x + reach + halfSize) / cellSize).rounded(.up)))
        let minRow = max(0, Int(((box.min.z - reach + halfSize) / cellSize).rounded(.down)))
        let maxRow = min(resolution - 1, Int(((box.max.z + reach + halfSize) / cellSize).rounded(.up)))
        guard minColumn <= maxColumn, minRow <= maxRow else { return nil }

        var touched: TerrainVertexRange?
        for row in minRow...maxRow {
            for column in minColumn...maxColumn {
                let x = worldX(column)
                let z = worldZ(row)
                let slot = index(x: column, z: row)
                guard let hit = road.nearest(to: Vec3(x, heights[slot], z)) else { continue }

                let half = hit.frame.width * 0.5
                let flatReach = half + shoulder
                let distance = hit.horizontalDistance
                guard distance < flatReach + blend else { continue }

                // The road's surface height at the nearest edge, kept just below the road.
                let clampedLateral = clamp(hit.lateral, -half, half)
                let target = hit.frame.position.y - clampedLateral * tan(hit.frame.bank) - 0.15

                let weight = distance <= flatReach ? 1 : 1 - smoothstep(flatReach, flatReach + blend, distance)
                heights[slot] = lerp(heights[slot], target, weight)

                let vertex = TerrainVertexRange(columns: column...column, rows: row...row)
                touched = touched.map { $0.union(vertex) } ?? vertex
            }
        }
        return touched
    }
}
