@preconcurrency import AVFoundation
import Foundation
import os

/// Thread-safe handle driving a single live vehicle's `VehicleSoundSynthesizer` inside `AudioEngine`.
public final class VehicleAudioVoice: Sendable {
    public let id: UUID

    fileprivate struct ControlMailbox: Sendable {
        var telemetry = VehicleAudioTelemetry()
        var profile: VehicleAudioProfile
        var spatial = AudioSpatialParameters()
        var mix = AudioMixSettings()
        var hasPendingTelemetry = false
    }

    private let mailboxLock: OSAllocatedUnfairLock<ControlMailbox>
    private let synthLock: OSAllocatedUnfairLock<VehicleSoundSynthesizer>

    fileprivate init(id: UUID = UUID(), profile: VehicleAudioProfile, seed: UInt32) {
        self.id = id
        self.mailboxLock = OSAllocatedUnfairLock(initialState: ControlMailbox(profile: profile))
        self.synthLock = OSAllocatedUnfairLock(initialState: VehicleSoundSynthesizer(profile: profile, seed: seed))
    }

    /// Publishes fresh telemetry and spatial parameters for the real-time render thread.
    public func update(
        telemetry: VehicleAudioTelemetry,
        profile: VehicleAudioProfile? = nil,
        spatial: AudioSpatialParameters = AudioSpatialParameters(),
        mix: AudioMixSettings = AudioMixSettings()
    ) {
        mailboxLock.withLock { box in
            box.telemetry = telemetry
            if let profile { box.profile = profile }
            box.spatial = spatial
            box.mix = mix
            box.hasPendingTelemetry = true
        }
    }

    /// Silence this voice smoothly when paused or despawned.
    public func silence(mix: AudioMixSettings) {
        let mutedMix: AudioMixSettings = {
            var copy = mix
            copy.isMuted = true
            return copy
        }()
        mailboxLock.withLock { box in
            box.mix = mutedMix
            box.hasPendingTelemetry = true
        }
    }

    fileprivate func makeSourceNode(sampleRate: Double) -> AVAudioSourceNode {
        AudioRenderFactory.makeVehicleNode(sampleRate: sampleRate, mailbox: mailboxLock, synth: synthLock)
    }
}

/// Nonisolated factories for real-time CoreAudio `AVAudioSourceNode` render blocks.
/// Constructing these blocks outside `@MainActor` prevents Swift 6 from inserting main-actor
/// executor assertions onto CoreAudio's real-time IO thread.
private enum AudioRenderFactory {
    nonisolated static func makeVehicleNode(
        sampleRate: Double,
        mailbox: OSAllocatedUnfairLock<VehicleAudioVoice.ControlMailbox>,
        synth: OSAllocatedUnfairLock<VehicleSoundSynthesizer>
    ) -> AVAudioSourceNode {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let block: @Sendable (
            UnsafeMutablePointer<ObjCBool>,
            UnsafePointer<AudioTimeStamp>,
            AVAudioFrameCount,
            UnsafeMutablePointer<AudioBufferList>
        ) -> OSStatus = { isSilence, _, frameCount, audioBufferList in
            let frames = Int(frameCount)
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                isSilence.pointee = ObjCBool(true)
                return noErr
            }

            let addrL = UInt(bitPattern: ptrL)
            let addrR = UInt(bitPattern: ptrR)

            // Never block the real-time audio thread; if telemetry lock is busy, keep current DSP targets.
            let pending: VehicleAudioVoice.ControlMailbox? = mailbox.withLockIfAvailable { box in
                guard box.hasPendingTelemetry else { return nil }
                box.hasPendingTelemetry = false
                return box
            } ?? nil

            synth.withLock { dsp in
                if let pending {
                    dsp.update(
                        telemetry: pending.telemetry,
                        profile: pending.profile,
                        spatial: pending.spatial,
                        mix: pending.mix
                    )
                }
                if let outL = UnsafeMutablePointer<Float>(bitPattern: addrL),
                   let outR = UnsafeMutablePointer<Float>(bitPattern: addrR) {
                    dsp.render(frameCount: frames, sampleRate: sampleRate, left: outL, right: outR)
                }
            }

            isSilence.pointee = ObjCBool(false)
            return noErr
        }
        return AVAudioSourceNode(format: format, renderBlock: block)
    }

    nonisolated static func makeWindNode(
        sampleRate: Double,
        mailbox: OSAllocatedUnfairLock<AudioEngine.WindMailbox>,
        dsp: OSAllocatedUnfairLock<AmbientWindSynthesizer>
    ) -> AVAudioSourceNode {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let block: @Sendable (
            UnsafeMutablePointer<ObjCBool>,
            UnsafePointer<AudioTimeStamp>,
            AVAudioFrameCount,
            UnsafeMutablePointer<AudioBufferList>
        ) -> OSStatus = { isSilence, _, frameCount, audioBufferList in
            let frames = Int(frameCount)
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let ptrL = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let ptrR = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                isSilence.pointee = ObjCBool(true)
                return noErr
            }
            let addrL = UInt(bitPattern: ptrL)
            let addrR = UInt(bitPattern: ptrR)
            let state = mailbox.withLockIfAvailable { $0 } ?? AudioEngine.WindMailbox()
            let target = state.level * state.gain
            dsp.withLock { synth in
                if let outL = UnsafeMutablePointer<Float>(bitPattern: addrL),
                   let outR = UnsafeMutablePointer<Float>(bitPattern: addrR) {
                    synth.render(frameCount: frames, sampleRate: sampleRate, targetLevel: target, left: outL, right: outR)
                }
            }
            isSilence.pointee = ObjCBool(target <= 1e-4)
            return noErr
        }
        return AVAudioSourceNode(format: format, renderBlock: block)
    }
}

