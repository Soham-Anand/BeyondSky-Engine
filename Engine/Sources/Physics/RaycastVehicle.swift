/// A car, simulated from four suspension rays, anti-roll bars, aerodynamic downforce,
/// Ackermann steering, limited-slip differential, and four tyres.
///
/// This follows ADR-0010: a dedicated, deterministic simarcade vehicle model:
///
///  * Each wheel casts a ray down to find the ground. Spring compression, damping, and
///    left-right anti-roll bars produce the vertical load on each wheel (and weight
///    transfer when braking, accelerating, and cornering).
///  * Speed-squared aerodynamic downforce presses the front and rear axles onto the road
///    at high speed.
///  * Front wheels steer with Ackermann geometry, progressive speed-sensitive authority,
///    and self-aligning counter-steer assist when catching a slide.
///  * Each tyre shares one friction-circle budget between longitudinal (drive/brake) and
///    lateral (Pacejka-style slip-angle cornering) forces, with tire load sensitivity and
///    LSD torque distribution.
///
/// The simulation is deterministic: the same inputs on the same ground always give the
/// same result.

import Foundation

public struct WheelState: Sendable, Equatable {
    public var isGrounded = false
    /// Current length of the suspension.
    public var suspensionLength: Float = 0
    /// How much the spring is squashed, from 0 (hanging) to 1 (bottomed out).
    public var compression: Float = 0
    /// Steering angle in radians (positive is to the right).
    public var steerAngle: Float = 0
    /// How far the wheel has turned, in radians.
    public var spin: Float = 0
    /// Angular speed of the wheel in rad/s.
    public var angularVelocity: Float = 0
    /// The force pressing the tyre onto the ground, in newtons.
    public var load: Float = 0
    /// Lateral slip angle in radians.
    public var slipAngle: Float = 0
    /// Longitudinal slip ratio (-1 locked brake, 0 rolling freely, >0 wheelspin).
    public var slipRatio: Float = 0
    /// Combined tire slide intensity from 0 (gripping) to 1 (full skid/smoke).
    public var skidIntensity: Float = 0
    public var longitudinalForce: Float = 0
    public var lateralForce: Float = 0
    public var surface: SurfaceKind = .road
    public var contactPoint: Vec3 = .zero

    public init() {}
}

public struct VehicleState: Sendable, Equatable {
    /// The centre of mass.
    public var position: Vec3
    public var orientation: Quat
    public var velocity: Vec3 = .zero
    public var angularVelocity: Vec3 = .zero
    /// Front-left (0), front-right (1), rear-left (2), rear-right (3).
    public var wheels: [WheelState] = Array(repeating: WheelState(), count: 4)

    public var rpm: Float = 900
    /// 1 and up are forward gears; -1 is reverse.
    public var gear: Int = 1
    public var throttle: Float = 0
    public var brake: Float = 0
    public var steering: Float = 0
    public var shiftTimer: Float = 0
    public var manualShiftCooldown: Float = 0
    public var isInReverse = false
    public var airborneTime: Float = 0
    /// Instantaneous longitudinal acceleration in Gs (+ accelerating, - braking).
    public var longitudinalG: Float = 0
    /// Instantaneous lateral cornering acceleration in Gs (+ right, - left).
    public var lateralG: Float = 0
    /// Body sideslip / drift angle in radians.
    public var driftAngle: Float = 0

    public init(position: Vec3, orientation: Quat) {
        self.position = position
        self.orientation = orientation
    }

    public var forward: Vec3 { orientation.rotate(.forward) }
    public var right: Vec3 { orientation.rotate(.right) }
    public var up: Vec3 { orientation.rotate(.up) }
    public var speed: Float { velocity.length }
    /// Speed along the direction the car faces; negative when rolling backwards.
    public var forwardSpeed: Float { Vec3.dot(velocity, forward) }
    /// Sideways speed across the car (+ right, - left).
    public var lateralSpeed: Float { Vec3.dot(velocity, right) }
    public var heading: Float { forward.heading }
    public var isGrounded: Bool { wheels.contains { $0.isGrounded } }
    /// Whether the car is actively power-sliding or drifting at speed.
    public var isDrifting: Bool { isGrounded && forwardSpeed > 6 && abs(driftAngle) > 0.18 }
    public var isFinite: Bool {
        position.x.isFinite && position.y.isFinite && position.z.isFinite
            && velocity.x.isFinite && velocity.y.isFinite && velocity.z.isFinite
    }
}

