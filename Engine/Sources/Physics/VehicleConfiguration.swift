/// Everything that makes one car feel different from another.
///
/// All of these numbers are real-world units (metres, kilograms, newtons, radians) and
/// all of them can be tuned live in the editor's Vehicle Tuning panel.

import Foundation

/// One point of the engine's torque curve.
public struct TorquePoint: Codable, Sendable, Equatable {
    public var rpm: Float
    /// Fraction of peak torque at this engine speed.
    public var factor: Float

    public init(rpm: Float, factor: Float) {
        self.rpm = rpm
        self.factor = factor
    }
}

/// Built-in vehicle handling archetypes.
public enum VehiclePreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case roadCar = "Road Car"
    case coastalGT = "Coastal GT3"
    case rallyAWD = "Rally AWD"
    case driftSpec = "Drift Spec"

    public var id: String { rawValue }
}

public struct VehicleConfiguration: Codable, Sendable, Equatable {
    public var name = "Road Car"

    // Body
    public var mass: Float = 1300
    /// Resistance to turning about the sideways (pitch), up (yaw) and forward (roll) axes.
    public var pitchInertia: Float = 2400
    public var yawInertia: Float = 2500
    public var rollInertia: Float = 900
    /// Distance of each axle from the centre of mass (front is -Z).
    public var frontAxle: Float = 1.35
    public var rearAxle: Float = 1.35
    /// Half the distance between left and right wheels.
    public var halfTrack: Float = 0.95

    // Suspension & Anti-Roll Bars
    /// Height of the suspension mounts above the centre of mass.
    public var anchorHeight: Float = 0.2
    public var wheelRadius: Float = 0.36
    public var springRate: Float = 42_000
    public var damping: Float = 4_500
    public var restLength: Float = 0.45
    public var minimumLength: Float = 0.12
    public var maximumLength: Float = 0.60
    /// Front anti-roll (sway) bar stiffness in N/m of left-right compression difference.
    public var frontAntiRollStiffness: Float = 15_000
    /// Rear anti-roll (sway) bar stiffness in N/m of left-right compression difference.
    public var rearAntiRollStiffness: Float = 13_500

    // Engine, Differential and Gearbox
    public var peakTorque: Float = 360
    public var torqueCurve: [TorquePoint] = [
        TorquePoint(rpm: 900, factor: 0.60), TorquePoint(rpm: 2000, factor: 0.84),
        TorquePoint(rpm: 3500, factor: 0.96), TorquePoint(rpm: 4800, factor: 1.0),
        TorquePoint(rpm: 6000, factor: 0.93), TorquePoint(rpm: 7200, factor: 0.78),
    ]
    public var idleRPM: Float = 900
    public var redlineRPM: Float = 6800
    public var launchRPM: Float = 4200
    public var upshiftRPM: Float = 6200
    public var downshiftRPM: Float = 2500
    public var gearRatios: [Float] = [3.6, 2.4, 1.7, 1.3, 1.0, 0.82]
    public var reverseRatio: Float = 3.4
    public var finalDrive: Float = 4.3
    public var drivetrainEfficiency: Float = 0.9
    /// Share of the drive that goes to the front wheels (0 is rear-wheel drive, 1 is FWD).
    public var frontDriveShare: Float = 0
    /// Limited-slip differential locking (0 = open diff, 1 = fully locked axle).
    public var differentialLock: Float = 0.50
    public var engineBraking: Float = 135

    // Brakes, Drag and Aerodynamics
    /// Braking force per wheel at full pedal, in newtons.
    public var brakeForce: Float = 5_800
    /// Share of braking force applied to the front axle (0.5 = even, 0.6 = front-biased).
    public var brakeBias: Float = 0.58
    /// Aerodynamic drag: half of air density times drag coefficient times frontal area.
    public var dragFactor: Float = 0.42
    /// Speed-squared aerodynamic downforce factor (`N` per `(m/s)^2`).
    public var downforceFactor: Float = 1.45
    /// Fraction of aerodynamic downforce applied over the front axle.
    public var frontDownforceSplit: Float = 0.48
    public var rollingResistance: Float = 0.015

    // Steering & Simarcade Assists
    public var maxSteerAngle: Float = 0.55
    public var maxSteerAngleAtSpeed: Float = 0.20
    /// Ackermann steering geometry blend (0 = parallel steer, 1 = full Ackermann inner wheel angle).
    public var ackermannFactor: Float = 0.75
    /// Simarcade counter-steer & yaw drift stabilization (0 = raw sim, 1 = arcade drift lock).
    public var countersteerAssist: Float = 0.40
    /// Simarcade traction control limiting excessive 1st/2nd gear wheelspin (0 = off, 1 = full TCS).
    public var tractionControl: Float = 0.45

