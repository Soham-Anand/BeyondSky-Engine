/// Draws simple shapes into a mesh.
///
/// Every shape is made of flat-shaded triangles, which gives the scenery its clean,
/// low-poly look and keeps the code short.

import Foundation

public struct MeshBuilder: Sendable {
    public private(set) var mesh = MeshData()

    public init() {}

    // MARK: Triangles

    /// Adds one flat-shaded triangle. Points are counter-clockwise seen from the front.
    public mutating func addTriangle(_ a: Vec3, _ b: Vec3, _ c: Vec3, color: SIMD4<Float>) {
        let normal = Vec3.cross(b - a, c - a).normalized.components
        let base = UInt32(mesh.vertices.count)
        mesh.vertices.append(MeshVertex(position: a.components, normal: normal, color: color))
        mesh.vertices.append(MeshVertex(position: b.components, normal: normal, color: color))
        mesh.vertices.append(MeshVertex(position: c.components, normal: normal, color: color))
        mesh.indices.append(contentsOf: [base, base + 1, base + 2])
    }

    /// Adds a flat four-sided face. Points are counter-clockwise seen from the front.
    public mutating func addQuad(_ a: Vec3, _ b: Vec3, _ c: Vec3, _ d: Vec3, color: SIMD4<Float>) {
        addTriangle(a, b, c, color: color)
        addTriangle(a, c, d, color: color)
    }

    // MARK: Boxes

    /// Adds a box whose sides line up with the given axes.
    public mutating func addBox(
        center: Vec3, size: Vec3,
        xAxis: Vec3 = .right, yAxis: Vec3 = .up, zAxis: Vec3 = Vec3(0, 0, 1),
        color: SIMD4<Float>
    ) {
        let half = size * 0.5
        // Each face: outward normal, then two in-face axes with u x v = normal, and the
        // half-size along each.
        let faces: [(n: Vec3, u: Vec3, v: Vec3, hn: Float, hu: Float, hv: Float)] = [
            (xAxis, yAxis, zAxis, half.x, half.y, half.z),
            (-xAxis, zAxis, yAxis, half.x, half.z, half.y),
            (yAxis, zAxis, xAxis, half.y, half.z, half.x),
            (-yAxis, xAxis, zAxis, half.y, half.x, half.z),
            (zAxis, xAxis, yAxis, half.z, half.x, half.y),
            (-zAxis, yAxis, xAxis, half.z, half.y, half.x),
        ]
        for face in faces {
            let middle = center + face.n * face.hn
            let u = face.u * face.hu
            let v = face.v * face.hv
            addQuad(middle - u - v, middle + u - v, middle + u + v, middle - u + v, color: color)
        }
    }

    /// Adds a box turned by a rotation.
    public mutating func addBox(center: Vec3, size: Vec3, rotation: Quat, color: SIMD4<Float>) {
        addBox(center: center, size: size,
               xAxis: rotation.rotate(.right), yAxis: rotation.rotate(.up),
               zAxis: rotation.rotate(Vec3(0, 0, 1)), color: color)
    }

    // MARK: Round shapes

    /// Two perpendicular unit vectors that are both perpendicular to `axis`.
    /// `cross(u, v)` points along `axis`.
    static func basis(for axis: Vec3) -> (u: Vec3, v: Vec3) {
        let helper: Vec3 = abs(axis.y) < 0.99 ? .up : .right
        let u = Vec3.cross(helper, axis).normalized
        let v = Vec3.cross(axis, u)
        return (u, v)
    }

    /// Adds a tube, cone or disc-capped cylinder along `axis`.
    ///
    /// A top radius of 0 makes a cone.
    public mutating func addFrustum(
        base: Vec3, axis: Vec3, length: Float,
        baseRadius: Float, topRadius: Float, segments: Int,
        color: SIMD4<Float>, capBase: Bool = true, capTop: Bool = true
    ) {
        let direction = axis.normalized
        let (u, v) = Self.basis(for: direction)
        let top = base + direction * length
        let count = max(3, segments)

        func ring(_ center: Vec3, _ radius: Float, _ index: Int) -> Vec3 {
            let angle = Float(index % count) / Float(count) * 2 * .pi
            return center + (u * cos(angle) + v * sin(angle)) * radius
        }

        for i in 0..<count {
            let b0 = ring(base, baseRadius, i)
            let b1 = ring(base, baseRadius, i + 1)
            if topRadius > 1e-5 {
                let t0 = ring(top, topRadius, i)
                let t1 = ring(top, topRadius, i + 1)
                addQuad(b0, b1, t1, t0, color: color)
                if capTop { addTriangle(top, t0, t1, color: color) }
            } else {
                addTriangle(b0, b1, top, color: color)
            }
            if capBase && baseRadius > 1e-5 {
                addTriangle(base, b1, b0, color: color)
            }
        }
    }

    /// Adds a round ball. `jitter` can nudge each point's distance from the centre,
    /// which turns the ball into a lumpy rock.
    public mutating func addSphere(
        center: Vec3, radius: Vec3, segments: Int, rings: Int, color: SIMD4<Float>,
        jitter: (_ ring: Int, _ segment: Int) -> Float = { _, _ in 1 }
    ) {
        let segmentCount = max(3, segments)
        let ringCount = max(2, rings)

        func point(_ ring: Int, _ segment: Int) -> Vec3 {
            let phi = Float(ring) / Float(ringCount) * .pi
            let theta = Float(segment % segmentCount) / Float(segmentCount) * 2 * .pi
            // Points at the poles and the seam must agree, so jitter by wrapped index.
            let amount = (ring == 0 || ring == ringCount) ? 1 : jitter(ring, segment % segmentCount)
            return center + Vec3(sin(phi) * cos(theta) * radius.x,
                                 cos(phi) * radius.y,
                                 sin(phi) * sin(theta) * radius.z) * amount
        }

        for ring in 0..<ringCount {
            for segment in 0..<segmentCount {
                let p00 = point(ring, segment)
                let p01 = point(ring, segment + 1)
                let p10 = point(ring + 1, segment)
                let p11 = point(ring + 1, segment + 1)
                addTriangle(p00, p01, p10, color: color)
                addTriangle(p01, p11, p10, color: color)
            }
        }
    }
}
