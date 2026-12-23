import Foundation
import Testing
@testable import BeyondSky

private let step: Float = 1.0 / 60

private func newCar(on surface: any SurfaceQuery = FlatSurface(), drop: Float = 0,
                    configuration: VehicleConfiguration = VehicleConfiguration()) -> RaycastVehicle {
    RaycastVehicle(configuration: configuration, position: Vec3(0, 0, 0), heading: 0,
                   surface: surface, dropHeight: drop)
}

private func run(_ car: inout RaycastVehicle, seconds: Float, input: VehicleInput = .none,
                 on surface: any SurfaceQuery = FlatSurface()) {
    for _ in 0..<Int(seconds / step) {
        car.step(input: input, surface: surface, deltaTime: step)
    }
}

@Suite("Vehicle: resting")
struct VehicleRestTests {
    @Test func sitsStillOnItsSprings() {
        var car = newCar()
        run(&car, seconds: 4)
        #expect(car.state.speed < 0.05)
        #expect(approxEqual(car.state.position.y, car.configuration.restingCenterHeight, tolerance: 0.02))
        #expect(car.state.wheels.allSatisfy { $0.isGrounded })
        #expect(car.state.up.y > 0.999)
    }

    @Test func settlesAfterBeingDropped() {
        var car = newCar(drop: 0.4)
        run(&car, seconds: 4)
        #expect(car.state.speed < 0.1)
        #expect(approxEqual(car.state.position.y, car.configuration.restingCenterHeight, tolerance: 0.03))
        #expect(car.state.isFinite)
    }

    @Test func weightIsSharedBetweenTheWheels() {
        var car = newCar()
        run(&car, seconds: 3)
        let total = car.state.wheels.reduce(0) { $0 + $1.load }
        #expect(approxEqual(total, car.configuration.mass * 9.81, tolerance: 200))
        for wheel in car.state.wheels {
            #expect(approxEqual(wheel.load, total / 4, tolerance: total * 0.05))
        }
    }

    @Test func fallsFreelyWhenNothingIsBelow() {
        var car = newCar(drop: 30)
        let start = car.state.position.y
        run(&car, seconds: 1)
        #expect(approxEqual(start - car.state.position.y, 4.9, tolerance: 0.4))
        #expect(!car.state.isGrounded)
        #expect(car.state.airborneTime > 0.9)
    }

    @Test func sitsOnASlopeFollowingItsAngle() {
        // Ground rising towards -Z (the car's front) at about 10 degrees.
        struct Ramp: SurfaceQuery {
            func sample(x: Float, z: Float, nearY: Float) -> SurfaceSample {
                let slope = tan(Float(10).degreesToRadians)
                let normal = Vec3(0, 1, slope).normalized
                return SurfaceSample(x: x, z: z, height: -z * slope, normal: normal, kind: .road)
            }
        }
        var car = newCar(on: Ramp())
        run(&car, seconds: 0.6, on: Ramp())
        // The nose points uphill: forward has a positive vertical part.
        #expect(car.state.forward.y > 0.1)
        #expect(car.state.wheels.allSatisfy { $0.isGrounded })
    }
}

@Suite("Vehicle: driving")
struct VehicleDrivingTests {
    @Test func acceleratesForwards() {
        var car = newCar()
        run(&car, seconds: 6, input: VehicleInput(throttle: 1))
        #expect(car.state.forwardSpeed > 25)
        #expect(car.state.position.z < -50) // forward is -Z
        #expect(car.state.isFinite)
    }

    @Test func shiftsThroughTheGearsAtTheConfiguredSpeed() {
        var car = newCar()
        var upshifts: [Float] = []
        var previousGear = car.state.gear
        var previousRPM = car.state.rpm
        for _ in 0..<(20 * 60) {
            car.step(input: VehicleInput(throttle: 1), surface: FlatSurface(), deltaTime: step)
            if car.state.gear > previousGear { upshifts.append(previousRPM) }
            previousGear = car.state.gear
            previousRPM = car.state.rpm
            #expect(car.state.rpm <= car.configuration.redlineRPM * 1.03)
        }
        #expect(upshifts.count >= 4)
        for rpm in upshifts {
            #expect(rpm > car.configuration.upshiftRPM - 800)
            #expect(rpm < car.configuration.upshiftRPM + 800)
        }
    }

