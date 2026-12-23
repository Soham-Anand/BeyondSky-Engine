/// Deterministic spatial-hash broadphase, sequential impulse solver, and scene queries.
///
/// Designed for simarcade racing: vehicles, dynamic props (cones, barrels), static
/// obstacles (rocks, trees), and road guardrails all interact through one solver.

import Foundation

/// A physics body entry submitted to `CollisionWorld.solve(...)`.
public struct PhysicsBodyEntry: Sendable {
    public var id: Int
    public var position: Vec3
    public var rotation: Quat
    public var shape: ColliderShape
    public var body: RigidBody
    public var material: PhysicsMaterial
    public var filter: CollisionFilter
    public var isTrigger: Bool
    /// Optional yaw-lock / upright bias (0 = full 3D tumble, 1 = keep mostly upright).
    public var uprightStabilization: Float

    public init(
        id: Int,
        position: Vec3,
        rotation: Quat,
        shape: ColliderShape,
        body: RigidBody,
        material: PhysicsMaterial = .prop,
        filter: CollisionFilter = CollisionFilter(),
        isTrigger: Bool = false,
        uprightStabilization: Float = 0
    ) {
        self.id = id
        self.position = position
        self.rotation = rotation
        self.shape = shape
        self.body = body
        self.material = material
        self.filter = filter
        self.isTrigger = isTrigger
        self.uprightStabilization = uprightStabilization
    }
}

/// A resolved contact emitted by `CollisionWorld.solve(...)`.
public struct PhysicsContactEvent: Sendable, Equatable {
    public var idA: Int
    public var idB: Int
    public var point: Vec3
    public var normal: Vec3
    public var impulse: Float
    public var isTrigger: Bool
}

/// Result of a raycast query against `CollisionWorld`.
public struct PhysicsRayHit: Sendable, Equatable {
    public var bodyID: Int
    public var distance: Float
    public var point: Vec3
    public var normal: Vec3
}

public enum CollisionWorld {
    public static let solverIterations = 4
    private static let cellSize: Float = 8.0
    private static let baumgarteSlop: Float = 0.005
    private static let baumgartePercent: Float = 0.35

    private struct GridCell: Hashable {
        var x: Int32
        var z: Int32
    }

    private struct ContactPair {
        var idxA: Int
        var idxB: Int
        var manifold: ContactManifold
        var restitution: Float
        var friction: Float
        var accumulatedNormalImpulse: Float = 0
    }

