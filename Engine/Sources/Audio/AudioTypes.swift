import Foundation

/// Output routing categories controlled by `AudioMixSettings`.
public enum AudioBus: String, Codable, Sendable, CaseIterable, Identifiable {
    case master
    case vehicle
    case surface
    case sfx
    case ambience
    case music

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .master: "Master"
        case .vehicle: "Engine & Drivetrain"
        case .surface: "Tires & Surface"
        case .sfx: "Impacts & Shifts"
        case .ambience: "Wind & Environment"
        case .music: "Music"
        }
    }
}

/// Global audio mix and acoustic environment parameters.
public struct AudioMixSettings: Codable, Sendable, Equatable {
    public var isMuted: Bool = false
    public var masterVolume: Float = 0.85
    public var vehicleVolume: Float = 0.95
    public var surfaceVolume: Float = 0.90
    public var sfxVolume: Float = 0.95
    public var ambienceVolume: Float = 0.55
    public var musicVolume: Float = 0.70
    /// Subtle outdoor valley / canyon acoustic reflection blend (`0...0.45`).
    public var environmentReverbMix: Float = 0.07

    public init() {}

    public func effectiveGain(for bus: AudioBus) -> Float {
        guard !isMuted else { return 0 }
        let m = clamp(masterVolume, 0, 1.5)
        switch bus {
        case .master: return m
        case .vehicle: return m * clamp(vehicleVolume, 0, 1.5)
        case .surface: return m * clamp(surfaceVolume, 0, 1.5)
        case .sfx: return m * clamp(sfxVolume, 0, 1.5)
        case .ambience: return m * clamp(ambienceVolume, 0, 1.5)
        case .music: return m * clamp(musicVolume, 0, 1.5)
        }
    }
}

/// Acoustic surface classification decoupled from the physics layer.
public enum AudioSurfaceKind: Int, Codable, Sendable, Equatable, CaseIterable {
    case road = 0
    case dirt = 1
    case rock = 2
    case grass = 3
    case sand = 4
    case water = 5
}

/// Listener position, orientation, and velocity used for stereo panning,
/// distance roll-off, air absorption, and Doppler pitch shifting.
public struct AudioListenerState: Sendable, Equatable {
    public var position: Vec3
    public var forward: Vec3
    public var up: Vec3
    public var velocity: Vec3

    public init(
        position: Vec3 = .zero,
        forward: Vec3 = .forward,
        up: Vec3 = .up,
        velocity: Vec3 = .zero
    ) {
        self.position = position
        self.forward = forward.lengthSquared > 1e-6 ? forward.normalized : .forward
        self.up = up.lengthSquared > 1e-6 ? up.normalized : .up
        self.velocity = velocity
    }

    public var right: Vec3 {
        let r = Vec3.cross(forward, up)
        return r.lengthSquared > 1e-6 ? r.normalized : .right
    }
}

/// Spatialized acoustic parameters computed between a world source and `AudioListenerState`.
public struct AudioSpatialParameters: Sendable, Equatable {
    /// Distance + directional attenuation (`0...1`).
    public var distanceGain: Float
    /// Stereo pan (`-1` = hard left, `0` = center, `+1` = hard right).
    public var pan: Float
    /// Relativistic Doppler multiplier (`~0.55...1.65`).
    public var dopplerPitch: Float
    /// Suggested air-absorption low-pass cutoff frequency in Hz.
    public var airLowPassHz: Float

    public init(
        distanceGain: Float = 1,
        pan: Float = 0,
        dopplerPitch: Float = 1,
        airLowPassHz: Float = 20_000
    ) {
        self.distanceGain = distanceGain
        self.pan = pan
        self.dopplerPitch = dopplerPitch
        self.airLowPassHz = airLowPassHz
    }

    /// Computes distance roll-off, stereo pan, air low-pass absorption, and Doppler shift.
    ///
    /// Speed of sound is ~`343 m/s`. For close chase cameras (within `8 m`), panning stays
    /// centered around the hero car while preserving sub-mix depth and natural high-frequency air roll-off.
    public static func compute(
        sourcePosition: Vec3,
        sourceVelocity: Vec3,
        listener: AudioListenerState,
        referenceDistance: Float = 10.0,
        maxDistance: Float = 280.0,
        rolloff: Float = 1.05
    ) -> AudioSpatialParameters {
        let offset = sourcePosition - listener.position
        let distance = offset.length
        guard distance > 1e-3 else {
            return AudioSpatialParameters(distanceGain: 1, pan: 0, dopplerPitch: 1, airLowPassHz: 20_000)
        }

        let dir = offset / distance
        let effectiveRef = max(referenceDistance, 1.0)
        let clampedDist = min(distance, maxDistance)
        let rawAtten = effectiveRef / (effectiveRef + max(0, clampedDist - effectiveRef) * rolloff)
        let fadeTail = 1.0 - smoothstep(maxDistance * 0.72, maxDistance, distance)
        let distanceGain = clamp(rawAtten * fadeTail, 0, 1)

        // Stereo azimuth pan; chase cam is directly behind hero car so near distances stay subtle.
        let rightDot = clamp(Vec3.dot(dir, listener.right), -1, 1)
        let panWeight = smoothstep(2.0, 10.0, distance)
        let pan = clamp(rightDot * 0.85 * panWeight, -1, 1)

        // Radial velocity along line from listener to source (+ means receding -> lower pitch).
        let relativeVelocity = sourceVelocity - listener.velocity
        let radialSpeed = Vec3.dot(relativeVelocity, dir)
        let speedOfSound: Float = 343.0
        let doppler = clamp(speedOfSound / max(110.0, speedOfSound + radialSpeed), 0.58, 1.65)

        // Subtle air absorption rolls off extreme highs beyond ~30m.
        let airT = saturate((distance - 25.0) / 220.0)
        let airLowPassHz = lerp(20_000, 2_200, airT * airT)

        return AudioSpatialParameters(
            distanceGain: distanceGain,
            pan: pan,
            dopplerPitch: doppler,
            airLowPassHz: airLowPassHz
        )
    }
}

/// Decoded or procedurally constructed PCM clip usable by `AudioEngine`.
public struct AudioClip: Sendable, Equatable {
    public let name: String
    public let sampleRate: Double
    public let channelCount: Int
    /// Non-interleaved planar samples (`channels[0]` = left/mono, `channels[1]` = right if stereo).
    public let channels: [[Float]]

    public var frameCount: Int { channels.first?.count ?? 0 }
    public var durationSeconds: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(frameCount) / sampleRate
    }

    public init(name: String, sampleRate: Double, channels: [[Float]]) {
        self.name = name
        self.sampleRate = max(sampleRate, 8_000)
        self.channels = channels
        self.channelCount = channels.count
    }
}
