import Foundation

/// High-level scene bridge connecting `World`, `VehicleComponent`, `PhysicsEvent`, and
/// `Camera` movement into `AudioEngine` and real-time spatialized `VehicleAudioVoice` synthesis.
@MainActor
public final class AudioSystem {
    public let engine: AudioEngine
    public var profileOverride: VehicleAudioProfile.Preset?

    private struct VoiceEntry {
        var voice: VehicleAudioVoice
        var pendingImpulse: Float = 0
        var lastProfileKey: String = ""
        var cachedProfile: VehicleAudioProfile = VehicleAudioProfile()
    }

    private var voices: [Entity: VoiceEntry] = [:]
    private var previousListenerPosition: Vec3?

    public init(engine: AudioEngine = AudioEngine()) {
        self.engine = engine
    }

    public func start() {
        engine.start()
    }

    public func stop() {
        for entry in voices.values {
            engine.removeVehicleVoice(entry.voice)
        }
        voices.removeAll()
        previousListenerPosition = nil
        engine.stop()
    }

    public var mixSettings: AudioMixSettings {
        get { engine.mixSettings }
        set { engine.mixSettings = newValue }
    }

    /// Feeds physics collision events and current world/camera state into active vehicle voices.
    public func update(
        world: World,
        events: [PhysicsEvent] = [],
        listenerPosition: Vec3,
        listenerForward: Vec3,
        listenerUp: Vec3 = .up,
        listenerVelocity: Vec3? = nil,
        deltaTime: Float
    ) {
        // Compute camera/listener velocity if caller did not pass an explicit velocity.
        let computedVelocity: Vec3
        if let listenerVelocity {
            computedVelocity = listenerVelocity
        } else if let prev = previousListenerPosition, deltaTime > 1e-4 {
            let raw = (listenerPosition - prev) / deltaTime
            computedVelocity = raw.length > 200 ? .zero : raw
        } else {
            computedVelocity = .zero
        }
        previousListenerPosition = listenerPosition

        engine.listener = AudioListenerState(
            position: listenerPosition,
            forward: listenerForward,
            up: listenerUp,
            velocity: computedVelocity
        )
        engine.windIntensity = clamp(0.08 + max(0, listenerPosition.y) / 360.0, 0.08, 0.24)

        // Accumulate impact impulses onto affected vehicles.
        for event in events where !event.isTrigger && event.impulse > 80 {
            let normalized = clamp(event.impulse / 4_500.0, 0.08, 1.25)
            if let a = event.entityA, var entry = voices[a] {
                entry.pendingImpulse = max(entry.pendingImpulse, normalized)
                voices[a] = entry
            }
            if let b = event.entityB, var entry = voices[b] {
                entry.pendingImpulse = max(entry.pendingImpulse, normalized)
                voices[b] = entry
            }
        }

        // Gather all active vehicle entities in the world.
        var activeEntities: Set<Entity> = []
        world.query(VehicleComponent.self).forEach { chunk in
            let entities = Array(chunk.entities)
            var components: [VehicleComponent] = []
            chunk.withColumn(VehicleComponent.self) { components = Array($0) }

            for idx in entities.indices where idx < components.count {
                let entity = entities[idx]
                activeEntities.insert(entity)
                let component = components[idx]
                let isHero = world.has(PlayerControlledTag.self, for: entity)

                let desiredKey: String
                let profile: VehicleAudioProfile
                if isHero, let override = profileOverride {
                    desiredKey = "override:\(override.rawValue)"
                    profile = VehicleAudioProfile.preset(override)
                } else {
                    desiredKey = "config:\(component.vehicle.configuration.name)"
                    profile = VehicleAudioProfile.preset(forName: component.vehicle.configuration.name)
                }

                var entry: VoiceEntry
                if let existing = voices[entity] {
                    entry = existing
                } else {
                    let seed = UInt32(truncatingIfNeeded: entity.index &* 2_654_435_761 ^ 0xA511_E9B3)
                    let voice = engine.addVehicleVoice(profile: profile, seed: seed)
                    entry = VoiceEntry(voice: voice, pendingImpulse: 0, lastProfileKey: desiredKey, cachedProfile: profile)
                }

                if entry.lastProfileKey != desiredKey {
                    entry.lastProfileKey = desiredKey
                    entry.cachedProfile = profile
                }

                let telemetry = Self.makeTelemetry(
                    vehicle: component.vehicle,
                    handbrake: component.input.handbrake,
                    collisionImpulse: entry.pendingImpulse
                )
                entry.pendingImpulse = 0

                engine.updateVehicleVoice(
                    entry.voice,
                    telemetry: telemetry,
                    profile: entry.cachedProfile,
                    isHeroVehicle: isHero
                )
                voices[entity] = entry
            }
        }

        // Detach voices for despawned vehicles.
        let stale = voices.keys.filter { !activeEntities.contains($0) }
        for entity in stale {
            if let removed = voices.removeValue(forKey: entity) {
                engine.removeVehicleVoice(removed.voice)
            }
        }
    }

    /// Converts a `RaycastVehicle` snapshot into an allocation-free `VehicleAudioTelemetry` struct.
    public static func makeTelemetry(
        vehicle: RaycastVehicle,
        handbrake: Bool = false,
        collisionImpulse: Float = 0
    ) -> VehicleAudioTelemetry {
        let s = vehicle.state
        let c = vehicle.configuration
        let ratio: Float = s.gear > 0
            ? c.gearRatios[min(s.gear, c.gearRatios.count) - 1]
            : c.reverseRatio

        func convertWheel(_ index: Int) -> WheelAudioSample {
            guard s.wheels.indices.contains(index) else { return WheelAudioSample() }
            let w = s.wheels[index]
            return WheelAudioSample(
                isGrounded: w.isGrounded,
                load: w.load,
                compression: w.compression,
                slipAngle: w.slipAngle,
                slipRatio: w.slipRatio,
                skidIntensity: w.skidIntensity,
                angularVelocity: w.angularVelocity,
                surface: convertSurface(w.surface)
            )
        }

        return VehicleAudioTelemetry(
            rpm: s.rpm,
            idleRPM: c.idleRPM,
            redlineRPM: c.redlineRPM,
            gear: s.gear,
            gearRatio: ratio,
            throttle: s.throttle,
            brake: s.brake,
            handbrake: handbrake,
            shiftTimer: s.shiftTimer,
            isInReverse: s.isInReverse,
            speed: s.speed,
            forwardSpeed: s.forwardSpeed,
            lateralSpeed: s.lateralSpeed,
            driftAngle: s.driftAngle,
            longitudinalG: s.longitudinalG,
            lateralG: s.lateralG,
            isGrounded: s.isGrounded,
            airborneTime: s.airborneTime,
            collisionImpulse: collisionImpulse,
            scrapeIntensity: 0,
            wheelFL: convertWheel(0),
            wheelFR: convertWheel(1),
            wheelRL: convertWheel(2),
            wheelRR: convertWheel(3),
            position: s.position,
            velocity: s.velocity,
            forward: s.forward
        )
    }

    private static func convertSurface(_ kind: SurfaceKind) -> AudioSurfaceKind {
        switch kind {
        case .road: .road
        case .dirt: .dirt
        case .rock: .rock
        case .grass: .grass
        case .sand: .sand
        case .water: .water
        }
    }
}
