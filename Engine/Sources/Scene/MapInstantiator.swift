/// Turns a map into running ECS entities.
///
/// Games call this after loading a map: it creates one entity per gameplay marker,
/// colliders for placed props, and optionally a car at the first spawn point.

import Foundation

public enum MapInstantiator {
    /// Where a car should start on a map: the first spawn point, otherwise the start of
    /// the first road, otherwise the middle of the map.
    public static func startPose(for document: MapDocument, roads: [RoadGeometry]) -> (position: Vec3, heading: Float) {
        if let spawn = document.spawnPoints.first {
            return (spawn.position, spawn.heading)
        }
        if let road = roads.first(where: \.isUsable) {
            let frame = road.frame(atDistance: min(10, road.length * 0.5))
            return (frame.position, frame.forward.heading)
        }
        let height = document.terrain?.height(x: 0, z: 0) ?? 0
        return (Vec3(0, height, 0), 0)
    }

    /// Creates the map's entities in `world` and returns the player's car, if one was asked for.
    @discardableResult
    public static func instantiate(
        _ document: MapDocument, roads: [RoadGeometry], into world: World,
        spawnPlayer: Bool, configuration: VehicleConfiguration = VehicleConfiguration(),
        carAsset: String = ProceduralAssets.car,
        carScale: Vec3 = .one,
        carRotation: Quat = .identity,
        wheelRig: VehicleWheelRig? = nil
    ) -> Entity? {
        func addMarker(_ kind: MarkerComponent.Kind, name: String, order: Int, transform: Transform) {
            let entity = world.createEntity()
            world.set(TransformComponent(transform), for: entity)
            world.set(MarkerComponent(kind: kind, name: name, order: order), for: entity)
        }

        for (index, spawn) in document.spawnPoints.enumerated() {
            addMarker(.spawn, name: spawn.name, order: index,
                      transform: Transform(position: spawn.position, rotation: .heading(spawn.heading)))
        }
        for (index, checkpoint) in document.checkpoints.enumerated() {
            addMarker(.checkpoint, name: "Checkpoint \(index + 1)", order: index,
                      transform: Transform(position: checkpoint.position, rotation: .heading(checkpoint.heading)))
        }
        for (index, camera) in document.cameraPoints.enumerated() {
            addMarker(.camera, name: camera.name, order: index, transform: Transform(position: camera.position))
        }
        for (index, zone) in document.triggerZones.enumerated() {
            addMarker(.trigger, name: zone.name, order: index,
                      transform: Transform(position: zone.position, rotation: .heading(zone.heading), scale: zone.size))
        }

        // Instantiate colliders for placed props (rocks, trees, barriers, cones, signs).
        for prop in document.props {
            guard let spec = propPhysicsSpec(for: prop) else { continue }
            let entity = world.createEntity()
            world.set(TransformComponent(prop.transform), for: entity)
            world.set(spec.collider, for: entity)
            if let rigidBody = spec.rigidBody {
                world.set(rigidBody, for: entity)
            }
        }

        guard spawnPlayer else { return nil }
        let surface = MapSurface(document: document, roads: roads)
        let pose = startPose(for: document, roads: roads)
        let vehicle = RaycastVehicle(configuration: configuration, position: pose.position, heading: pose.heading,
                                     surface: surface, dropHeight: 0.3)
        let car = world.createEntity()
        let resolvedRig = wheelRig ?? (carAsset == ProceduralAssets.car
            ? VehicleWheelRig.autoDetect(model: ProceduralAssets.importedCarModel(), assetRotation: carRotation)
            : nil)
        world.set(TransformComponent(Transform(position: vehicle.state.position, rotation: vehicle.state.orientation)),
                  for: car)
        world.set(VehicleComponent(vehicle: vehicle, assetID: carAsset, assetScale: carScale,
                                   assetRotation: carRotation, wheelRig: resolvedRig),
                  for: car)
        world.set(vehicleCollider(for: configuration), for: car)
        world.set(PlayerControlledTag(), for: car)
        return car
    }

    /// Standard simarcade box collider for a vehicle configuration.
    public static func vehicleCollider(for configuration: VehicleConfiguration) -> ColliderComponent {
        ColliderComponent(
            shape: .box(halfExtents: Vec3(
                configuration.halfTrack + 0.08,
                0.62,
                (configuration.frontAxle + configuration.rearAxle) * 0.5 + 0.85
            )),
            material: .car,
            filter: .vehicle
        )
    }

    /// Maps built-in prop assets to appropriate static or dynamic colliders.
    private static func propPhysicsSpec(for prop: PropObject) -> (collider: ColliderComponent, rigidBody: RigidBodyComponent?)? {
        let s = prop.transform.scale
        let avgScale = (s.x + s.y + s.z) / 3.0
        switch prop.assetID {
        case ProceduralAssets.rock:
            let collider = ColliderComponent(
                shape: .sphere(radius: 0.9 * avgScale, offset: Vec3(0, 0.5 * s.y, 0)),
                material: .prop,
                filter: .staticProp
            )
            return (collider, nil)
        case ProceduralAssets.pine, ProceduralAssets.palm:
            let collider = ColliderComponent(
                shape: .capsule(radius: 0.35 * max(s.x, s.z), halfHeight: 2.2 * s.y, offset: Vec3(0, 2.2 * s.y, 0)),
                material: .prop,
                filter: .staticProp
            )
            return (collider, nil)
        case ProceduralAssets.barrier:
            let collider = ColliderComponent(
                shape: .box(halfExtents: Vec3(1.0 * s.x, 0.45 * s.y, 0.32 * s.z), offset: Vec3(0, 0.45 * s.y, 0)),
                material: .barrier,
                filter: .barrier
            )
            return (collider, nil)
        case ProceduralAssets.cone:
            let collider = ColliderComponent(
                shape: .capsule(radius: 0.2 * max(s.x, s.z), halfHeight: 0.25 * s.y, offset: Vec3(0, 0.35 * s.y, 0)),
                material: .cone,
                filter: .dynamicProp
            )
            let rb = RigidBodyComponent(body: .sphere(mass: 4.0, radius: 0.35), uprightStabilization: 0.1)
            return (collider, rb)
        case ProceduralAssets.sign:
            let collider = ColliderComponent(
                shape: .capsule(radius: 0.15 * max(s.x, s.z), halfHeight: 1.4 * s.y, offset: Vec3(0, 1.4 * s.y, 0)),
                material: .prop,
                filter: .staticProp
            )
            return (collider, nil)
        case ProceduralAssets.arch:
            // Arch pillars sit on +/- 0.5 * scale.x; leave the driving lane clear.
            return nil
        default:
            if prop.assetID.hasPrefix("model:") {
                let collider = ColliderComponent(
                    shape: .box(halfExtents: Vec3(1.0 * s.x, 1.0 * s.y, 1.0 * s.z), offset: Vec3(0, 1.0 * s.y, 0)),
                    material: .prop,
                    filter: .staticProp
                )
                return (collider, nil)
            }
            return nil
        }
    }
}
