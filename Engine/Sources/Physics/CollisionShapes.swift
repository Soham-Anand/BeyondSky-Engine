/// Collision shapes, materials, filtering layers, and 3D narrowphase tests.
///
/// Pure Swift, deterministic, and allocation-light so it integrates directly with
/// `World` ECS columns and `RaycastVehicle`.

import Foundation

// MARK: - Layers & materials

/// Bitmask controlling which categories of objects can collide or answer queries.
public struct CollisionLayer: OptionSet, Codable, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let vehicle     = CollisionLayer(rawValue: 1 << 0)
    public static let prop        = CollisionLayer(rawValue: 1 << 1)
    public static let barrier     = CollisionLayer(rawValue: 1 << 2)
    public static let dynamicBody = CollisionLayer(rawValue: 1 << 3)
    public static let trigger     = CollisionLayer(rawValue: 1 << 4)
    public static let all         = CollisionLayer(rawValue: 0xFFFF_FFFF)
}

/// Filter attached to every collider: what it is (`layer`) and what it hits (`mask`).
public struct CollisionFilter: Codable, Sendable, Equatable {
    public var layer: CollisionLayer
    public var mask: CollisionLayer

    public init(layer: CollisionLayer = .dynamicBody, mask: CollisionLayer = .all) {
        self.layer = layer
        self.mask = mask
    }

    @inlinable
    public func collides(with other: CollisionFilter) -> Bool {
        !mask.intersection(other.layer).isEmpty && !other.mask.intersection(layer).isEmpty
    }

    public static let vehicle = CollisionFilter(layer: .vehicle, mask: [.vehicle, .prop, .barrier, .dynamicBody])
    public static let staticProp = CollisionFilter(layer: .prop, mask: [.vehicle, .dynamicBody])
    public static let dynamicProp = CollisionFilter(layer: .dynamicBody, mask: [.vehicle, .prop, .barrier, .dynamicBody])
    public static let barrier = CollisionFilter(layer: .barrier, mask: [.vehicle, .dynamicBody])
}

/// Surface response properties for impulse resolution.
public struct PhysicsMaterial: Codable, Sendable, Equatable {
    /// Bounciness from 0 (dead stop) to 1 (elastic).
    public var restitution: Float
    /// Friction coefficient on contact.
    public var friction: Float

    public init(restitution: Float = 0.2, friction: Float = 0.45) {
        self.restitution = clamp(restitution, 0, 1)
        self.friction = max(0, friction)
    }

    public static let car = PhysicsMaterial(restitution: 0.14, friction: 0.15)
    public static let barrier = PhysicsMaterial(restitution: 0.08, friction: 0.05)
    public static let prop = PhysicsMaterial(restitution: 0.12, friction: 0.25)
    public static let cone = PhysicsMaterial(restitution: 0.35, friction: 0.30)
}

// MARK: - Shapes

/// A 3D collision volume in an entity's local space.
public enum ColliderShape: Codable, Sendable, Equatable {
    case sphere(radius: Float, offset: Vec3 = .zero)
    case box(halfExtents: Vec3, offset: Vec3 = .zero)
    /// Vertical capsule aligned with local +Y, total height = `2 * (halfHeight + radius)`.
    case capsule(radius: Float, halfHeight: Float, offset: Vec3 = .zero)

    /// Computes a conservative world-space AABB for broadphase culling.
    public func worldAABB(position: Vec3, rotation: Quat) -> AABB {
        let center = position + rotation.rotate(offset)
        switch self {
        case .sphere(let radius, _):
            let r = Vec3(radius, radius, radius)
            return AABB(min: center - r, max: center + r)

        case .box(let half, _):
            let ax = rotation.rotate(.right)
            let ay = rotation.rotate(.up)
            let az = rotation.rotate(.forward)
            let ex = abs(ax.x) * half.x + abs(ay.x) * half.y + abs(az.x) * half.z
            let ey = abs(ax.y) * half.x + abs(ay.y) * half.y + abs(az.y) * half.z
            let ez = abs(ax.z) * half.x + abs(ay.z) * half.y + abs(az.z) * half.z
            let extent = Vec3(ex, ey, ez)
            return AABB(min: center - extent, max: center + extent)

        case .capsule(let radius, let halfHeight, _):
            let upAxis = rotation.rotate(.up) * halfHeight
            let p0 = center - upAxis
            let p1 = center + upAxis
            let r = Vec3(radius, radius, radius)
            return AABB(
                min: Vec3(min(p0.x, p1.x), min(p0.y, p1.y), min(p0.z, p1.z)) - r,
                max: Vec3(max(p0.x, p1.x), max(p0.y, p1.y), max(p0.z, p1.z)) + r
            )
        }
    }

