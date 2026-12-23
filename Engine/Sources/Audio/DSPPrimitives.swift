import Foundation
import simd

/// Deterministic real-time-safe PRNG (Xorshift32). Zero allocations, zero OS locks,
/// safe on the CoreAudio render thread and compliant with strict engine determinism rules.
public struct AudioPRNG: Sendable, Equatable {
    private var state: UInt32

    public init(seed: UInt32 = 0x5EED_CAFE) {
        self.state = seed == 0 ? 0x6D2B_79F5 : seed
    }

    @inline(__always)
    public mutating func nextUInt32() -> UInt32 {
        var x = state
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        state = x
        return x
    }

    /// Returns a uniform float in `[0, 1]`.
    @inline(__always)
    public mutating func nextUnit() -> Float {
        Float(nextUInt32() >> 8) * (1.0 / 16_777_215.0)
    }

    /// Returns a uniform float in `[-1, 1]`.
    @inline(__always)
    public mutating func nextBipolar() -> Float {
        nextUnit() * 2.0 - 1.0
    }

    /// Soft-shaped pink-ish impulse approximation centered at 0.
    @inline(__always)
    public mutating func nextGaussianish() -> Float {
        (nextBipolar() + nextBipolar() + nextBipolar()) * (1.0 / 3.0)
    }
}

/// Fast single-pole smoothing filter / low-pass resonator.
public struct OnePoleLP: Sendable, Equatable {
    public var value: Float = 0

    public init(initial: Float = 0) {
        self.value = initial
    }

    @inline(__always)
    public mutating func process(_ input: Float, cutoffHz: Float, sampleRate: Float) -> Float {
        let clampedCutoff = max(1.0, min(cutoffHz, sampleRate * 0.45))
        let alpha = 1.0 - exp(-2.0 * Float.pi * clampedCutoff / max(sampleRate, 1_000))
        value += (input - value) * alpha
        return value
    }

    @inline(__always)
    public mutating func dampToward(_ target: Float, halfLifeSeconds: Float, dt: Float) -> Float {
        guard halfLifeSeconds > 1e-6 else {
            value = target
            return value
        }
        let factor = 1.0 - pow(0.5, dt / halfLifeSeconds)
        value += (target - value) * factor
        return value
    }
}

/// Simple DC blocker removing any asymmetric waveshaper offset so speaker cones stay centered.
public struct DCBlocker: Sendable, Equatable {
    private var prevX: Float = 0
    private var prevY: Float = 0

    public init() {}

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        let y = x - prevX + 0.996 * prevY
        prevX = x
        prevY = y
        return y
    }
}

/// Direct Form II Transposed resonant biquad filter with clamped coefficient computation.
public struct BiquadFilter: Sendable, Equatable {
    public enum Mode: Sendable, Equatable {
        case lowPass
        case bandPass
        case highPass
        case peaking(gainDB: Float)
    }

    private var b0: Float = 1
    private var b1: Float = 0
    private var b2: Float = 0
    private var a1: Float = 0
    private var a2: Float = 0
    private var z1: Float = 0
    private var z2: Float = 0
    private var lastFreq: Float = -1
    private var lastQ: Float = -1

    public init() {}

    public mutating func reset() {
        z1 = 0
        z2 = 0
    }

    @inline(__always)
    public mutating func set(mode: Mode, frequencyHz: Float, q: Float, sampleRate: Float) {
        let sr = max(sampleRate, 8_000)
        let f = max(18.0, min(frequencyHz, sr * 0.45))
        let qSafe = max(0.25, min(q, 24.0))

        // Skip trig recompute when parameters haven't shifted noticeably.
        if abs(f - lastFreq) < 0.4 && abs(qSafe - lastQ) < 0.02 { return }
        lastFreq = f
        lastQ = qSafe

        let w0 = 2.0 * Float.pi * f / sr
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2.0 * qSafe)

        var rb0: Float = 1
        var rb1: Float = 0
        var rb2: Float = 0
        var ra0: Float = 1
        var ra1: Float = 0
        var ra2: Float = 0

        switch mode {
        case .lowPass:
            let oneMinusCos = 1.0 - cosW
            rb0 = oneMinusCos * 0.5
            rb1 = oneMinusCos
            rb2 = oneMinusCos * 0.5
            ra0 = 1.0 + alpha
            ra1 = -2.0 * cosW
            ra2 = 1.0 - alpha

        case .bandPass:
            rb0 = alpha
            rb1 = 0
            rb2 = -alpha
            ra0 = 1.0 + alpha
            ra1 = -2.0 * cosW
            ra2 = 1.0 - alpha

        case .highPass:
            let onePlusCos = 1.0 + cosW
            rb0 = onePlusCos * 0.5
            rb1 = -onePlusCos
            rb2 = onePlusCos * 0.5
            ra0 = 1.0 + alpha
            ra1 = -2.0 * cosW
            ra2 = 1.0 - alpha

        case .peaking(let gainDB):
            let a = pow(10.0, clamp(gainDB, -24, 24) / 40.0)
            let alphaA = alpha * a
            let alphaDivA = alpha / max(a, 0.05)
            rb0 = 1.0 + alphaA
            rb1 = -2.0 * cosW
            rb2 = 1.0 - alphaA
            ra0 = 1.0 + alphaDivA
            ra1 = -2.0 * cosW
            ra2 = 1.0 - alphaDivA
        }

