import Foundation
import Testing
@testable import BeyondSky

private func rmsEnergy(_ samples: [Float]) -> Float {
    guard !samples.isEmpty else { return 0 }
    var sum: Double = 0
    for s in samples { sum += Double(s * s) }
    return Float((sum / Double(samples.count)).squareRoot())
}

private func renderStereo(
    _ synth: inout VehicleSoundSynthesizer,
    frames: Int,
    sampleRate: Double = 48_000
) -> (left: [Float], right: [Float]) {
    var left = [Float](repeating: 0, count: frames)
    var right = [Float](repeating: 0, count: frames)
    left.withUnsafeMutableBufferPointer { lBuf in
        right.withUnsafeMutableBufferPointer { rBuf in
            synth.render(frameCount: frames, sampleRate: sampleRate, left: lBuf.baseAddress!, right: rBuf.baseAddress!)
        }
    }
    return (left, right)
}

@Suite("Audio: DSP synthesis & spatialization")
struct AudioSystemTests {
    @Test func synthesizerProducesBoundedFiniteAudioFromIdleToRedline() {
        for preset in VehicleAudioProfile.Preset.allCases {
            var synth = VehicleSoundSynthesizer(profile: VehicleAudioProfile.preset(preset))
            for rpm in [900, 2800, 5200, 6800] as [Float] {
                let telemetry = VehicleAudioTelemetry(
                    rpm: rpm,
                    idleRPM: 900,
                    redlineRPM: 6800,
                    gear: rpm > 4500 ? 3 : 1,
                    throttle: rpm > 1200 ? 0.9 : 0.0,
                    speed: rpm > 1200 ? 28 : 0
                )
                synth.update(telemetry: telemetry)
                let (left, right) = renderStereo(&synth, frames: 4_096)
                #expect(left.allSatisfy { $0.isFinite && abs($0) < 0.99 })
                #expect(right.allSatisfy { $0.isFinite && abs($0) < 0.99 })
                #expect(rmsEnergy(left) > 0.004)
            }
        }
    }

    @Test func muteSilencesOutputCompletely() {
        var synth = VehicleSoundSynthesizer(profile: .preset(.rallyTurboInline4))
        var mix = AudioMixSettings()
        mix.isMuted = true
        synth.update(telemetry: VehicleAudioTelemetry(rpm: 5500, throttle: 1, speed: 35), mix: mix)
        let (left, right) = renderStereo(&synth, frames: 1_024)
        #expect(left.allSatisfy { $0 == 0 })
        #expect(right.allSatisfy { $0 == 0 })
    }

    @Test func upshiftDownshiftAndTurboFlutterGenerateDistinctTransients() {
        var synth = VehicleSoundSynthesizer(profile: .preset(.rallyTurboInline4))

        // Spool turbo up in 2nd gear
        let spoolTelemetry = VehicleAudioTelemetry(rpm: 6100, gear: 2, gearRatio: 2.4, throttle: 1.0, speed: 24)
        for _ in 0..<25 {
            synth.update(telemetry: spoolTelemetry)
            _ = renderStereo(&synth, frames: 1_024)
        }

        // Upshift 2 -> 3 at full boost
        let upshift = VehicleAudioTelemetry(rpm: 4600, gear: 3, gearRatio: 1.7, throttle: 1.0, shiftTimer: 0.26, speed: 24.5)
        synth.update(telemetry: upshift)
        let (shiftL, shiftR) = renderStereo(&synth, frames: 2_048)
        #expect(shiftL.allSatisfy { $0.isFinite && abs($0) < 0.99 })
        #expect(rmsEnergy(shiftL) > 0.01)
        #expect(rmsEnergy(shiftR) > 0.01)

        // Sudden throttle lift under boost -> BOV flutter; then sharp downshift 3 -> 2
        let liftOff = VehicleAudioTelemetry(rpm: 5200, gear: 3, gearRatio: 1.7, throttle: 0.0, speed: 24)
        synth.update(telemetry: liftOff)
        let (bovL, _) = renderStereo(&synth, frames: 4_096)
        #expect(rmsEnergy(bovL) > 0.01)

        let downshift = VehicleAudioTelemetry(rpm: 5900, gear: 2, gearRatio: 2.4, throttle: 0.05, shiftTimer: 0.22, speed: 23)
        synth.update(telemetry: downshift)
        let (downL, _) = renderStereo(&synth, frames: 2_048)
        #expect(downL.allSatisfy { $0.isFinite })
        #expect(rmsEnergy(downL) > 0.01)
    }

