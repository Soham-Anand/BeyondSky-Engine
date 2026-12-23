import Foundation
import Testing
@testable import BeyondSky

/// Whether every triangle faces away from `center` (true for convex shapes).
private func facesOutward(_ mesh: MeshData, from center: Vec3) -> Bool {
    for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
        let a = Vec3(mesh.vertices[Int(mesh.indices[triangle])].position)
        let b = Vec3(mesh.vertices[Int(mesh.indices[triangle + 1])].position)
        let c = Vec3(mesh.vertices[Int(mesh.indices[triangle + 2])].position)
        let normal = Vec3.cross(b - a, c - a)
        if normal.lengthSquared < 1e-12 { continue } // a degenerate sliver at a pole
        let centroid = (a + b + c) / 3
        if Vec3.dot(normal.normalized, (centroid - center).normalized) <= 0 { return false }
    }
    return true
}

@Suite("Mesh building")
struct MeshBuilderTests {
    @Test func vertexLayoutMatchesTheShader() {
        #expect(MemoryLayout<MeshVertex>.stride == 64)
        #expect(MemoryLayout<MeshVertex>.offset(of: \.position) == 0)
        #expect(MemoryLayout<MeshVertex>.offset(of: \.normal) == 16)
        #expect(MemoryLayout<MeshVertex>.offset(of: \.uv) == 32)
        #expect(MemoryLayout<MeshVertex>.offset(of: \.color) == 48)
    }

    @Test func boxFacesPointOutward() {
        var builder = MeshBuilder()
        builder.addBox(center: Vec3(1, 2, 3), size: Vec3(2, 4, 6), color: SIMD4<Float>(1, 1, 1, 1))
        #expect(builder.mesh.isValid)
        #expect(builder.mesh.triangleCount == 12)
        #expect(facesOutward(builder.mesh, from: Vec3(1, 2, 3)))
    }

    @Test func rotatedBoxStillFacesOutward() {
        var builder = MeshBuilder()
        builder.addBox(center: .zero, size: Vec3(1, 2, 3),
                       rotation: Quat(axis: Vec3(1, 1, 0), angle: 0.9), color: SIMD4<Float>(1, 1, 1, 1))
        #expect(facesOutward(builder.mesh, from: .zero))
    }

    @Test func boxStoredNormalsMatchTheWinding() {
        var builder = MeshBuilder()
        builder.addBox(center: .zero, size: Vec3(2, 2, 2), color: SIMD4<Float>(1, 1, 1, 1))
        let mesh = builder.mesh
        for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[triangle])]
            let b = mesh.vertices[Int(mesh.indices[triangle + 1])]
            let c = mesh.vertices[Int(mesh.indices[triangle + 2])]
            let geometric = Vec3.cross(Vec3(b.position) - Vec3(a.position),
                                       Vec3(c.position) - Vec3(a.position)).normalized
            #expect(Vec3.dot(geometric, Vec3(a.normal)) > 0.99)
        }
    }

    @Test func cylinderFacesPointOutward() {
        var builder = MeshBuilder()
        builder.addFrustum(base: Vec3(0, -1, 0), axis: .up, length: 2, baseRadius: 1, topRadius: 1,
                           segments: 12, color: SIMD4<Float>(1, 1, 1, 1))
        #expect(builder.mesh.isValid)
        #expect(facesOutward(builder.mesh, from: .zero))
    }

    @Test func tiltedConeFacesOutward() {
        var builder = MeshBuilder()
        builder.addFrustum(base: .zero, axis: Vec3(1, 1, 0), length: 3, baseRadius: 1, topRadius: 0,
                           segments: 10, color: SIMD4<Float>(1, 1, 1, 1))
        // The cone's own centre of mass is a quarter of the way up from the base.
        let axis = Vec3(1, 1, 0).normalized
        #expect(facesOutward(builder.mesh, from: axis * 0.75))
    }

    @Test func sphereFacesPointOutward() {
        var builder = MeshBuilder()
        builder.addSphere(center: Vec3(2, 0, 0), radius: Vec3(1, 1, 1), segments: 10, rings: 6,
                          color: SIMD4<Float>(1, 1, 1, 1))
        #expect(builder.mesh.isValid)
        #expect(facesOutward(builder.mesh, from: Vec3(2, 0, 0)))
    }

    @Test func appendingMovesAndKeepsIndicesValid() {
        var cube = MeshBuilder()
        cube.addBox(center: .zero, size: Vec3(2, 2, 2), color: SIMD4<Float>(1, 1, 1, 1))

        var combined = MeshData()
        combined.append(cube.mesh)
        combined.append(cube.mesh, transform: Mat4.translation(Vec3(10, 0, 0)))
        #expect(combined.isValid)
        #expect(combined.vertices.count == cube.mesh.vertices.count * 2)
        #expect(approxEqual(combined.bounds.max.x, 11, tolerance: 1e-4))
        #expect(approxEqual(combined.bounds.min.x, -1, tolerance: 1e-4))
    }
}

