/// Smooth, repeatable noise for shaping terrain.
///
/// The same position and seed always give the same value on every machine, which is
/// what lets a generated map be identical every time.

import Foundation

public enum TerrainNoise {
    /// A pseudo-random value in `0..<1` for an integer grid point.
    static func hash(_ x: Int, _ z: Int, seed: UInt32) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 374_761_393
        h = h &+ UInt32(truncatingIfNeeded: z) &* 668_265_263
        h = h &+ seed &* 2_246_822_519
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Float(h & 0x00FF_FFFF) / 16_777_216
    }

    /// Smooth noise in `0...1`: random values at grid points, blended in between.
    public static func value(x: Float, z: Float, seed: UInt32 = 0) -> Float {
        let ix = Int(x.rounded(.down))
        let iz = Int(z.rounded(.down))
        let fx = x - Float(ix)
        let fz = z - Float(iz)
        let ux = fx * fx * (3 - 2 * fx)
        let uz = fz * fz * (3 - 2 * fz)

        let a = hash(ix, iz, seed: seed)
        let b = hash(ix + 1, iz, seed: seed)
        let c = hash(ix, iz + 1, seed: seed)
        let d = hash(ix + 1, iz + 1, seed: seed)
        return lerp(lerp(a, b, ux), lerp(c, d, ux), uz)
    }

    /// Several layers of noise at growing detail, in `0...1`.
    public static func fractal(x: Float, z: Float, octaves: Int = 4, seed: UInt32 = 0) -> Float {
        var total: Float = 0
        var amplitude: Float = 0.5
        var frequency: Float = 1
        var norm: Float = 0
        for octave in 0..<max(1, octaves) {
            total += value(x: x * frequency, z: z * frequency, seed: seed &+ UInt32(octave) &* 31) * amplitude
            norm += amplitude
            amplitude *= 0.5
            frequency *= 2
        }
        return total / norm
    }
}
