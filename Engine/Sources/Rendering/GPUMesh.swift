/// A mesh that lives on the GPU.

import Foundation
import Metal

public final class GPUMesh: @unchecked Sendable {
    public let vertexBuffer: MTLBuffer
    public let indexBuffer: MTLBuffer
    public let indexCount: Int
    public let vertexCount: Int
    public let bounds: AABB

    /// Uploads a mesh. Returns nil if the mesh is empty or invalid, or the GPU is out
    /// of memory.
    public init?(device: MTLDevice, mesh: MeshData, label: String? = nil) {
        guard !mesh.isEmpty, mesh.isValid else { return nil }

        let vertexBytes = mesh.vertices.count * MeshData.vertexStride
        let indexBytes = mesh.indices.count * MemoryLayout<UInt32>.stride
        guard let vertices = mesh.vertices.withUnsafeBytes({
                  device.makeBuffer(bytes: $0.baseAddress!, length: vertexBytes, options: .storageModeShared)
              }),
              let indices = mesh.indices.withUnsafeBytes({
                  device.makeBuffer(bytes: $0.baseAddress!, length: indexBytes, options: .storageModeShared)
              })
        else { return nil }

        vertices.label = label.map { "\($0) vertices" }
        indices.label = label.map { "\($0) indices" }
        vertexBuffer = vertices
        indexBuffer = indices
        indexCount = mesh.indices.count
        vertexCount = mesh.vertices.count
        bounds = mesh.bounds
    }
}