    @Test func brakesToAStopWithoutRollingBackwards() {
        var car = newCar()
        car.setVelocity(Vec3(0, 0, -25))
        run(&car, seconds: 0.5, input: VehicleInput(throttle: 1))
        var minimumSpeed = car.state.forwardSpeed
        let startZ = car.state.position.z
        var time: Float = 0
        while car.state.forwardSpeed > 0.2 && time < 10 {
            // Brake only until we stop, so we never trigger reverse.
            car.step(input: VehicleInput(brake: 1), surface: FlatSurface(), deltaTime: step)
            minimumSpeed = min(minimumSpeed, car.state.forwardSpeed)
            time += step
        }
        #expect(time < 7)
        #expect(startZ - car.state.position.z < 90)
        #expect(minimumSpeed > -0.5)
    }

    @Test func holdingBrakeWhileStoppedReverses() {
        var car = newCar()
        run(&car, seconds: 3.5, input: VehicleInput(brake: 1))
        #expect(car.state.forwardSpeed < -2)
        #expect(car.state.isInReverse)
        // Pressing the throttle goes forward again.
        run(&car, seconds: 5, input: VehicleInput(throttle: 1))
        #expect(car.state.forwardSpeed > 2)
        #expect(!car.state.isInReverse)
    }

    @Test func steeringRightTurnsRight() {
        var car = newCar()
        car.setVelocity(Vec3(0, 0, -15))
        run(&car, seconds: 0.5, input: VehicleInput(throttle: 0.3))
        let before = car.state.heading
        run(&car, seconds: 2, input: VehicleInput(throttle: 0.3, steering: 1))
        // Turning right means the heading (rotation about up) decreases.
        #expect(car.state.heading < before - 0.25)
        #expect(car.state.velocity.x > 1)
    }

    @Test func steeringLeftTurnsLeft() {
        var car = newCar()
        car.setVelocity(Vec3(0, 0, -15))
        run(&car, seconds: 0.5, input: VehicleInput(throttle: 0.3))
        let before = car.state.heading
        run(&car, seconds: 2, input: VehicleInput(throttle: 0.3, steering: -1))
        #expect(car.state.heading > before + 0.25)
        #expect(car.state.velocity.x < -1)
    }

    @Test func theOutsideWheelsCarryMoreWeightInATurn() {
        var car = newCar()
        car.setVelocity(Vec3(0, 0, -20))
        run(&car, seconds: 0.4, input: VehicleInput(throttle: 0.3))
        run(&car, seconds: 1, input: VehicleInput(throttle: 0.3, steering: 1))
        let left = car.state.wheels[0].load + car.state.wheels[2].load
        let right = car.state.wheels[1].load + car.state.wheels[3].load
        #expect(left > right) // turning right loads the left side
    }

    @Test func brakingShiftsWeightToTheFront() {
        var car = newCar()
        car.setVelocity(Vec3(0, 0, -25))
        run(&car, seconds: 0.4, input: VehicleInput(brake: 1))
        let front = car.state.wheels[0].load + car.state.wheels[1].load
        let rear = car.state.wheels[2].load + car.state.wheels[3].load
        #expect(front > rear * 1.3)
    }

    @Test func identicalInputsGiveIdenticalResults() {
        func drive() -> VehicleState {
            var car = newCar()
            for frame in 0..<600 {
                let steering: Float = sin(Float(frame) * 0.05)
                car.step(input: VehicleInput(throttle: 0.8, steering: steering), surface: FlatSurface(), deltaTime: step)
            }
            return car.state
        }
        #expect(drive() == drive())
    }

    @Test func lessGripOnGrassMeansLongerBraking() {
        func brakingDistance(on surface: FlatSurface) -> Float {
            var car = newCar(on: surface)
            car.setVelocity(Vec3(0, 0, -20))
            let start = car.state.position.z
            var time: Float = 0
            while car.state.forwardSpeed > 0.5 && time < 15 {
                car.step(input: VehicleInput(brake: 1), surface: surface, deltaTime: step)
                time += step
            }
            return start - car.state.position.z
        }
        let road = brakingDistance(on: FlatSurface(kind: .road))
        let grass = brakingDistance(on: FlatSurface(kind: .grass))
        #expect(grass > road * 1.3)
    }

    @Test func topSpeedComesFromDragNotAHardLimit() {
        func topSpeed(drag: Float) -> (late: Float, later: Float) {
            var configuration = VehicleConfiguration()
            configuration.dragFactor = drag
            var car = newCar(configuration: configuration)
            run(&car, seconds: 50, input: VehicleInput(throttle: 1))
            let late = car.state.forwardSpeed
            run(&car, seconds: 10, input: VehicleInput(throttle: 1))
            return (late, car.state.forwardSpeed)
        }
        let normal = topSpeed(drag: 0.42)
        let draggy = topSpeed(drag: 1.2)
        #expect(abs(normal.later - normal.late) < normal.later * 0.02) // settled
        #expect(normal.later > 40)
        #expect(draggy.later < normal.later * 0.9)
    }
}

