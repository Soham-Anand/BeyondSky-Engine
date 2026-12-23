import Foundation

/// Physically-modeled, allocation-free, deterministic stereo DSP synthesizer for a single vehicle.
///
/// Uses smooth Von Mises cylinder combustion pulses paired with a 4th-order (24 dB/oct)
/// acoustic muffler filter bank, deep tailpipe waveguide body, subtle turbo spool + soft
/// wastegate flutter, damped sequential/DCT shift transients, and surface-aware tire/gravel
/// physics so engines sound warm, chesty, and organic rather than harsh or buzzy.
public struct VehicleSoundSynthesizer: Sendable {
    public var profile: VehicleAudioProfile

    // Control state (smoothed at audio sample rate)
    private var telemetry = VehicleAudioTelemetry()
    private var spatial = AudioSpatialParameters()
    private var mix = AudioMixSettings()

    private var rpmSmooth = OnePoleLP(initial: 900)
    private var throttleSmooth = OnePoleLP(initial: 0)
    private var speedSmooth = OnePoleLP(initial: 0)
    private var skidRoadSmooth = OnePoleLP(initial: 0)
    private var dirtLeftSmooth = OnePoleLP(initial: 0)
    private var dirtRightSmooth = OnePoleLP(initial: 0)
    private var rumbleSmooth = OnePoleLP(initial: 0)
    private var windSmooth = OnePoleLP(initial: 0)

    // Phases
    private var cyclePhase: Float = 0
    private var idleLopePhase: Float = 0
    private var revLimiterPhase: Float = 0
    private var turboWhinePhase: Float = 0
    private var gearboxWhinePhase: Float = 0
    private var reverseWhinePhase: Float = 0
    private var tireSquealPhaseA: Float = 0
    private var tireSquealPhaseB: Float = 0
    private var clunkOscPhase: Float = 0
    private var impactOscPhase: Float = 0
    private var flutterPhase: Float = 0

    // Dynamic physical states & event envelopes
    private var turboBoost: Float = 0
    private var prevThrottleInput: Float = 0
    private var lastGear: Int = 1
    private var wasGrounded: Bool = true
    private var prevMaxCompression: Float = 0.35

    private var ignitionCutEnv: Float = 0
    private var downshiftBlipEnv: Float = 0
    private var shiftClunkEnv: Float = 0
    private var bovFlutterEnv: Float = 0
    private var bovHissEnv: Float = 0
    private var crackleEnv: Float = 0
    private var cracklePulse: Float = 0
    private var crackleRateCooldown: Float = 0
    private var suspensionThudEnv: Float = 0
    private var impactEnv: Float = 0
    private var gravelStoneEnvL: Float = 0
    private var gravelStoneEnvR: Float = 0

    // Filters & waveguides
    private var exhaustPipe = FixedDelayLine256()
    private var pipeDampLP = OnePoleLP()
    private var exhaustLowFilter = BiquadFilter()
    private var exhaustMidFilter = BiquadFilter()
    private var exhaustSubHP = BiquadFilter()
    private var exhaustMufflerLP1 = BiquadFilter()
    private var exhaustMufflerLP2 = BiquadFilter()
    private var popLowPass = OnePoleLP()
    private var intakeFilter = BiquadFilter()
    private var valvetrainLP = OnePoleLP()
    private var airAbsorptionL = OnePoleLP()
    private var airAbsorptionR = OnePoleLP()

    private var turboAirBP = BiquadFilter()
    private var bovBP = BiquadFilter()
    private var gearboxBP = BiquadFilter()

    private var roadRumbleLP = OnePoleLP()
    private var tireSquealBP = BiquadFilter()
    private var gravelSprayBPL = BiquadFilter()
    private var gravelSprayBPR = BiquadFilter()
    private var gravelCrunchLP = OnePoleLP()
    private var windBandLP = BiquadFilter()
    private var thudLP = OnePoleLP()

    private var prng: AudioPRNG
    private var dcBlockL = DCBlocker()
    private var dcBlockR = DCBlocker()

    // Sub-block filter coefficient refresh counter
    private var coeffRefreshCountdown: Int = 0

    public init(profile: VehicleAudioProfile = VehicleAudioProfile.preset(.rallyTurboInline4), seed: UInt32 = 0x91E0_A0D1) {
        self.profile = profile
        self.prng = AudioPRNG(seed: seed)
    }