public struct RaycastVehicle: Sendable {
    public var configuration: VehicleConfiguration
    public private(set) var state: VehicleState

    /// How many smaller steps each simulation step is divided into. Stiff springs need
    /// short steps to stay stable.
    public static let substeps = 4
    private static let gravity: Float = 9.81

    /// Puts a car on the ground at a spot, facing a heading, already settled on its springs.
    public init(configuration: VehicleConfiguration, position: Vec3, heading: Float,
                surface: any SurfaceQuery, dropHeight: Float = 0) {
        self.configuration = configuration
        let ground = surface.sample(x: position.x, z: position.z, nearY: position.y)

        // Tilt the car to lie on the slope, then turn it to face the heading.
        let tilt: Quat
        let axis = Vec3.cross(.up, ground.normal)
        if axis.lengthSquared > 1e-8 {
            tilt = Quat(axis: axis, angle: acos(clamp(ground.normal.y, -1, 1)))
        } else {
            tilt = .identity
        }
        let orientation = (tilt * Quat.heading(heading)).normalized
        let center = Vec3(position.x, ground.height, position.z)
            + ground.normal * (configuration.restingCenterHeight + dropHeight)
        state = VehicleState(position: center, orientation: orientation)
        let sag = configuration.mass * Self.gravity / (4 * configuration.springRate)
        let initialLength = clamp(configuration.restLength - sag, configuration.minimumLength, configuration.maximumLength)
        for index in 0..<4 {
            state.wheels[index].suspensionLength = dropHeight > 0 ? configuration.restLength : initialLength
        }
    }

    // MARK: Stepping

    /// Advances the car by `deltaTime` seconds (normally 1/60).
    public mutating func step(input: VehicleInput, surface: any SurfaceQuery, deltaTime: Float) {
        guard deltaTime > 0 else { return }
        let previousVelocity = state.velocity
        updateDriverInputs(input, deltaTime: deltaTime)

        let h = deltaTime / Float(Self.substeps)
        var drivenSpeedSum: Float = 0
        var drivenCount: Float = 0
        for _ in 0..<Self.substeps {
            let drivenSpeed = integrate(input: input, surface: surface, h: h)
            drivenSpeedSum += drivenSpeed.sum
            drivenCount += drivenSpeed.count
        }
        updateEngine(drivenWheelSpeed: drivenCount > 0 ? drivenSpeedSum / drivenCount : state.forwardSpeed,
                     input: input, deltaTime: deltaTime)

        if state.isGrounded { state.airborneTime = 0 } else { state.airborneTime += deltaTime }

        // Telemetry & G-forces
        let accel = (state.velocity - previousVelocity) / deltaTime
        let g = Self.gravity
        state.longitudinalG = damp(state.longitudinalG, Vec3.dot(accel, state.forward) / g, halfLife: 0.05, dt: deltaTime)
        state.lateralG = damp(state.lateralG, Vec3.dot(accel, state.right) / g, halfLife: 0.05, dt: deltaTime)
        let fwdSpeed = state.forwardSpeed
        state.driftAngle = fwdSpeed > 2.0 ? atan2(state.lateralSpeed, abs(fwdSpeed)) : 0
    }

