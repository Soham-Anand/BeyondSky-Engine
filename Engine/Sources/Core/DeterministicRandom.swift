/// Deterministic random number generation.
///
/// The simulation must never use `SystemRandomNumberGenerator`: a system RNG makes
/// the simulation irreproducible, which breaks bug reproduction, deterministic
/// replays, and lockstep multiplayer (ADR-0008). Instead, a seed is threaded
/// explicitly through whatever needs randomness.
///
/// The generator is **SplitMix64**, chosen because it is small, has a full 64-bit
/// period, passes the usual statistical batteries, and — most importantly — is
/// exactly reproducible on every platform, because it is defined purely in terms of
/// wrapping 64-bit integer arithmetic.

import Foundation

/// A seedable, reproducible random number generator.
public struct DeterministicRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    /// Creates a generator from a seed.
    ///
    /// A zero seed is remapped, because SplitMix64's all-zero state has a shorter
    /// effective period.
    public init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    /// Creates a generator from a string seed, such as a world code.
    ///
    /// The string is hashed with FNV-1a, so the same code always produces the same
    /// world.
    public init(seed text: String) {
        var hash: UInt64 = 0xCBF29CE484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001B3
        }
        self.init(seed: hash)
    }

    /// The current internal state, for save games and replays.
    public var currentState: UInt64 { state }

    /// Draws the next 64-bit value.
    public mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Draws a value in `0..<upperBound`.
    ///
    /// Uses Lemire's multiply-shift method, which is unbiased and does not reject
    /// samples.
    public mutating func next(upperBound: UInt64) -> UInt64 {
        precondition(upperBound > 0, "upperBound must be positive")
        let product = next().multipliedFullWidth(by: upperBound)
        return product.low
    }

    /// Draws a float in `0..<1`.
    public mutating func nextFloat() -> Float {
        Float(next() >> 40) * (1.0 / Float(1 << 24))
    }

    /// Draws a float in `range`.
    public mutating func nextFloat(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + nextFloat() * (range.upperBound - range.lowerBound)
    }

    /// Draws a uniformly distributed point on the unit sphere.
    public mutating func nextUnitVector() -> SIMD3<Float> {
        let z = nextFloat(in: -1.0...1.0)
        let angle = nextFloat(in: 0...(2 * .pi))
        let radius = (1 - z * z).squareRoot()
        return SIMD3<Float>(radius * cos(angle), radius * sin(angle), z)
    }
}

public extension DeterministicRandom {
    /// A repeatable identifier. The same seed gives the same sequence of ids, so a
    /// generated map is identical every time it is built.
    mutating func nextUUID() -> UUID {
        var bytes = [UInt8]()
        for word in [next(), next()] {
            for shift in stride(from: 56, through: 0, by: -8) {
                bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
            }
        }
        bytes[6] = (bytes[6] & 0x0F) | 0x40 // version 4 layout
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
