/// Simple lines and solid shapes for tools: selection boxes, gizmos, brush circles.
///
/// Fill a `DebugDraw` during the frame and hand it to the renderer. "Overlay" shapes
/// are drawn on top of everything; the others are hidden by the scene in front of them.

import Foundation

/// One point of a debug shape. 32 bytes, matching the shader.
public struct DebugVertex: Sendable, Equatable {
    public var position: SIMD3<Float>
    public var color: SIMD4<Float>

    public init(position: SIMD3<Float>, color: SIMD4<Float>) {
        self.position = position
        self.color = color
    }
}

public struct DebugDraw: Sendable {
    public private(set) var lines: [DebugVertex] = []
    public private(set) var triangles: [DebugVertex] = []
    public private(set) var overlayLines: [DebugVertex] = []
    public private(set) var overlayTriangles: [DebugVertex] = []

    public init() {}

    public var isEmpty: Bool {
        lines.isEmpty && triangles.isEmpty && overlayLines.isEmpty && overlayTriangles.isEmpty
    }

    public mutating func clear() {
        lines.removeAll(keepingCapacity: true)
        triangles.removeAll(keepingCapacity: true)
        overlayLines.removeAll(keepingCapacity: true)
        overlayTriangles.removeAll(keepingCapacity: true)
    }

    // MARK: Lines

    public mutating func line(_ a: Vec3, _ b: Vec3, color: SIMD4<Float>, overlay: Bool = false) {
        let pair = [DebugVertex(position: a.components, color: color),
                    DebugVertex(position: b.components, color: color)]
        if overlay { overlayLines.append(contentsOf: pair) } else { lines.append(contentsOf: pair) }
    }

    public mutating func polyline(_ points: [Vec3], closed: Bool = false, color: SIMD4<Float>,
                                  overlay: Bool = false) {
        guard points.count >= 2 else { return }
        for index in 0..<(points.count - 1) {
            line(points[index], points[index + 1], color: color, overlay: overlay)
        }
        if closed { line(points[points.count - 1], points[0], color: color, overlay: overlay) }
    }

    /// A circle lying in the plane perpendicular to `normal`.
    public mutating func circle(center: Vec3, normal: Vec3, radius: Float, color: SIMD4<Float>,
                                segments: Int = 48, overlay: Bool = false) {
        let (u, v) = MeshBuilder.basis(for: normal.normalized)
        var points: [Vec3] = []
        for index in 0..<max(3, segments) {
            let angle = Float(index) / Float(max(3, segments)) * 2 * .pi
            points.append(center + (u * cos(angle) + v * sin(angle)) * radius)
        }
        polyline(points, closed: true, color: color, overlay: overlay)
    }

    /// The edges of an axis-aligned box.
    public mutating func box(_ box: AABB, color: SIMD4<Float>, overlay: Bool = false) {
        wireBox(center: box.center, halfExtents: box.halfExtents, xAxis: .right, yAxis: .up,
                zAxis: Vec3(0, 0, 1), color: color, overlay: overlay)
    }

    /// The edges of a box turned by a rotation.
    public mutating func box(center: Vec3, halfExtents: Vec3, rotation: Quat, color: SIMD4<Float>,
                             overlay: Bool = false) {
        wireBox(center: center, halfExtents: halfExtents, xAxis: rotation.rotate(.right),
                yAxis: rotation.rotate(.up), zAxis: rotation.rotate(Vec3(0, 0, 1)),
                color: color, overlay: overlay)
    }

    private mutating func wireBox(center: Vec3, halfExtents h: Vec3, xAxis: Vec3, yAxis: Vec3,
                                  zAxis: Vec3, color: SIMD4<Float>, overlay: Bool) {
        func corner(_ sx: Float, _ sy: Float, _ sz: Float) -> Vec3 {
            center + xAxis * (h.x * sx) + yAxis * (h.y * sy) + zAxis * (h.z * sz)
        }
        let c = [corner(-1, -1, -1), corner(1, -1, -1), corner(1, 1, -1), corner(-1, 1, -1),
                 corner(-1, -1, 1), corner(1, -1, 1), corner(1, 1, 1), corner(-1, 1, 1)]
        let edges = [(0, 1), (1, 2), (2, 3), (3, 0), (4, 5), (5, 6), (6, 7), (7, 4),
                     (0, 4), (1, 5), (2, 6), (3, 7)]
        for (a, b) in edges { line(c[a], c[b], color: color, overlay: overlay) }
    }

    // MARK: Solid shapes

    public mutating func triangle(_ a: Vec3, _ b: Vec3, _ c: Vec3, color: SIMD4<Float>, overlay: Bool = false) {
        let corners = [DebugVertex(position: a.components, color: color),
                       DebugVertex(position: b.components, color: color),
                       DebugVertex(position: c.components, color: color)]
        if overlay { overlayTriangles.append(contentsOf: corners) } else { triangles.append(contentsOf: corners) }
    }

    /// Adds every triangle of a mesh in one flat colour.
    public mutating func solid(_ mesh: MeshData, color: SIMD4<Float>, overlay: Bool = false) {
        for triangleStart in stride(from: 0, to: mesh.indices.count, by: 3) {
            triangle(Vec3(mesh.vertices[Int(mesh.indices[triangleStart])].position),
                     Vec3(mesh.vertices[Int(mesh.indices[triangleStart + 1])].position),
                     Vec3(mesh.vertices[Int(mesh.indices[triangleStart + 2])].position),
                     color: color, overlay: overlay)
        }
    }

    /// A solid box whose sides line up with the given axes.
    public mutating func solidBox(center: Vec3, size: Vec3, xAxis: Vec3 = .right, yAxis: Vec3 = .up,
                                  zAxis: Vec3 = Vec3(0, 0, 1), color: SIMD4<Float>, overlay: Bool = false) {
        var builder = MeshBuilder()
        builder.addBox(center: center, size: size, xAxis: xAxis, yAxis: yAxis, zAxis: zAxis, color: color)
        solid(builder.mesh, color: color, overlay: overlay)
    }

    /// An arrow from `start` to `end`: a thin shaft and a cone head.
    public mutating func arrow(from start: Vec3, to end: Vec3, color: SIMD4<Float>, shaftRadius: Float,
                               headLength: Float, headRadius: Float, overlay: Bool = true) {
        let direction = (end - start).normalized
        guard direction != .zero else { return }
        let shaftEnd = end - direction * headLength
        var builder = MeshBuilder()
        builder.addFrustum(base: start, axis: direction, length: max(0, (shaftEnd - start).length),
                           baseRadius: shaftRadius, topRadius: shaftRadius, segments: 8, color: color)
        builder.addFrustum(base: shaftEnd, axis: direction, length: headLength, baseRadius: headRadius,
                           topRadius: 0, segments: 12, color: color)
        solid(builder.mesh, color: color, overlay: overlay)
    }
}
