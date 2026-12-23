/// ECS integration for simarcade rigid-body dynamics and collision resolution.
///
/// Connects `World` (`VehicleComponent`, `ColliderComponent`, `RigidBodyComponent`,
/// `TransformComponent`) with `CollisionWorld` and continuous spline road-barrier
/// wall sliding.

import Foundation

// MARK: - ECS Components

/// Attaches a 3D collision shape and material to an entity.
public struct ColliderComponent: Component {
    public var shape: ColliderShape
    public var material: PhysicsMaterial
    public var filter: CollisionFilter
    public var isTrigger: Bool

    public init() {
        shape = .box(halfExtents: Vec3(0.5, 0.5, 0.5))
        material = .prop
        filter = CollisionFilter()
        isTrigger = false
    }

    public init(
        shape: ColliderShape,
        material: PhysicsMaterial = .prop,
        filter: CollisionFilter = CollisionFilter(),
        isTrigger: Bool = false
    ) {
        self.shape = shape
        self.material = material
        self.filter = filter
        self.isTrigger = isTrigger
    }
}

/// Attaches rigid-body dynamics to a non-vehicle entity (e.g. cones, barrels, crates).
public struct RigidBodyComponent: Component {
    public var body: RigidBody
    /// 0 = full 3D tumble, 1 = keep upright.
    public var uprightStabilization: Float

    public init() {
        body = .static
        uprightStabilization = 0
    }

    public init(body: RigidBody, uprightStabilization: Float = 0) {
        self.body = body
        self.uprightStabilization = uprightStabilization
    }
}

/// A resolved contact event in ECS terms.
public struct PhysicsEvent: Sendable, Equatable {
    public var entityA: Entity?
    public var entityB: Entity?
    public var point: Vec3
    public var normal: Vec3
    public var impulse: Float
    public var isTrigger: Bool
}

// MARK: - PhysicsSystem

public enum PhysicsSystem {
    /// Extracts the road geometries for all roads in `document` that have `barriers == true`.
    public static func barrierRoadGeometries(
        for document: MapDocument,
        roads: [UUID: RoadGeometry]
    ) -> [RoadGeometry] {
        document.roads.compactMap { road in
            guard road.barriers else { return nil }
            return roads[road.id]
        }
    }

    /// Builds static guardrail OBB segments along the left and right edges of every
    /// road in `document` that has `barriers == true` (used for raycast queries and
    /// non-vehicle dynamic props).
    public static func barrierEntries(
        for document: MapDocument,
        roads: [UUID: RoadGeometry],
        startingID: Int = 1_000_000
    ) -> [PhysicsBodyEntry] {
        var entries: [PhysicsBodyEntry] = []
        var nextID = startingID

        for road in document.roads where road.barriers {
            guard let geometry = roads[road.id], geometry.isUsable else { continue }
            let step: Float = 8.0
            let sampleCount = max(2, Int(ceil(geometry.length / step)))
            let actualStep = geometry.length / Float(sampleCount)

            for i in 0..<sampleCount {
                let d0 = Float(i) * actualStep
                let d1 = min(geometry.length, Float(i + 1) * actualStep)
                if !road.closed && i == sampleCount - 1 && d1 - d0 < 0.5 { continue }

                let f0 = geometry.frame(atDistance: d0)
                let f1 = geometry.frame(atDistance: d1)

                for side: Float in [-1, 1] {
                    let p0 = f0.position + f0.right * (side * (f0.width * 0.5 + 0.7))
                    let p1 = f1.position + f1.right * (side * (f1.width * 0.5 + 0.7))
                    let seg = p1 - p0
                    let len = seg.length
                    guard len > 0.25 else { continue }

                    let mid = (p0 + p1) * 0.5 + Vec3(0, 0.55, 0)
                    let forward = seg / len
                    let heading = forward.heading
                    let entry = PhysicsBodyEntry(
                        id: nextID,
                        position: mid,
                        rotation: Quat.heading(heading),
                        shape: .box(halfExtents: Vec3(0.20, 0.65, len * 0.5)),
                        body: .static,
                        material: .barrier,
                        filter: CollisionFilter(layer: .barrier, mask: [.dynamicBody])
                    )
                    entries.append(entry)
                    nextID += 1
                }
            }
        }

        return entries
    }

