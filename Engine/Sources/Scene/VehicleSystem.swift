/// Cars as ECS entities.
///
/// Every car is an entity with a `TransformComponent` (where it is drawn) and a
/// `VehicleComponent` (its physics). `VehicleSystem` steps every car once per fixed
/// simulation step and copies the result into the transform.

import Foundation

/// Where an entity is in the world.
public struct TransformComponent: Component {
    public var transform: Transform = .identity
    public init() {}
    public init(_ transform: Transform) { self.transform = transform }
}

/// A simulated car.
public struct VehicleComponent: Component {
    public var vehicle: RaycastVehicle
    /// What the driver is asking for this step.
    public var input: VehicleInput = .none
    /// Which model to draw.
    public var assetID: String = ProceduralAssets.car
    /// Visual scale applied to the rendered car model.
    public var assetScale: Vec3 = .one
    /// Local visual orientation offset (for example `Quat.heading(.pi)` when a model faces +Z).
    public var assetRotation: Quat = .identity
    /// Optional submesh rig that rotates/steers wheels from `vehicle.state.wheels`.
    public var wheelRig: VehicleWheelRig? = nil

    public init() {
        vehicle = RaycastVehicle(configuration: VehicleConfiguration(), position: .zero, heading: 0,
                                 surface: FlatSurface())
    }

    public init(
        vehicle: RaycastVehicle,
        assetID: String = ProceduralAssets.car,
        assetScale: Vec3 = .one,
        assetRotation: Quat = .identity,
        wheelRig: VehicleWheelRig? = nil
    ) {
        self.vehicle = vehicle
        self.assetID = assetID
        self.assetScale = assetScale
        self.assetRotation = assetRotation
        self.wheelRig = wheelRig
    }
}

/// Previous fixed-step snapshot of a vehicle for smooth display-rate interpolation.
public struct VehiclePoseSnapshot: Sendable {
    public var position: Vec3
    public var orientation: Quat
    public var centerPosition: Vec3
    public var forward: Vec3
    public var velocity: Vec3
    public var wheels: [WheelState]

    public init(
        position: Vec3,
        orientation: Quat,
        centerPosition: Vec3,
        forward: Vec3,
        velocity: Vec3,
        wheels: [WheelState]
    ) {
        self.position = position
        self.orientation = orientation
        self.centerPosition = centerPosition
        self.forward = forward
        self.velocity = velocity
        self.wheels = wheels
    }
}

/// Marks the car the player drives.
public struct PlayerControlledTag: TagComponent {
    public init() {}
}

/// A named marker from the map, such as a spawn point or camera point.
public struct MarkerComponent: Component {
    public enum Kind: Sendable { case spawn, checkpoint, camera, trigger }

    public var kind: Kind = .spawn
    public var name: String = ""
    public var order: Int = 0
    public init() {}
    public init(kind: Kind, name: String, order: Int) {
        self.kind = kind
        self.name = name
        self.order = order
    }
}