    public var offset: Vec3 {
        switch self {
        case .sphere(_, let offset), .box(_, let offset), .capsule(_, _, let offset):
            return offset
        }
    }
}

// MARK: - Contacts & Narrowphase

/// A single contact between shape A and shape B.
/// `normal` points from A towards B (pushing A along `-normal`, B along `+normal`).
public struct ContactManifold: Sendable, Equatable {
    public var normal: Vec3
    public var penetration: Float
    public var point: Vec3

    public init(normal: Vec3, penetration: Float, point: Vec3) {
        self.normal = normal
        self.penetration = penetration
        self.point = point
    }
}

public enum CollisionDetection {
    /// Tests two posed shapes and returns a contact manifold if they overlap.
    public static func test(
        _ shapeA: ColliderShape, posA: Vec3, rotA: Quat,
        _ shapeB: ColliderShape, posB: Vec3, rotB: Quat
    ) -> ContactManifold? {
        let cA = posA + rotA.rotate(shapeA.offset)
        let cB = posB + rotB.rotate(shapeB.offset)

        switch (shapeA, shapeB) {
        case (.sphere(let rA, _), .sphere(let rB, _)):
            return sphereSphere(cA, rA, cB, rB)

        case (.sphere(let r, _), .box(let half, _)):
            return sphereOBB(cA, r, cB, rotB, half)

        case (.box(let half, _), .sphere(let r, _)):
            guard let hit = sphereOBB(cB, r, cA, rotA, half) else { return nil }
            return ContactManifold(normal: -hit.normal, penetration: hit.penetration, point: hit.point)

        case (.sphere(let r, _), .capsule(let rc, let hc, _)):
            let up = rotB.rotate(.up) * hc
            return sphereSegment(cA, r, cB - up, cB + up, rc)

        case (.capsule(let rc, let hc, _), .sphere(let r, _)):
            let up = rotA.rotate(.up) * hc
            guard let hit = sphereSegment(cB, r, cA - up, cA + up, rc) else { return nil }
            return ContactManifold(normal: -hit.normal, penetration: hit.penetration, point: hit.point)

        case (.box(let hA, _), .box(let hB, _)):
            return obbOBB(cA, rotA, hA, cB, rotB, hB)

        case (.capsule(let r, let h, _), .box(let half, _)):
            return capsuleOBB(cA, rotA, r, h, cB, rotB, half)

        case (.box(let half, _), .capsule(let r, let h, _)):
            guard let hit = capsuleOBB(cB, rotB, r, h, cA, rotA, half) else { return nil }
            return ContactManifold(normal: -hit.normal, penetration: hit.penetration, point: hit.point)

        case (.capsule(let rA, let hA, _), .capsule(let rB, let hB, _)):
            return capsuleCapsule(cA, rotA, rA, hA, cB, rotB, rB, hB)
        }
    }

    // MARK: Sphere pairs

    private static func sphereSphere(_ cA: Vec3, _ rA: Float, _ cB: Vec3, _ rB: Float) -> ContactManifold? {
        let delta = cB - cA
        let distSq = delta.lengthSquared
        let radiusSum = rA + rB
        guard distSq < radiusSum * radiusSum else { return nil }
        let dist = distSq.squareRoot()
        let normal = dist > 1e-6 ? delta / dist : Vec3(0, 1, 0)
        let penetration = radiusSum - dist
        let point = cA + normal * (rA - penetration * 0.5)
        return ContactManifold(normal: normal, penetration: penetration, point: point)
    }

    private static func sphereSegment(
        _ center: Vec3, _ radius: Float,
        _ segA: Vec3, _ segB: Vec3, _ segRadius: Float
    ) -> ContactManifold? {
        let closest = closestPointOnSegment(point: center, a: segA, b: segB)
        return sphereSphere(center, radius, closest, segRadius)
    }

