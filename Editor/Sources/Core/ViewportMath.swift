/// The maths behind the viewport: the fly camera, turning a mouse position into a ray,
/// finding what the ray hits, and dragging gizmo handles.

import BeyondSky
import Foundation

// MARK: - Fly camera

/// An Unreal-style free camera: hold the right mouse button to look around, WASD to
/// move, Q and E to go down and up, scroll to change speed.
public struct FlyCamera: Sendable, Equatable {
    public var position: Vec3
    /// Turn left and right, in radians. 0 looks along -Z.
    public var yaw: Float
    /// Look up and down, in radians.
    public var pitch: Float
    /// Metres per second.
    public var speed: Float = 30
    public var fieldOfView: Float = Float(60).degreesToRadians

    public static let speedRange: ClosedRange<Float> = 1...800
    public static let pitchLimit: Float = 1.54

    public init(position: Vec3 = Vec3(0, 60, 160), yaw: Float = 0, pitch: Float = -0.35) {
        self.position = position
        self.yaw = yaw
        self.pitch = pitch
    }

    public var forward: Vec3 {
        Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
    }

    public var right: Vec3 { Vec3(cos(yaw), 0, -sin(yaw)) }

    /// Turns the camera by a mouse movement in points.
    public mutating func look(delta: SIMD2<Float>, sensitivity: Float = 0.0035) {
        yaw -= delta.x * sensitivity
        pitch = clamp(pitch - delta.y * sensitivity, -Self.pitchLimit, Self.pitchLimit)
    }

    /// Orbits around a world-space pivot while keeping the camera the same distance
    /// from it. Trackpad rotation uses this instead of changing the camera in place.
    public mutating func orbit(around pivot: Vec3, yawDelta: Float, pitchDelta: Float) {
        let offset = position - pivot
        let distance = max(offset.length, 0.01)
        let direction = offset / distance
        let orbitYaw = direction.heading + yawDelta
        let orbitPitch = clamp(asin(clamp(direction.y, -1, 1)) + pitchDelta,
                               -Self.pitchLimit, Self.pitchLimit)
        let horizontal = cos(orbitPitch)
        position = pivot + Vec3(-sin(orbitYaw) * horizontal, sin(orbitPitch),
                                -cos(orbitYaw) * horizontal) * distance

        // The orbit angle describes where the camera is around the pivot. The camera
        // itself must look back at the pivot, not away from it.
        let viewDirection = (pivot - position).normalized
        yaw = viewDirection.heading
        pitch = clamp(asin(viewDirection.y), -Self.pitchLimit, Self.pitchLimit)
    }

    /// Moves sideways and vertically in world space, as a viewport pan.
    public mutating func pan(by delta: SIMD2<Float>, scale: Float) {
        position += right * delta.x * scale
        position += Vec3.up * delta.y * scale
    }

    /// Moves forward/backward without changing the view direction.
    public mutating func dolly(_ amount: Float) {
        position += forward * amount
    }

    /// Moves the camera. `move` is (right, up, forward), each from -1 to 1.
    public mutating func fly(move: SIMD3<Float>, deltaTime: Float, fast: Bool = false) {
        var direction = right * move.x + Vec3.up * move.y + forward * move.z
        if direction.lengthSquared > 1 { direction = direction.normalized }
        position += direction * (speed * (fast ? 3 : 1) * deltaTime)
    }

    /// Changes speed by a scroll amount, multiplicatively, so it feels the same at any speed.
    public mutating func adjustSpeed(scroll: Float) {
        speed = clamp(speed * pow(1.15, scroll), Self.speedRange.lowerBound, Self.speedRange.upperBound)
    }

    /// Moves to look at a point from a distance that fits an object of `radius`.
    public mutating func focus(on point: Vec3, radius: Float) {
        let direction = (point - position).normalized
        if direction.lengthSquared > 1e-6 {
            yaw = direction.heading
            pitch = clamp(asin(direction.y), -Self.pitchLimit, Self.pitchLimit)
        }
        let distance = max(radius, 1) / tan(fieldOfView * 0.5) * 1.3
        position = point - forward * distance
    }