    /// Steps all dynamic rigid bodies, applies continuous spline road-barrier sliding
    /// and simarcade stabilization to vehicles, solves collisions among vehicles and
    /// props, and writes updated poses/velocities back into `world`.
    @discardableResult
    public static func step(
        world: World,
        surface: any SurfaceQuery,
        barriers: [PhysicsBodyEntry] = [],
        barrierRoads: [RoadGeometry] = [],
        deltaTime: Float
    ) -> [PhysicsEvent] {
        guard deltaTime > 0 else { return [] }

        // 1. Gather vehicles and resolve continuous spline road barriers first (seam-free wall sliding).
        var vehicleEntities: [Entity] = []
        var entries: [PhysicsBodyEntry] = []
        var entityForID: [Int: Entity] = [:]
        var nextID = 1

        var vehicleStartPositions: [Int: Vec3] = [:]
        world.query(VehicleComponent.self, TransformComponent.self).forEach { chunk in
            let entities = Array(chunk.entities)
            chunk.withColumn(VehicleComponent.self) { vehicles in
                for i in vehicles.indices {
                    vehicles[i].vehicle.applySimarcadeStabilizer(deltaTime: deltaTime)
                    if !barrierRoads.isEmpty {
                        vehicles[i].vehicle.resolveRoadBarriers(
                            barrierRoadGeometries: barrierRoads,
                            deltaTime: deltaTime
                        )
                    }
                    let v = vehicles[i].vehicle
                    let c = v.configuration
                    let halfExtents = Vec3(
                        c.halfTrack + 0.06,
                        0.60,
                        (c.frontAxle + c.rearAxle) * 0.5 + 0.82
                    )
                    var body = RigidBody(
                        mass: c.mass,
                        inertia: Vec3(c.pitchInertia, c.yawInertia, c.rollInertia),
                        linearDamping: 0,
                        angularDamping: 0,
                        gravityScale: 0
                    )
                    body.linearVelocity = v.state.velocity
                    body.angularVelocity = v.state.angularVelocity

                    let collider = world.get(ColliderComponent.self, for: entities[i])
                    let shape = collider?.shape ?? .box(halfExtents: halfExtents)
                    let material = collider?.material ?? .car
                    let filter = collider?.filter ?? .vehicle

                    let id = nextID
                    nextID += 1
                    entityForID[id] = entities[i]
                    vehicleEntities.append(entities[i])
                    vehicleStartPositions[id] = v.state.position

                    entries.append(PhysicsBodyEntry(
                        id: id,
                        position: v.state.position,
                        rotation: v.state.orientation,
                        shape: shape,
                        body: body,
                        material: material,
                        filter: filter,
                        isTrigger: false,
                        uprightStabilization: 0.85
                    ))
                }
            }
            // Keep TransformComponent in sync after barrier sliding.
            var poses: [Transform] = []
            chunk.withColumn(VehicleComponent.self) { vehicles in
                poses = vehicles.map {
                    let state = $0.vehicle.state
                    let drop = $0.vehicle.configuration.restingCenterHeight
                    return Transform(position: state.position - state.up * drop, rotation: state.orientation)
                }
            }
            chunk.withColumn(TransformComponent.self) { transforms in
                for index in transforms.indices where index < poses.count {
                    transforms[index].transform = poses[index]
                }
            }
        }

        // 2. Gather non-vehicle colliders (static props + dynamic rigid bodies).
        var rigidBodyEntries: [(bodyID: Int, entity: Entity)] = []
        world.query(ColliderComponent.self, TransformComponent.self)
            .without(VehicleComponent.self)
            .forEach { chunk in
                let entities = Array(chunk.entities)
                var colliders: [ColliderComponent] = []
                var transforms: [Transform] = []
                chunk.withColumn(ColliderComponent.self) { col in colliders = Array(col) }
                chunk.withColumn(TransformComponent.self) { xform in transforms = xform.map(\.transform) }

                for i in entities.indices {
                    let entity = entities[i]
                    let col = colliders[i]
                    let xform = transforms[i]
                    let id = nextID
                    nextID += 1
                    entityForID[id] = entity

                    if var rb = world.get(RigidBodyComponent.self, for: entity) {
                        rb.body.integrateForces(dt: deltaTime)
                        var updatedTransform = xform
                        rb.body.integrateVelocities(transform: &updatedTransform, dt: deltaTime)

                        let ground = surface.sample(
                            x: updatedTransform.position.x,
                            z: updatedTransform.position.z,
                            nearY: updatedTransform.position.y
                        )
                        if updatedTransform.position.y < ground.height {
                            updatedTransform.position.y = ground.height
                            if rb.body.linearVelocity.y < 0 {
                                rb.body.linearVelocity.y = -rb.body.linearVelocity.y * col.material.restitution * 0.4
                            }
                            rb.body.linearVelocity.x *= 0.92
                            rb.body.linearVelocity.z *= 0.92
                        }

                        entries.append(PhysicsBodyEntry(
                            id: id,
                            position: updatedTransform.position,
                            rotation: updatedTransform.rotation,
                            shape: col.shape,
                            body: rb.body,
                            material: col.material,
                            filter: col.filter,
                            isTrigger: col.isTrigger,
                            uprightStabilization: rb.uprightStabilization
                        ))
                        rigidBodyEntries.append((id, entity))
                    } else {
                        entries.append(PhysicsBodyEntry(
                            id: id,
                            position: xform.position,
                            rotation: xform.rotation,
                            shape: col.shape,
                            body: .static,
                            material: col.material,
                            filter: col.filter,
                            isTrigger: col.isTrigger
                        ))
                    }
                }
            }

        let vehicleCount = vehicleEntities.count
        let rigidCount = rigidBodyEntries.count
        let dynamicCount = vehicleCount + rigidCount
        guard dynamicCount > 0 else { return [] }

        // 3. Append static barrier entries (if barrierRoads is empty, let vehicles hit discrete barriers too).
        if barrierRoads.isEmpty {
            for var b in barriers {
                b.filter = .barrier
                entries.append(b)
            }
        } else {
            entries.append(contentsOf: barriers)
        }

        // 4. Solve all contacts deterministically.
        let rawEvents = CollisionWorld.solve(&entries, deltaTime: deltaTime)

        // 5. Write resolved positions & velocities back to vehicles.
        for idx in 0..<vehicleCount {
            let entry = entries[idx]
            let entity = vehicleEntities[idx]
            guard var comp = world.get(VehicleComponent.self, for: entity),
                  let startPos = vehicleStartPositions[entry.id] else { continue }
            let delta = entry.position - startPos
            if delta.lengthSquared > 1e-10 || entry.body.linearVelocity != comp.vehicle.state.velocity
                || entry.body.angularVelocity != comp.vehicle.state.angularVelocity {
                comp.vehicle.applyCollisionResponse(
                    positionDelta: delta,
                    velocity: entry.body.linearVelocity,
                    angularVelocity: entry.body.angularVelocity
                )
                world.set(comp, for: entity)

                let state = comp.vehicle.state
                let drop = comp.vehicle.configuration.restingCenterHeight
                world.set(
                    TransformComponent(Transform(position: state.position - state.up * drop, rotation: state.orientation)),
                    for: entity
                )
            }
        }

        // 6. Write resolved positions & velocities back to dynamic rigid bodies.
        for offset in 0..<rigidCount {
            let entry = entries[vehicleCount + offset]
            let entity = rigidBodyEntries[offset].entity
            if var rb = world.get(RigidBodyComponent.self, for: entity) {
                rb.body = entry.body
                world.set(rb, for: entity)
            }
            if var xform = world.get(TransformComponent.self, for: entity) {
                xform.transform.position = entry.position
                xform.transform.rotation = entry.rotation
                world.set(xform, for: entity)
            }
        }

        // 7. Map events back to ECS entities.
        return rawEvents.map { ev in
            PhysicsEvent(
                entityA: entityForID[ev.idA],
                entityB: entityForID[ev.idB],
                point: ev.point,
                normal: ev.normal,
                impulse: ev.impulse,
                isTrigger: ev.isTrigger
            )
        }
    }
}
