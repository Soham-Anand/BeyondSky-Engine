/// The camera: a position, a target, and the matrices they produce.

import Foundation

/// A perspective camera.
///
/// The projection uses Metal's `0...1` depth range, matching the convention the
/// rest of the renderer assumes.
public struct Camera: Sendable {
    /// The eye position, in world space.
    public var position: Vec3
    /// The point the camera looks at.
    public var target: Vec3
    /// The up direction.
    public var up: Vec3
    /// The vertical field of view, in radians.
    public var fieldOfViewY: Float
    /// The near plane distance.
    public var near: Float
    /// The far plane distance.
    public var far: Float
    /// The aspect ratio, width divided by height.
    public var aspect: Float

    /// The view matrix. Valid after `update()`.
    public private(set) var view: Mat4 = .identity
    /// The projection matrix. Valid after `update()`.
    public private(set) var projection: Mat4 = .identity
    /// The combined view-projection matrix. Valid after `update()`.
    public private(set) var viewProjection: Mat4 = .identity

    public init(
        position: Vec3 = Vec3(0, 5, 15),
        target: Vec3 = .zero,
        up: Vec3 = .up,
        fieldOfViewY: Float = Float(60).degreesToRadians,
        near: Float = 0.1,
        far: Float = 4000,
        aspect: Float = 16.0 / 9.0
    ) {
        self.position = position
        self.target = target
        self.up = up
        self.fieldOfViewY = fieldOfViewY
        self.near = near
        self.far = far
        self.aspect = aspect
        update()
    }

    /// Recomputes the matrices from the current position and orientation.
    public mutating func update() {
        view = Mat4.lookAt(eye: position, target: target, up: up)
        projection = Mat4.perspective(
            fieldOfViewY: fieldOfViewY,
            aspect: aspect,
            near: near,
            far: far
        )
        viewProjection = projection * view
    }

    /// The direction the camera is looking.
    public var forward: Vec3 {
        (target - position).normalized
    }

    /// The camera's right vector.
    public var right: Vec3 {
        Vec3.cross(forward, up).normalized
    }

    /// The camera's up vector.
    public var cameraUp: Vec3 {
        Vec3.cross(right, forward)
    }
}