    public func camera(aspect: Float, far: Float = 4000) -> Camera {
        Camera(position: position, target: position + forward, up: .up, fieldOfViewY: fieldOfView,
               near: 0.3, far: far, aspect: aspect)
    }
}

// MARK: - Rays

public enum ViewportRay {
    /// The ray through a point of the viewport.
    ///
    /// - Parameters:
    ///   - point: position in points, origin at the top-left.
    ///   - size: viewport size in points.
    public static func make(camera: Camera, point: SIMD2<Float>, size: SIMD2<Float>) -> Ray? {
        guard size.x > 0, size.y > 0, let inverse = camera.viewProjection.inverse else { return nil }
        let ndcX = point.x / size.x * 2 - 1
        let ndcY = 1 - point.y / size.y * 2
        let near = inverse * Vec4(ndcX, ndcY, 0, 1)
        let far = inverse * Vec4(ndcX, ndcY, 1, 1)
        guard abs(near.w) > 1e-9, abs(far.w) > 1e-9 else { return nil }
        let a = near.xyz / near.w
        let b = far.xyz / far.w
        return Ray(origin: a, direction: b - a)
    }

    /// Where a world point appears on screen (points from the top-left), or nil if behind.
    public static func project(camera: Camera, point: Vec3, size: SIMD2<Float>) -> SIMD2<Float>? {
        let clip = camera.viewProjection * Vec4(point.x, point.y, point.z, 1)
        guard clip.w > 1e-5 else { return nil }
        let ndc = SIMD2<Float>(clip.x / clip.w, clip.y / clip.w)
        return SIMD2<Float>((ndc.x + 1) * 0.5 * size.x, (1 - ndc.y) * 0.5 * size.y)
    }
}

public extension TerrainField {
    /// Where a ray first hits the terrain, if within `maximumDistance`.
    func raycast(_ ray: Ray, maximumDistance: Float = 5000) -> Vec3? {
        // Step along the ray until it goes below the ground, then narrow it down.
        let step = max(cellSize * 0.5, 0.25)
        var t: Float = 0
        var previousT: Float = 0
        var previousAbove = ray.origin.y >= height(x: ray.origin.x, z: ray.origin.z)
        guard previousAbove else { return nil } // starting underground

        while t < maximumDistance {
            t += step
            let p = ray.point(at: t)
            let above = p.y >= height(x: p.x, z: p.z)
            if !above && previousAbove {
                var low = previousT
                var high = t
                for _ in 0..<24 {
                    let middle = (low + high) * 0.5
                    let m = ray.point(at: middle)
                    if m.y >= height(x: m.x, z: m.z) { low = middle } else { high = middle }
                }
                let hit = ray.point(at: high)
                return Vec3(hit.x, height(x: hit.x, z: hit.z), hit.z)
            }
            // Below the lowest ground and heading down: give up.
            if p.y < heightRange.lowerBound - 1, ray.direction.y < 0 { return nil }
            previousAbove = above
            previousT = t
        }
        return nil
    }
}

public extension Ray {
    /// Where the ray crosses a horizontal plane, if it does (in front of the origin).
    func intersectHorizontalPlane(y: Float) -> Vec3? {
        guard abs(direction.y) > 1e-6 else { return nil }
        let t = (y - origin.y) / direction.y
        return t >= 0 ? point(at: t) : nil
    }

    /// Where the ray crosses a plane.
    func intersect(planePoint: Vec3, normal: Vec3) -> Vec3? {
        let facing = Vec3.dot(direction, normal)
        guard abs(facing) > 1e-6 else { return nil }
        let t = Vec3.dot(planePoint - origin, normal) / facing
        return t >= 0 ? point(at: t) : nil
    }

