/// The line an AI driver follows round a road, and how fast it can take each part.
///
/// The builder starts on the centre line and repeatedly straightens it, which pulls the
/// line towards the inside of corners, while keeping it inside the road edges. Each
/// point then gets a target speed from how tightly the line curves there: the grip a
/// tyre has caps the speed at `sqrt(grip * g * radius)`. Finally speeds are lowered
/// ahead of corners so a car has room to brake.

import Foundation

public struct RacingLinePoint: Sendable, Equatable {
    public var position: Vec3
    /// Distance along the road.
    public var distance: Float
    /// Sideways shift from the centre line, positive to the right.
    public var offset: Float
    /// The tightest the line bends here: 1 / radius.
    public var curvature: Float
    /// Fastest sensible speed here, in metres per second.
    public var targetSpeed: Float
}

public enum RacingLineBuilder {
    /// Margin kept from each edge of the road, in metres.
    public static let edgeMargin: Float = 1.2

    public static func build(
        road geometry: RoadGeometry, line: RacingLine, grip: Float = 1.0, maximumSpeed: Float = 65,
        braking: Float = 7, smoothingPasses: Int = 60
    ) -> [RacingLinePoint] {
        guard geometry.isUsable else { return [] }
        let spacing = max(line.spacing, 1)
        let count = geometry.closed
            ? max(4, Int((geometry.length / spacing).rounded()))
            : max(2, Int((geometry.length / spacing).rounded(.down)) + 1)
        let step = geometry.closed ? geometry.length / Float(count) : geometry.length / Float(count - 1)

        let frames = (0..<count).map { geometry.frame(atDistance: Float($0) * step) }
        let limits = frames.map { max(0, $0.width * 0.5 - edgeMargin) }
        let useManual = line.offsets.count == count

        var offsets: [Float]
        if useManual {
            offsets = zip(line.offsets, limits).map { clamp($0, -$1, $1) }
        } else {
            offsets = [Float](repeating: 0, count: count)
            func point(_ index: Int) -> Vec3 { frames[index].position + frames[index].right * offsets[index] }
            for _ in 0..<smoothingPasses {
                var next = offsets
                for index in 0..<count {
                    let isEnd = !geometry.closed && (index == 0 || index == count - 1)
                    if isEnd { continue }
                    let previous = (index - 1 + count) % count
                    let following = (index + 1) % count
                    let middle = (point(previous) + point(following)) * 0.5
                    // Move this point sideways towards the midpoint of its neighbours.
                    let wanted = Vec3.dot(middle - frames[index].position, frames[index].right)
                    next[index] = clamp(lerp(offsets[index], wanted, 0.5), -limits[index], limits[index])
                }
                offsets = next
            }
        }

        let positions = (0..<count).map { frames[$0].position + frames[$0].right * offsets[$0] }

        // Curvature from the circle through each point and its neighbours.
        var curvatures = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let isEnd = !geometry.closed && (index == 0 || index == count - 1)
            if isEnd { continue }
            let a = positions[(index - 1 + count) % count].horizontal
            let b = positions[index].horizontal
            let c = positions[(index + 1) % count].horizontal
            let ab = Vec3.distance(a, b)
            let bc = Vec3.distance(b, c)
            let ca = Vec3.distance(c, a)
            let area2 = abs(Vec3.cross(b - a, c - a).y)
            let denominator = ab * bc * ca
            curvatures[index] = denominator > 1e-6 ? 2 * area2 / denominator : 0
        }

        var speeds = curvatures.map { curvature -> Float in
            curvature > 1e-5 ? min(maximumSpeed, (grip * 9.81 / curvature).squareRoot()) : maximumSpeed
        }

        // Brake in time: going backwards, a point can only be as fast as the next one
        // allows for, given how hard the car can brake over the gap between them.
        let passes = geometry.closed ? 2 : 1
        for _ in 0..<passes {
            for index in stride(from: count - 1, through: 0, by: -1) {
                let following = index + 1
                guard following < count || geometry.closed else { continue }
                let next = speeds[following % count]
                speeds[index] = min(speeds[index], (next * next + 2 * braking * step).squareRoot())
            }
        }

        return (0..<count).map { index in
            RacingLinePoint(position: positions[index], distance: Float(index) * step, offset: offsets[index],
                            curvature: curvatures[index], targetSpeed: speeds[index])
        }
    }
}