/// Procedural outdoor wind & canyon ambience synthesizer running gently beneath the mix.
public struct AmbientWindSynthesizer: Sendable {
    private var prng = AudioPRNG(seed: 0x0A1B_CDEF)
    private var lfoPhase: Float = 0
    private var lpLeft = BiquadFilter()
    private var lpRight = BiquadFilter()
    private var gainSmooth = OnePoleLP(initial: 0)
    private var coeffCountdown = 0

    public init() {}

    public mutating func render(
        frameCount: Int,
        sampleRate: Double,
        targetLevel: Float,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>
    ) {
        let sr = Float(max(sampleRate, 8_000))
        let dt = 1.0 / sr
        let twoPi: Float = 2.0 * .pi

        for i in 0..<frameCount {
            let level = gainSmooth.dampToward(clamp(targetLevel, 0, 1), halfLifeSeconds: 0.25, dt: dt)
            if level <= 1e-4 {
                left[i] = 0
                right[i] = 0
                continue
            }

            lfoPhase += 0.14 * dt
            if lfoPhase >= 1.0 { lfoPhase -= 1.0 }
            let gust = 0.65 + 0.35 * sin(lfoPhase * twoPi)

            if coeffCountdown <= 0 {
                coeffCountdown = 64
                lpLeft.set(mode: .bandPass, frequencyHz: 165 + 110 * gust, q: 0.90, sampleRate: sr)
                lpRight.set(mode: .bandPass, frequencyHz: 185 + 105 * (1.0 - gust), q: 0.90, sampleRate: sr)
            }
            coeffCountdown -= 1

            let nL = prng.nextGaussianish()
            let nR = prng.nextGaussianish()
            left[i] = lpLeft.process(nL) * level * gust * 0.09
            right[i] = lpRight.process(nR) * level * gust * 0.09
        }
    }
}

/// Engine-wide real-time audio mixer and synthesizer host built on Apple's `AVAudioEngine`.
///
/// Features:
/// - Procedural vehicle voices (`VehicleAudioVoice`) mixed with outdoor canyon reverb
/// - Mountain wind ambience synthesizer
/// - Audio clip loading (`.wav`, `.m4a`, `.mp3`, `.caf`) & spatial one-shot / loop playback
/// - Automatic safe fallback when running in headless CI/unit-test environments without output hardware
@MainActor
public final class AudioEngine {
    public var mixSettings = AudioMixSettings() {
        didSet { applyMixSettings() }
    }

    public var listener = AudioListenerState()
    public var windIntensity: Float = 0.35 {
        didSet {
            let v = windIntensity
            windMailbox.withLock { $0.level = v }
        }
    }

    public private(set) var isRunning = false
    public private(set) var sampleRate: Double = 48_000

    private var engine: AVAudioEngine?
    private var sceneMixer: AVAudioMixerNode?
    private var reverbUnit: AVAudioUnitReverb?
    private var windNode: AVAudioSourceNode?
    private var vehicleNodes: [UUID: (voice: VehicleAudioVoice, node: AVAudioSourceNode)] = [:]
    private var clipPlayers: [AVAudioPlayerNode] = []

    fileprivate struct WindMailbox: Sendable {
        var level: Float = 0.35
        var gain: Float = 0.45
    }
    private let windMailbox = OSAllocatedUnfairLock(initialState: WindMailbox())
    private let windDSP = OSAllocatedUnfairLock(initialState: AmbientWindSynthesizer())
    private var isHeadless: Bool