    /// Smooths the pedals and wheel, applies Ackermann steering and self-aligning
    /// counter-steer assist, and decides between forward and reverse.
    private mutating func updateDriverInputs(_ input: VehicleInput, deltaTime: Float) {
        let c = configuration
        state.throttle = damp(state.throttle, clamp(input.throttle, 0, 1), halfLife: 0.05, dt: deltaTime)
        state.brake = damp(state.brake, clamp(input.brake, 0, 1), halfLife: 0.04, dt: deltaTime)

        // Faster steering return when centering, smooth turn-in when pressing keys.
        let steerHalfLife: Float = abs(input.steering) < abs(state.steering) ? 0.045 : 0.065
        state.steering = damp(state.steering, clamp(input.steering, -1, 1), halfLife: steerHalfLife, dt: deltaTime)

        // Holding brake while stopped means "go backwards" in automatic transmission mode.
        if !input.manualTransmission {
            if !state.isInReverse, state.forwardSpeed < 0.8, input.brake > 0.1, input.throttle < 0.05 {
                state.isInReverse = true
                state.gear = -1
            } else if state.isInReverse, input.throttle > 0.1 {
                state.isInReverse = false
                state.gear = 1
            }
        }

        // Progressive speed-sensitive steering curve (keeps strong turn authority through
        // mid-speed corners up to 110 km/h before tapering at top speed).
        let speedT = smoothstep(12, 65, state.speed)
        let steerLimit = lerp(c.maxSteerAngle, c.maxSteerAngleAtSpeed, speedT)
        var angle = state.steering * steerLimit

        // Self-aligning counter-steer assist: engages ONLY when the driver is centering
        // the wheel or counter-steering into a slide, never fighting intentional turn-in!
        if c.countersteerAssist > 0, state.forwardSpeed > 5.0, abs(state.driftAngle) > 0.06 {
            let driverTurningIntoSlide = (input.steering * state.driftAngle) < -0.05
            if !driverTurningIntoSlide {
                let assist = state.driftAngle * c.countersteerAssist * 0.75
                angle = clamp(angle + assist, -c.maxSteerAngle, c.maxSteerAngle)
            }
        }

        let ackermann = c.ackermannAngles(for: angle)
        state.wheels[0].steerAngle = ackermann.left
        state.wheels[1].steerAngle = ackermann.right
    }