@Suite("Procedural assets")
struct ProceduralAssetTests {
    @Test func everyBuiltInAssetBuildsAValidMesh() throws {
        for id in ProceduralAssets.all {
            for variant in 0..<ProceduralAssets.variantCount {
                let mesh = try #require(ProceduralAssets.mesh(for: id, variant: variant), "\(id) variant \(variant)")
                #expect(mesh.isValid, "\(id) is valid")
                #expect(!mesh.isEmpty, "\(id) is not empty")
                #expect(mesh.vertices.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite })
            }
        }
    }

    @Test func theSameVariantIsAlwaysTheSameMesh() {
        #expect(ProceduralAssets.mesh(for: ProceduralAssets.rock, variant: 2)
                == ProceduralAssets.mesh(for: ProceduralAssets.rock, variant: 2))
        #expect(ProceduralAssets.mesh(for: ProceduralAssets.pine, variant: 1)
                == ProceduralAssets.mesh(for: ProceduralAssets.pine, variant: 1))
    }

    @Test func variantsLookDifferent() {
        #expect(ProceduralAssets.mesh(for: ProceduralAssets.rock, variant: 0)
                != ProceduralAssets.mesh(for: ProceduralAssets.rock, variant: 1))
        #expect(ProceduralAssets.mesh(for: ProceduralAssets.palm, variant: 0)
                != ProceduralAssets.mesh(for: ProceduralAssets.palm, variant: 3))
    }

    @Test func unknownAssetsHaveNoBuiltInMesh() {
        #expect(ProceduralAssets.mesh(for: "model:Models/car.usdz") == nil)
        #expect(!ProceduralAssets.isBuiltin("model:Models/car.usdz"))
    }

    @Test func seedsPickVariantsInRange() {
        for seed: UInt64 in [0, 1, 7, 12345, UInt64.max] {
            let variant = ProceduralAssets.variant(forSeed: seed)
            #expect(variant >= 0 && variant < ProceduralAssets.variantCount)
        }
    }

    @Test func carSitsOnTheGround() throws {
        let car = try #require(ProceduralAssets.mesh(for: ProceduralAssets.car))
        #expect(approxEqual(car.bounds.min.y, 0, tolerance: 0.05))
        #expect(car.bounds.size.z > car.bounds.size.x) // longer than wide
    }

    @Test func meshSimplificationReducesTriangleCountCleanly() {
        var builder = MeshBuilder()
        builder.addSphere(center: .zero, radius: Vec3(2, 2, 2), segments: 24, rings: 16,
                          color: SIMD4<Float>(0.5, 0.5, 0.5, 1))
        let dense = builder.mesh
        let lod = dense.simplified(gridResolution: 8, preserveUVSeams: false)
        #expect(lod.isValid)
        #expect(lod.triangleCount > 0)
        #expect(lod.triangleCount < dense.triangleCount)
    }
}

@Suite("Terrain meshes")
struct TerrainMeshTests {
    @Test func chunkCountCoversTheWholeTerrain() {
        #expect(TerrainMeshBuilder.chunkCount(for: TerrainField(size: 100, resolution: 65)) == 2)
        #expect(TerrainMeshBuilder.chunkCount(for: TerrainField(size: 100, resolution: 33)) == 1)
        #expect(TerrainMeshBuilder.chunkCount(for: TerrainField(size: 100, resolution: 100)) == 4)
        #expect(TerrainMeshBuilder.allChunks(for: TerrainField(size: 100, resolution: 65)).count == 4)
    }