    /// Updates acoustic target parameters & detects discrete mechanical transitions
    /// (gearshifts, throttle lifts under boost, jump landings, suspension bottom-outs, impacts).
    public mutating func update(
        telemetry newTelemetry: VehicleAudioTelemetry,
        profile newProfile: VehicleAudioProfile? = nil,
        spatial newSpatial: AudioSpatialParameters = AudioSpatialParameters(),
        mix newMix: AudioMixSettings = AudioMixSettings()
    ) {
        if let newProfile, newProfile != profile {
            profile = newProfile
        }
        spatial = newSpatial
        mix = newMix

        // Gearshift event detection
        if newTelemetry.gear != lastGear {
            if newTelemetry.gear == -1 || lastGear == -1 {
                shiftClunkEnv = max(shiftClunkEnv, 0.85 * profile.shiftClunkGain)
                downshiftBlipEnv = max(downshiftBlipEnv, 0.14)
            } else if newTelemetry.gear > lastGear {
                // Upshift: smooth spark/fuel cut + deep drivetrain thud + single warm exhaust pop
                ignitionCutEnv = 1.0
                shiftClunkEnv = max(shiftClunkEnv, clamp(0.60 + 0.40 * newTelemetry.throttle, 0.35, 1.0) * profile.shiftClunkGain)
                let popStrength = (0.28 + 0.72 * max(turboBoost, newTelemetry.throttle)) * profile.upshiftPopGain
                if popStrength > 0.12 {
                    cracklePulse = max(cracklePulse, popStrength * 0.90)
                }
            } else if newTelemetry.gear < lastGear {
                // Downshift: crisp rev-match throttle bark + soft mechanical clunk + warm overrun
                downshiftBlipEnv = max(downshiftBlipEnv, clamp(0.45 + 0.55 * profile.downshiftBlipGain, 0.2, 1.0))
                shiftClunkEnv = max(shiftClunkEnv, 0.80 * profile.shiftClunkGain)
                if profile.overrunCrackleIntensity > 0.15 {
                    crackleEnv = max(crackleEnv, 0.40 * profile.overrunCrackleIntensity)
                }
            }
            lastGear = newTelemetry.gear
        }

        // Lift-off turbo blow-off valve / compressor surge flutter
        let throttleDrop = prevThrottleInput - newTelemetry.throttle
        if profile.hasTurbo && throttleDrop > 0.28 && newTelemetry.throttle < 0.22 && turboBoost > 0.24 {
            let intensity = clamp((turboBoost - 0.18) * 1.35, 0.25, 1.0)
            bovFlutterEnv = max(bovFlutterEnv, intensity * profile.turboFlutterGain)
            bovHissEnv = max(bovHissEnv, intensity * profile.bovHissGain)
            if profile.overrunCrackleIntensity > 0.20 && newTelemetry.rpm > newTelemetry.idleRPM * 2.8 {
                crackleEnv = max(crackleEnv, 0.42 * profile.overrunCrackleIntensity)
            }
        }
        prevThrottleInput = newTelemetry.throttle

        // Suspension jump landing & compression spike detection
        let maxComp = max(
            max(newTelemetry.wheelFL.compression, newTelemetry.wheelFR.compression),
            max(newTelemetry.wheelRL.compression, newTelemetry.wheelRR.compression)
        )
        let landed = !wasGrounded && newTelemetry.isGrounded && telemetry.airborneTime > 0.08
        let compJump = maxComp - prevMaxCompression
        if landed {
            let landingStrength = clamp(0.35 + telemetry.airborneTime * 1.6 + compJump * 1.4, 0.3, 1.15)
            suspensionThudEnv = max(suspensionThudEnv, landingStrength)
        } else if compJump > 0.18 && newTelemetry.speed > 5.0 {
            suspensionThudEnv = max(suspensionThudEnv, clamp(compJump * 1.8, 0.2, 0.85))
        }
        wasGrounded = newTelemetry.isGrounded
        prevMaxCompression = maxComp

        // Collision / barrier impact injection
        if newTelemetry.collisionImpulse > 0.02 {
            impactEnv = max(impactEnv, clamp(newTelemetry.collisionImpulse, 0.1, 1.25))
        }

        telemetry = newTelemetry
    }

