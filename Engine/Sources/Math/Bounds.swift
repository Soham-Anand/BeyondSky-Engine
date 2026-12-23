/// Bounding volumes and geometric queries.
///
/// These are the primitives the renderer's culling and the game's collision use. They
/// are deliberately plain value types with no allocation, so they can be stored in
/// component columns and computed in bulk.

import Foundation

// MARK: - AABB

/// An axis-aligned bounding box.
///
/// The engine's primary culling volume. For a rotated object the world-space AABB is
/// computed from the object's local AABB transformed by its matrix — slightly
/// conservative, but cheap and adequate for frustum culling.
@frozen
public struct AABB: Sendable, Equatable {
    public var min: Vec3
    public var max: Vec3

    @inlinable public init(min: Vec3, max: Vec3) {
        self.min = min
        self.max = max
    }

    /// A box centred on `center` with the given half-extents.
    @inlinable public init(center: Vec3, halfExtents: Vec3) {
        self.init(min: center - halfExtents, max: center + halfExtents)
    }

    public static let empty = AABB(
        min: Vec3(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude),
        max: Vec3(-Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude)
    )

    @inlinable public var center: Vec3 { (min + max) * 0.5 }

    @inlinable public var halfExtents: Vec3 { (max - min) * 0.5 }

    @inlinable public var size: Vec3 { max - min }

    @inlinable public var isEmpty: Bool { max.x < min.x || max.y < min.y || max.z < min.z }

    @inlinable public var volume: Float {
        let s = size
        guard s.x > 0, s.y > 0, s.z > 0 else { return 0 }
        return s.x * s.y * s.z
    }

    /// Grows the box to contain `point`.
    @inlinable public mutating func expand(toInclude point: Vec3) {
        min = Vec3(Swift.min(min.x, point.x), Swift.min(min.y, point.y), Swift.min(min.z, point.z))
        max = Vec3(Swift.max(max.x, point.x), Swift.max(max.y, point.y), Swift.max(max.z, point.z))
    }

    /// Grows the box to contain `other`.
    @inlinable public mutating func expand(toInclude other: AABB) {
        expand(toInclude: other.min)
        expand(toInclude: other.max)
    }

    /// The eight corners, in a fixed order.
    public var corners: [Vec3] {
        [
            Vec3(min.x, min.y, min.z), Vec3(max.x, min.y, min.z),
            Vec3(min.x, max.y, min.z), Vec3(max.x, max.y, min.z),
            Vec3(min.x, min.y, max.z), Vec3(max.x, min.y, max.z),
            Vec3(min.x, max.y, max.z), Vec3(max.x, max.y, max.z),
        ]
    }

    /// The world-space AABB of this box after applying `transform`.
    public func transformed(by transform: Mat4) -> AABB {
        var result = AABB.empty
        for corner in corners {
            result.expand(toInclude: transform.transformPoint(corner))
        }
        return result
    }

    /// The bounding sphere that contains this box.
    public var boundingSphere: Sphere {
        Sphere(center: center, radius: halfExtents.length)
    }

    /// Whether `point` is inside the box.
    @inlinable public func contains(_ point: Vec3) -> Bool {
        point.x >= min.x && point.x <= max.x
            && point.y >= min.y && point.y <= max.y
            && point.z >= min.z && point.z <= max.z
    }

    /// Whether this box overlaps `other`.
    @inlinable public func intersects(_ other: AABB) -> Bool {
        min.x <= other.max.x && max.x >= other.min.x
            && min.y <= other.max.y && max.y >= other.min.y
            && min.z <= other.max.z && max.z >= other.min.z
    }
}

// MARK: - Sphere

/// A bounding sphere.
@frozen
public struct Sphere: Sendable, Equatable {
    public var center: Vec3
    public var radius: Float

    @inlinable public init(center: Vec3, radius: Float) {
        self.center = center
        self.radius = radius
    }

    @inlinable public func contains(_ point: Vec3) -> Bool {
        Vec3.distance(point, center) <= radius
    }

    @inlinable public func intersects(_ other: Sphere) -> Bool {
        Vec3.distance(center, other.center) <= radius + other.radius
    }
}

// MARK: - Ray

/// An infinite ray: a point plus a direction.
@frozen
public struct Ray: Sendable, Equatable {
    public var origin: Vec3
    /// The direction. Normalized on construction.
    public var direction: Vec3

    @inlinable public init(origin: Vec3, direction: Vec3) {
        self.origin = origin
        self.direction = direction.normalized
    }

    /// The point at `distance` along the ray.
    @inlinable public func point(at distance: Float) -> Vec3 {
        origin + direction * distance
    }

    /// Slab-method intersection against an axis-aligned box.
    ///
    /// - Returns: The distance to the entry point, or `nil` when the ray misses.
    public func intersection(with box: AABB) -> Float? {
        var tMin: Float = -Float.greatestFiniteMagnitude
        var tMax: Float = Float.greatestFiniteMagnitude

        for axis in 0..<3 {
            let originComponent: Float
            let directionComponent: Float
            let minComponent: Float
            let maxComponent: Float

            switch axis {
            case 0:
                originComponent = origin.x; directionComponent = direction.x
                minComponent = box.min.x; maxComponent = box.max.x
            case 1:
                originComponent = origin.y; directionComponent = direction.y
                minComponent = box.min.y; maxComponent = box.max.y
            default:
                originComponent = origin.z; directionComponent = direction.z
                minComponent = box.min.z; maxComponent = box.max.z
            }

            if abs(directionComponent) < 1e-8 {
                // Parallel to this slab: miss unless the origin is already inside it.
                if originComponent < minComponent || originComponent > maxComponent {
                    return nil
                }
                continue
            }

            let inverse = 1.0 / directionComponent
            var t1 = (minComponent - originComponent) * inverse
            var t2 = (maxComponent - originComponent) * inverse
            if t1 > t2 { swap(&t1, &t2) }

            tMin = max(tMin, t1)
            tMax = min(tMax, t2)

            if tMin > tMax { return nil }
        }

        return tMin >= 0 ? tMin : (tMax >= 0 ? tMax : nil)
    }

    /// Intersection against a sphere.
    ///
    /// - Returns: The distance to the entry point, or `nil` when the ray misses.
    public func intersection(with sphere: Sphere) -> Float? {
        let toCenter = origin - sphere.center
        let b = Vec3.dot(toCenter, direction)
        let c = Vec3.dot(toCenter, toCenter) - sphere.radius * sphere.radius
        let discriminant = b * b - c
        guard discriminant >= 0 else { return nil }

        let root = discriminant.squareRoot()
        let t0 = -b - root
        let t1 = -b + root

        if t0 >= 0 { return t0 }
        if t1 >= 0 { return t1 }
        return nil
    }
}

// MARK: - Plane

/// An infinite plane in Hesse normal form: `dot(normal, point) + distance = 0`.
@frozen
public struct Plane: Sendable, Equatable {
    public var normal: Vec3
    public var distance: Float

    @inlinable public init(normal: Vec3, distance: Float) {
        self.normal = normal.normalized
        self.distance = distance
    }

    /// A plane through `point` with the given normal.
    @inlinable public init(point: Vec3, normal: Vec3) {
        let n = normal.normalized
        self.normal = n
        self.distance = -Vec3.dot(n, point)
    }

    /// The signed distance from `point` to the plane.
    @inlinable public func signedDistance(to point: Vec3) -> Float {
        Vec3.dot(normal, point) + distance
    }

    /// Whether `point` is on the positive side of the plane.
    @inlinable public func isFrontFacing(_ point: Vec3) -> Bool {
        signedDistance(to: point) > 0
    }
}