        let invA0 = 1.0 / max(abs(ra0), 1e-6)
        b0 = rb0 * invA0
        b1 = rb1 * invA0
        b2 = rb2 * invA0
        a1 = ra1 * invA0
        a2 = ra2 * invA0
    }

    @inline(__always)
    public mutating func process(_ x: Float) -> Float {
        let out = b0 * x + z1
        z1 = b1 * x - a1 * out + z2
        z2 = b2 * x - a2 * out
        // Denormal flush guard for sustained silent passages.
        if abs(z1) < 1e-18 { z1 = 0 }
        if abs(z2) < 1e-18 { z2 = 0 }
        return out
    }
}

/// Zero-heap-allocation 256-sample circular delay buffer using inline SIMD storage.
/// Ideal for acoustic exhaust tailpipe waveguides & metallic resonators in the CoreAudio callback.
public struct FixedDelayLine256: Sendable, Equatable {
    private var b0: SIMD16<Float> = .zero
    private var b1: SIMD16<Float> = .zero
    private var b2: SIMD16<Float> = .zero
    private var b3: SIMD16<Float> = .zero
    private var b4: SIMD16<Float> = .zero
    private var b5: SIMD16<Float> = .zero
    private var b6: SIMD16<Float> = .zero
    private var b7: SIMD16<Float> = .zero
    private var b8: SIMD16<Float> = .zero
    private var b9: SIMD16<Float> = .zero
    private var b10: SIMD16<Float> = .zero
    private var b11: SIMD16<Float> = .zero
    private var b12: SIMD16<Float> = .zero
    private var b13: SIMD16<Float> = .zero
    private var b14: SIMD16<Float> = .zero
    private var b15: SIMD16<Float> = .zero
    private var writeIndex: Int = 0

    public init() {}

    @inline(__always)
    private func readSlot(_ index: Int) -> Float {
        let wrapped = index & 255
        let lane = wrapped & 15
        switch wrapped >> 4 {
        case 0: return b0[lane]
        case 1: return b1[lane]
        case 2: return b2[lane]
        case 3: return b3[lane]
        case 4: return b4[lane]
        case 5: return b5[lane]
        case 6: return b6[lane]
        case 7: return b7[lane]
        case 8: return b8[lane]
        case 9: return b9[lane]
        case 10: return b10[lane]
        case 11: return b11[lane]
        case 12: return b12[lane]
        case 13: return b13[lane]
        case 14: return b14[lane]
        default: return b15[lane]
        }
    }

    @inline(__always)
    private mutating func writeSlot(_ index: Int, _ value: Float) {
        let wrapped = index & 255
        let lane = wrapped & 15
        switch wrapped >> 4 {
        case 0: b0[lane] = value
        case 1: b1[lane] = value
        case 2: b2[lane] = value
        case 3: b3[lane] = value
        case 4: b4[lane] = value
        case 5: b5[lane] = value
        case 6: b6[lane] = value
        case 7: b7[lane] = value
        case 8: b8[lane] = value
        case 9: b9[lane] = value
        case 10: b10[lane] = value
        case 11: b11[lane] = value
        case 12: b12[lane] = value
        case 13: b13[lane] = value
        case 14: b14[lane] = value
        default: b15[lane] = value
        }
    }

    @inline(__always)
    public mutating func writeAndTap(input: Float, delaySamples: Float, feedback: Float) -> Float {
        let clampedDelay = clamp(delaySamples, 1.0, 250.0)
        let whole = Int(clampedDelay)
        let frac = clampedDelay - Float(whole)
        let idxA = writeIndex - whole
        let idxB = idxA - 1
        let sA = readSlot(idxA)
        let sB = readSlot(idxB)
        let delayed = sA + (sB - sA) * frac

        let fb = clamp(feedback, -0.92, 0.92)
        writeSlot(writeIndex, tanhFast(input + delayed * fb))
        writeIndex = (writeIndex + 1) & 255
        return delayed
    }
}

/// Soft saturation curve preventing harsh digital clipping while adding warm harmonic odd/even overtones.
@inline(__always)
public func tanhFast(_ x: Float) -> Float {
    let clamped = clamp(x, -4.5, 4.5)
    let x2 = clamped * clamped
    return clamped * (27.0 + x2) / (27.0 + 9.0 * x2)
}
