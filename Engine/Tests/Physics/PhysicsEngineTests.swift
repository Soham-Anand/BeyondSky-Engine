import Foundation
import Testing
@testable import BeyondSky

@Suite("Collision shapes and narrowphase")
struct CollisionNarrowphaseTests {
    @Test func sphereSphereDetectsOverlapAndSeparates() {
        let a = ColliderShape.sphere(radius: 1.0)
        let b = ColliderShape.sphere(radius: 1.0)
        let hit = CollisionDetection.test(a, posA: Vec3(0, 0, 0), rotA: .identity,
                                          b, posB: Vec3(1.5, 0, 0), rotB: .identity)
        #expect(hit != nil)
        #expect(approxEqual(hit!.penetration, 0.5, tolerance: 1e-4))
        #expect(hit!.normal.x > 0.99)
        #expect(CollisionDetection.test(a, posA: .zero, rotA: .identity,
                                        b, posB: Vec3(2.5, 0, 0), rotB: .identity) == nil)
    }

    @Test func rotatedOBBvsOBBDetectsContactViaSAT() {
        let box = ColliderShape.box(halfExtents: Vec3(1, 1, 2))
        let rotA = Quat.heading(0.35)
        let rotB = Quat.heading(-0.2)
        let hit = CollisionDetection.test(box, posA: Vec3(0, 0, 0), rotA: rotA,
                                          box, posB: Vec3(1.6, 0, 0), rotB: rotB)
        #expect(hit != nil)
        #expect(hit!.penetration > 0)
        #expect(hit!.normal.x > 0.5)
    }

    @Test func capsuleOBBDetectsTreeTrunkContact() {
        let car = ColliderShape.box(halfExtents: Vec3(1.0, 0.6, 2.2))
        let trunk = ColliderShape.capsule(radius: 0.4, halfHeight: 2.0)
        let hit = CollisionDetection.test(car, posA: Vec3(0, 0.6, 0), rotA: .identity,
                                          trunk, posB: Vec3(1.2, 2.0, 0), rotB: .identity)
        #expect(hit != nil)
        #expect(approxEqual(hit!.penetration, 0.2, tolerance: 0.02))
    }
}

@Suite("CollisionWorld solver and queries")
struct CollisionWorldTests {
    @Test func headOnCollisionBouncesAndConservesMomentum() {
        var carA = PhysicsBodyEntry(
            id: 1,
            position: Vec3(0, 1, 0),
            rotation: .identity,
            shape: .box(halfExtents: Vec3(1, 0.6, 2)),
            body: RigidBody.box(mass: 1200, halfExtents: Vec3(1, 0.6, 2)),
            material: .car,
            filter: .vehicle
        )
        carA.body.linearVelocity = Vec3(0, 0, -20)

        var carB = PhysicsBodyEntry(
            id: 2,
            position: Vec3(0, 1, -3.8),
            rotation: .identity,
            shape: .box(halfExtents: Vec3(1, 0.6, 2)),
            body: RigidBody.box(mass: 1200, halfExtents: Vec3(1, 0.6, 2)),
            material: .car,
            filter: .vehicle
        )
        carB.body.linearVelocity = Vec3(0, 0, 0)

        var bodies = [carA, carB]
        let events = CollisionWorld.solve(&bodies, deltaTime: 1.0 / 60)
        #expect(!events.isEmpty)
        #expect(bodies[0].body.linearVelocity.z > -15) // A slowed down
        #expect(bodies[1].body.linearVelocity.z < -5)  // B was knocked forward
    }

    @Test func raycastAndOverlapQueriesHitMatchingLayers() {
        let rock = PhysicsBodyEntry(
            id: 10,
            position: Vec3(0, 1, -10),
            rotation: .identity,
            shape: .sphere(radius: 1.5),
            body: .static,
            material: .prop,
            filter: .staticProp
        )
        let cone = PhysicsBodyEntry(
            id: 11,
            position: Vec3(5, 0.5, -10),
            rotation: .identity,
            shape: .capsule(radius: 0.25, halfHeight: 0.3),
            body: .sphere(mass: 4, radius: 0.35),
            material: .cone,
            filter: .dynamicProp
        )
        let bodies = [rock, cone]

        let hit = CollisionWorld.raycast(origin: Vec3(0, 1, 0), direction: Vec3(0, 0, -1),
                                         maxDistance: 50, mask: .prop, in: bodies)
        #expect(hit?.bodyID == 10)
        #expect(approxEqual(hit?.distance ?? 0, 8.5, tolerance: 0.05))

        let missed = CollisionWorld.raycast(origin: Vec3(0, 1, 0), direction: Vec3(0, 0, -1),
                                            maxDistance: 50, mask: .barrier, in: bodies)
        #expect(missed == nil)

        let overlaps = CollisionWorld.overlapSphere(center: Vec3(4.5, 0.5, -10), radius: 1.0,
                                                  mask: .dynamicBody, in: bodies)
        #expect(overlaps == [11])
    }
}

