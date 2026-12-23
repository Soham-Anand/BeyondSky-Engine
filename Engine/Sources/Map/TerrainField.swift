/// The terrain: a square grid of heights plus paint weights.
///
/// The terrain is centred on the world origin and covers `size` x `size` metres. It
/// has `resolution` vertices along each side. Heights are in metres. Each vertex also
/// has four paint weights (grass, rock, sand, dirt) that always add up to 255.

import Foundation

/// The paintable surface layers.
public enum TerrainLayer: Int, Sendable, CaseIterable, Codable {
    case grass = 0
    case rock = 1
    case sand = 2
    case dirt = 3

    public var name: String {
        switch self {
        case .grass: "Grass"
        case .rock: "Rock"
        case .sand: "Sand"
        case .dirt: "Dirt"
        }
    }
}

public struct TerrainField: Sendable, Equatable {
    /// Side length in metres.
    public let size: Float
    /// Vertices along one side.
    public let resolution: Int
    /// Heights in metres, row by row: index = z * resolution + x.
    public var heights: [Float]
    /// Paint weights, four bytes per vertex, in `TerrainLayer` order.
    public var splat: [UInt8]

    /// Creates a flat terrain painted entirely with grass.
    public init(size: Float, resolution: Int, baseHeight: Float = 0) {
        precondition(resolution >= 2, "terrain needs at least 2 vertices per side")
        precondition(size > 0, "terrain size must be positive")
        self.size = size
        self.resolution = resolution
        self.heights = [Float](repeating: baseHeight, count: resolution * resolution)
        var weights = [UInt8](repeating: 0, count: resolution * resolution * 4)
        for vertex in 0..<(resolution * resolution) {
            weights[vertex * 4] = 255
        }
        self.splat = weights
    }

    // MARK: Layout

    /// Distance between neighbouring vertices.
    public var cellSize: Float { size / Float(resolution - 1) }

    /// Half the side length.
    public var halfSize: Float { size * 0.5 }

    /// The number of vertices.
    public var vertexCount: Int { resolution * resolution }

    /// The array index of a vertex.
    @inlinable public func index(x: Int, z: Int) -> Int { z * resolution + x }

    /// The world X of a grid column.
    @inlinable public func worldX(_ column: Int) -> Float { -halfSize + Float(column) * cellSize }

    /// The world Z of a grid row.
    @inlinable public func worldZ(_ row: Int) -> Float { -halfSize + Float(row) * cellSize }

    /// Whether a world position is over the terrain.
    public func contains(x: Float, z: Float) -> Bool {
        x >= -halfSize && x <= halfSize && z >= -halfSize && z <= halfSize
    }

    /// The world position of a vertex.
    public func vertexPosition(x: Int, z: Int) -> Vec3 {
        Vec3(worldX(x), heights[index(x: x, z: z)], worldZ(z))
    }

    // MARK: Sampling

    /// The grid coordinates of a world position, clamped to the terrain.
    func gridCoordinates(x: Float, z: Float) -> (gx: Float, gz: Float) {
        let maxIndex = Float(resolution - 1)
        return (clamp((x + halfSize) / cellSize, 0, maxIndex),
                clamp((z + halfSize) / cellSize, 0, maxIndex))
    }

    /// The terrain height at a world position. Positions outside the terrain use the
    /// nearest edge.
    public func height(x: Float, z: Float) -> Float {
        let (gx, gz) = gridCoordinates(x: x, z: z)
        let ix = min(Int(gx), resolution - 2)
        let iz = min(Int(gz), resolution - 2)
        let fx = gx - Float(ix)
        let fz = gz - Float(iz)

        let h00 = heights[index(x: ix, z: iz)]
        let h10 = heights[index(x: ix + 1, z: iz)]
        let h01 = heights[index(x: ix, z: iz + 1)]
        let h11 = heights[index(x: ix + 1, z: iz + 1)]

        let top = h00 + (h10 - h00) * fx
        let bottom = h01 + (h11 - h01) * fx
        return top + (bottom - top) * fz
    }

    /// The surface normal at a world position.
    public func normal(x: Float, z: Float) -> Vec3 {
        let step = cellSize
        let dx = (height(x: x + step, z: z) - height(x: x - step, z: z)) / (2 * step)
        let dz = (height(x: x, z: z + step) - height(x: x, z: z - step)) / (2 * step)
        return Vec3(-dx, 1, -dz).normalized
    }

    /// The paint weights at a world position, each in `0...1`, adding up to 1.
    public func surfaceWeights(x: Float, z: Float) -> SIMD4<Float> {
        let (gx, gz) = gridCoordinates(x: x, z: z)
        let ix = min(Int(gx), resolution - 2)
        let iz = min(Int(gz), resolution - 2)
        let fx = gx - Float(ix)
        let fz = gz - Float(iz)

        func weights(_ vx: Int, _ vz: Int) -> SIMD4<Float> {
            let base = index(x: vx, z: vz) * 4
            return SIMD4<Float>(Float(splat[base]), Float(splat[base + 1]),
                                Float(splat[base + 2]), Float(splat[base + 3])) / 255
        }

        let top = weights(ix, iz) + (weights(ix + 1, iz) - weights(ix, iz)) * fx
        let bottom = weights(ix, iz + 1) + (weights(ix + 1, iz + 1) - weights(ix, iz + 1)) * fx
        return top + (bottom - top) * fz
    }

    /// The most strongly painted layer at a world position.
    public func dominantLayer(x: Float, z: Float) -> TerrainLayer {
        let weights = surfaceWeights(x: x, z: z)
        var best = 0
        for layer in 1..<4 where weights[layer] > weights[best] {
            best = layer
        }
        return TerrainLayer(rawValue: best) ?? .grass
    }

    /// The smallest and largest heights.
    public var heightRange: ClosedRange<Float> {
        var low = Float.greatestFiniteMagnitude
        var high = -Float.greatestFiniteMagnitude
        for value in heights {
            low = min(low, value)
            high = max(high, value)
        }
        return low...high
    }

    // MARK: Consistency

    /// Whether the arrays match the declared resolution.
    public var isConsistent: Bool {
        heights.count == vertexCount && splat.count == vertexCount * 4
    }
}
