import Foundation

/// Fixed-size per-wheel snapshot passed to the audio synthesizer without heap allocations.
public struct WheelAudioSample: Sendable, Equatable {
    public var isGrounded: Bool
    public var load: Float
    public var compression: Float
    public var slipAngle: Float
    public var slipRatio: Float
    public var skidIntensity: Float
    public var angularVelocity: Float
    public var surface: AudioSurfaceKind

    public init(
        isGrounded: Bool = true,
        load: Float = 3_000,
        compression: Float = 0.35,
        slipAngle: Float = 0,
        slipRatio: Float = 0,
        skidIntensity: Float = 0,
        angularVelocity: Float = 0,
        surface: AudioSurfaceKind = .road
    ) {
        self.isGrounded = isGrounded
        self.load = load
        self.compression = compression
        self.slipAngle = slipAngle
        self.slipRatio = slipRatio
        self.skidIntensity = skidIntensity
        self.angularVelocity = angularVelocity
        self.surface = surface
    }
}

/// Complete allocation-free snapshot of a vehicle's real-time physical state for DSP synthesis.
public struct VehicleAudioTelemetry: Sendable, Equatable {
    public var rpm: Float
    public var idleRPM: Float
    public var redlineRPM: Float
    public var gear: Int
    public var gearRatio: Float
    public var throttle: Float
    public var brake: Float
    public var handbrake: Bool
    public var shiftTimer: Float
    public var isInReverse: Bool

    public var speed: Float
    public var forwardSpeed: Float
    public var lateralSpeed: Float
    public var driftAngle: Float
    public var longitudinalG: Float
    public var lateralG: Float
    public var isGrounded: Bool
    public var airborneTime: Float

    /// Instantaneous normalized impact intensity (`0...1.5`), e.g. from landing or collisions.
    public var collisionImpulse: Float
    /// Continuous scrape/grind intensity (`0...1`).
    public var scrapeIntensity: Float

    public var wheelFL: WheelAudioSample
    public var wheelFR: WheelAudioSample
    public var wheelRL: WheelAudioSample
    public var wheelRR: WheelAudioSample

    public var position: Vec3
    public var velocity: Vec3
    public var forward: Vec3

    public init(
        rpm: Float = 900,
        idleRPM: Float = 900,
        redlineRPM: Float = 6800,
        gear: Int = 1,
        gearRatio: Float = 3.6,
        throttle: Float = 0,
        brake: Float = 0,
        handbrake: Bool = false,
        shiftTimer: Float = 0,
        isInReverse: Bool = false,
        speed: Float = 0,
        forwardSpeed: Float = 0,
        lateralSpeed: Float = 0,
        driftAngle: Float = 0,
        longitudinalG: Float = 0,
        lateralG: Float = 0,
        isGrounded: Bool = true,
        airborneTime: Float = 0,
        collisionImpulse: Float = 0,
        scrapeIntensity: Float = 0,
        wheelFL: WheelAudioSample = WheelAudioSample(),
        wheelFR: WheelAudioSample = WheelAudioSample(),
        wheelRL: WheelAudioSample = WheelAudioSample(),
        wheelRR: WheelAudioSample = WheelAudioSample(),
        position: Vec3 = .zero,
        velocity: Vec3 = .zero,
        forward: Vec3 = .forward
    ) {
        self.rpm = rpm
        self.idleRPM = idleRPM
        self.redlineRPM = redlineRPM
        self.gear = gear
        self.gearRatio = gearRatio
        self.throttle = throttle
        self.brake = brake
        self.handbrake = handbrake
        self.shiftTimer = shiftTimer
        self.isInReverse = isInReverse
        self.speed = speed
        self.forwardSpeed = forwardSpeed
        self.lateralSpeed = lateralSpeed
        self.driftAngle = driftAngle
        self.longitudinalG = longitudinalG
        self.lateralG = lateralG
        self.isGrounded = isGrounded
        self.airborneTime = airborneTime
        self.collisionImpulse = collisionImpulse
        self.scrapeIntensity = scrapeIntensity
        self.wheelFL = wheelFL
        self.wheelFR = wheelFR
        self.wheelRL = wheelRL
        self.wheelRR = wheelRR
        self.position = position
        self.velocity = velocity
        self.forward = forward
    }
}