@Suite("Vehicle: tuning data")
struct VehicleConfigurationTests {
    @Test func sidewaysGripPeaksThenFallsOff() {
        let c = VehicleConfiguration()
        #expect(c.lateralGripFactor(slipAngle: 0) == 0)
        #expect(approxEqual(c.lateralGripFactor(slipAngle: c.peakSlipAngle), 1))
        #expect(c.lateralGripFactor(slipAngle: c.peakSlipAngle * 0.5) < 1)
        #expect(c.lateralGripFactor(slipAngle: c.peakSlipAngle * 2) < 1)
        #expect(approxEqual(c.lateralGripFactor(slipAngle: 1.5), c.slideGripFraction))
        #expect(c.lateralGripFactor(slipAngle: -c.peakSlipAngle) == c.lateralGripFactor(slipAngle: c.peakSlipAngle))
    }

    @Test func torqueCurveBlendsBetweenPoints() {
        let c = VehicleConfiguration()
        #expect(c.torqueFactor(atRPM: 0) == c.torqueCurve.first?.factor)
        #expect(c.torqueFactor(atRPM: 99_999) == c.torqueCurve.last?.factor)
        #expect(approxEqual(c.torqueFactor(atRPM: 4800), 1))
        let between = c.torqueFactor(atRPM: 4150)
        #expect(between > 0.95 && between < 1)
    }

    @Test func presetsSaveAndReload() throws {
        var c = VehicleConfiguration()
        c.name = "Rally"
        c.springRate = 55_000
        c.torqueCurve.append(TorquePoint(rpm: 8000, factor: 0.5))
        let loaded = try #require(VehicleConfiguration.decode(try c.encoded()).value)
        #expect(loaded == c)
    }

    @Test func aBrokenPresetIsRejected() {
        #expect(VehicleConfiguration.decode(Data("not json".utf8)).error?.kind == .corruptData)
    }
}

@Suite("Map surface")
struct MapSurfaceTests {
    private func mapWithRoad() -> (MapDocument, [RoadGeometry]) {
        var document = MapDocument()
        document.terrain = TerrainField(size: 400, resolution: 81, baseHeight: 6)
        document.environment.waterLevel = 2
        let road = RoadObject(points: [
            RoadPoint(position: Vec3(-100, 7, 0), width: 10),
            RoadPoint(position: Vec3(100, 7, 0), width: 10),
        ])
        document.roads = [road]
        return (document, [RoadGeometry(road: road)])
    }

    @Test func roadsAreTarmacAndGroundIsGrass() {
        let (document, roads) = mapWithRoad()
        let surface = MapSurface(document: document, roads: roads)
        let onRoad = surface.sample(x: 0, z: 1, nearY: 7)
        let beside = surface.sample(x: 0, z: 30, nearY: 6)
        #expect(onRoad.kind == .road)
        #expect(approxEqual(onRoad.height, 7 + RoadMeshBuilder.surfaceLift, tolerance: 0.01))
        #expect(beside.kind == .grass)
        #expect(approxEqual(beside.height, 6, tolerance: 0.01))
        #expect(onRoad.grip > beside.grip)
    }

    @Test func lowGroundUnderTheWaterlineIsWater() {
        var (document, roads) = mapWithRoad()
        document.terrain = TerrainField(size: 400, resolution: 81, baseHeight: -3)
        roads = []
        let surface = MapSurface(document: document, roads: roads)
        #expect(surface.sample(x: 10, z: 10, nearY: 0).kind == .water)
    }

    @Test func aMapWithoutTerrainHasFlatGround() {
        let surface = MapSurface(terrain: nil, roads: [])
        #expect(surface.sample(x: 5, z: 5, nearY: 3).height == 0)
    }

    @Test func aCarDrivesOnTheMapRoad() {
        let (document, roads) = mapWithRoad()
        let surface = MapSurface(document: document, roads: roads)
        var car = RaycastVehicle(configuration: VehicleConfiguration(), position: Vec3(-80, 7, 0),
                                 heading: -.pi / 2, surface: surface)
        for _ in 0..<(5 * 60) {
            car.step(input: VehicleInput(throttle: 1), surface: surface, deltaTime: step)
        }
        #expect(car.state.position.x > -40) // heading -90 degrees faces +X
        #expect(abs(car.state.position.z) < 3) // stays on the road
        #expect(car.state.wheels.allSatisfy { $0.surface == .road })
    }
}