    /// Runs broadphase, narrowphase, and sequential-impulse resolution over `bodies`.
    /// Returns all contact/trigger events generated during this step.
    @discardableResult
    public static func solve(_ bodies: inout [PhysicsBodyEntry], deltaTime: Float) -> [PhysicsContactEvent] {
        guard bodies.count > 1, deltaTime > 0 else { return [] }

        // 1. Broadphase: 2D XZ spatial hash (fast for open-world racing tracks).
        var aabbs = [AABB](repeating: .empty, count: bodies.count)
        var grid: [GridCell: [Int]] = [:]
        grid.reserveCapacity(bodies.count * 2)

        for i in bodies.indices {
            let box = bodies[i].shape.worldAABB(position: bodies[i].position, rotation: bodies[i].rotation)
            aabbs[i] = box
            let minX = Int32(floor(box.min.x / cellSize))
            let maxX = Int32(floor(box.max.x / cellSize))
            let minZ = Int32(floor(box.min.z / cellSize))
            let maxZ = Int32(floor(box.max.z / cellSize))
            for cx in minX...maxX {
                for cz in minZ...maxZ {
                    grid[GridCell(x: cx, z: cz), default: []].append(i)
                }
            }
        }

        // Collect unique deterministic candidate pairs (i < j).
        var seenPairs = Set<UInt64>()
        seenPairs.reserveCapacity(bodies.count * 4)
        var contacts: [ContactPair] = []
        var events: [PhysicsContactEvent] = []

        for cellIndices in grid.values where cellIndices.count > 1 {
            for aPos in 0..<(cellIndices.count - 1) {
                let i = cellIndices[aPos]
                for bPos in (aPos + 1)..<cellIndices.count {
                    let j = cellIndices[bPos]
                    let lo = min(i, j)
                    let hi = max(i, j)
                    if bodies[lo].body.isStatic && bodies[hi].body.isStatic { continue }
                    if !bodies[lo].filter.collides(with: bodies[hi].filter) { continue }
                    let key = (UInt64(UInt32(lo)) << 32) | UInt64(UInt32(hi))
                    guard seenPairs.insert(key).inserted else { continue }
                    guard aabbs[lo].intersects(aabbs[hi]) else { continue }

                    guard let manifold = CollisionDetection.test(
                        bodies[lo].shape, posA: bodies[lo].position, rotA: bodies[lo].rotation,
                        bodies[hi].shape, posB: bodies[hi].position, rotB: bodies[hi].rotation
                    ) else { continue }

                    if bodies[lo].isTrigger || bodies[hi].isTrigger {
                        events.append(PhysicsContactEvent(
                            idA: bodies[lo].id, idB: bodies[hi].id,
                            point: manifold.point, normal: manifold.normal,
                            impulse: 0, isTrigger: true
                        ))
                        continue
                    }

                    let restitution = max(bodies[lo].material.restitution, bodies[hi].material.restitution)
                    let friction = (bodies[lo].material.friction * bodies[hi].material.friction).squareRoot()
                    contacts.append(ContactPair(
                        idxA: lo, idxB: hi, manifold: manifold,
                        restitution: restitution, friction: friction
                    ))
                }
            }
        }

        // Sort deterministically by body IDs so solver order never depends on Dictionary hash order.
        contacts.sort {
            if bodies[$0.idxA].id != bodies[$1.idxA].id { return bodies[$0.idxA].id < bodies[$1.idxA].id }
            return bodies[$0.idxB].id < bodies[$1.idxB].id
        }

        // 2. Sequential-impulse velocity solver.
        for _ in 0..<solverIterations {
            for cIdx in contacts.indices {
                var pair = contacts[cIdx]
                var a = bodies[pair.idxA]
                var b = bodies[pair.idxB]

                let invMassSum = a.body.inverseMass + b.body.inverseMass
                guard invMassSum > 0 else { continue }

                let n = pair.manifold.normal
                let rA = pair.manifold.point - a.position
                let rB = pair.manifold.point - b.position

                let velA = a.body.linearVelocity + Vec3.cross(a.body.angularVelocity, rA)
                let velB = b.body.linearVelocity + Vec3.cross(b.body.angularVelocity, rB)
                let relVel = velB - velA
                let velAlongNormal = Vec3.dot(relVel, n)

                if velAlongNormal < 0 {
                    let rnA = Vec3.cross(rA, n)
                    let rnB = Vec3.cross(rB, n)
                    let angTermA = Vec3.dot(Vec3.cross(a.body.worldInverseInertia(a.rotation, vector: rnA), rA), n)
                    let angTermB = Vec3.dot(Vec3.cross(b.body.worldInverseInertia(b.rotation, vector: rnB), rB), n)
                    let effectiveMass = invMassSum + angTermA + angTermB
                    guard effectiveMass > 1e-8 else { continue }

                    let e: Float = -velAlongNormal > 1.5 ? pair.restitution : 0
                    var j = -(1 + e) * velAlongNormal / effectiveMass
                    let prev = pair.accumulatedNormalImpulse
                    pair.accumulatedNormalImpulse = max(0, prev + j)
                    j = pair.accumulatedNormalImpulse - prev

                    let impulse = n * j
                    applyImpulse(&a, -impulse, r: rA)
                    applyImpulse(&b, impulse, r: rB)

                    // Coulomb friction impulse
                    let postVelA = a.body.linearVelocity + Vec3.cross(a.body.angularVelocity, rA)
                    let postVelB = b.body.linearVelocity + Vec3.cross(b.body.angularVelocity, rB)
                    let postRel = postVelB - postVelA
                    let tangentRaw = postRel - n * Vec3.dot(postRel, n)
                    let tLenSq = tangentRaw.lengthSquared
                    if tLenSq > 1e-8 {
                        let t = tangentRaw / tLenSq.squareRoot()
                        let rtA = Vec3.cross(rA, t)
                        let rtB = Vec3.cross(rB, t)
                        let tAngA = Vec3.dot(Vec3.cross(a.body.worldInverseInertia(a.rotation, vector: rtA), rA), t)
                        let tAngB = Vec3.dot(Vec3.cross(b.body.worldInverseInertia(b.rotation, vector: rtB), rB), t)
                        let tEffMass = invMassSum + tAngA + tAngB
                        if tEffMass > 1e-8 {
                            var jt = -Vec3.dot(postRel, t) / tEffMass
                            let maxFriction = pair.friction * j
                            jt = clamp(jt, -maxFriction, maxFriction)
                            let fImpulse = t * jt
                            applyImpulse(&a, -fImpulse, r: rA)
                            applyImpulse(&b, fImpulse, r: rB)
                        }
                    }

                    bodies[pair.idxA] = a
                    bodies[pair.idxB] = b
                    contacts[cIdx] = pair
                }
            }
        }

        // 3. Positional correction (Baumgarte with slop) + emit events.
        for pair in contacts {
            let invMassA = bodies[pair.idxA].body.inverseMass
            let invMassB = bodies[pair.idxB].body.inverseMass
            let invMassSum = invMassA + invMassB
            guard invMassSum > 0 else { continue }

            let depth = max(0, pair.manifold.penetration - baumgarteSlop)
            if depth > 0 {
                let correction = pair.manifold.normal * (depth / invMassSum * baumgartePercent)
                if invMassA > 0 { bodies[pair.idxA].position -= correction * invMassA }
                if invMassB > 0 { bodies[pair.idxB].position += correction * invMassB }
            }

            if pair.accumulatedNormalImpulse > 0 {
                events.append(PhysicsContactEvent(
                    idA: bodies[pair.idxA].id,
                    idB: bodies[pair.idxB].id,
                    point: pair.manifold.point,
                    normal: pair.manifold.normal,
                    impulse: pair.accumulatedNormalImpulse,
                    isTrigger: false
                ))
            }
        }

        return events
    }

