import BeyondSky
import Foundation

/// The circuit: a seeded, deterministic closed loop.
///
/// The layout is generated from a seed, but within a fixed vocabulary — so every
/// circuit is recognisably the same *kind* of coastal road while being individually
/// different. The same seed always produces the same circuit, on every machine.
struct Circuit {
    /// The seed code that produced this circuit.
    let seed: String

    /// The control points of the centreline, in world space.
    private(set) var controlPoints: [Vec3] = []

    /// The total length of the circuit, in metres.
    private(set) var length: Float = 0

    /// The number of control points in the generated loop.
    private let controlPointCount = 16

    init(seed: String) {
        self.seed = seed
    }

    /// Generates the circuit from its seed.
    mutating func generate() {
        var random = DeterministicRandom(seed: seed)

        controlPoints.removeAll(keepingCapacity: true)
        controlPoints.reserveCapacity(controlPointCount)

        // The circuit is a ring of points at varying radius and height. The radius
        // wobble is what stops it being a circle; the height variation is what gives
        // the road its crests and descents.
        let baseRadius: Float = 620
        var angle: Float = 0

        for _ in 0..<controlPointCount {
            angle += (2 * .pi) / Float(controlPointCount)

            let radius = baseRadius * random.nextFloat(in: 0.68...1.32)
            let height = random.nextFloat(in: -8...46)

            controlPoints.append(
                Vec3(cos(angle) * radius, height, sin(angle) * radius)
            )
        }

        length = computeLength()
    }

    /// The cumulative distance along the centreline at each control point.
    private func computeLength() -> Float {
        guard controlPoints.count > 1 else { return 0 }

        var total: Float = 0
        for index in 0..<controlPoints.count {
            let next = controlPoints[(index + 1) % controlPoints.count]
            total += Vec3.distance(controlPoints[index], next)
        }
        return total
    }

    /// The point at a given distance along the centreline.
    func point(atDistance distance: Float) -> Vec3 {
        guard controlPoints.count > 1 else { return .zero }

        var remaining = distance.truncatingRemainder(dividingBy: length)
        if remaining < 0 { remaining += length }

        for index in 0..<controlPoints.count {
            let a = controlPoints[index]
            let b = controlPoints[(index + 1) % controlPoints.count]
            let segment = Vec3.distance(a, b)
            if remaining <= segment {
                let t = segment > 0 ? remaining / segment : 0
                return Vec3.lerp(a, b, t)
            }
            remaining -= segment
        }

        return controlPoints[0]
    }

    /// The direction of travel at a given distance along the centreline.
    func direction(atDistance distance: Float) -> Vec3 {
        let ahead = point(atDistance: distance + 12)
        let behind = point(atDistance: distance - 12)
        return (ahead - behind).normalized
    }

    /// The format the seed is displayed in.
    var displayCode: String {
        seed.count >= 8 ? String(seed.prefix(8)) : seed
    }
}