public enum VehicleSystem {
    /// Steps every car by one fixed step.
    public static func step(world: World, surface: any SurfaceQuery, deltaTime: Float) {
        world.query(VehicleComponent.self, TransformComponent.self).forEach { chunk in
            chunk.withColumn(VehicleComponent.self) { vehicles in
                for index in vehicles.indices {
                    vehicles[index].vehicle.step(input: vehicles[index].input, surface: surface, deltaTime: deltaTime)
                }
            }
            // Copy the physics result to the transform in the same chunk.
            var poses: [Transform] = []
            chunk.withColumn(VehicleComponent.self) { vehicles in
                poses = vehicles.map {
                    // The physics tracks the centre of mass; the model's origin is between
                    // the wheels on the ground.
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
    }

    /// Captures all vehicles' transforms and wheel states before stepping physics so visuals
    /// can interpolate smoothly across sub-step display frames.
    public static func captureSnapshots(world: World) -> [Entity: VehiclePoseSnapshot] {
        var result: [Entity: VehiclePoseSnapshot] = [:]
        world.query(VehicleComponent.self, TransformComponent.self).forEach { chunk in
            let entities = Array(chunk.entities)
            var vehicles: [VehicleComponent] = []
            var transforms: [TransformComponent] = []
            chunk.withColumn(VehicleComponent.self) { vehicles = Array($0) }
            chunk.withColumn(TransformComponent.self) { transforms = Array($0) }
            for i in entities.indices where i < vehicles.count && i < transforms.count {
                let v = vehicles[i].vehicle.state
                let t = transforms[i].transform
                result[entities[i]] = VehiclePoseSnapshot(
                    position: t.position,
                    orientation: t.rotation,
                    centerPosition: v.position,
                    forward: v.forward,
                    velocity: v.velocity,
                    wheels: v.wheels
                )
            }
        }
        return result
    }

    /// Computes a smoothly interpolated camera target pose & wheels for a specific vehicle entity.
    public static func interpolatedState(
        for entity: Entity,
        in world: World,
        previous: [Entity: VehiclePoseSnapshot],
        alpha: Float
    ) -> (centerPosition: Vec3, forward: Vec3, velocity: Vec3, wheels: [WheelState])? {
        guard let comp = world.get(VehicleComponent.self, for: entity) else { return nil }
        let curr = comp.vehicle.state
        let t = clamp(alpha, 0, 1)
        guard let prev = previous[entity] else {
            return (curr.position, curr.forward, curr.velocity, curr.wheels)
        }
        let centerPos = Vec3.lerp(prev.centerPosition, curr.position, t)
        let rot = Quat.slerp(prev.orientation, curr.orientation, t)
        let fwd = rot.rotate(.forward)
        let vel = Vec3.lerp(prev.velocity, curr.velocity, t)
        let wheels = interpolateWheels(prev: prev.wheels, curr: curr.wheels, alpha: t)
        return (centerPos, fwd, vel, wheels)
    }

    private static func interpolateWheels(prev: [WheelState], curr: [WheelState], alpha: Float) -> [WheelState] {
        guard prev.count == curr.count else { return curr }
        var out = curr
        for i in curr.indices {
            out[i].steerAngle = lerp(prev[i].steerAngle, curr[i].steerAngle, alpha)
            out[i].spin = lerp(prev[i].spin, curr[i].spin, alpha)
            out[i].compression = lerp(prev[i].compression, curr[i].compression, alpha)
        }
        return out
    }

    /// Objects for the renderer to draw this frame, one per car, optionally interpolated
    /// between `previous` simulation states and the current `world` with factor `alpha`.
    public static func renderObjects(
        world: World,
        previous: [Entity: VehiclePoseSnapshot] = [:],
        alpha: Float = 1
    ) -> [SceneObject] {
        let blend = clamp(alpha, 0, 1)
        var objects: [SceneObject] = []
        world.query(VehicleComponent.self, TransformComponent.self).forEach { chunk in
            let entities = Array(chunk.entities)
            var comps: [VehicleComponent] = []
            var transforms: [TransformComponent] = []
            chunk.withColumn(VehicleComponent.self) { comps = Array($0) }
            chunk.withColumn(TransformComponent.self) { transforms = Array($0) }

            for index in entities.indices where index < comps.count && index < transforms.count {
                let comp = comps[index]
                var modelTransform = transforms[index].transform
                var wheels = comp.vehicle.state.wheels
                if let prev = previous[entities[index]], blend < 0.9999 {
                    modelTransform.position = Vec3.lerp(prev.position, modelTransform.position, blend)
                    modelTransform.rotation = Quat.slerp(prev.orientation, modelTransform.rotation, blend)
                    wheels = interpolateWheels(prev: prev.wheels, curr: wheels, alpha: blend)
                }
                modelTransform.rotation = (modelTransform.rotation * comp.assetRotation).normalized
                modelTransform.scale = comp.assetScale
                let subTransforms = comp.wheelRig?.submeshTransforms(
                    wheels: wheels,
                    assetRotation: comp.assetRotation,
                    assetScale: comp.assetScale
                ) ?? [:]
                objects.append(SceneObject(
                    assetID: comp.assetID,
                    transform: modelTransform.matrix,
                    submeshTransforms: subTransforms
                ))
            }
        }
        return objects
    }
}
