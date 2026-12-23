/// Position, rotation and scale in one value.

import Foundation

/// A rigid transform with scale.
///
/// Used for props, markers and anything else that lives somewhere in a map.
public struct Transform: Sendable, Equatable, Codable {
    public var position: Vec3
    public var rotation: Quat
    public var scale: Vec3

    public init(position: Vec3 = .zero, rotation: Quat = .identity, scale: Vec3 = .one) {
        self.position = position
        self.rotation = rotation
        self.scale = scale
    }

    public static let identity = Transform()

    /// The matrix that moves a point from local space to world space.
    public var matrix: Mat4 {
        Mat4.compose(translation: position, rotation: rotation, scale: scale)
    }

    /// The direction the object faces (its local -Z axis) in world space.
    public var forward: Vec3 { rotation.rotate(.forward) }

    /// The object's local +X axis in world space.
    public var right: Vec3 { rotation.rotate(.right) }

    /// The object's local +Y axis in world space.
    public var up: Vec3 { rotation.rotate(.up) }
}

public extension Quat {
    /// A rotation about +Y. At heading 0 the object faces -Z.
    static func heading(_ radians: Float) -> Quat {
        Quat(axis: .up, angle: radians)
    }
}

public extension Vec3 {
    /// The horizontal unit vector for a heading. Heading 0 faces -Z.
    static func forward(heading: Float) -> Vec3 {
        Vec3(-sin(heading), 0, -cos(heading))
    }

    /// The heading (rotation about +Y) that faces along this vector's horizontal part.
    ///
    /// Returns 0 when the vector points straight up or down.
    var heading: Float {
        guard x * x + z * z > 1e-12 else { return 0 }
        return atan2(-x, -z)
    }

    /// This vector with its vertical part removed.
    var horizontal: Vec3 { Vec3(x, 0, z) }
}
