/// Rigid-body dynamics state for simarcade props and vehicles.
///
/// Value-type representation so it fits directly inside `ContiguousArray` ECS columns.

import Foundation

public struct RigidBody: Codable, Sendable, Equatable {
    public var mass: Float
    public var inverseMass: Float
    /// Principal moments of inertia in body-local space.
    public var inertia: Vec3
    public var inverseInertia: Vec3

    public var linearVelocity: Vec3 = .zero
    public var angularVelocity: Vec3 = .zero

    public var linearDamping: Float = 0.08
    public var angularDamping: Float = 0.25
    public var gravityScale: Float = 1.0

    public var isStatic: Bool
    public var isKinematic: Bool

    public init(
        mass: Float,
        inertia: Vec3,
        linearDamping: Float = 0.08,
        angularDamping: Float = 0.25,
        gravityScale: Float = 1.0,
        isStatic: Bool = false,
        isKinematic: Bool = false
    ) {
        self.isStatic = isStatic
        self.isKinematic = isKinematic
        if isStatic || isKinematic || mass <= 0 {
            self.mass = 0
            self.inverseMass = 0
            self.inertia = .zero
            self.inverseInertia = .zero
        } else {
            self.mass = mass
            self.inverseMass = 1.0 / mass
            self.inertia = inertia
            self.inverseInertia = Vec3(
                inertia.x > 0 ? 1.0 / inertia.x : 0,
                inertia.y > 0 ? 1.0 / inertia.y : 0,
                inertia.z > 0 ? 1.0 / inertia.z : 0
            )
        }
        self.linearDamping = linearDamping
        self.angularDamping = angularDamping
        self.gravityScale = gravityScale
    }

    public static let `static` = RigidBody(mass: 0, inertia: .zero, isStatic: true)

    public static func box(mass: Float, halfExtents: Vec3) -> RigidBody {
        let sx = halfExtents.x * 2
        let sy = halfExtents.y * 2
        let sz = halfExtents.z * 2
        let factor = mass / 12.0
        let inertia = Vec3(
            factor * (sy * sy + sz * sz),
            factor * (sx * sx + sz * sz),
            factor * (sx * sx + sy * sy)
        )
        return RigidBody(mass: mass, inertia: inertia)
    }

    public static func sphere(mass: Float, radius: Float) -> RigidBody {
        let i = 0.4 * mass * radius * radius
        return RigidBody(mass: mass, inertia: Vec3(i, i, i))
    }

    /// World-space inverse inertia tensor diagonal approximation rotated into world space.
    public func worldInverseInertia(_ orientation: Quat, vector: Vec3) -> Vec3 {
        guard inverseMass > 0 else { return .zero }
        let local = orientation.conjugate.rotate(vector)
        let scaled = Vec3(local.x * inverseInertia.x, local.y * inverseInertia.y, local.z * inverseInertia.z)
        return orientation.rotate(scaled)
    }

    /// Integrates gravity and damping over `dt`.
    public mutating func integrateForces(dt: Float, gravity: Float = -9.81) {
        guard !isStatic, !isKinematic, inverseMass > 0 else { return }
        linearVelocity.y += gravity * gravityScale * dt
        linearVelocity *= max(0, 1 - linearDamping * dt)
        angularVelocity *= max(0, 1 - angularDamping * dt)
    }

    /// Integrates linear and angular velocity into `transform` over `dt`.
    public mutating func integrateVelocities(transform: inout Transform, dt: Float) {
        guard !isStatic, !isKinematic, inverseMass > 0 else { return }
        transform.position += linearVelocity * dt
        let omega = angularVelocity
        let spin = Quat(x: omega.x, y: omega.y, z: omega.z, w: 0)
        let q = transform.rotation
        let dq = spin * q
        transform.rotation = Quat(
            x: q.x + 0.5 * dt * dq.x,
            y: q.y + 0.5 * dt * dq.y,
            z: q.z + 0.5 * dt * dq.z,
            w: q.w + 0.5 * dt * dq.w
        ).normalized
    }
}