    // Tyres
    /// Peak friction compared with the load pressing on the tyre.
    public var tireGrip: Float = 1.32
    /// The slip angle (radians) where sideways grip is strongest.
    public var peakSlipAngle: Float = 0.14
    /// Sideways grip left once the tyre is sliding, as a fraction of the peak.
    public var slideGripFraction: Float = 0.80
    /// How much sideways grip the rear tyres keep while the handbrake is held.
    public var handbrakeGripFactor: Float = 0.40
    /// Diminishing grip per newton under extreme vertical load (0 = linear, 0.08 = realistic).
    public var loadSensitivity: Float = 0.03

    public var angularDamping: Float = 0.85

    public init() {}

    /// Wheelbase in metres (`frontAxle + rearAxle`).
    public var wheelbase: Float { frontAxle + rearAxle }

    /// How high the centre of mass sits above flat ground when the car is at rest.
    public var restingCenterHeight: Float {
        let sag = mass * 9.81 / (4 * springRate)
        return (restLength - sag) + wheelRadius - anchorHeight
    }

    /// Computes inner and outer front wheel steering angles using Ackermann geometry.
    /// Returns `(leftWheelAngle, rightWheelAngle)` in radians (positive is right).
    public func ackermannAngles(for steerAngle: Float) -> (left: Float, right: Float) {
        guard abs(steerAngle) > 1e-4, ackermannFactor > 0 else {
            return (steerAngle, steerAngle)
        }
        let wb = max(wheelbase, 0.5)
        let turnRadius = wb / tan(abs(steerAngle))
        let innerRadius = max(turnRadius - halfTrack, 0.2)
        let outerRadius = turnRadius + halfTrack
        let innerAngle = atan(wb / innerRadius)
        let outerAngle = atan(wb / outerRadius)

        let sign: Float = steerAngle >= 0 ? 1 : -1
        let ackInner = sign * innerAngle
        let ackOuter = sign * outerAngle
        if steerAngle > 0 {
            return (
                left: lerp(steerAngle, ackOuter, ackermannFactor),
                right: lerp(steerAngle, ackInner, ackermannFactor)
            )
        } else {
            return (
                left: lerp(steerAngle, ackInner, ackermannFactor),
                right: lerp(steerAngle, ackOuter, ackermannFactor)
            )
        }
    }

    /// Engine torque as a fraction of the peak, between curve points.
    public func torqueFactor(atRPM rpm: Float) -> Float {
        guard let first = torqueCurve.first, let last = torqueCurve.last else { return 1 }
        if rpm <= first.rpm { return first.factor }
        if rpm >= last.rpm { return last.factor }
        for index in 1..<torqueCurve.count where rpm <= torqueCurve[index].rpm {
            let a = torqueCurve[index - 1]
            let b = torqueCurve[index]
            return lerp(a.factor, b.factor, (rpm - a.rpm) / max(b.rpm - a.rpm, 1))
        }
        return last.factor
    }

    /// How much of its peak sideways grip a tyre has at a slip angle (in radians).
    ///
    /// Uses a Pacejka-style concave cornering stiffness rise (`1 - (1 - t)^2`) up to
    /// `peakSlipAngle` so the car has crisp, immediate turn-in response at small slip
    /// angles (1°–4°), then smoothly transitions to `slideGripFraction` past the limit.
    public func lateralGripFactor(slipAngle: Float) -> Float {
        let angle = abs(slipAngle)
        guard peakSlipAngle > 1e-4 else { return 1 }
        if angle <= peakSlipAngle {
            let t = angle / peakSlipAngle
            let u = 1 - t
            return 1 - u * u
        }
        return lerp(1, slideGripFraction, smoothstep(peakSlipAngle, peakSlipAngle * 3, angle))
    }

    /// Effective friction multiplier accounting for tire load sensitivity.
    public func effectiveTireGrip(baseGrip: Float, load: Float) -> Float {
        let nominalWheelLoad = mass * 9.81 * 0.25
        guard nominalWheelLoad > 1, loadSensitivity > 0 else { return baseGrip }
        let ratio = max(0, load / nominalWheelLoad - 1)
        let factor = max(0.80, 1 - loadSensitivity * ratio)
        return baseGrip * factor
    }

    // MARK: Presets