    /// Synthesizes `frameCount` stereo audio samples into caller-provided `left` and `right` buffers.
    ///
    /// Executes zero heap allocations and zero locks, making it safe inside the real-time
    /// CoreAudio `AVAudioSourceNode` callback as well as deterministic offline tests.
    public mutating func render(
        frameCount: Int,
        sampleRate: Double,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        let sr = Float(max(sampleRate, 8_000))
        let dt = 1.0 / sr
        let twoPi: Float = 2.0 * .pi

        let vehicleGain = mix.effectiveGain(for: .vehicle)
        let surfaceGain = mix.effectiveGain(for: .surface)
        let sfxGain = mix.effectiveGain(for: .sfx)
        let ambienceGain = mix.effectiveGain(for: .ambience)

        if mix.isMuted || (vehicleGain + surfaceGain + sfxGain + ambienceGain) <= 1e-5 {
            for i in 0..<frameCount {
                left[i] = 0
                right[i] = 0
            }
            return
        }

        // Spatial left/right constant-power panning gains once per buffer.
        let panAngle = (clamp(spatial.pan, -1, 1) * 0.5 + 0.5) * (Float.pi * 0.5)
        let distGain = spatial.distanceGain
        let spatialPanL = cos(panAngle) * distGain * 1.414
        let spatialPanR = sin(panAngle) * distGain * 1.414
        let doppler = spatial.dopplerPitch

        let wheelSurface = analyzeWheels(telemetry)

        let targetRPM = max(telemetry.idleRPM * 0.85, telemetry.rpm)
        let targetThrottle = clamp(telemetry.throttle, 0, 1)
        let targetSpeed = max(0, telemetry.speed)

        // Longer quarter-wave tailpipe delay produces deep warm chest resonance instead of tinny ringing.
        let pipeDelaySamples = clamp(profile.exhaustPipeDelayMs * 0.001 * sr, 40, 245)
        let idleFloor = max(telemetry.idleRPM, 550)
        let redlineSpan = max(telemetry.redlineRPM - idleFloor, 1500)

        for i in 0..<frameCount {
            // 1. Sample-smooth continuous parameters
            let rpm = rpmSmooth.dampToward(targetRPM, halfLifeSeconds: 0.014, dt: dt)
            let throttleBase = throttleSmooth.dampToward(targetThrottle, halfLifeSeconds: 0.020, dt: dt)
            let speed = speedSmooth.dampToward(targetSpeed, halfLifeSeconds: 0.025, dt: dt)
            let skidRoad = skidRoadSmooth.dampToward(wheelSurface.roadSkid, halfLifeSeconds: 0.02, dt: dt)
            let dirtL = dirtLeftSmooth.dampToward(wheelSurface.dirtSprayLeft, halfLifeSeconds: 0.025, dt: dt)
            let dirtR = dirtRightSmooth.dampToward(wheelSurface.dirtSprayRight, halfLifeSeconds: 0.025, dt: dt)
            let rumbleLvl = rumbleSmooth.dampToward(wheelSurface.rumbleIntensity, halfLifeSeconds: 0.03, dt: dt)

            let effectiveThrottle = clamp(throttleBase + downshiftBlipEnv * 0.82, 0, 1)
            let rpmNorm = clamp((rpm - idleFloor) / redlineSpan, 0, 1.15)

            // Smooth envelope decays
            ignitionCutEnv *= exp(-dt / 0.032)
            downshiftBlipEnv *= exp(-dt / 0.062)
            shiftClunkEnv *= exp(-dt / 0.024)
            bovFlutterEnv *= exp(-dt / 0.19)
            bovHissEnv *= exp(-dt / 0.10)
            crackleEnv *= exp(-dt / 0.28)
            cracklePulse *= exp(-dt / 0.024)
            suspensionThudEnv *= exp(-dt / 0.068)
            impactEnv *= exp(-dt / 0.088)
            if crackleRateCooldown > 0 { crackleRateCooldown -= dt }

            // 2. Spool continuous turbo boost
            if profile.hasTurbo {
                let exhaustEnergy = smoothstep(0.18, 0.88, rpmNorm) * (0.14 + 0.86 * pow(effectiveThrottle, 0.75))
                let spoolHalfLife = exhaustEnergy > turboBoost ? max(0.10, profile.turboSpoolTime * 0.48) : 0.16
                let factor = 1.0 - pow(0.5, dt / spoolHalfLife)
                turboBoost += (exhaustEnergy - turboBoost) * factor
            } else {
                turboBoost = 0
            }

            // 3. Organic idle breathing & rev-limiter ignition spark cut
            idleLopePhase += dt * 2.65
            if idleLopePhase >= 1.0 { idleLopePhase -= 1.0 }
            let idleWeight = (1.0 - smoothstep(0.0, 0.18, rpmNorm)) * (1.0 - smoothstep(0.0, 0.16, effectiveThrottle))
            let lope = (sin(idleLopePhase * twoPi) * 0.65 + sin(idleLopePhase * twoPi * 1.618) * 0.35)
                * profile.firingRoughness * idleWeight
            let instantRPM = rpm * (1.0 + lope * 0.038)

            var sparkActive: Float = 1.0
            if ignitionCutEnv > 0.22 {
                sparkActive = lerp(1.0, 0.14, smoothstep(0.22, 0.65, ignitionCutEnv))
            } else if rpm >= telemetry.redlineRPM * 0.985 && effectiveThrottle > 0.25 {
                revLimiterPhase += dt * profile.revLimiterCutHz
                if revLimiterPhase >= 1.0 {
                    revLimiterPhase -= 1.0
                    if profile.upshiftPopGain > 0.1 {
                        cracklePulse = max(cracklePulse, 0.32 * profile.upshiftPopGain)
                    }
                }
                sparkActive = revLimiterPhase < 0.40 ? 0.12 : 1.0
            } else {
                revLimiterPhase = 0
            }

            // Warm, sparse muffled overrun pops when lifting off at speed
            if profile.overrunCrackleIntensity > 0.08 && effectiveThrottle < 0.10 && rpmNorm > 0.34 {
                crackleEnv = max(crackleEnv, smoothstep(0.34, 0.85, rpmNorm) * 0.48 * profile.overrunCrackleIntensity)
            }
            if crackleEnv > 0.05 && crackleRateCooldown <= 0 {
                let triggerChance = dt * (4.0 + crackleEnv * 14.0)
                if prng.nextUnit() < triggerChance {
                    cracklePulse = clamp(cracklePulse + (0.28 + prng.nextUnit() * 0.55) * crackleEnv, 0, 0.95)
                    crackleRateCooldown = 0.055 + prng.nextUnit() * 0.095
                }
            }

            // 4. Refresh Biquad filters every 32 samples (~1500 Hz control rate)
            if coeffRefreshCountdown <= 0 {
                coeffRefreshCountdown = 32
                let crankHz = max(7.0, (instantRPM / 60.0) * doppler)
                let fireHz = crankHz * Float(profile.layout.cylinderCount) * 0.5

                // Trim infrasound (<44 Hz) so laptop speakers deliver tight punch instead of muddy sub rumble
                exhaustSubHP.set(mode: .highPass, frequencyHz: 44.0, q: 0.71, sampleRate: sr)

                // Balanced warm chest boost (+3.5 dB) + muscular exhaust throat formant (+7.5 dB)
                exhaustLowFilter.set(
                    mode: .peaking(gainDB: 3.5),
                    frequencyHz: clamp(profile.exhaustLowFormantHz * (0.92 + 0.35 * rpmNorm), 65, 200),
                    q: 0.85,
                    sampleRate: sr
                )
                exhaustMidFilter.set(
                    mode: .peaking(gainDB: 7.5),
                    frequencyHz: clamp(profile.exhaustMidFormantHz * (0.92 + 0.90 * rpmNorm + 0.15 * effectiveThrottle), 180, 820),
                    q: 0.90,
                    sampleRate: sr
                )

                // Smooth 24 dB/oct muffler low-pass opens cleanly under load
                let baseMinCutoff = min(680, profile.mufflerMaxCutoffHz * 0.48)
                let loadOpen = saturate(rpmNorm * 0.56 + effectiveThrottle * 0.44)
                let mufflerCutoff = min(lerp(baseMinCutoff, profile.mufflerMaxCutoffHz, loadOpen), spatial.airLowPassHz)
                exhaustMufflerLP1.set(mode: .lowPass, frequencyHz: mufflerCutoff, q: 0.71, sampleRate: sr)
                exhaustMufflerLP2.set(mode: .lowPass, frequencyHz: mufflerCutoff * 1.18, q: 0.71, sampleRate: sr)

                // Warm intake chest bark (220 - 980 Hz)
                intakeFilter.set(
                    mode: .bandPass,
                    frequencyHz: clamp(fireHz * 2.1 + 175.0 + effectiveThrottle * 180.0, 180, 1_050),
                    q: 1.15,
                    sampleRate: sr
                )

                if profile.hasTurbo {
                    let turboCenter = clamp((profile.turboWhineBaseHz + turboBoost * profile.turboWhineSpanHz) * doppler, 750, 3_600)
                    turboAirBP.set(mode: .bandPass, frequencyHz: turboCenter, q: 2.0, sampleRate: sr)
                    let bovCenter = clamp((880 + bovFlutterEnv * 460) * doppler, 500, 1_900)
                    bovBP.set(mode: .bandPass, frequencyHz: bovCenter, q: 2.2, sampleRate: sr)
                }

                let gearMeshHz = computeGearMeshHz(speed: speed, gear: telemetry.gear, ratio: telemetry.gearRatio, doppler: doppler)
                gearboxBP.set(mode: .bandPass, frequencyHz: clamp(gearMeshHz, 220, 1_950), q: 2.1, sampleRate: sr)

                let tirePitch = clamp((540 + wheelSurface.meanSlipRatio * 180 + speed * 2.5) * doppler, 380, 1_250)
                tireSquealBP.set(mode: .bandPass, frequencyHz: tirePitch, q: 2.2, sampleRate: sr)
                gravelSprayBPL.set(mode: .bandPass, frequencyHz: clamp(1_250 + speed * 14.0, 850, 2_300), q: 1.0, sampleRate: sr)
                gravelSprayBPR.set(mode: .bandPass, frequencyHz: clamp(1_340 + speed * 13.0, 850, 2_300), q: 1.0, sampleRate: sr)
                windBandLP.set(mode: .lowPass, frequencyHz: clamp(190 + speed * 12.0, 160, 720), q: 0.71, sampleRate: sr)
            }
            coeffRefreshCountdown -= 1

            // 5. Crankshaft Cycle Synthesis (Smooth Von Mises Pressure Pulses)
            let crankHz = max(7.0, (instantRPM / 60.0) * doppler)
            cyclePhase += (crankHz * 0.5) * dt
            if cyclePhase >= 1.0 { cyclePhase -= 1.0 }

            let noiseSample = prng.nextGaussianish()
            let engineTone = synthesizeCombustion(cyclePhase: cyclePhase, rpmNorm: rpmNorm, load: effectiveThrottle, spark: sparkActive)

            let combustionDrive = (0.48 + 0.52 * effectiveThrottle) * profile.exhaustDrive * (0.35 + 0.65 * sparkActive)
            let cleanedCombustion = exhaustSubHP.process(engineTone.exhaust)
            let saturatedCombustion = tanhFast(cleanedCombustion * combustionDrive + lope * 0.10)

            // Muffle exhaust pops deeply BEFORE feeding tailpipe waveguide so they thump warmly!
            let warmPop = popLowPass.process(cracklePulse * (0.70 + 0.30 * noiseSample), cutoffHz: 340.0, sampleRate: sr)
            let pipeIn = saturatedCombustion + warmPop * 0.85
            let rawPipeEcho = exhaustPipe.writeAndTap(input: pipeIn, delaySamples: pipeDelaySamples, feedback: profile.exhaustPipeFeedback)
            let dampedEcho = pipeDampLP.process(rawPipeEcho, cutoffHz: 520.0, sampleRate: sr)
            let exhaustBody = exhaustMidFilter.process(exhaustLowFilter.process(pipeIn * 0.76 + dampedEcho * 0.30))
            let exhaustFiltered = exhaustMufflerLP2.process(exhaustMufflerLP1.process(exhaustBody)) * profile.exhaustBaseGain

            // Warm intake chest growl + subtle softened mechanical engine pulse
            let intakeDrive = (0.14 + 0.86 * pow(effectiveThrottle, 0.70)) * (0.35 + 0.65 * rpmNorm)
            let intakeSignal = intakeFilter.process(engineTone.intake + noiseSample * 0.025 * intakeDrive)
                * profile.intakeRoarGain * (0.45 + 0.85 * intakeDrive)
            let valveWarm = valvetrainLP.process(engineTone.mechanical, cutoffHz: 950.0, sampleRate: sr)
                * profile.mechanicalTickGain * (0.35 + 0.65 * rpmNorm)

            // 6. Subtle Turbo Spool Air & Rounded Compressor Surge Flutter
            var turboSignal: Float = 0
            if profile.hasTurbo {
                let whineHz = clamp((profile.turboWhineBaseHz + turboBoost * profile.turboWhineSpanHz) * doppler, 500, 4_200)
                turboWhinePhase += whineHz * dt
                if turboWhinePhase >= 1.0 { turboWhinePhase -= 1.0 }

                let softWhistle = sin(turboWhinePhase * twoPi)
                let turboAir = turboAirBP.process(noiseSample)
                turboSignal = (softWhistle * 0.28 + turboAir * 0.95) * turboBoost * profile.turboWhineGain

                if bovFlutterEnv > 0.005 || bovHissEnv > 0.005 {
                    let rate = lerp(8.0, profile.turboFlutterRateHz, saturate(bovFlutterEnv * 1.4))
                    flutterPhase += rate * dt
                    if flutterPhase >= 1.0 { flutterPhase -= 1.0 }
                    let flutterGate = pow(max(0, sin(flutterPhase * twoPi)), 1.25)
                    let bovAir = bovBP.process(noiseSample * 1.45)
                    turboSignal += bovAir * (bovFlutterEnv * flutterGate * 1.30 + bovHissEnv * 0.55)
                } else {
                    flutterPhase = 0
                }
            }

            // 7. Gentle Sequential / Helical Transmission Whine + Damped Shift Clunk
            let gearMeshHz = computeGearMeshHz(speed: speed, gear: telemetry.gear, ratio: telemetry.gearRatio, doppler: doppler)
            var drivetrainSignal: Float = 0
            if speed > 1.2 {
                gearboxWhinePhase += gearMeshHz * dt
                if gearboxWhinePhase >= 1.0 { gearboxWhinePhase -= 1.0 }
                let gearTone = sin(gearboxWhinePhase * twoPi) * 0.80 + sin(gearboxWhinePhase * twoPi * 1.998) * 0.20
                let meshTexture = gearboxBP.process(noiseSample) * 0.22
                let driveStress = 0.25 + 0.75 * max(effectiveThrottle, telemetry.brake * 0.65)
                let speedEnvelope = smoothstep(1.2, 16.0, speed)
                let isRev = telemetry.gear < 0 || telemetry.isInReverse
                let whineAmp = isRev ? profile.reverseWhineGain : profile.gearboxWhineGain
                if isRev {
                    reverseWhinePhase += (gearMeshHz * 1.25) * dt
                    if reverseWhinePhase >= 1.0 { reverseWhinePhase -= 1.0 }
                    let revTone = sin(reverseWhinePhase * twoPi)
                    drivetrainSignal += (gearTone * 0.50 + revTone * 0.50 + meshTexture) * whineAmp * speedEnvelope
                } else {
                    drivetrainSignal += (gearTone + meshTexture) * whineAmp * driveStress * speedEnvelope
                }
            }

            var sfxSignal: Float = 0
            if shiftClunkEnv > 0.004 {
                clunkOscPhase += 98.0 * dt
                if clunkOscPhase >= 1.0 { clunkOscPhase -= 1.0 }
                let clunkBody = sin(clunkOscPhase * twoPi) * 0.78 + sin(clunkOscPhase * twoPi * 4.2) * 0.22
                sfxSignal += (clunkBody * 0.82 + noiseSample * 0.12) * shiftClunkEnv
            } else {
                clunkOscPhase = 0
            }

            // 8. Tires, Smooth Surface Rumble & Gravel Spray
            var surfL: Float = 0
            var surfR: Float = 0

            let rumbleCut: Float = wheelSurface.dominant == .road ? 95.0 : (wheelSurface.dominant == .dirt ? 175.0 : 220.0)
            let roadBed = roadRumbleLP.process(noiseSample, cutoffHz: rumbleCut, sampleRate: sr)
                * rumbleLvl * smoothstep(1.2, 22.0, speed) * 0.30
            surfL += roadBed
            surfR += roadBed

            if skidRoad > 0.03 {
                let squealFreqA = clamp((540 + skidRoad * 150 + wheelSurface.meanSlipRatio * 90) * doppler, 360, 1_150)
                let squealFreqB = squealFreqA * 1.48 + noiseSample * 10.0
                tireSquealPhaseA += squealFreqA * dt
                tireSquealPhaseB += squealFreqB * dt
                if tireSquealPhaseA >= 1.0 { tireSquealPhaseA -= 1.0 }
                if tireSquealPhaseB >= 1.0 { tireSquealPhaseB -= 1.0 }
                let rawSqueal = sin(tireSquealPhaseA * twoPi) * 0.62 + sin(tireSquealPhaseB * twoPi) * 0.38
                let filteredSqueal = tireSquealBP.process(rawSqueal + noiseSample * 0.14)
                let squealGain = smoothstep(0.08, 0.88, skidRoad) * profile.tireSquealGain * 0.38
                surfL += filteredSqueal * squealGain
                surfR += filteredSqueal * squealGain
            }

            gravelStoneEnvL *= exp(-dt / 0.0028)
            gravelStoneEnvR *= exp(-dt / 0.0028)
            if dirtL > 0.03 || dirtR > 0.03 {
                let pL = saturate(dirtL) * 0.065
                let pR = saturate(dirtR) * 0.065
                if prng.nextUnit() < pL {
                    gravelStoneEnvL = clamp(gravelStoneEnvL + (0.35 + prng.nextUnit() * 0.75) * dirtL, 0, 1.15)
                }
                if prng.nextUnit() < pR {
                    gravelStoneEnvR = clamp(gravelStoneEnvR + (0.35 + prng.nextUnit() * 0.75) * dirtR, 0, 1.15)
                }
                let pebbleL = gravelSprayBPL.process(prng.nextBipolar() * gravelStoneEnvL * 1.65)
                let pebbleR = gravelSprayBPR.process(prng.nextBipolar() * gravelStoneEnvR * 1.65)
                let crush = gravelCrunchLP.process(noiseSample, cutoffHz: 260, sampleRate: sr) * 0.22 * max(dirtL, dirtR)
                surfL += (pebbleL * 0.78 + crush) * profile.gravelSprayGain
                surfR += (pebbleR * 0.78 + crush) * profile.gravelSprayGain
            }

            // 9. Suspension Thuds & Collisions
            if suspensionThudEnv > 0.004 || impactEnv > 0.004 {
                impactOscPhase += 52.0 * dt
                if impactOscPhase >= 1.0 { impactOscPhase -= 1.0 }
                let lowBump = thudLP.process(sin(impactOscPhase * twoPi) * 0.90 + noiseSample * 0.40, cutoffHz: 150, sampleRate: sr)
                sfxSignal += lowBump * suspensionThudEnv * 0.80
                sfxSignal += (lowBump * 0.92 + noiseSample * 0.30) * impactEnv * 0.90
            } else {
                impactOscPhase = 0
            }

            // 10. Speed Aerodynamic Wind Rush
            let targetWind = pow(saturate(speed / 65.0), 1.75) * (telemetry.isGrounded ? 0.14 : 0.24)
            let wind = windSmooth.dampToward(targetWind, halfLifeSeconds: 0.09, dt: dt)
            let windNoise = windBandLP.process(noiseSample) * wind

            // 11. Bus Mix, Spatial Pan, Air Absorption & Limiter
            let monoEngine = (exhaustFiltered + intakeSignal + valveWarm + turboSignal + drivetrainSignal) * vehicleGain
            let monoSfx = sfxSignal * sfxGain
            let stereoWind = windNoise * ambienceGain

            let rawL = monoEngine + surfL * surfaceGain + monoSfx + stereoWind
            let rawR = monoEngine + surfR * surfaceGain + monoSfx - stereoWind * 0.25

            let cut = spatial.airLowPassHz
            let filtL = airAbsorptionL.process(rawL * spatialPanL, cutoffHz: cut, sampleRate: sr)
            let filtR = airAbsorptionR.process(rawR * spatialPanR, cutoffHz: cut, sampleRate: sr)

            left[i] = tanhFast(dcBlockL.process(filtL)) * 0.88
            right[i] = tanhFast(dcBlockR.process(filtR)) * 0.88
        }
    }