    /// One short physics step. Returns the summed forward speed of the driven wheels.
    private mutating func integrate(input: VehicleInput, surface: any SurfaceQuery, h: Float)
        -> (sum: Float, count: Float) {
        let c = configuration
        let q = state.orientation
        let up = q.rotate(.up)
        let forward = q.rotate(.forward)
        let mass = c.mass

        var force = Vec3(0, -Self.gravity * mass, 0)
        var torque = Vec3.zero

        // 1. Aerodynamic drag and speed-squared downforce.
        let speed = state.velocity.length
        force -= state.velocity * (c.dragFactor * speed)

        let forwardSpeed = max(0, Vec3.dot(state.velocity, forward))
        let totalDownforce = c.downforceFactor * forwardSpeed * forwardSpeed
        if totalDownforce > 0 {
            let frontDF = totalDownforce * clamp(c.frontDownforceSplit, 0, 1)
            let rearDF = totalDownforce - frontDF
            let frontPoint = q.rotate(Vec3(0, 0, -c.frontAxle))
            let rearPoint = q.rotate(Vec3(0, 0, c.rearAxle))
            let dfVectorFront = -up * frontDF
            let dfVectorRear = -up * rearDF
            force += dfVectorFront + dfVectorRear
            torque += Vec3.cross(frontPoint, dfVectorFront) + Vec3.cross(rearPoint, dfVectorRear)
        }

        // 2. Engine force shared between the driven wheels, with brief shift cut.
        let ratio = (state.gear > 0 ? c.gearRatios[min(state.gear, c.gearRatios.count) - 1] : c.reverseRatio)
            * c.finalDrive
        let driveSign: Float = state.gear > 0 ? 1 : -1
        let pedal = state.isInReverse ? state.brake : state.throttle
        let brakeInput = state.isInReverse ? state.throttle : state.brake
        let shiftScale: Float = state.shiftTimer > 0.22 ? 0.35 : 1.0
        var engineTorque = c.peakTorque * c.torqueFactor(atRPM: state.rpm) * pedal * shiftScale
        if state.rpm >= c.redlineRPM { engineTorque = 0 }
        let totalDrive = engineTorque * ratio * c.drivetrainEfficiency / c.wheelRadius * driveSign
        let engineBrakeForce = (1 - pedal) * c.engineBraking * ratio / c.wheelRadius * (state.rpm / c.redlineRPM)

        // 3. First pass: sample ground under all 4 wheels and compute raw spring/damper forces.
        struct WheelSample {
            var contact: (distance: Float, sample: SurfaceSample)?
            var anchor: Vec3
            var length: Float
            var suspensionForce: Float
        }
        var samples: [WheelSample] = []
        samples.reserveCapacity(4)

        for index in 0..<4 {
            let isFront = index < 2
            let side: Float = index % 2 == 0 ? -1 : 1
            let anchorLocal = Vec3(side * c.halfTrack, c.anchorHeight, isFront ? -c.frontAxle : c.rearAxle)
            let anchor = state.position + q.rotate(anchorLocal)

            guard let contact = findGround(anchor: anchor, up: up, surface: surface,
                                           reach: c.maximumLength + c.wheelRadius) else {
                samples.append(WheelSample(contact: nil, anchor: anchor, length: c.maximumLength, suspensionForce: 0))
                continue
            }

            let normal = contact.sample.normal
            let rawLength = contact.distance - c.wheelRadius
            let length = clamp(rawLength, c.minimumLength, c.maximumLength)
            let anchorVelocity = state.velocity + Vec3.cross(state.angularVelocity, anchor - state.position)
            let lengthRate = Vec3.dot(anchorVelocity, normal)

            var suspension = c.springRate * (c.restLength - length) - c.damping * lengthRate
            if rawLength < c.minimumLength {
                suspension += 250_000 * (c.minimumLength - rawLength) // bump stop
            }
            samples.append(WheelSample(contact: contact, anchor: anchor, length: length, suspensionForce: suspension))
        }

        // 4. Anti-roll bars: transfer force across left/right wheels on each axle.
        if samples[0].contact != nil && samples[1].contact != nil {
            let frontDiff = samples[1].length - samples[0].length
            let arbForce = frontDiff * c.frontAntiRollStiffness
            samples[0].suspensionForce += arbForce
            samples[1].suspensionForce -= arbForce
        }
        if samples[2].contact != nil && samples[3].contact != nil {
            let rearDiff = samples[3].length - samples[2].length
            let arbForce = rearDiff * c.rearAntiRollStiffness
            samples[2].suspensionForce += arbForce
            samples[3].suspensionForce -= arbForce
        }

        for index in 0..<4 {
            samples[index].suspensionForce = clamp(samples[index].suspensionForce, 0, mass * Self.gravity * 6)
        }

        // 5. Limited-slip differential (LSD) load weighting on each axle.
        func axleTorqueSplit(leftLoad: Float, rightLoad: Float) -> (left: Float, right: Float) {
            let total = leftLoad + rightLoad
            guard total > 1, c.differentialLock > 0 else { return (0.5, 0.5) }
            let loadBiasedLeft = leftLoad / total
            let leftShare = lerp(0.5, loadBiasedLeft, clamp(c.differentialLock, 0, 1))
            return (leftShare, 1 - leftShare)
        }
        let frontSplit = axleTorqueSplit(leftLoad: samples[0].suspensionForce, rightLoad: samples[1].suspensionForce)
        let rearSplit = axleTorqueSplit(leftLoad: samples[2].suspensionForce, rightLoad: samples[3].suspensionForce)

        var drivenSum: Float = 0
        var drivenCount: Float = 0

        // 6. Second pass: apply suspension and tyre forces per wheel.
        for index in 0..<4 {
            let isFront = index < 2
            let isLeft = index % 2 == 0
            let sample = samples[index]

            guard let contact = sample.contact else {
                var wheel = state.wheels[index]
                wheel.isGrounded = false
                wheel.suspensionLength = lerp(wheel.suspensionLength, c.maximumLength, 0.2)
                wheel.compression = 0
                wheel.load = 0
                wheel.slipAngle = 0
                wheel.slipRatio = 0
                wheel.skidIntensity = 0
                wheel.longitudinalForce = 0
                wheel.lateralForce = 0
                state.wheels[index] = wheel
                continue
            }

            let normal = contact.sample.normal
            let length = sample.length
            let suspension = sample.suspensionForce
            let anchor = sample.anchor

            let anchorArm = anchor - state.position
            force += normal * suspension
            torque += Vec3.cross(anchorArm, normal * suspension)

            // Tyre contact patch.
            let contactPoint = anchor - up * contact.distance
            let contactVelocity = state.velocity + Vec3.cross(state.angularVelocity, contactPoint - state.position)

            var wheelForward = forward
            if isFront {
                wheelForward = Quat(axis: up, angle: -state.wheels[index].steerAngle).rotate(forward)
            }
            let flatForward = (wheelForward - normal * Vec3.dot(wheelForward, normal)).normalized
            let flatRight = Vec3.cross(flatForward, normal).normalized
            let longitudinalSpeed = Vec3.dot(contactVelocity, flatForward)
            let lateralSpeed = Vec3.dot(contactVelocity, flatRight)

            let load = suspension
            var gripFactor = c.effectiveTireGrip(baseGrip: c.tireGrip, load: load) * contact.sample.grip
            var lateralGrip = gripFactor
            let handbrakeOnRear = input.handbrake && !isFront
            if handbrakeOnRear { lateralGrip *= c.handbrakeGripFactor }
            gripFactor = max(gripFactor, 0.01)

            let limit = gripFactor * load
            let share = mass * 0.25

            // Along the wheel: drive, brake, resist.
            var longitudinal: Float = 0
            let driven = isFront ? c.frontDriveShare > 0 : c.frontDriveShare < 1
            if driven {
                let axleShare = isFront ? c.frontDriveShare : (1 - c.frontDriveShare)
                let sideShare = isFront
                    ? (isLeft ? frontSplit.left : frontSplit.right)
                    : (isLeft ? rearSplit.left : rearSplit.right)
                var wheelDrive = totalDrive * axleShare * sideShare
                if c.tractionControl > 0 {
                    let maxAllowedSpinDrive = limit * lerp(1.55, 0.95, clamp(c.tractionControl, 0, 1))
                    wheelDrive = clamp(wheelDrive, -maxAllowedSpinDrive, maxAllowedSpinDrive)
                }
                longitudinal += wheelDrive
                drivenSum += longitudinalSpeed
                drivenCount += 1
            }

            let frontBrakeMult = c.brakeBias * 2.0
            let rearBrakeMult = (1.0 - c.brakeBias) * 2.0
            let slowing = (brakeInput * c.brakeForce * (isFront ? frontBrakeMult : rearBrakeMult)
                           + (handbrakeOnRear ? c.brakeForce * 2 : 0)
                           + (driven ? engineBrakeForce / 2 : 0)
                           + c.rollingResistance * load)
            // Braking opposes motion but can never push the car the other way.
            let stopForce = share * abs(longitudinalSpeed) / h
            let opposing = min(slowing, stopForce) * (longitudinalSpeed >= 0 ? -1 : 1)
            longitudinal += opposing

            // Across the wheel: Pacejka-style grip from the slip angle.
            let slipAngle = atan2(lateralSpeed, max(abs(longitudinalSpeed), 1.5))
            let curve = c.lateralGripFactor(slipAngle: abs(slipAngle))
            let direction: Float = slipAngle > 0 ? 1 : (slipAngle < 0 ? -1 : 0)
            var lateral = -direction * lateralGrip * load * curve

            // Friction circle BEFORE low-speed lateral clamping so the lateral stopping
            // clamp is never scaled down a second time!
            let lateralLimit = max(lateralGrip, 0.01) * load
            let demand = (longitudinal / max(limit, 1)) * (longitudinal / max(limit, 1))
                + (lateral / max(lateralLimit, 1)) * (lateral / max(lateralLimit, 1))
            if demand > 1 {
                let scale = 1 / demand.squareRoot()
                longitudinal *= scale
                let minLatScale: Float = handbrakeOnRear ? scale : max(scale, lerp(0.68, 0.88, clamp(c.countersteerAssist, 0, 1)))
                lateral *= minLatScale
            }

            // Prevent low-speed lateral force from overshooting zero lateral velocity in a single substep.
            let maxLateralArrest = share * abs(lateralSpeed) / h
            lateral = clamp(lateral, -maxLateralArrest, maxLateralArrest)

            // Tyre forces act at the hub, a little above the ground.
            let hub = contactPoint + normal * c.wheelRadius
            let tyreForce = flatForward * longitudinal + flatRight * lateral
            force += tyreForce
            torque += Vec3.cross(hub - state.position, tyreForce)

            // Wheel spin & slip telemetry
            let freeRollingOmega = longitudinalSpeed / c.wheelRadius
            let slipRatio = clamp((longitudinal / max(limit, 1)) * 0.35, -1, 1)
            let wheelOmega = handbrakeOnRear ? 0 : freeRollingOmega * (1 + slipRatio * 0.4)
            let latSkid = saturate((abs(slipAngle) - c.peakSlipAngle * 0.85) / max(c.peakSlipAngle * 2, 0.05))
            let longSkid = saturate((abs(longitudinal) / max(limit, 1) - 0.75) * 4)

            var wheel = state.wheels[index]
            wheel.isGrounded = true
            wheel.suspensionLength = length
            wheel.compression = saturate((c.maximumLength - length) / max(c.maximumLength - c.minimumLength, 1e-3))
            wheel.load = load
            wheel.slipAngle = slipAngle
            wheel.slipRatio = slipRatio
            wheel.skidIntensity = max(latSkid, longSkid)
            wheel.longitudinalForce = longitudinal
            wheel.lateralForce = lateral
            wheel.surface = contact.sample.kind
            wheel.contactPoint = contactPoint
            wheel.angularVelocity = wheelOmega
            wheel.spin += wheelOmega * h
            state.wheels[index] = wheel
        }

        // Move the body.
        state.velocity += force * (h / mass)

        let bodyTorque = q.conjugate.rotate(torque)
        var bodyOmega = q.conjugate.rotate(state.angularVelocity)
        let inertia = Vec3(c.pitchInertia, c.yawInertia, c.rollInertia)
        let momentum = Vec3(inertia.x * bodyOmega.x, inertia.y * bodyOmega.y, inertia.z * bodyOmega.z)
        let gyro = Vec3.cross(bodyOmega, momentum)
        let net = bodyTorque - gyro
        bodyOmega += Vec3(net.x / inertia.x, net.y / inertia.y, net.z / inertia.z) * h

        // Extra yaw stabilization when centering steering so the tail settles cleanly
        // without fishtailing oscillations.
        let yawDamp: Float = abs(input.steering) < 0.05 && state.isGrounded
            ? c.angularDamping * (1.0 + c.countersteerAssist * 1.4)
            : c.angularDamping
        bodyOmega.y *= max(0, 1 - yawDamp * h)
        bodyOmega.x *= max(0, 1 - c.angularDamping * h)
        bodyOmega.z *= max(0, 1 - c.angularDamping * h)
        state.angularVelocity = q.rotate(bodyOmega)

        if state.velocity.length > 120 { state.velocity = state.velocity.normalized * 120 }
        state.position += state.velocity * h

        let spin = Quat(x: state.angularVelocity.x, y: state.angularVelocity.y, z: state.angularVelocity.z, w: 0)
        let change = spin * q
        state.orientation = Quat(x: q.x + 0.5 * h * change.x, y: q.y + 0.5 * h * change.y,
                                 z: q.z + 0.5 * h * change.z, w: q.w + 0.5 * h * change.w).normalized
        return (drivenSum, drivenCount)
    }

