/// Turns a road into triangles.

import Foundation

public enum RoadMeshBuilder {
    /// How far the road floats above its centre line, to avoid flickering against the
    /// terrain underneath.
    public static let surfaceLift: Float = 0.05

    /// The driving surface. `uv.x` runs 0 to 1 across the road and `uv.y` is the
    /// distance along it in metres, which the shader uses to draw lane markings.
    public static func build(_ geometry: RoadGeometry) -> MeshData {
        guard geometry.isUsable else { return MeshData() }
        let spline = geometry.spline
        let sampleCount = spline.sampleCount
        let ringCount = sampleCount + (geometry.closed ? 1 : 0)

        var mesh = MeshData()
        mesh.vertices.reserveCapacity(ringCount * 2)
        mesh.indices.reserveCapacity(ringCount * 6)

        for ring in 0..<ringCount {
            let sample = ring % sampleCount
            let frame = geometry.frame(atSample: sample)
            let distance = ring == sampleCount ? spline.length : spline.distances[sample]
            let half = frame.width * 0.5
            let center = frame.position + frame.up * surfaceLift
            let surfaceColor: SIMD4<Float> = switch geometry.surface {
            case .dirt: SIMD4<Float>(0.30, 0.22, 0.15, 0)
            case .rock: SIMD4<Float>(0.32, 0.30, 0.28, 0)
            case .sand: SIMD4<Float>(0.55, 0.47, 0.34, 0)
            default: SIMD4<Float>(1, 1, 1, 1)
            }

            mesh.vertices.append(MeshVertex(
                position: (center - frame.right * half).components, normal: frame.up.components,
                uv: SIMD2<Float>(0, distance), color: surfaceColor))
            mesh.vertices.append(MeshVertex(
                position: (center + frame.right * half).components, normal: frame.up.components,
                uv: SIMD2<Float>(1, distance), color: surfaceColor))
        }

        for ring in 0..<(ringCount - 1) {
            let l0 = UInt32(ring * 2)
            let r0 = l0 + 1
            let l1 = l0 + 2
            let r1 = l0 + 3
            mesh.indices.append(contentsOf: [l0, r0, l1, r0, r1, l1])
        }
        return mesh
    }

    /// Guard rails along both edges: posts every few metres joined by a rail.
    public static func buildBarriers(
        _ geometry: RoadGeometry, edgeOffset: Float = 0.7, spacing: Float = 4
    ) -> MeshData {
        guard geometry.isUsable else { return MeshData() }

        let length = geometry.length
        let postCount = geometry.closed
            ? max(3, Int((length / spacing).rounded()))
            : max(2, Int((length / spacing).rounded(.down)) + 1)
        let step = geometry.closed ? length / Float(postCount) : length / Float(postCount - 1)

        let railColor = SIMD4<Float>(0.80, 0.81, 0.84, 1)
        let postColor = SIMD4<Float>(0.35, 0.36, 0.40, 1)
        var builder = MeshBuilder()

        for side: Float in [-1, 1] {
            var points: [(position: Vec3, frame: RoadFrame)] = []
            for index in 0..<postCount {
                let frame = geometry.frame(atDistance: Float(index) * step)
                let sideways = side * (frame.width * 0.5 + edgeOffset)
                // Follow the ground height of a banked road at that sideways spot.
                let position = frame.position + frame.right * sideways
                points.append((position, frame))
            }

            for index in 0..<postCount {
                let (position, frame) = points[index]
                builder.addBox(center: position + frame.up * 0.4, size: Vec3(0.14, 0.8, 0.14),
                               xAxis: frame.right, yAxis: frame.up, zAxis: -frame.forward,
                               color: postColor)

                let nextIndex = index + 1
                guard nextIndex < postCount || geometry.closed else { continue }
                let next = points[nextIndex % postCount].position
                let along = next - position
                let railLength = along.length
                guard railLength > 1e-3 else { continue }

                let z = along / railLength
                let y0 = frame.up
                let x = Vec3.cross(y0, z).normalized
                let y = Vec3.cross(z, x).normalized
                builder.addBox(center: (position + next) * 0.5 + y * 0.62,
                               size: Vec3(0.06, 0.3, railLength),
                               xAxis: x, yAxis: y, zAxis: z, color: railColor)
            }
        }
        return builder.mesh
    }
}