    @Test func flatTerrainFacesUp() {
        let terrain = TerrainField(size: 100, resolution: 65, baseHeight: 4)
        for chunk in TerrainMeshBuilder.allChunks(for: terrain) {
            let mesh = TerrainMeshBuilder.buildChunk(terrain, chunk: chunk)
            #expect(mesh.isValid)
            #expect(mesh.vertices.allSatisfy { $0.normal.y > 0.999 })
            for triangle in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = Vec3(mesh.vertices[Int(mesh.indices[triangle])].position)
                let b = Vec3(mesh.vertices[Int(mesh.indices[triangle + 1])].position)
                let c = Vec3(mesh.vertices[Int(mesh.indices[triangle + 2])].position)
                #expect(Vec3.cross(b - a, c - a).y > 0)
            }
        }
    }

    @Test func chunksCoverEveryCellExactlyOnce() {
        let terrain = TerrainField(size: 100, resolution: 100)
        let triangles = TerrainMeshBuilder.allChunks(for: terrain).reduce(0) {
            $0 + TerrainMeshBuilder.buildChunk(terrain, chunk: $1).triangleCount
        }
        #expect(triangles == 99 * 99 * 2)
    }

    @Test func verticesMatchTheHeightField() {
        var terrain = TerrainField(size: 64, resolution: 65)
        terrain.heights[terrain.index(x: 10, z: 12)] = 9
        let mesh = TerrainMeshBuilder.buildChunk(terrain, chunk: TerrainChunkID(x: 0, z: 0))
        let expected = terrain.vertexPosition(x: 10, z: 12)
        let found = mesh.vertices.contains { Vec3.distance(Vec3($0.position), expected) < 1e-4 }
        #expect(found)
    }

    @Test func neighbouringChunksShareTheirBorderExactly() {
        var terrain = TerrainField(size: 100, resolution: 65)
        for index in terrain.heights.indices {
            terrain.heights[index] = Float((index * 37) % 11) * 0.3
        }
        let left = TerrainMeshBuilder.buildChunk(terrain, chunk: TerrainChunkID(x: 0, z: 0))
        let right = TerrainMeshBuilder.buildChunk(terrain, chunk: TerrainChunkID(x: 1, z: 0))
        let border = terrain.worldX(32)
        let leftBorder = left.vertices.filter { abs($0.position.x - border) < 1e-4 }
        let rightBorder = right.vertices.filter { abs($0.position.x - border) < 1e-4 }
        #expect(leftBorder.count == 33)
        #expect(rightBorder.count == 33)
        for vertex in leftBorder {
            let twin = rightBorder.first { abs($0.position.z - vertex.position.z) < 1e-4 }
            #expect(twin?.position == vertex.position)
            #expect(twin?.normal == vertex.normal)
        }
    }

    @Test func paintWeightsGoIntoTheVertexColour() {
        var terrain = TerrainField(size: 32, resolution: 33)
        let base = terrain.index(x: 5, z: 5) * 4
        terrain.splat[base] = 0
        terrain.splat[base + 2] = 255
        let mesh = TerrainMeshBuilder.buildChunk(terrain, chunk: TerrainChunkID(x: 0, z: 0))
        let vertex = mesh.vertices[5 * 33 + 5]
        #expect(vertex.color == SIMD4<Float>(0, 0, 1, 0))
    }

    @Test func touchedChunksIncludeBorderNeighbours() {
        let terrain = TerrainField(size: 100, resolution: 129) // 4 x 4 chunks
        // A vertex strictly inside one chunk touches only that chunk.
        let inside = TerrainMeshBuilder.chunks(touching: 50...50, rows: 50...50, in: terrain)
        #expect(inside == [TerrainChunkID(x: 1, z: 1)])
        // A vertex on the border between chunks touches all neighbours that share it.
        let border = TerrainMeshBuilder.chunks(touching: 64...64, rows: 10...10, in: terrain)
        #expect(border.contains(TerrainChunkID(x: 1, z: 0)))
        #expect(border.contains(TerrainChunkID(x: 2, z: 0)))
        // The whole terrain touches every chunk.
        let all = TerrainMeshBuilder.chunks(touching: 0...128, rows: 0...128, in: terrain)
        #expect(all.count == 16)
    }
}