    /// Finds the ground under a wheel mount, looking along the car's own down direction.
    private func findGround(anchor: Vec3, up: Vec3, surface: any SurfaceQuery, reach: Float)
        -> (distance: Float, sample: SurfaceSample)? {
        var sample = surface.sample(x: anchor.x, z: anchor.z, nearY: anchor.y)
        var distance: Float = 0
        for _ in 0..<2 {
            let facing = Vec3.dot(up, sample.normal)
            guard facing > 0.15 else { return nil }
            let planePoint = Vec3(sample.x, sample.height, sample.z)
            distance = Vec3.dot(anchor - planePoint, sample.normal) / facing
            let hit = anchor - up * distance
            sample = surface.sample(x: hit.x, z: hit.z, nearY: hit.y)
        }
        let facing = Vec3.dot(up, sample.normal)
        guard facing > 0.15 else { return nil }
        distance = Vec3.dot(anchor - Vec3(sample.x, sample.height, sample.z), sample.normal) / facing
        guard distance <= reach else { return nil }
        return (max(distance, 0), sample)
    }

    /// Updates engine speed and gear once per step.
    private mutating func updateEngine(drivenWheelSpeed: Float, input: VehicleInput, deltaTime: Float) {
        let c = configuration
        let ratio = (state.gear > 0 ? c.gearRatios[min(state.gear, c.gearRatios.count) - 1] : c.reverseRatio)
            * c.finalDrive
        let wheelSpeed = abs(drivenWheelSpeed) / c.wheelRadius
        let fromWheels = wheelSpeed * ratio * 60 / (2 * .pi)
        let pedal = state.isInReverse ? state.brake : state.throttle
        let launch = c.launchRPM * pedal * (1 - smoothstep(0, c.launchRPM, fromWheels))
        let airborneFreeRev: Float = state.isGrounded ? 0 : pedal * max(0, c.redlineRPM * 0.96 - fromWheels)
        let target = max(c.idleRPM, fromWheels + airborneFreeRev, launch)
        let flywheelHalfLife: Float = target > state.rpm ? 0.085 : 0.115
        state.rpm = clamp(damp(state.rpm, target, halfLife: flywheelHalfLife, dt: deltaTime), c.idleRPM, c.redlineRPM * 1.02)

        if state.manualShiftCooldown > 0 {
            state.manualShiftCooldown = max(0, state.manualShiftCooldown - deltaTime)
        }

        if state.shiftTimer > 0 {
            state.shiftTimer -= deltaTime
        } else if input.shiftUp {
            if state.gear < 0 {
                state.gear = 1
                state.isInReverse = false
                state.shiftTimer = 0.24
                state.manualShiftCooldown = 1.6
            } else if state.gear < c.gearRatios.count {
                state.gear += 1
                state.shiftTimer = 0.26
                state.manualShiftCooldown = 1.6
            }
        } else if input.shiftDown {
            if state.gear > 1 {
                state.gear -= 1
                state.shiftTimer = 0.22
                state.manualShiftCooldown = 1.6
                let newRatio = c.gearRatios[state.gear - 1] * c.finalDrive
                let matchedRPM = wheelSpeed * newRatio * 60 / (2 * .pi)
                state.rpm = clamp(max(state.rpm, matchedRPM + 650), c.idleRPM, c.redlineRPM)
            } else if state.gear == 1, input.manualTransmission, state.forwardSpeed < 2.5 {
                state.gear = -1
                state.isInReverse = true
                state.shiftTimer = 0.24
                state.manualShiftCooldown = 1.6
            }
        } else if !input.manualTransmission, state.manualShiftCooldown <= 0, state.gear > 0 {
            if state.rpm > c.upshiftRPM, state.gear < c.gearRatios.count, state.throttle > 0.2 {
                state.gear += 1
                state.shiftTimer = 0.26
            } else if state.rpm < c.downshiftRPM, state.gear > 1 {
                state.gear -= 1
                state.shiftTimer = 0.22
                let newRatio = c.gearRatios[state.gear - 1] * c.finalDrive
                let matchedRPM = wheelSpeed * newRatio * 60 / (2 * .pi)
                state.rpm = clamp(max(state.rpm, matchedRPM), c.idleRPM, c.redlineRPM)
            }
        }
    }

