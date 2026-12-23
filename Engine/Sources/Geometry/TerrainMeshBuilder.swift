/// Turns the terrain grid into triangles, one chunk at a time.
///
/// The terrain is cut into square chunks so that editing a small area only rebuilds
/// and re-uploads the chunks it touched.

import Foundation

/// Identifies one square piece of the terrain.
public struct TerrainChunkID: Hashable, Sendable {
    public var x: Int
    public var z: Int

    public init(x: Int, z: Int) {
        self.x = x
        self.z = z
    }
}

public enum TerrainMeshBuilder {
    /// How many grid cells wide a chunk is.
    public static let chunkCells = 32

    /// How many chunks there are along each side.
    public static func chunkCount(for terrain: TerrainField) -> Int {
        (terrain.resolution - 1 + chunkCells - 1) / chunkCells
    }

    /// Every chunk of the terrain.
    public static func allChunks(for terrain: TerrainField) -> [TerrainChunkID] {
        let count = chunkCount(for: terrain)
        var chunks: [TerrainChunkID] = []
        for z in 0..<count {
            for x in 0..<count {
                chunks.append(TerrainChunkID(x: x, z: z))
            }
        }
        return chunks
    }

    /// The chunks that contain any vertex in a range of grid columns and rows.
    ///
    /// A vertex on a chunk border belongs to both neighbouring chunks, and normals
    /// depend on neighbouring vertices, so the range is widened by one vertex.
    public static func chunks(
        touching columns: ClosedRange<Int>, rows: ClosedRange<Int>, in terrain: TerrainField
    ) -> [TerrainChunkID] {
        let count = chunkCount(for: terrain)
        let maxIndex = terrain.resolution - 1
        let firstColumn = max(0, columns.lowerBound - 1)
        let lastColumn = min(maxIndex, columns.upperBound + 1)
        let firstRow = max(0, rows.lowerBound - 1)
        let lastRow = min(maxIndex, rows.upperBound + 1)

        // A cell belongs to chunk floor(index / chunkCells); a border vertex also
        // touches the chunk before it.
        let x0 = max(0, (firstColumn - 1) / chunkCells)
        let x1 = min(count - 1, lastColumn / chunkCells)
        let z0 = max(0, (firstRow - 1) / chunkCells)
        let z1 = min(count - 1, lastRow / chunkCells)

        var result: [TerrainChunkID] = []
        guard x0 <= x1, z0 <= z1 else { return result }
        for z in z0...z1 {
            for x in x0...x1 {
                result.append(TerrainChunkID(x: x, z: z))
            }
        }
        return result
    }

    /// Builds the mesh of one chunk, in world coordinates.
    public static func buildChunk(_ terrain: TerrainField, chunk: TerrainChunkID) -> MeshData {
        let resolution = terrain.resolution
        let firstColumn = chunk.x * chunkCells
        let firstRow = chunk.z * chunkCells
        guard firstColumn < resolution - 1, firstRow < resolution - 1 else { return MeshData() }
        let lastColumn = min(firstColumn + chunkCells, resolution - 1)
        let lastRow = min(firstRow + chunkCells, resolution - 1)
        let columns = lastColumn - firstColumn + 1
        let rows = lastRow - firstRow + 1

        var mesh = MeshData()
        mesh.vertices.reserveCapacity(columns * rows)
        mesh.indices.reserveCapacity((columns - 1) * (rows - 1) * 6)

        let cell = terrain.cellSize
        for row in firstRow...lastRow {
            for column in firstColumn...lastColumn {
                // Normal from the height difference between neighbours, using the whole
                // terrain so chunk borders have no visible seam.
                let left = terrain.heights[terrain.index(x: max(column - 1, 0), z: row)]
                let right = terrain.heights[terrain.index(x: min(column + 1, resolution - 1), z: row)]
                let down = terrain.heights[terrain.index(x: column, z: max(row - 1, 0))]
                let up = terrain.heights[terrain.index(x: column, z: min(row + 1, resolution - 1))]
                let spanX = Float(min(column + 1, resolution - 1) - max(column - 1, 0)) * cell
                let spanZ = Float(min(row + 1, resolution - 1) - max(row - 1, 0)) * cell
                let normal = Vec3(-(right - left) / spanX, 1, -(up - down) / spanZ).normalized

                let position = terrain.vertexPosition(x: column, z: row)
                let base = terrain.index(x: column, z: row) * 4
                let weights = SIMD4<Float>(Float(terrain.splat[base]), Float(terrain.splat[base + 1]),
                                           Float(terrain.splat[base + 2]), Float(terrain.splat[base + 3])) / 255
                mesh.vertices.append(MeshVertex(
                    position: position.components, normal: normal.components,
                    uv: SIMD2<Float>(position.x, position.z), color: weights))
            }
        }

        for row in 0..<(rows - 1) {
            for column in 0..<(columns - 1) {
                let i00 = UInt32(row * columns + column)
                let i10 = i00 + 1
                let i01 = i00 + UInt32(columns)
                let i11 = i01 + 1
                mesh.indices.append(contentsOf: [i00, i01, i10, i10, i01, i11])
            }
        }
        return mesh
    }
}