    private static func sphereOBB(
        _ sphereCenter: Vec3, _ radius: Float,
        _ boxCenter: Vec3, _ boxRot: Quat, _ half: Vec3
    ) -> ContactManifold? {
        let invRot = boxRot.conjugate
        let local = invRot.rotate(sphereCenter - boxCenter)
        let clamped = Vec3(
            clamp(local.x, -half.x, half.x),
            clamp(local.y, -half.y, half.y),
            clamp(local.z, -half.z, half.z)
        )
        let diff = local - clamped
        let distSq = diff.lengthSquared

        if distSq > radius * radius { return nil }

        if distSq > 1e-8 {
            let dist = distSq.squareRoot()
            let localNormal = -diff / dist // from sphere towards box
            let worldNormal = boxRot.rotate(localNormal).normalized
            let worldPoint = boxCenter + boxRot.rotate(clamped)
            return ContactManifold(normal: worldNormal, penetration: radius - dist, point: worldPoint)
        }

        // Sphere center is inside the box: push out along the shallowest face.
        let dx = half.x - abs(local.x)
        let dy = half.y - abs(local.y)
        let dz = half.z - abs(local.z)
        let localNormal: Vec3
        let faceDepth: Float
        if dx <= dy && dx <= dz {
            localNormal = Vec3(local.x >= 0 ? -1 : 1, 0, 0)
            faceDepth = dx
        } else if dy <= dz {
            localNormal = Vec3(0, local.y >= 0 ? -1 : 1, 0)
            faceDepth = dy
        } else {
            localNormal = Vec3(0, 0, local.z >= 0 ? -1 : 1)
            faceDepth = dz
        }
        let worldNormal = boxRot.rotate(localNormal).normalized
        return ContactManifold(normal: worldNormal, penetration: radius + faceDepth, point: sphereCenter)
    }

    // MARK: Capsule pairs

    private static func capsuleCapsule(
        _ cA: Vec3, _ rotA: Quat, _ rA: Float, _ hA: Float,
        _ cB: Vec3, _ rotB: Quat, _ rB: Float, _ hB: Float
    ) -> ContactManifold? {
        let upA = rotA.rotate(.up) * hA
        let upB = rotB.rotate(.up) * hB
        let (pA, pB) = closestPointsBetweenSegments(cA - upA, cA + upA, cB - upB, cB + upB)
        return sphereSphere(pA, rA, pB, rB)
    }

    private static func capsuleOBB(
        _ capCenter: Vec3, _ capRot: Quat, _ radius: Float, _ halfHeight: Float,
        _ boxCenter: Vec3, _ boxRot: Quat, _ half: Vec3
    ) -> ContactManifold? {
        let invBox = boxRot.conjugate
        let segCenter = invBox.rotate(capCenter - boxCenter)
        let segDir = invBox.rotate(capRot.rotate(.up)) * halfHeight
        let a = segCenter - segDir
        let b = segCenter + segDir

        var bestT: Float = 0.5
        var bestDistSq: Float = .greatestFiniteMagnitude
        for step in 0...4 {
            let t = Float(step) * 0.25
            let p = a + (b - a) * t
            let clamped = Vec3(clamp(p.x, -half.x, half.x), clamp(p.y, -half.y, half.y), clamp(p.z, -half.z, half.z))
            let d = (p - clamped).lengthSquared
            if d < bestDistSq {
                bestDistSq = d
                bestT = t
            }
        }
        var lo = max(0, bestT - 0.25)
        var hi = min(1, bestT + 0.25)
        for _ in 0..<5 {
            let m1 = lo + (hi - lo) * (1.0 / 3.0)
            let m2 = lo + (hi - lo) * (2.0 / 3.0)
            let p1 = a + (b - a) * m1
            let p2 = a + (b - a) * m2
            let c1 = Vec3(clamp(p1.x, -half.x, half.x), clamp(p1.y, -half.y, half.y), clamp(p1.z, -half.z, half.z))
            let c2 = Vec3(clamp(p2.x, -half.x, half.x), clamp(p2.y, -half.y, half.y), clamp(p2.z, -half.z, half.z))
            if (p1 - c1).lengthSquared < (p2 - c2).lengthSquared { hi = m2 } else { lo = m1 }
        }
        let worldTestPoint = capCenter + capRot.rotate(.up) * ((lo + hi) * 0.5 * 2 - 1) * halfHeight
        return sphereOBB(worldTestPoint, radius, boxCenter, boxRot, half)
    }

    // MARK: OBB vs OBB (15-axis SAT with clamped overlap contact point)