    // MARK: Convenience

    /// Sets the car moving, for example to start a test at speed.
    public mutating func setVelocity(_ velocity: Vec3) {
        state.velocity = velocity
    }

    /// Applies an external collision response (position separation and velocity/angular velocity).
    public mutating func applyCollisionResponse(positionDelta: Vec3, velocity: Vec3, angularVelocity: Vec3) {
        state.position += positionDelta
        state.velocity = velocity
        state.angularVelocity = angularVelocity
    }

    /// Resolves continuous, seam-free guardrail sliding along any road in `roads` that
    /// belongs to a road with `barriers == true`. Instead of spinning the car on polygon
    /// seams, scraping a guardrail pushes the car back onto the road, absorbs the outward
    /// normal velocity, and gently aligns the car parallel to the rail.
    @discardableResult
    public mutating func resolveRoadBarriers(
        barrierRoadGeometries: [RoadGeometry],
        edgeOffset: Float = 0.7,
        deltaTime: Float
    ) -> Bool {
        guard !barrierRoadGeometries.isEmpty else { return false }
        let c = configuration
        let halfLength = (c.frontAxle + c.rearAxle) * 0.5 + 0.82
        let halfWidth = c.halfTrack + 0.06
        let forward = state.forward
        let right = state.right

        // Check the 4 horizontal corners + center of the car against the nearest barrier road.
        var didCollide = false
        for road in barrierRoadGeometries where road.isUsable {
            guard let centerHit = road.nearest(to: state.position) else { continue }
            // Only collide if the car is vertically near the road surface and within reach of the road edges.
            guard abs(state.position.y - centerHit.surfaceHeight) < 3.5 else { continue }
            let wallHalfWidth = centerHit.frame.width * 0.5 + edgeOffset
            guard abs(centerHit.lateral) + halfLength > wallHalfWidth - 0.5 else { continue }

            let roadRight = Vec3(-centerHit.frame.forward.z, 0, centerHit.frame.forward.x).normalized
            var roadTangent = Vec3(centerHit.frame.forward.x, 0, centerHit.frame.forward.z).normalized
            if Vec3.dot(roadTangent, forward) < 0 { roadTangent = -roadTangent }

            // How far the car's oriented rectangle extends laterally toward the left (-1) and right (+1) barriers.
            let lateralExtent = abs(Vec3.dot(forward, roadRight)) * halfLength
                + abs(Vec3.dot(right, roadRight)) * halfWidth

            let rightPenetration = (centerHit.lateral + lateralExtent) - wallHalfWidth
            let leftPenetration = (-centerHit.lateral + lateralExtent) - wallHalfWidth

            let penetration: Float
            let inwardNormal: Vec3 // points from the wall back onto the road
            if rightPenetration > 0 && rightPenetration >= leftPenetration {
                penetration = rightPenetration
                inwardNormal = -roadRight
            } else if leftPenetration > 0 {
                penetration = leftPenetration
                inwardNormal = roadRight
            } else {
                continue
            }

            didCollide = true

            // 1. Smoothly push the car out of the barrier back onto the track.
            state.position += inwardNormal * penetration

            // 2. Remove velocity going into the wall (with a tiny 6% cushion bounce) and apply light scrape drag.
            let velIntoWall = -Vec3.dot(state.velocity, inwardNormal)
            if velIntoWall > 0 {
                let restitution: Float = velIntoWall > 4.0 ? 0.06 : 0.0
                state.velocity += inwardNormal * ((1.0 + restitution) * velIntoWall)
                let scrapeFriction = min(0.03, velIntoWall * 0.0025)
                state.velocity *= (1.0 - scrapeFriction)
            }

            // 3. Directly rotate the car's body toward the barrier tangent on impact so the
            //    tires don't scrub at a steep angle against the redirected velocity vector,
            //    and damp any wild yaw spin!
            let sinMismatch = Vec3.cross(forward, roadTangent).y
            let alignFraction = min(0.55, penetration * 1.8 + deltaTime * 9.0)
            let alignStep = sinMismatch * alignFraction
            if abs(alignStep) > 1e-4 {
                state.orientation = (Quat(axis: .up, angle: alignStep) * state.orientation).normalized
            }
            state.angularVelocity.y = sinMismatch * 2.2
            state.angularVelocity.x *= 0.4
            state.angularVelocity.z *= 0.4
        }

        return didCollide
    }

    /// Gently damps excessive pitch/roll when airborne or tilted sharply so simarcade
    /// cars recover naturally after jumps and kerb hits.
    public mutating func applySimarcadeStabilizer(deltaTime: Float) {
        guard deltaTime > 0 else { return }
        let up = state.up
        if up.y < 0.90 || !state.isGrounded {
            let correctionAxis = Vec3.cross(up, .up)
            let sinAngle = correctionAxis.length
            if sinAngle > 1e-4 {
                let strength: Float = state.isGrounded ? 4.5 : 2.2
                state.angularVelocity += correctionAxis * (strength * deltaTime)
            }
        }
    }

    /// Moves the car somewhere else and stops it (used for respawning).
    public mutating func reset(position: Vec3, heading: Float, surface: any SurfaceQuery) {
        self = RaycastVehicle(configuration: configuration, position: position, heading: heading, surface: surface)
    }
}