    @Test func gravelDriftCreatesStereoLeftRightVariationAndSkidEnergy() {
        var synth = VehicleSoundSynthesizer(profile: .preset(.rallyTurboInline4))
        let idle = VehicleAudioTelemetry(rpm: 900, throttle: 0, speed: 0)
        synth.update(telemetry: idle)
        _ = renderStereo(&synth, frames: 2_048)
        let (idleL, _) = renderStereo(&synth, frames: 2_048)

        let driftLeftBias = VehicleAudioTelemetry(
            rpm: 5400,
            gear: 3,
            throttle: 0.85,
            speed: 26,
            wheelFL: WheelAudioSample(load: 4_200, slipAngle: 0.35, slipRatio: 0.30, skidIntensity: 0.92, surface: .dirt),
            wheelFR: WheelAudioSample(load: 1_800, slipAngle: 0.12, slipRatio: 0.05, skidIntensity: 0.15, surface: .dirt),
            wheelRL: WheelAudioSample(load: 4_100, slipAngle: 0.38, slipRatio: 0.35, skidIntensity: 0.95, surface: .dirt),
            wheelRR: WheelAudioSample(load: 1_600, slipAngle: 0.10, slipRatio: 0.05, skidIntensity: 0.12, surface: .dirt)
        )
        synth.update(telemetry: driftLeftBias)
        _ = renderStereo(&synth, frames: 2_048)
        let (driftL, driftR) = renderStereo(&synth, frames: 4_096)

        #expect(rmsEnergy(driftL) > rmsEnergy(idleL))
        #expect(rmsEnergy(driftL) != rmsEnergy(driftR))
    }

    @Test func spatialAudioComputesDopplerPanAndAttenuation() {
        let listener = AudioListenerState(position: .zero, forward: Vec3(0, 0, -1), up: .up, velocity: .zero)

        let approaching = AudioSpatialParameters.compute(
            sourcePosition: Vec3(15, 0, -40),
            sourceVelocity: Vec3(0, 0, 40),
            listener: listener
        )
        let receding = AudioSpatialParameters.compute(
            sourcePosition: Vec3(-15, 0, -40),
            sourceVelocity: Vec3(0, 0, -40),
            listener: listener
        )
        let farAway = AudioSpatialParameters.compute(
            sourcePosition: Vec3(0, 0, -180),
            sourceVelocity: .zero,
            listener: listener
        )

        #expect(approaching.dopplerPitch > 1.05)
        #expect(receding.dopplerPitch < 0.95)
        #expect(approaching.pan > 0.1)
        #expect(receding.pan < -0.1)
        #expect(farAway.distanceGain < approaching.distanceGain)
        #expect(farAway.airLowPassHz < approaching.airLowPassHz)
    }

    @Test @MainActor func headlessAudioSystemTracksVehicleEntitiesInWorld() {
        let world = World()
        let vehicle = RaycastVehicle(
            configuration: .preset(.rallyAWD),
            position: .zero,
            heading: 0,
            surface: FlatSurface()
        )
        let entity = world.createEntity()
        world.set(TransformComponent(Transform(position: vehicle.state.position, rotation: vehicle.state.orientation)), for: entity)
        world.set(VehicleComponent(vehicle: vehicle), for: entity)
        world.set(PlayerControlledTag(), for: entity)

        let system = AudioSystem(engine: AudioEngine(headless: true))
        system.start()
        system.update(
            world: world,
            events: [PhysicsEvent(entityA: entity, entityB: nil, point: .zero, normal: .up, impulse: 1_800, isTrigger: false)],
            listenerPosition: Vec3(0, 3, 8),
            listenerForward: Vec3(0, 0, -1),
            deltaTime: 1.0 / 60.0
        )

        let telemetry = AudioSystem.makeTelemetry(vehicle: vehicle, collisionImpulse: 0.4)
        #expect(telemetry.rpm >= 800)
        #expect(telemetry.collisionImpulse == 0.4)

        system.stop()
        #expect(!system.engine.isRunning)
    }
}