    private static func obbOBB(
        _ cA: Vec3, _ rotA: Quat, _ hA: Vec3,
        _ cB: Vec3, _ rotB: Quat, _ hB: Vec3
    ) -> ContactManifold? {
        let axesA = [rotA.rotate(.right), rotA.rotate(.up), rotA.rotate(.forward)]
        let axesB = [rotB.rotate(.right), rotB.rotate(.up), rotB.rotate(.forward)]
        let d = cB - cA

        var minOverlap: Float = .greatestFiniteMagnitude
        var bestAxis = Vec3(0, 1, 0)

        func testAxis(_ rawAxis: Vec3, weight: Float = 1.0) -> Bool {
            let lenSq = rawAxis.lengthSquared
            if lenSq < 1e-8 { return true }
            let axis = rawAxis / lenSq.squareRoot()
            let rA = abs(Vec3.dot(axesA[0], axis)) * hA.x
                + abs(Vec3.dot(axesA[1], axis)) * hA.y
                + abs(Vec3.dot(axesA[2], axis)) * hA.z
            let rB = abs(Vec3.dot(axesB[0], axis)) * hB.x
                + abs(Vec3.dot(axesB[1], axis)) * hB.y
                + abs(Vec3.dot(axesB[2], axis)) * hB.z
            let dist = abs(Vec3.dot(d, axis))
            let overlap = (rA + rB) - dist
            if overlap <= 0 { return false }
            if overlap * weight < minOverlap {
                minOverlap = overlap
                bestAxis = Vec3.dot(d, axis) >= 0 ? axis : -axis
            }
            return true
        }

        // Prefer face normals over edge-cross normals to avoid spurious edge normals.
        for i in 0..<3 { if !testAxis(axesA[i], weight: 0.95) { return nil } }
        for i in 0..<3 { if !testAxis(axesB[i], weight: 0.95) { return nil } }
        for i in 0..<3 {
            for j in 0..<3 {
                if !testAxis(Vec3.cross(axesA[i], axesB[j]), weight: 1.05) { return nil }
            }
        }

        // Compute contact point by clamping each box center into the other's local OBB,
        // avoiding extreme corner lever-arm jumps when an axis is nearly perpendicular.
        let bInA = rotA.conjugate.rotate(cB - cA)
        let clampedOnA = cA + rotA.rotate(Vec3(
            clamp(bInA.x, -hA.x, hA.x),
            clamp(bInA.y, -hA.y, hA.y),
            clamp(bInA.z, -hA.z, hA.z)
        ))
        let aInB = rotB.conjugate.rotate(cA - cB)
        let clampedOnB = cB + rotB.rotate(Vec3(
            clamp(aInB.x, -hB.x, hB.x),
            clamp(aInB.y, -hB.y, hB.y),
            clamp(aInB.z, -hB.z, hB.z)
        ))
        let contactPoint = (clampedOnA + clampedOnB) * 0.5

        return ContactManifold(normal: bestAxis, penetration: minOverlap, point: contactPoint)
    }

    // MARK: Segment helpers

    private static func closestPointOnSegment(point: Vec3, a: Vec3, b: Vec3) -> Vec3 {
        let ab = b - a
        let lenSq = ab.lengthSquared
        guard lenSq > 1e-8 else { return a }
        let t = clamp(Vec3.dot(point - a, ab) / lenSq, 0, 1)
        return a + ab * t
    }

    private static func closestPointsBetweenSegments(
        _ p1: Vec3, _ q1: Vec3, _ p2: Vec3, _ q2: Vec3
    ) -> (Vec3, Vec3) {
        let d1 = q1 - p1
        let d2 = q2 - p2
        let r = p1 - p2
        let a = Vec3.dot(d1, d1)
        let e = Vec3.dot(d2, d2)
        let f = Vec3.dot(d2, r)

        var s: Float = 0
        var t: Float = 0

        if a <= 1e-6 && e <= 1e-6 {
            return (p1, p2)
        }
        if a <= 1e-6 {
            t = clamp(f / e, 0, 1)
        } else {
            let c = Vec3.dot(d1, r)
            if e <= 1e-6 {
                s = clamp(-c / a, 0, 1)
            } else {
                let b = Vec3.dot(d1, d2)
                let denom = a * e - b * b
                s = denom != 0 ? clamp((b * f - c * e) / denom, 0, 1) : 0
                t = (b * s + f) / e
                if t < 0 {
                    t = 0
                    s = clamp(-c / a, 0, 1)
                } else if t > 1 {
                    t = 1
                    s = clamp((b - c) / a, 0, 1)
                }
            }
        }
        return (p1 + d1 * s, p2 + d2 * t)
    }
}
