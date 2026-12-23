/// Unit quaternions.
///
/// Stored as four `Float32` values in `(x, y, z, w)` order — *not* as `simd_quatf` —
/// so the type is trivially `Sendable` and can live in ECS component columns without
/// an `@unchecked` escape hatch. Conversion to `simd_quatf` happens at the Metal
/// boundary.
///
/// Quaternions are always assumed to be **unit length**. Call `normalized` after
/// accumulating rotations by hand.

import Foundation
import simd

/// A unit quaternion representing a rotation.
@frozen
public struct Quat: Sendable, Equatable, Hashable {
    /// The vector part.
    public var x: Float
    /// The vector part.
    public var y: Float
    /// The vector part.
    public var z: Float
    /// The scalar part.
    public var w: Float

    @inlinable public init(x: Float, y: Float, z: Float, w: Float) {
        self.x = x
        self.y = y
        self.z = z
        self.w = w
    }

    public static let identity = Quat(x: 0, y: 0, z: 0, w: 1)

    // MARK: Constructors

    /// A rotation of `angle` radians about `axis`.
    ///
    /// The axis is normalised internally.
    public init(axis: Vec3, angle: Float) {
        let normalized = axis.normalized
        let half = angle * 0.5
        let sine = sin(half)
        self.x = normalized.x * sine
        self.y = normalized.y * sine
        self.z = normalized.z * sine
        self.w = cos(half)
    }

    /// A rotation built from yaw, pitch, and roll in **YXZ** order.
    ///
    /// Yaw is applied first (about +Y), then pitch (about +X), then roll (about +Z).
    /// This is the order a camera or a vehicle naturally uses: heading, then look up or
    /// down, then bank.
    public init(yaw: Float, pitch: Float, roll: Float) {
        let halfYaw = yaw * 0.5
        let halfPitch = pitch * 0.5
        let halfRoll = roll * 0.5

        let sinYaw = sin(halfYaw), cosYaw = cos(halfYaw)
        let sinPitch = sin(halfPitch), cosPitch = cos(halfPitch)
        let sinRoll = sin(halfRoll), cosRoll = cos(halfRoll)

        // q = qRoll * qPitch * qYaw
        x = cosRoll * sinPitch * cosYaw + sinRoll * cosPitch * cosYaw + cosRoll * sinPitch * sinYaw - sinRoll * cosPitch * sinYaw
        y = cosRoll * cosPitch * sinYaw - sinRoll * sinPitch * sinYaw + cosRoll * sinPitch * cosYaw + sinRoll * cosPitch * cosYaw
        z = cosRoll * cosPitch * cosYaw + sinRoll * sinPitch * cosYaw - cosRoll * sinPitch * sinYaw + sinRoll * cosPitch * sinYaw
        w = cosRoll * cosPitch * cosYaw - sinRoll * sinPitch * sinYaw
    }

    /// A quaternion looking from `origin` towards `target`.
    ///
    /// Produces the orientation of an object whose local `-Z` axis points at the
    /// target — the convention used throughout the renderer.
    public static func lookRotation(from origin: Vec3, to target: Vec3, up: Vec3 = .up) -> Quat {
        let forward = (target - origin).normalized
        let side = Vec3.cross(forward, up).normalized
        let trueUp = Vec3.cross(side, forward)

        // Convert the rotation basis back into a quaternion.
        let trace = side.x + trueUp.y + -forward.z
        var quat: Quat

        if trace > 0 {
            let s = sqrt(trace + 1.0) * 2
            quat = Quat(
                x: (trueUp.z - -forward.y) / s,
                y: (-forward.x - side.z) / s,
                z: (side.y - trueUp.x) / s,
                w: 0.25 * s
            )
        } else if side.x > trueUp.y, side.x > -forward.z {
            let s = sqrt(1.0 + side.x - trueUp.y + forward.z) * 2
            quat = Quat(
                x: 0.25 * s,
                y: (trueUp.x + side.y) / s,
                z: (-forward.x + side.z) / s,
                w: (trueUp.z - -forward.y) / s
            )
        } else if trueUp.y > -forward.z {
            let s = sqrt(1.0 + trueUp.y - side.x + forward.z) * 2
            quat = Quat(
                x: (trueUp.x + side.y) / s,
                y: 0.25 * s,
                z: (-forward.y + trueUp.z) / s,
                w: (-forward.x + side.z) / s
            )
        } else {
            let s = sqrt(1.0 + -forward.z - side.x - trueUp.y) * 2
            quat = Quat(
                x: (-forward.y + trueUp.z) / s,
                y: (-forward.x + side.z) / s,
                z: 0.25 * s,
                w: (side.y - trueUp.x) / s
            )
        }

        return quat.normalized
    }

    // MARK: Properties

    @inlinable public var lengthSquared: Float {
        x * x + y * y + z * z + w * w
    }

    @inlinable public var length: Float {
        lengthSquared.squareRoot()
    }

    @inlinable public var normalized: Quat {
        let len = length
        guard len > 0 else { return .identity }
        let inverse = 1.0 / len
        return Quat(x: x * inverse, y: y * inverse, z: z * inverse, w: w * inverse)
    }

    /// The conjugate, which for a unit quaternion is its inverse.
    @inlinable public var conjugate: Quat {
        Quat(x: -x, y: -y, z: -z, w: w)
    }

    /// The rotation as a `simd_quatf`, for handing to Metal or `simd`.
    @inlinable public var simd: simd_quatf {
        simd_quatf(ix: x, iy: y, iz: z, r: w)
    }

    // MARK: Operations

    /// Composes two rotations: `self` applied *after* `other`.
    @inlinable public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z
        )
    }

    /// Rotates a vector by the quaternion.
    @inlinable public func rotate(_ vector: Vec3) -> Vec3 {
        // v' = v + 2 * cross(q.xyz, cross(q.xyz, v) + q.w * v)
        let q = SIMD3<Float>(x, y, z)
        let v = vector.components
        let t = 2.0 * simd_cross(q, v)
        return Vec3(v + t * w + simd_cross(q, t))
    }

    /// Spherically interpolates between two rotations.
    ///
    /// Falls back to a normalised linear blend when the rotations are nearly
    /// opposite, where `slerp` is numerically unstable.
    public static func slerp(_ a: Quat, _ b: Quat, _ t: Float) -> Quat {
        var cosine = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w

        var target = b
        if cosine < 0 {
            cosine = -cosine
            target = Quat(x: -b.x, y: -b.y, z: -b.z, w: -b.w)
        }

        if cosine > 0.9995 {
            return Quat(
                x: a.x + (target.x - a.x) * t,
                y: a.y + (target.y - a.y) * t,
                z: a.z + (target.z - a.z) * t,
                w: a.w + (target.w - a.w) * t
            ).normalized
        }

        let theta = acos(clamp(cosine, -1, 1))
        let sinTheta = sin(theta)
        let scaleA = sin((1 - t) * theta) / sinTheta
        let scaleB = sin(t * theta) / sinTheta

        return Quat(
            x: a.x * scaleA + target.x * scaleB,
            y: a.y * scaleA + target.y * scaleB,
            z: a.z * scaleA + target.z * scaleB,
            w: a.w * scaleA + target.w * scaleB
        )
    }
}