    /// The shortest distance between this ray and a line segment, plus the position
    /// along the segment (0...1) of the closest point.
    func distance(toSegment a: Vec3, _ b: Vec3) -> (distance: Float, segmentT: Float, rayT: Float) {
        let u = direction
        let v = b - a
        let w = origin - a
        let aa = Vec3.dot(u, u)
        let bb = Vec3.dot(u, v)
        let cc = Vec3.dot(v, v)
        let dd = Vec3.dot(u, w)
        let ee = Vec3.dot(v, w)
        let denominator = aa * cc - bb * bb
        var s: Float = 0
        var t: Float = 0
        if denominator > 1e-8 {
            s = (bb * ee - cc * dd) / denominator
            t = (aa * ee - bb * dd) / denominator
        } else {
            t = cc > 1e-8 ? ee / cc : 0
        }
        t = clamp(t, 0, 1)
        s = max(0, (Vec3.dot(a + v * t - origin, u)) / max(aa, 1e-8))
        let closestRay = point(at: s)
        let closestSegment = a + v * t
        return (Vec3.distance(closestRay, closestSegment), t, s)
    }
}

// MARK: - Gizmos

public enum GizmoMode: String, Sendable, CaseIterable {
    case move, rotate, scale

    public var label: String {
        switch self {
        case .move: "Move (W)"
        case .rotate: "Rotate (E)"
        case .scale: "Scale (R)"
        }
    }
}

public enum GizmoAxis: Int, Sendable, CaseIterable {
    case x, y, z

    public var color: SIMD4<Float> {
        switch self {
        case .x: SIMD4<Float>(0.95, 0.25, 0.22, 1)
        case .y: SIMD4<Float>(0.35, 0.85, 0.3, 1)
        case .z: SIMD4<Float>(0.25, 0.5, 1.0, 1)
        }
    }

    public var unit: Vec3 {
        switch self {
        case .x: .right
        case .y: .up
        case .z: Vec3(0, 0, 1)
        }
    }
}

public enum GizmoMath {
    /// How big to draw the gizmo so it stays the same size on screen.
    public static func handleLength(cameraPosition: Vec3, center: Vec3, fieldOfView: Float) -> Float {
        Vec3.distance(cameraPosition, center) * tan(fieldOfView * 0.5) * 0.28
    }

    /// The direction of an axis, in world or local space.
    public static func axisDirection(_ axis: GizmoAxis, rotation: Quat, local: Bool) -> Vec3 {
        local ? rotation.rotate(axis.unit) : axis.unit
    }

    /// The closest point on an infinite axis line to a ray, as a distance along the axis.
    public static func parameterAlongAxis(ray: Ray, origin: Vec3, direction: Vec3) -> Float? {
        let u = ray.direction
        let v = direction.normalized
        let w = ray.origin - origin
        let b = Vec3.dot(u, v)
        let denominator = 1 - b * b
        guard denominator > 1e-5 else { return nil } // looking straight down the axis
        let d = Vec3.dot(u, w)
        let e = Vec3.dot(v, w)
        return (e - b * d) / denominator
    }

    /// The angle of a ray's crossing point around an axis, for rotation dragging.
    public static func angleAroundAxis(ray: Ray, center: Vec3, axis: Vec3, reference: Vec3) -> Float? {
        guard let hit = ray.intersect(planePoint: center, normal: axis) else { return nil }
        let offset = hit - center
        let u = (reference - axis * Vec3.dot(reference, axis)).normalized
        let v = Vec3.cross(axis, u)
        return atan2(Vec3.dot(offset, v), Vec3.dot(offset, u))
    }

    /// Rounds a value to the nearest multiple of `step` (if step is positive).
    public static func snap(_ value: Float, step: Float) -> Float {
        step > 0 ? (value / step).rounded() * step : value
    }