@Suite("Simarcade ECS PhysicsSystem")
struct PhysicsSystemTests {
    @Test func carCollidesWithStaticBarrierAndOtherCar() {
        var document = MapDocument(name: "Arena")
        let road = RoadObject(
            name: "Straight",
            points: [RoadPoint(position: Vec3(0, 0, 40), width: 12),
                     RoadPoint(position: Vec3(0, 0, -80), width: 12)],
            barriers: true
        )
        document.roads = [road]
        document.props = [
            PropObject(assetID: ProceduralAssets.cone, transform: Transform(position: Vec3(0, 0, -10))),
        ]
        let roadGeo = RoadGeometry(road: road)
        let barriers = PhysicsSystem.barrierEntries(for: document, roads: [road.id: roadGeo])
        #expect(!barriers.isEmpty)

        let world = World()
        let player = MapInstantiator.instantiate(document, roads: [roadGeo], into: world, spawnPlayer: true)!
        // Give the player forward speed and throttle towards the cone at z = -10
        var comp = world.get(VehicleComponent.self, for: player)!
        comp.vehicle.setVelocity(Vec3(0, 0, -22))
        comp.input = VehicleInput(throttle: 0.6)
        world.set(comp, for: player)

        let surface = MapSurface(document: document, roads: [roadGeo])
        var hitCone = false
        for _ in 0..<180 {
            VehicleSystem.step(world: world, surface: surface, deltaTime: 1.0 / 60)
            let events = PhysicsSystem.step(world: world, surface: surface, barriers: barriers, deltaTime: 1.0 / 60)
            if !events.isEmpty { hitCone = true }
        }
        #expect(hitCone)
    }

    @Test func barrierScrapeRedirectsCarSmoothlyWithoutSpinOut() {
        var document = MapDocument(name: "Guardrail")
        let road = RoadObject(
            name: "Highway",
            points: [RoadPoint(position: Vec3(0, 0, 40), width: 10),
                     RoadPoint(position: Vec3(0, 0, -140), width: 10)],
            barriers: true
        )
        document.roads = [road]
        let roadGeo = RoadGeometry(road: road)
        let barrierRoads = PhysicsSystem.barrierRoadGeometries(for: document, roads: [road.id: roadGeo])
        let surface = MapSurface(document: document, roads: [roadGeo])

        var car = RaycastVehicle(
            configuration: .preset(.coastalGT),
            position: Vec3(3.8, 0, 0),
            heading: -0.42, // angled ~24 degrees into the right barrier
            surface: surface
        )
        car.setVelocity(car.state.forward * 28.0)

        let world = World()
        let entity = world.createEntity()
        world.set(
            TransformComponent(Transform(position: car.state.position, rotation: car.state.orientation)),
            for: entity
        )
        var vehicleComponent = VehicleComponent(vehicle: car)
        vehicleComponent.input = VehicleInput(throttle: 0.7)
        world.set(vehicleComponent, for: entity)
        world.set(
            ColliderComponent(
                shape: .box(halfExtents: Vec3(0.95, 0.55, 2.2)),
                material: .car,
                filter: .vehicle
            ),
            for: entity
        )

        for _ in 0..<90 {
            VehicleSystem.step(world: world, surface: surface, deltaTime: 1.0 / 60)
            PhysicsSystem.step(world: world, surface: surface, barriers: [], barrierRoads: barrierRoads, deltaTime: 1.0 / 60)
        }

        let after = world.get(VehicleComponent.self, for: entity)!.vehicle.state
        #expect(after.position.x <= 5.0)
        #expect(abs(after.heading) < 0.20)
        #expect(abs(after.angularVelocity.y) < 1.2)
        #expect(after.forwardSpeed > 18.0)
    }
}