@Suite("Vehicle: advanced dynamics")
struct VehicleAdvancedDynamicsTests {
    @Test func ackermannTurnsTheInnerWheelSharperThanTheOuterWheel() {
        let c = VehicleConfiguration()
        let rightTurn = c.ackermannAngles(for: 0.35)
        // Turning right (+): right wheel is inner, left wheel is outer.
        #expect(rightTurn.right > rightTurn.left)
        #expect(rightTurn.left > 0)

        let leftTurn = c.ackermannAngles(for: -0.35)
        // Turning left (-): left wheel is inner, right wheel is outer.
        #expect(abs(leftTurn.left) > abs(leftTurn.right))
        #expect(leftTurn.right < 0)
    }

    @Test func aerodynamicDownforceIncreasesWheelLoadAtSpeed() {
        var noAeroConfig = VehicleConfiguration()
        noAeroConfig.downforceFactor = 0
        var noAeroCar = newCar(configuration: noAeroConfig)
        noAeroCar.setVelocity(Vec3(0, 0, -45))
        run(&noAeroCar, seconds: 0.2, input: VehicleInput(throttle: 0.5))

        var aeroConfig = VehicleConfiguration()
        aeroConfig.downforceFactor = 3.0
        var aeroCar = newCar(configuration: aeroConfig)
        aeroCar.setVelocity(Vec3(0, 0, -45))
        run(&aeroCar, seconds: 0.2, input: VehicleInput(throttle: 0.5))

        let noAeroLoad = noAeroCar.state.wheels.reduce(0) { $0 + $1.load }
        let aeroLoad = aeroCar.state.wheels.reduce(0) { $0 + $1.load }
        #expect(aeroLoad > noAeroLoad + 2500)
    }

    @Test func antiRollBarsReduceBodyRollInACorner() {
        var softARB = VehicleConfiguration()
        softARB.frontAntiRollStiffness = 0
        softARB.rearAntiRollStiffness = 0
        var carSoft = newCar(configuration: softARB)
        carSoft.setVelocity(Vec3(0, 0, -22))
        run(&carSoft, seconds: 0.8, input: VehicleInput(throttle: 0.3, steering: 0.8))

        var stiffARB = VehicleConfiguration()
        stiffARB.frontAntiRollStiffness = 32_000
        stiffARB.rearAntiRollStiffness = 30_000
        var carStiff = newCar(configuration: stiffARB)
        carStiff.setVelocity(Vec3(0, 0, -22))
        run(&carStiff, seconds: 0.8, input: VehicleInput(throttle: 0.3, steering: 0.8))

        // Body roll is measured by how much the car's sideways axis tilts relative to world up.
        let rollSoft = abs(Vec3.dot(carSoft.state.right, .up))
        let rollStiff = abs(Vec3.dot(carStiff.state.right, .up))
        #expect(rollStiff < rollSoft)
    }

    @Test func allBuiltInVehiclePresetsDriveStably() {
        for preset in VehiclePreset.allCases {
            var car = newCar(configuration: .preset(preset))
            run(&car, seconds: 3.0, input: VehicleInput(throttle: 1.0, steering: 0.15))
            #expect(car.state.isFinite)
            #expect(car.state.forwardSpeed > 10)
            #expect(car.state.isGrounded)
        }
    }

    @Test func manualSequentialShiftingControlsGearsAndReverse() {
        var car = newCar(configuration: .preset(.rallyAWD))
        car.step(input: VehicleInput(throttle: 0.6, shiftUp: true, manualTransmission: true), surface: FlatSurface(), deltaTime: step)
        #expect(car.state.gear == 2)
        run(&car, seconds: 0.35, input: VehicleInput(throttle: 0.6, manualTransmission: true))
        #expect(car.state.gear == 2)

        car.step(input: VehicleInput(throttle: 0.2, shiftDown: true, manualTransmission: true), surface: FlatSurface(), deltaTime: step)
        #expect(car.state.gear == 1)

        // Slowed below threshold, sequential downshift from 1 engages Reverse.
        var stoppedCar = newCar(configuration: .preset(.rallyAWD))
        stoppedCar.step(input: VehicleInput(shiftDown: true, manualTransmission: true), surface: FlatSurface(), deltaTime: step)
        #expect(stoppedCar.state.gear == -1)
        #expect(stoppedCar.state.isInReverse)

        // Shifting up from Reverse engages 1st gear.
        run(&stoppedCar, seconds: 0.30, input: VehicleInput(manualTransmission: true))
        stoppedCar.step(input: VehicleInput(shiftUp: true, manualTransmission: true), surface: FlatSurface(), deltaTime: step)
        #expect(stoppedCar.state.gear == 1)
        #expect(!stoppedCar.state.isInReverse)
    }
}