    /// Creates the audio engine.
    /// - Parameter headless: Set `true` in unit tests / automated snapshot runs to skip CoreAudio hardware startup.
    public init(headless: Bool = false) {
        self.isHeadless = headless || ProcessInfo.processInfo.arguments.contains("--snapshot")
    }

    /// Starts CoreAudio output graph if available and not in headless mode.
    public func start() {
        guard !isRunning else { return }
        guard !isHeadless else { return }

        let avEngine = AVAudioEngine()
        let outputFormat = avEngine.outputNode.outputFormat(forBus: 0)
        let hardwareRate = outputFormat.sampleRate >= 8_000 && outputFormat.channelCount > 0
            ? outputFormat.sampleRate
            : 48_000
        self.sampleRate = hardwareRate

        let mixer = AVAudioMixerNode()
        let reverb = AVAudioUnitReverb()
        reverb.loadFactoryPreset(.largeChamber)
        reverb.wetDryMix = clamp(mixSettings.environmentReverbMix * 100.0, 0, 45)

        avEngine.attach(mixer)
        avEngine.attach(reverb)

        let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: hardwareRate, channels: 2)!
        avEngine.connect(mixer, to: reverb, format: stereoFormat)
        avEngine.connect(reverb, to: avEngine.mainMixerNode, format: stereoFormat)

        // Attach subtle outdoor wind bed using a nonisolated @Sendable render block
        let wNode = AudioRenderFactory.makeWindNode(sampleRate: hardwareRate, mailbox: windMailbox, dsp: windDSP)
        avEngine.attach(wNode)
        avEngine.connect(wNode, to: mixer, format: stereoFormat)

        // Attach any pre-registered vehicle voices or clip players at the active hardware sample rate
        for (id, pair) in vehicleNodes {
            let syncedNode = pair.voice.makeSourceNode(sampleRate: hardwareRate)
            avEngine.attach(syncedNode)
            avEngine.connect(syncedNode, to: mixer, format: stereoFormat)
            vehicleNodes[id] = (pair.voice, syncedNode)
        }

        self.engine = avEngine
        self.sceneMixer = mixer
        self.reverbUnit = reverb
        self.windNode = wNode
        applyMixSettings()