    private static func applyImpulse(_ entry: inout PhysicsBodyEntry, _ impulse: Vec3, r: Vec3) {
        guard entry.body.inverseMass > 0 else { return }
        entry.body.linearVelocity += impulse * entry.body.inverseMass
        let angImpulse = entry.body.worldInverseInertia(entry.rotation, vector: Vec3.cross(r, impulse))
        if entry.uprightStabilization > 0 {
            let s = clamp(entry.uprightStabilization, 0, 1)
            let pitchRollKeep = 1 - s
            let yawKeep = 1 - s * 0.65
            entry.body.angularVelocity += Vec3(
                angImpulse.x * pitchRollKeep,
                angImpulse.y * yawKeep,
                angImpulse.z * pitchRollKeep
            )
        } else {
            entry.body.angularVelocity += angImpulse
        }
    }

    // MARK: - Scene Queries

    /// Casts a ray against `bodies`, returning the closest hit matching `mask`.
    public static func raycast(
        origin: Vec3,
        direction: Vec3,
        maxDistance: Float,
        mask: CollisionLayer = .all,
        in bodies: [PhysicsBodyEntry]
    ) -> PhysicsRayHit? {
        let ray = Ray(origin: origin, direction: direction)
        var best: PhysicsRayHit?

        for entry in bodies {
            guard !entry.filter.layer.intersection(mask).isEmpty else { continue }
            let box = entry.shape.worldAABB(position: entry.position, rotation: entry.rotation)
            guard let boxT = ray.intersection(with: box), boxT <= maxDistance else { continue }

            let center = entry.position + entry.rotation.rotate(entry.shape.offset)
            let hitT: Float?
            let hitNormal: Vec3

            switch entry.shape {
            case .sphere(let radius, _):
                hitT = ray.intersection(with: Sphere(center: center, radius: radius))
                if let t = hitT {
                    hitNormal = (ray.point(at: t) - center).normalized
                } else {
                    hitNormal = .up
                }
            case .box(let half, _):
                let invRot = entry.rotation.conjugate
                let localRay = Ray(
                    origin: invRot.rotate(ray.origin - center),
                    direction: invRot.rotate(ray.direction)
                )
                hitT = localRay.intersection(with: AABB(center: .zero, halfExtents: half))
                if let t = hitT {
                    let localHit = localRay.point(at: t)
                    let dx = abs(abs(localHit.x) - half.x)
                    let dy = abs(abs(localHit.y) - half.y)
                    let dz = abs(abs(localHit.z) - half.z)
                    let localN: Vec3
                    if dx <= dy && dx <= dz {
                        localN = Vec3(localHit.x >= 0 ? 1 : -1, 0, 0)
                    } else if dy <= dz {
                        localN = Vec3(0, localHit.y >= 0 ? 1 : -1, 0)
                    } else {
                        localN = Vec3(0, 0, localHit.z >= 0 ? 1 : -1)
                    }
                    hitNormal = entry.rotation.rotate(localN).normalized
                } else {
                    hitNormal = .up
                }
            case .capsule(let radius, let halfHeight, _):
                hitT = ray.intersection(with: Sphere(center: center, radius: radius + halfHeight * 0.5))
                if let t = hitT {
                    hitNormal = (ray.point(at: t) - center).normalized
                } else {
                    hitNormal = .up
                }
            }

            if let t = hitT, t <= maxDistance, best == nil || t < best!.distance {
                best = PhysicsRayHit(
                    bodyID: entry.id,
                    distance: t,
                    point: ray.point(at: t),
                    normal: hitNormal
                )
            }
        }

        return best
    }

    /// Returns IDs of all bodies overlapping a sphere.
    public static func overlapSphere(
        center: Vec3,
        radius: Float,
        mask: CollisionLayer = .all,
        in bodies: [PhysicsBodyEntry]
    ) -> [Int] {
        let probe = ColliderShape.sphere(radius: radius)
        let probeBox = probe.worldAABB(position: center, rotation: .identity)
        var hits: [Int] = []
        for entry in bodies {
            guard !entry.filter.layer.intersection(mask).isEmpty else { continue }
            guard probeBox.intersects(entry.shape.worldAABB(position: entry.position, rotation: entry.rotation)) else {
                continue
            }
            if CollisionDetection.test(probe, posA: center, rotA: .identity,
                                      entry.shape, posB: entry.position, rotB: entry.rotation) != nil {
                hits.append(entry.id)
            }
        }
        return hits
    }
}