    // MARK: - Sub-DSP Helpers

    @inline(__always)
    private func synthesizeCombustion(
        cyclePhase: Float,
        rpmNorm: Float,
        load: Float,
        spark: Float
    ) -> (exhaust: Float, intake: Float, mechanical: Float) {
        let tau = cyclePhase * 2.0 * Float.pi
        let n = Float(profile.layout.cylinderCount)
        let fireTheta = tau * (n * 0.5)

        // Smooth balanced exhaust pressure harmonics (zero-DC, warm fundamental/chest focus)
        let subFundamental = cos(fireTheta)
        let secondHarmonic = cos(fireTheta * 2.0 + 0.25)
        let thirdHarmonic = cos(fireTheta * 3.0 + 0.52)
        let fourthHarmonic = cos(fireTheta * 4.0 + 0.85)
        let fifthHarmonic = cos(fireTheta * 5.0 + 1.15)

        // Crank 1.0x and 1.5x header orders keep idle warm (60-150 Hz) without infrasound mud
        let firstCrank = cos(tau * 2.0 + 0.20)
        let sesquiCrank = cos(tau * 3.0 + 0.45)

        let loadFactor = 0.42 + 0.58 * load
        let bite = saturate(load * 0.65 + rpmNorm * 0.35)
        let idleHarmonicBoost = 1.0 - smoothstep(0.0, 0.28, rpmNorm)
        let h2Weight = 0.52 + 0.24 * idleHarmonicBoost + 0.18 * bite
        let h3Weight = 0.36 + 0.24 * idleHarmonicBoost + 0.24 * bite
        let h4Weight = 0.18 + 0.18 * bite
        let h5Weight = 0.08 + 0.10 * bite

        let rawExhaust: Float
        switch profile.layout {
        case .inline4Turbo, .inline4Street:
            // Muscular 2.0L 4-cylinder punch: strong 1x/2x/3x body + gentle header pulse asymmetry
            let body = subFundamental * (0.48 + 0.18 * profile.subBassWeight)
                + secondHarmonic * (h2Weight * (0.72 + 0.28 * profile.midHarmonicWeight))
                + thirdHarmonic * (h3Weight * profile.midHarmonicWeight)
                + fourthHarmonic * (h4Weight * profile.midHarmonicWeight)
                + fifthHarmonic * (h5Weight * profile.midHarmonicWeight * 0.65)
            let header = sesquiCrank * (0.18 * profile.halfOrderWeight) + firstCrank * (0.10 * profile.firingRoughness)
            rawExhaust = body * loadFactor + header * (0.65 + 0.35 * loadFactor)

        case .flat6NA:
            // Rich, velvety flat-6 singing effortlessly with clean 2nd & 3rd harmonics
            let body = subFundamental * (0.44 + 0.12 * profile.subBassWeight)
                + secondHarmonic * (h2Weight * 1.05 * profile.midHarmonicWeight)
                + thirdHarmonic * (h3Weight * 0.95 * profile.midHarmonicWeight)
                + fourthHarmonic * (h4Weight * 0.75 * profile.midHarmonicWeight)
            let boxer = sesquiCrank * (0.10 * profile.halfOrderWeight)
            rawExhaust = (body + boxer) * loadFactor

        case .v8CrossPlane:
            // Deep cross-plane V8 lope: strong uneven crank pulse + thick low-mid growl
            let body = subFundamental * (0.46 + 0.24 * profile.subBassWeight)
                + secondHarmonic * (h2Weight * 0.95)
                + thirdHarmonic * (h3Weight * 0.80 * profile.midHarmonicWeight)
                + fourthHarmonic * (h4Weight * 0.55)
            let v8Header = firstCrank * (0.20 * profile.halfOrderWeight)
                + sesquiCrank * (0.24 * profile.firingRoughness)
                + cos(tau * 5.0 + 0.3) * (0.12 * profile.firingRoughness)
            rawExhaust = body * loadFactor + v8Header * (0.65 + 0.35 * loadFactor)
        }

        // Smooth intake throat follows fundamental + octave cleanly
        let intake = (subFundamental * 0.55 + cos(fireTheta * 2.0 + 0.2) * 0.35 + firstCrank * 0.12)
            * (0.42 + 0.58 * load) * (0.45 + 0.55 * spark)
        let mechanical = cos(fireTheta * 3.0) * 0.5

        return (exhaust: rawExhaust * (0.40 + 0.60 * spark), intake: intake, mechanical: mechanical)
    }

