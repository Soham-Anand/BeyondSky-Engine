/// A camera that follows a car from behind, smoothly.

import Foundation

public struct ChaseCamera: Sendable {
    /// How far behind the car the camera sits.
    public var distance: Float = 7.5
    /// How far above the car the camera sits.
    public var height: Float = 2.6
    /// How far above the car the camera looks.
    public var lookHeight: Float = 1.1
    /// How quickly the camera catches up, in seconds to close half the gap.
    public var halfLife: Float = 0.08

    public private(set) var position: Vec3 = .zero
    public private(set) var target: Vec3 = .zero
    private var heading: Float = 0
    private var started = false

    public init() {}

    /// Moves the camera towards its spot behind the car.
    public mutating func update(carPosition: Vec3, carForward: Vec3, velocity: Vec3, deltaTime: Float,
                                minimumHeight: (Float, Float) -> Float = { _, _ in -.infinity }) {
        // Follow the direction of travel when moving, otherwise where the car points.
        let flatVelocity = velocity.horizontal
        let wanted = flatVelocity.length > 3 ? flatVelocity.heading : carForward.heading
        if !started {
            heading = wanted
        } else {
            var change = wanted - heading
            while change > .pi { change -= 2 * .pi }
            while change < -.pi { change += 2 * .pi }
            heading += change * (1 - exp2(-deltaTime / max(halfLife * 2.5, 1e-3)))
        }

        let behind = -Vec3.forward(heading: heading)
        var desired = carPosition + behind * distance + Vec3(0, height, 0)
        desired.y = max(desired.y, minimumHeight(desired.x, desired.z) + 0.8)
        let look = carPosition + Vec3(0, lookHeight, 0)

        if !started {
            position = desired
            target = look
            started = true
            return
        }
        let factor = 1 - exp2(-deltaTime / max(halfLife, 1e-3))
        position = Vec3.lerp(position, desired, factor)
        target = Vec3.lerp(target, look, min(1, factor * 2))
    }

    /// Jumps straight to the right spot next update.
    public mutating func snap() { started = false }
}