    public static func preset(_ kind: VehiclePreset) -> VehicleConfiguration {
        switch kind {
        case .roadCar:
            return VehicleConfiguration()

        case .coastalGT:
            var c = VehicleConfiguration()
            c.name = VehiclePreset.coastalGT.rawValue
            c.mass = 1220
            c.pitchInertia = 2150
            c.yawInertia = 2250
            c.rollInertia = 780
            c.springRate = 62_000
            c.damping = 6_000
            c.restLength = 0.36
            c.frontAntiRollStiffness = 24_000
            c.rearAntiRollStiffness = 22_000
            c.peakTorque = 520
            c.redlineRPM = 8400
            c.upshiftRPM = 7900
            c.downshiftRPM = 3600
            c.torqueCurve = [
                TorquePoint(rpm: 1000, factor: 0.55), TorquePoint(rpm: 3000, factor: 0.85),
                TorquePoint(rpm: 5500, factor: 0.98), TorquePoint(rpm: 7000, factor: 1.00),
                TorquePoint(rpm: 8200, factor: 0.92), TorquePoint(rpm: 8600, factor: 0.78),
            ]
            c.brakeForce = 7_600
            c.dragFactor = 0.45
            c.downforceFactor = 3.2
            c.frontDownforceSplit = 0.49
            c.tireGrip = 1.55
            c.peakSlipAngle = 0.13
            c.slideGripFraction = 0.82
            c.differentialLock = 0.65
            c.countersteerAssist = 0.40
            c.tractionControl = 0.55
            return c

        case .rallyAWD:
            var c = VehicleConfiguration()
            c.name = VehiclePreset.rallyAWD.rawValue
            c.mass = 1260
            c.springRate = 34_000
            c.damping = 4_600
            c.restLength = 0.52
            c.maximumLength = 0.68
            c.frontAntiRollStiffness = 11_000
            c.rearAntiRollStiffness = 10_500
            c.peakTorque = 440
            c.frontDriveShare = 0.44
            c.differentialLock = 0.75
            c.finalDrive = 4.6
            c.tireGrip = 1.38
            c.peakSlipAngle = 0.16
            c.slideGripFraction = 0.86
            c.handbrakeGripFactor = 0.30
            c.countersteerAssist = 0.45
            c.tractionControl = 0.35
            c.downforceFactor = 1.5
            return c

        case .driftSpec:
            var c = VehicleConfiguration()
            c.name = VehiclePreset.driftSpec.rawValue
            c.mass = 1240
            c.peakTorque = 490
            c.frontDriveShare = 0.0
            c.differentialLock = 0.90
            c.maxSteerAngle = 0.68
            c.maxSteerAngleAtSpeed = 0.28
            c.tireGrip = 1.24
            c.peakSlipAngle = 0.16
            c.slideGripFraction = 0.86
            c.handbrakeGripFactor = 0.25
            c.countersteerAssist = 0.68
            c.tractionControl = 0.20
            c.frontAntiRollStiffness = 18_000
            c.rearAntiRollStiffness = 19_500
            return c
        }
    }

    // MARK: Saving

    public func encoded() throws -> Data { try BSJSON.encode(self) }

    public static func decode(_ data: Data) -> BSResult<VehicleConfiguration, BSError> {
        do {
            return .success(try BSJSON.decode(VehicleConfiguration.self, from: data))
        } catch {
            return .failure(BSError(.corruptData, "Vehicle preset could not be read: \(error)"))
        }
    }
}

/// What the driver (a person or the AI) is asking the car to do.
public struct VehicleInput: Sendable, Equatable {
    /// 0 to 1.
    public var throttle: Float
    /// 0 to 1.
    public var brake: Float
    /// -1 (full left) to 1 (full right).
    public var steering: Float
    public var handbrake: Bool
    /// Requests one sequential upshift (from Reverse -> 1, or `gear + 1`).
    public var shiftUp: Bool
    /// Requests one sequential downshift (`gear - 1`, or 1 -> Reverse when nearly stopped).
    public var shiftDown: Bool
    /// Disables automatic shifts so the driver has full manual sequential control.
    public var manualTransmission: Bool

    public init(
        throttle: Float = 0,
        brake: Float = 0,
        steering: Float = 0,
        handbrake: Bool = false,
        shiftUp: Bool = false,
        shiftDown: Bool = false,
        manualTransmission: Bool = false
    ) {
        self.throttle = throttle
        self.brake = brake
        self.steering = steering
        self.handbrake = handbrake
        self.shiftUp = shiftUp
        self.shiftDown = shiftDown
        self.manualTransmission = manualTransmission
    }

    public static let none = VehicleInput()
}