    @inline(__always)
    private func computeGearMeshHz(speed: Float, gear: Int, ratio: Float, doppler: Float) -> Float {
        let gearFactor: Float
        if gear < 0 {
            gearFactor = 1.45
        } else {
            gearFactor = max(0.75, 1.32 - Float(gear - 1) * 0.09)
        }
        let ratioTerm = clamp(ratio, 0.7, 5.0)
        return clamp((140.0 + speed * 16.5 * gearFactor * (ratioTerm * 0.22)) * doppler, 150.0, 1_950.0)
    }

    private struct WheelSurfaceSummary {
        var dominant: AudioSurfaceKind = .road
        var roadSkid: Float = 0
        var dirtSprayLeft: Float = 0
        var dirtSprayRight: Float = 0
        var rumbleIntensity: Float = 0
        var meanSlipRatio: Float = 0
    }

    private func analyzeWheels(_ t: VehicleAudioTelemetry) -> WheelSurfaceSummary {
        var summary = WheelSurfaceSummary()
        var roadSkidAccum: Float = 0
        var roadGrounded: Float = 0
        var rumbleAccum: Float = 0
        var slipRatioAccum: Float = 0
        var groundedCount: Float = 0
        var dirtCount: Float = 0

        func accumulate(_ wheel: WheelAudioSample, isLeft: Bool, isRear: Bool) {
            guard wheel.isGrounded else { return }
            groundedCount += 1
            let speedNorm = saturate(t.speed / 30.0)
            let handbrakeLock: Float = (isRear && t.handbrake && t.speed > 2.5)
                ? saturate(t.speed / 12.0) * 0.92
                : 0
            let slipMag = saturate(max(wheel.skidIntensity, abs(wheel.slipAngle) * 2.2, handbrakeLock))
            let spinSlip = saturate(abs(wheel.slipRatio) * 2.8)
            let combinedSkid = max(slipMag, spinSlip * 0.75)

            slipRatioAccum += abs(wheel.slipRatio) + abs(wheel.slipAngle)

            switch wheel.surface {
            case .dirt:
                dirtCount += 1
                rumbleAccum += 0.95
                let spray = speedNorm * (0.16 + combinedSkid * 1.40 + spinSlip * 0.80)
                if isLeft { summary.dirtSprayLeft += spray * 0.60 }
                else { summary.dirtSprayRight += spray * 0.60 }

            case .rock:
                dirtCount += 0.5
                rumbleAccum += 1.05
                roadSkidAccum += combinedSkid * 0.45
                roadGrounded += 1
                let spray = speedNorm * (0.12 + combinedSkid * 1.10)
                if isLeft { summary.dirtSprayLeft += spray * 0.45 }
                else { summary.dirtSprayRight += spray * 0.45 }

            case .grass, .sand:
                dirtCount += 0.5
                rumbleAccum += 0.75
                let spray = speedNorm * (0.10 + combinedSkid * 0.75)
                if isLeft { summary.dirtSprayLeft += spray * 0.35 }
                else { summary.dirtSprayRight += spray * 0.35 }

            case .road:
                rumbleAccum += 0.28
                roadSkidAccum += combinedSkid
                roadGrounded += 1

            case .water:
                rumbleAccum += 0.60
                let spray = speedNorm * 1.05
                if isLeft { summary.dirtSprayLeft += spray * 0.52 }
                else { summary.dirtSprayRight += spray * 0.52 }
            }
        }

        accumulate(t.wheelFL, isLeft: true, isRear: false)
        accumulate(t.wheelFR, isLeft: false, isRear: false)
        accumulate(t.wheelRL, isLeft: true, isRear: true)
        accumulate(t.wheelRR, isLeft: false, isRear: true)

        if groundedCount > 0 {
            summary.rumbleIntensity = rumbleAccum / groundedCount
            summary.meanSlipRatio = slipRatioAccum / groundedCount
        }
        if roadGrounded > 0 {
            summary.roadSkid = saturate(roadSkidAccum / roadGrounded)
        }
        summary.dirtSprayLeft = saturate(summary.dirtSprayLeft)
        summary.dirtSprayRight = saturate(summary.dirtSprayRight)
        if dirtCount >= 2 {
            summary.dominant = .dirt
        } else if t.wheelFL.surface == .rock || t.wheelFR.surface == .rock {
            summary.dominant = .rock
        } else {
            summary.dominant = t.wheelFL.surface
        }
        return summary
    }
}
