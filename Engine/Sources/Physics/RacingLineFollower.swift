/// An AI driver that follows a racing line.
///
/// It steers towards a point a little way ahead (further ahead at higher speed), and
/// uses the throttle and brake to match the line's target speed. It produces the same
/// `VehicleInput` a person would, so AI cars use exactly the same physics as the player.

import Foundation

public struct RacingLineFollower: Sendable {
    public let points: [RacingLinePoint]
    public let closed: Bool
    /// Extra sideways shift, for example to overtake.
    public var lateralOffset: Float = 0
    /// How aggressively it drives, from about 0.8 (careful) to 1.05 (brave).
    public var pace: Float = 1

    private var index = 0

    public init(points: [RacingLinePoint], closed: Bool) {
        self.points = points
        self.closed = closed
    }

    /// Decides what to do this step.
    public mutating func drive(_ state: VehicleState) -> VehicleInput {
        guard points.count >= 2 else { return VehicleInput(brake: 1) }

        // Find the nearest point, searching forwards from last time.
        var best = index
        var bestDistance = Float.greatestFiniteMagnitude
        let window = min(points.count, 40)
        for step in -5..<window {
            let candidate = wrap(index + step)
            let distance = Vec3.distance(points[candidate].position.horizontal, state.position.horizontal)
            if distance < bestDistance {
                bestDistance = distance
                best = candidate
            }
        }
        index = best

        let speed = max(0, state.forwardSpeed)
        let spacing = max(Vec3.distance(points[0].position, points[1].position), 0.5)
        let lookahead = clamp(6 + speed * 0.55, 6, 40)
        let ahead = points[wrap(index + max(1, Int((lookahead / spacing).rounded())))]

        var aim = ahead.position
        if lateralOffset != 0 {
            let direction = (ahead.position - points[index].position).horizontal.normalized
            aim += Vec3(-direction.z, 0, direction.x) * lateralOffset
        }

        // Steering: the angle between where the car points and where it should go.
        let toAim = (aim - state.position).horizontal
        let forward = state.forward.horizontal.normalized
        let right = Vec3(-forward.z, 0, forward.x)
        let angle = atan2(Vec3.dot(toAim, right), max(Vec3.dot(toAim, forward), 0.01))
        let steering = clamp(angle * 2.2, -1, 1)

        // Speed: look a little ahead so braking starts before the corner.
        let brakingPoint = points[wrap(index + max(1, Int((speed * 0.6 / spacing).rounded())))]
        let target = min(points[index].targetSpeed, brakingPoint.targetSpeed) * pace
        let error = target - speed
        var throttle: Float = 0
        var brake: Float = 0
        if error > 0 {
            throttle = clamp(0.35 + error * 0.25, 0, 1)
        } else if error < -1.5 {
            brake = clamp(-error * 0.15, 0, 1)
        }
        // Lift off when steering hard, which stops the car running wide.
        throttle *= 1 - 0.5 * abs(steering)

        return VehicleInput(throttle: throttle, brake: brake, steering: steering)
    }

    /// How far round the line the car is, as a distance.
    public var progressDistance: Float { points.isEmpty ? 0 : points[index].distance }

    private func wrap(_ value: Int) -> Int {
        if closed { return ((value % points.count) + points.count) % points.count }
        return clamp(value, 0, points.count - 1)
    }
}