    /// Which axis handle (if any) a ray points at.
    public static func pickAxis(ray: Ray, center: Vec3, rotation: Quat, local: Bool, length: Float,
                                mode: GizmoMode) -> GizmoAxis? {
        var best: (axis: GizmoAxis, distance: Float)?
        let tolerance = length * 0.12
        for axis in GizmoAxis.allCases {
            let direction = axisDirection(axis, rotation: rotation, local: local)
            let distance: Float
            if mode == .rotate {
                // Rings: test points around the circle.
                var nearest = Float.greatestFiniteMagnitude
                let (u, v) = basis(direction)
                let segments = 32
                for index in 0..<segments {
                    let a0 = Float(index) / Float(segments) * 2 * .pi
                    let a1 = Float(index + 1) / Float(segments) * 2 * .pi
                    let p0 = center + (u * cos(a0) + v * sin(a0)) * length
                    let p1 = center + (u * cos(a1) + v * sin(a1)) * length
                    nearest = min(nearest, ray.distance(toSegment: p0, p1).distance)
                }
                distance = nearest
            } else {
                distance = ray.distance(toSegment: center, center + direction * length).distance
            }
            if distance < tolerance, best == nil || distance < best!.distance {
                best = (axis, distance)
            }
        }
        return best?.axis
    }

    /// Two unit vectors perpendicular to `axis` and to each other.
    public static func basis(_ axis: Vec3) -> (Vec3, Vec3) {
        let helper: Vec3 = abs(axis.y) < 0.99 ? .up : .right
        let u = Vec3.cross(helper, axis).normalized
        return (u, Vec3.cross(axis, u))
    }
}

/// An in-progress gizmo drag.
public struct GizmoDrag: Sendable {
    public var mode: GizmoMode
    public var axis: GizmoAxis
    public var direction: Vec3
    public var start: Transform
    public var startParameter: Float
    public var startAngle: Float
    public var reference: Vec3

    public init?(mode: GizmoMode, axis: GizmoAxis, ray: Ray, start: Transform, local: Bool) {
        self.mode = mode
        self.axis = axis
        self.start = start
        direction = GizmoMath.axisDirection(axis, rotation: start.rotation, local: local || mode == .scale)
        let (u, _) = GizmoMath.basis(direction)
        reference = u
        startParameter = GizmoMath.parameterAlongAxis(ray: ray, origin: start.position, direction: direction) ?? 0
        startAngle = GizmoMath.angleAroundAxis(ray: ray, center: start.position, axis: direction, reference: u) ?? 0
        if mode != .rotate,
           GizmoMath.parameterAlongAxis(ray: ray, origin: start.position, direction: direction) == nil {
            return nil
        }
    }

    /// The transform for the current mouse ray.
    public func update(ray: Ray, snapMove: Float = 0, snapAngle: Float = 0) -> Transform {
        var result = start
        switch mode {
        case .move:
            guard let t = GizmoMath.parameterAlongAxis(ray: ray, origin: start.position, direction: direction) else {
                return start
            }
            let delta = GizmoMath.snap(t - startParameter, step: snapMove)
            result.position = start.position + direction * delta
        case .rotate:
            guard let angle = GizmoMath.angleAroundAxis(ray: ray, center: start.position, axis: direction,
                                                        reference: reference) else { return start }
            var delta = angle - startAngle
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            delta = GizmoMath.snap(delta, step: snapAngle)
            result.rotation = (Quat(axis: direction, angle: delta) * start.rotation).normalized
        case .scale:
            guard let t = GizmoMath.parameterAlongAxis(ray: ray, origin: start.position, direction: direction) else {
                return start
            }
            // Dragging out by the handle's own length doubles the size.
            let length = max(abs(startParameter), 0.5)
            let factor = max(0.05, 1 + (t - startParameter) / length)
            var scale = start.scale
            switch axis {
            case .x: scale.x *= factor
            case .y: scale.y *= factor
            case .z: scale.z *= factor
            }
            result.scale = scale
        }
        return result
    }
}
