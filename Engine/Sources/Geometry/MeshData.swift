/// Meshes in memory, before they go to the GPU.
///
/// Everything that gets drawn (terrain, roads, props) is first built as `MeshData` on
/// the CPU. That keeps the building code simple to test: no GPU is needed to check
/// that a road has the right number of triangles.

import Foundation
import simd

/// One vertex. The layout is chosen to match the Metal shader's struct exactly:
/// position at byte 0, normal at 16, uv at 32, colour at 48, 64 bytes in total.
public struct MeshVertex: Sendable, Equatable {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    /// Texture coordinates. Roads store (across 0...1, metres along the road) here.
    public var uv: SIMD2<Float>
    /// Surface colour. Terrain stores its four paint weights here instead.
    public var color: SIMD4<Float>

    public init(position: SIMD3<Float>, normal: SIMD3<Float>,
                uv: SIMD2<Float> = .zero, color: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1)) {
        self.position = position
        self.normal = normal
        self.uv = uv
        self.color = color
    }
}

/// A triangle mesh. Triangles are counter-clockwise when seen from the front.
public struct MeshData: Sendable, Equatable {
    public var vertices: [MeshVertex] = []
    public var indices: [UInt32] = []

    public init() {}

    public init(vertices: [MeshVertex], indices: [UInt32]) {
        self.vertices = vertices
        self.indices = indices
    }

    public var isEmpty: Bool { indices.isEmpty }

    public var triangleCount: Int { indices.count / 3 }

    /// Whether the index list is a whole number of triangles and every index points at
    /// a real vertex.
    public var isValid: Bool {
        guard indices.count % 3 == 0 else { return false }
        let count = UInt32(vertices.count)
        return indices.allSatisfy { $0 < count }
    }

    /// The box around all vertices.
    public var bounds: AABB {
        var box = AABB.empty
        for vertex in vertices {
            box.expand(toInclude: Vec3(vertex.position))
        }
        return box
    }

    /// Adds another mesh to this one.
    public mutating func append(_ other: MeshData) {
        let base = UInt32(vertices.count)
        vertices.append(contentsOf: other.vertices)
        indices.append(contentsOf: other.indices.map { $0 + base })
    }

    /// Adds another mesh after moving it with `transform`.
    public mutating func append(_ other: MeshData, transform: Mat4) {
        let base = UInt32(vertices.count)
        let normalMatrix = transform.normalMatrix ?? Mat3.identity
        for vertex in other.vertices {
            var moved = vertex
            moved.position = transform.transformPoint(Vec3(vertex.position)).components
            moved.normal = (normalMatrix * Vec3(vertex.normal)).normalized.components
            vertices.append(moved)
        }
        indices.append(contentsOf: other.indices.map { $0 + base })
    }

    /// Produces a lighter LOD mesh by clustering nearby vertices into a 3D spatial grid.
    ///
    /// When `preserveUVSeams` is true, vertices at substantially different UVs remain
    /// separate so textured and cutout foliage assets keep crisp UV mapping.
    public func simplified(
        gridResolution: Int = 24,
        preserveUVSeams: Bool = true,
        uvBuckets: Int = 8
    ) -> MeshData {
        guard gridResolution >= 4, triangleCount > 24 else { return self }
        let box = bounds
        let span = box.size
        let longest = max(span.x, span.y, span.z)
        guard longest > 1e-6 else { return self }

        let cellSize = longest / Float(gridResolution)
        let invCell = 1.0 / cellSize
        let uvScale = Float(max(1, uvBuckets))

        struct CellKey: Hashable {
            var x: Int32
            var y: Int32
            var z: Int32
            var uvx: Int16
            var uvy: Int16
        }

        struct Accumulator {
            var posSum = SIMD3<Float>.zero
            var normSum = SIMD3<Float>.zero
            var uvSum = SIMD2<Float>.zero
            var colorSum = SIMD4<Float>.zero
            var count: Float = 0
        }

        var cellToIndex: [CellKey: UInt32] = [:]
        var accumulators: [Accumulator] = []
        var remap = [UInt32](repeating: 0, count: vertices.count)
        cellToIndex.reserveCapacity(vertices.count / 2)
        accumulators.reserveCapacity(vertices.count / 2)

        for (i, v) in vertices.enumerated() {
            let rel = (Vec3(v.position) - box.min).components * invCell
            let uvx = preserveUVSeams ? Int16(clamping: Int((v.uv.x * uvScale).rounded(.down))) : 0
            let uvy = preserveUVSeams ? Int16(clamping: Int((v.uv.y * uvScale).rounded(.down))) : 0
            let key = CellKey(
                x: Int32(clamping: Int(rel.x.rounded(.down))),
                y: Int32(clamping: Int(rel.y.rounded(.down))),
                z: Int32(clamping: Int(rel.z.rounded(.down))),
                uvx: uvx,
                uvy: uvy
            )
            let outIndex: UInt32
            if let existing = cellToIndex[key] {
                outIndex = existing
            } else {
                outIndex = UInt32(accumulators.count)
                cellToIndex[key] = outIndex
                accumulators.append(Accumulator())
            }
            let idx = Int(outIndex)
            accumulators[idx].posSum += v.position
            accumulators[idx].normSum += v.normal
            accumulators[idx].uvSum += v.uv
            accumulators[idx].colorSum += v.color
            accumulators[idx].count += 1
            remap[i] = outIndex
        }

        var outVertices: [MeshVertex] = []
        outVertices.reserveCapacity(accumulators.count)
        for acc in accumulators {
            let inv = 1.0 / max(acc.count, 1)
            let pos = acc.posSum * inv
            let nLen = simd_length(acc.normSum)
            let norm = nLen > 1e-6 ? (acc.normSum / nLen) : SIMD3<Float>(0, 1, 0)
            outVertices.append(MeshVertex(
                position: pos,
                normal: norm,
                uv: acc.uvSum * inv,
                color: acc.colorSum * inv
            ))
        }

        var outIndices: [UInt32] = []
        outIndices.reserveCapacity(indices.count)
        for triStart in stride(from: 0, to: indices.count - (indices.count % 3), by: 3) {
            let a = remap[Int(indices[triStart])]
            let b = remap[Int(indices[triStart + 1])]
            let c = remap[Int(indices[triStart + 2])]
            if a != b && b != c && a != c {
                outIndices.append(a)
                outIndices.append(b)
                outIndices.append(c)
            }
        }

        guard !outIndices.isEmpty, outIndices.count < indices.count else { return self }
        let result = MeshData(vertices: outVertices, indices: outIndices)
        return result.isValid ? result : self
    }

    /// The size of one vertex in bytes. Must stay 64 to match the shader.
    public static var vertexStride: Int { MemoryLayout<MeshVertex>.stride }
}