        do {
            avEngine.prepare()
            try avEngine.start()
            isRunning = true
        } catch {
            DiagnosticHub.shared.warning("Audio", "Audio hardware unavailable, continuing silently: \(error.localizedDescription)")
            stop()
        }
    }

    /// Stops audio hardware cleanly and silences all voices.
    public func stop() {
        for (_, pair) in vehicleNodes {
            pair.voice.silence(mix: mixSettings)
            engine?.detach(pair.node)
        }
        vehicleNodes.removeAll()
        for player in clipPlayers {
            player.stop()
            engine?.detach(player)
        }
        clipPlayers.removeAll()
        if let windNode {
            engine?.detach(windNode)
        }
        windNode = nil
        engine?.stop()
        engine = nil
        sceneMixer = nil
        reverbUnit = nil
        isRunning = false
    }

    /// Registers a spatial/synthesized vehicle audio voice in the mixer graph.
    @discardableResult
    public func addVehicleVoice(
        profile: VehicleAudioProfile = VehicleAudioProfile.preset(.rallyTurboInline4),
        seed: UInt32 = 0x55AA_1234
    ) -> VehicleAudioVoice {
        let voice = VehicleAudioVoice(profile: profile, seed: seed)
        let node = voice.makeSourceNode(sampleRate: sampleRate)
        if let engine, let sceneMixer,
           let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) {
            engine.attach(node)
            engine.connect(node, to: sceneMixer, format: stereoFormat)
        }
        vehicleNodes[voice.id] = (voice, node)
        return voice
    }

    /// Detaches and removes a vehicle voice when a car is despawned or driving stops.
    public func removeVehicleVoice(_ voice: VehicleAudioVoice) {
        voice.silence(mix: mixSettings)
        if let existing = vehicleNodes.removeValue(forKey: voice.id) {
            engine?.detach(existing.node)
        }
    }

    /// Updates a voice with spatial attenuation, stereo panning, and Doppler derived from `listener`.
    public func updateVehicleVoice(
        _ voice: VehicleAudioVoice,
        telemetry: VehicleAudioTelemetry,
        profile: VehicleAudioProfile,
        isHeroVehicle: Bool = false
    ) {
        var spatial = AudioSpatialParameters.compute(
            sourcePosition: telemetry.position,
            sourceVelocity: telemetry.velocity,
            listener: listener,
            referenceDistance: isHeroVehicle ? 14.0 : 11.0,
            maxDistance: isHeroVehicle ? 360.0 : 260.0
        )
        if isHeroVehicle {
            // Hero vehicle retains full rich bass & crisp shift presence at chase-cam distance
            // while still applying slight Doppler & pan when switching to fixed trackside cameras!
            let camDist = Vec3.distance(telemetry.position, listener.position)
            if camDist < 12.0 {
                spatial.distanceGain = max(spatial.distanceGain, 0.92)
                spatial.pan *= 0.35
                spatial.airLowPassHz = 20_000
            }
        }
        voice.update(telemetry: telemetry, profile: profile, spatial: spatial, mix: mixSettings)
    }

    // MARK: - Audio Clip File & One-Shot Playback

    /// Decodes an external audio file (`.wav`, `.m4a`, `.mp3`, `.caf`, `.aiff`) into a `Sendable` `AudioClip`.
    public static func loadClip(from url: URL) -> BSResult<AudioClip, BSError> {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: file.processingFormat.sampleRate,
                channels: file.processingFormat.channelCount,
                interleaved: false
            )!
            let frameCount = AVAudioFrameCount(file.length)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, frameCount)) else {
                return .failure(BSError(.ioFailure, "Could not allocate audio buffer for \(url.lastPathComponent)"))
            }
            try file.read(into: buffer)
            let count = Int(buffer.frameLength)
            let channelCount = Int(format.channelCount)
            var channels: [[Float]] = []
            channels.reserveCapacity(channelCount)
            if let floatData = buffer.floatChannelData {
                for c in 0..<channelCount {
                    let samples = Array(UnsafeBufferPointer(start: floatData[c], count: count))
                    channels.append(samples)
                }
            }
            return .success(AudioClip(
                name: url.deletingPathExtension().lastPathComponent,
                sampleRate: format.sampleRate,
                channels: channels
            ))
        } catch {
            return .failure(BSError(.ioFailure, "Failed to load audio \(url.lastPathComponent): \(error.localizedDescription)"))
        }
    }

    /// Plays an `AudioClip` once with spatial attenuation and optional looping (for music, chimes, or ambience).
    public func playClip(
        _ clip: AudioClip,
        bus: AudioBus = .sfx,
        position: Vec3? = nil,
        volume: Float = 1.0,
        loop: Bool = false
    ) {
        guard isRunning, let engine, let sceneMixer, clip.frameCount > 0 else { return }
        let channelCount = min(max(clip.channelCount, 1), 2)
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: clip.sampleRate,
            channels: AVAudioChannelCount(channelCount),
            interleaved: false
        ),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(clip.frameCount)),
        let dst = buffer.floatChannelData else { return }

        buffer.frameLength = AVAudioFrameCount(clip.frameCount)
        for ch in 0..<channelCount {
            let src = clip.channels[min(ch, clip.channels.count - 1)]
            src.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    dst[ch].update(from: base, count: clip.frameCount)
                }
            }
        }

        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: sceneMixer, format: format)

        if let position {
            let spatial = AudioSpatialParameters.compute(
                sourcePosition: position,
                sourceVelocity: .zero,
                listener: listener
            )
            player.pan = spatial.pan
            player.volume = mixSettings.effectiveGain(for: bus) * volume * spatial.distanceGain
        } else {
            player.pan = 0
            player.volume = mixSettings.effectiveGain(for: bus) * volume
        }

        // Clean up finished one-shot player nodes on the main actor before scheduling a new one.
        for index in clipPlayers.indices.reversed() where !clipPlayers[index].isPlaying {
            let dead = clipPlayers.remove(at: index)
            engine.detach(dead)
        }

        let options: AVAudioPlayerNodeBufferOptions = loop ? [.loops] : []
        player.scheduleBuffer(buffer, at: nil, options: options, completionHandler: nil)
        clipPlayers.append(player)
        if clipPlayers.count > 24 {
            let removed = clipPlayers.removeFirst()
            removed.stop()
            engine.detach(removed)
        }
        player.play()
    }

    private func applyMixSettings() {
        engine?.mainMixerNode.outputVolume = mixSettings.isMuted ? 0 : clamp(mixSettings.masterVolume, 0, 1.5)
        reverbUnit?.wetDryMix = clamp(mixSettings.environmentReverbMix * 100.0, 0, 45)
        let ambGain = mixSettings.effectiveGain(for: .ambience)
        windMailbox.withLock { $0.gain = ambGain }
    }
}
