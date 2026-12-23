/// Brushes for sculpting and painting the terrain.
///
/// A brush "dab" affects every vertex inside a circle. Strength fades towards the
/// circle's edge, and everything is scaled by the time since the last dab, so a brush
/// held still for a second does the same work whether the editor runs at 30 or 120
/// frames per second.

import Foundation

public enum TerrainBrushKind: String, Sendable, CaseIterable, Codable {
    case raise
    case lower
    case smooth
    case flatten
    case noise
    case paint

    public var name: String {
        switch self {
        case .raise: "Raise"
        case .lower: "Lower"
        case .smooth: "Smooth"
        case .flatten: "Flatten"
        case .noise: "Noise"
        case .paint: "Paint"
        }
    }
}

public struct TerrainBrush: Sendable, Equatable {
    public var kind: TerrainBrushKind
    /// Radius of the circle in metres.
    public var radius: Float
    /// How hard the brush works, from 0 to 1.
    public var strength: Float
    /// How soft the edge is: 0 is a hard edge, 1 fades from the very centre.
    public var falloff: Float
    /// The layer the paint brush applies.
    public var layer: TerrainLayer
    /// Seed for the noise brush.
    public var seed: UInt32

    public init(kind: TerrainBrushKind = .raise, radius: Float = 20, strength: Float = 0.5,
                falloff: Float = 0.6, layer: TerrainLayer = .grass, seed: UInt32 = 1) {
        self.kind = kind
        self.radius = radius
        self.strength = strength
        self.falloff = falloff
        self.layer = layer
        self.seed = seed
    }

    /// How strongly the brush affects a point `distance` from its centre, from 0 to 1.
    public func weight(atDistance distance: Float) -> Float {
        guard radius > 0, distance < radius else { return 0 }
        let inner = radius * (1 - saturate(falloff))
        if distance <= inner { return 1 }
        return 1 - smoothstep(inner, radius, distance)
    }
}

public extension TerrainField {
    /// Applies one dab of a brush.
    ///
    /// - Parameters:
    ///   - flattenHeight: for the flatten brush, the height to level towards.
    ///   - deltaTime: seconds since the previous dab.
    /// - Returns: the vertices that were touched, or nil if none were.
    @discardableResult
    mutating func apply(
        _ brush: TerrainBrush, atX x: Float, z: Float, deltaTime: Float, flattenHeight: Float? = nil
    ) -> TerrainVertexRange? {
        guard brush.radius > 0, deltaTime > 0 else { return nil }

        let minColumn = max(0, Int(((x - brush.radius + halfSize) / cellSize).rounded(.down)))
        let maxColumn = min(resolution - 1, Int(((x + brush.radius + halfSize) / cellSize).rounded(.up)))
        let minRow = max(0, Int(((z - brush.radius + halfSize) / cellSize).rounded(.down)))
        let maxRow = min(resolution - 1, Int(((z + brush.radius + halfSize) / cellSize).rounded(.up)))
        guard minColumn <= maxColumn, minRow <= maxRow else { return nil }

        // Smoothing reads neighbours, so read from a copy to avoid a directional smear.
        let source = brush.kind == .smooth ? heights : []
        let target = flattenHeight ?? height(x: x, z: z)
        var touched = false

        for row in minRow...maxRow {
            for column in minColumn...maxColumn {
                let dx = worldX(column) - x
                let dz = worldZ(row) - z
                let weight = brush.weight(atDistance: (dx * dx + dz * dz).squareRoot())
                guard weight > 0 else { continue }
                let slot = index(x: column, z: row)
                touched = true

                switch brush.kind {
                case .raise:
                    heights[slot] += brush.strength * 12 * weight * deltaTime
                case .lower:
                    heights[slot] -= brush.strength * 12 * weight * deltaTime
                case .smooth:
                    var total: Float = 0
                    var count: Float = 0
                    for nz in max(0, row - 1)...min(resolution - 1, row + 1) {
                        for nx in max(0, column - 1)...min(resolution - 1, column + 1) {
                            total += source[index(x: nx, z: nz)]
                            count += 1
                        }
                    }
                    heights[slot] = lerp(heights[slot], total / count, saturate(brush.strength * weight * 10 * deltaTime))
                case .flatten:
                    heights[slot] = lerp(heights[slot], target, saturate(brush.strength * weight * 10 * deltaTime))
                case .noise:
                    let n = TerrainNoise.fractal(x: worldX(column) * 0.08, z: worldZ(row) * 0.08,
                                                 octaves: 3, seed: brush.seed) - 0.5
                    heights[slot] += n * 2 * brush.strength * 8 * weight * deltaTime
                case .paint:
                    paint(layer: brush.layer, at: slot, amount: saturate(brush.strength * weight * 4 * deltaTime))
                }
            }
        }
        return touched ? TerrainVertexRange(columns: minColumn...maxColumn, rows: minRow...maxRow) : nil
    }

    /// Moves a vertex's paint towards one layer, keeping the four weights at 255 in total.
    private mutating func paint(layer: TerrainLayer, at slot: Int, amount: Float) {
        let base = slot * 4
        var weights = (0..<4).map { Float(splat[base + $0]) / 255 }
        for index in 0..<4 {
            let goal: Float = index == layer.rawValue ? 1 : 0
            weights[index] += (goal - weights[index]) * amount
        }
        var bytes = weights.map { UInt8(clamp(($0 * 255).rounded(), 0, 255)) }
        let sum = bytes.reduce(0) { $0 + Int($1) }
        bytes[layer.rawValue] = UInt8(clamp(Int(bytes[layer.rawValue]) + 255 - sum, 0, 255))
        // If clamping left a remainder (rare), give it to the strongest layer.
        let fixed = bytes.reduce(0) { $0 + Int($1) }
        if fixed != 255 {
            let strongest = bytes.indices.max { bytes[$0] < bytes[$1] } ?? 0
            bytes[strongest] = UInt8(clamp(Int(bytes[strongest]) + 255 - fixed, 0, 255))
        }
        for index in 0..<4 { splat[base + index] = bytes[index] }
    }
}
