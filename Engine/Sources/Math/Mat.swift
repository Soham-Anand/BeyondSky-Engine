/// Matrix primitives.
///
/// Matrices are **column-major**, matching Metal's `float4x4` memory layout.
/// `columns.0` is the first column, which is exactly what a `memcpy` of a
/// `simd_float4x4` into a uniform buffer produces — so a `Mat4` uploads to Metal with
/// no transposition.
///
/// Multiplication is `a * b` meaning "apply `b` first, then `a`", the convention every
/// graphics API uses.
///
/// Storage is `simd_float4x4` / `simd_float3x3` from Apple's `simd` module. These are
/// `Sendable` and `Equatable`, and their columns are plain tuples of `SIMD4<Float>` /
/// `SIMD3<Float>` — note that nested SIMD types (`SIMD4<SIMD4<Float>>`) are *not*
/// legal in Swift, which is why the matrix types come from `simd` rather than being
/// built out of `SIMD` vectors.

import Foundation
import simd

// MARK: - Mat3

/// A 3×3 matrix, stored as three column vectors.
@frozen
public struct Mat3: Sendable, Equatable {
    public var matrix: simd_float3x3

    @inlinable public init(matrix: simd_float3x3) {
        self.matrix = matrix
    }

    @inlinable public init(columns: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) {
        matrix = simd_float3x3(columns: columns)
    }

    public static let identity = Mat3(columns: (
        SIMD3<Float>(1, 0, 0),
        SIMD3<Float>(0, 1, 0),
        SIMD3<Float>(0, 0, 1)
    ))

    @inlinable public var columns: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        matrix.columns
    }

    /// The upper-left 3×3 of a 4×4 transform, with the translation removed.
    @inlinable public init(_ matrix: Mat4) {
        let c = matrix.columns
        self.init(columns: (
            SIMD3<Float>(c.0.x, c.0.y, c.0.z),
            SIMD3<Float>(c.1.x, c.1.y, c.1.z),
            SIMD3<Float>(c.2.x, c.2.y, c.2.z)
        ))
    }

    @inlinable public static func * (a: Mat3, b: Mat3) -> Mat3 {
        Mat3(matrix: a.matrix * b.matrix)
    }

    @inlinable public static func * (a: Mat3, b: Vec3) -> Vec3 {
        let c = a.columns
        return Vec3(c.0 * b.x + c.1 * b.y + c.2 * b.z)
    }

    public var transposed: Mat3 {
        let c = columns
        return Mat3(columns: (
            SIMD3<Float>(c.0.x, c.1.x, c.2.x),
            SIMD3<Float>(c.0.y, c.1.y, c.2.y),
            SIMD3<Float>(c.0.z, c.1.z, c.2.z)
        ))
    }
}

// MARK: - Mat4

/// A 4×4 transformation matrix, stored column-major.
@frozen
public struct Mat4: Sendable, Equatable {
    public var matrix: simd_float4x4

    @inlinable public init(matrix: simd_float4x4) {
        self.matrix = matrix
    }

    @inlinable public init(columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)) {
        matrix = simd_float4x4(columns: columns)
    }

    public static let identity = Mat4(columns: (
        SIMD4<Float>(1, 0, 0, 0),
        SIMD4<Float>(0, 1, 0, 0),
        SIMD4<Float>(0, 0, 1, 0),
        SIMD4<Float>(0, 0, 0, 1)
    ))

    @inlinable public var columns: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        matrix.columns
    }

    // MARK: Constructors

    @inlinable public static func translation(_ offset: Vec3) -> Mat4 {
        Mat4(columns: (
            SIMD4<Float>(1, 0, 0, 0),
            SIMD4<Float>(0, 1, 0, 0),
            SIMD4<Float>(0, 0, 1, 0),
            SIMD4<Float>(offset.x, offset.y, offset.z, 1)
        ))
    }

    @inlinable public static func scale(_ factor: Vec3) -> Mat4 {
        Mat4(columns: (
            SIMD4<Float>(factor.x, 0, 0, 0),
            SIMD4<Float>(0, factor.y, 0, 0),
            SIMD4<Float>(0, 0, factor.z, 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    @inlinable public static func rotation(about axis: Vec3, angle: Float) -> Mat4 {
        rotation(Quat(axis: axis, angle: angle))
    }

    @inlinable public static func rotation(_ quat: Quat) -> Mat4 {
        let q = quat.normalized
        let xx = q.x * q.x
        let yy = q.y * q.y
        let zz = q.z * q.z
        let xy = q.x * q.y
        let xz = q.x * q.z
        let yz = q.y * q.z
        let wx = q.w * q.x
        let wy = q.w * q.y
        let wz = q.w * q.z

        return Mat4(columns: (
            SIMD4<Float>(1 - 2 * (yy + zz), 2 * (xy + wz), 2 * (xz - wy), 0),
            SIMD4<Float>(2 * (xy - wz), 1 - 2 * (xx + zz), 2 * (yz + wx), 0),
            SIMD4<Float>(2 * (xz + wy), 2 * (yz - wx), 1 - 2 * (xx + yy), 0),
            SIMD4<Float>(0, 0, 0, 1)
        ))
    }

    /// A transform that combines translation, rotation, and scale.
    @inlinable public static func compose(
        translation offset: Vec3,
        rotation quat: Quat,
        scale factor: Vec3
    ) -> Mat4 {
        translation(offset) * Mat4.rotation(quat) * Mat4.scale(factor)
    }

    /// A right-handed perspective projection with a **0...1** depth range.
    ///
    /// Metal's clip space uses `z` in `0...1`, not OpenGL's `-1...1`. Using an
    /// OpenGL-convention matrix with Metal produces a reversed or clipped depth buffer
    /// — a classic and very confusing bug — so this builds the Metal convention
    /// directly.
    ///
    /// - Parameters:
    ///   - fieldOfViewY: vertical field of view in radians.
    ///   - aspect: width divided by height.
    ///   - near: distance to the near plane. Must be greater than zero.
    ///   - far: distance to the far plane.
    @inlinable public static func perspective(
        fieldOfViewY: Float,
        aspect: Float,
        near: Float,
        far: Float
    ) -> Mat4 {
        let f = 1.0 / tan(fieldOfViewY * 0.5)
        let range = near - far // negative: the camera looks down -Z

        // z' = (far * z + near * far) / (near - far), w' = -z. A point at the near plane
        // lands on depth 0 and a point at the far plane on depth 1.
        return Mat4(columns: (
            SIMD4<Float>(f / aspect, 0, 0, 0),
            SIMD4<Float>(0, f, 0, 0),
            SIMD4<Float>(0, 0, far / range, -1),
            SIMD4<Float>(0, 0, near * far / range, 0)
        ))
    }

    /// A right-handed orthographic projection with a **0...1** depth range.
    @inlinable public static func orthographic(
        left: Float,
        right: Float,
        bottom: Float,
        top: Float,
        near: Float,
        far: Float
    ) -> Mat4 {
        let rl = right - left
        let tb = top - bottom
        let fn = far - near

        return Mat4(columns: (
            SIMD4<Float>(2.0 / rl, 0, 0, 0),
            SIMD4<Float>(0, 2.0 / tb, 0, 0),
            SIMD4<Float>(0, 0, -1.0 / fn, 0),
            SIMD4<Float>(
                -(right + left) / rl,
                -(top + bottom) / tb,
                -near / fn,
                1
            )
        ))
    }

    /// A right-handed view matrix looking from `eye` towards `target`.
    @inlinable public static func lookAt(eye: Vec3, target: Vec3, up: Vec3 = .up) -> Mat4 {
        let forward = (target - eye).normalized
        let side = Vec3.cross(forward, up).normalized
        let trueUp = Vec3.cross(side, forward)

        return Mat4(columns: (
            SIMD4<Float>(side.x, trueUp.x, -forward.x, 0),
            SIMD4<Float>(side.y, trueUp.y, -forward.y, 0),
            SIMD4<Float>(side.z, trueUp.z, -forward.z, 0),
            SIMD4<Float>(
                -Vec3.dot(side, eye),
                -Vec3.dot(trueUp, eye),
                Vec3.dot(forward, eye),
                1
            )
        ))
    }

    // MARK: Arithmetic

    @inlinable public static func * (a: Mat4, b: Mat4) -> Mat4 {
        Mat4(matrix: a.matrix * b.matrix)
    }

    @inlinable public static func * (a: Mat4, b: Vec4) -> Vec4 {
        let c = a.columns
        var result = c.0 * b.x
        result += c.1 * b.y
        result += c.2 * b.z
        result += c.3 * b.w
        return Vec4(result)
    }

    /// Transforms a point, applying the translation.
    @inlinable public func transformPoint(_ point: Vec3) -> Vec3 {
        let c = columns
        var result = c.0 * point.x
        result += c.1 * point.y
        result += c.2 * point.z
        result += c.3
        return Vec3(result.x, result.y, result.z)
    }

    /// Transforms a direction, ignoring the translation.
    @inlinable public func transformDirection(_ direction: Vec3) -> Vec3 {
        let c = columns
        let result = c.0 * direction.x + c.1 * direction.y + c.2 * direction.z
        return Vec3(result.x, result.y, result.z)
    }

    @inlinable public var translation: Vec3 {
        let c = columns.3
        return Vec3(c.x, c.y, c.z)
    }

    @inlinable public static func + (a: Mat4, b: Mat4) -> Mat4 {
        let x = a.columns
        let y = b.columns
        return Mat4(columns: (
            x.0 + y.0, x.1 + y.1, x.2 + y.2, x.3 + y.3
        ))
    }

    @inlinable public static func * (a: Mat4, b: Float) -> Mat4 {
        let c = a.columns
        return Mat4(columns: (c.0 * b, c.1 * b, c.2 * b, c.3 * b))
    }

    public var transposed: Mat4 {
        let c = columns
        return Mat4(columns: (
            SIMD4<Float>(c.0.x, c.1.x, c.2.x, c.3.x),
            SIMD4<Float>(c.0.y, c.1.y, c.2.y, c.3.y),
            SIMD4<Float>(c.0.z, c.1.z, c.2.z, c.3.z),
            SIMD4<Float>(c.0.w, c.1.w, c.2.w, c.3.w)
        ))
    }

    /// The determinant of the matrix.
    @inlinable public var determinant: Float {
        matrix.determinant
    }

    /// The inverse of the matrix.
    ///
    /// Returns `nil` when the matrix is singular — for a transform, that means it is
    /// scaled to zero on some axis.
    public var inverse: Mat4? {
        let c = columns

        // Row-major element access. `mRC` is row R, column C.
        let m00 = c.0.x, m01 = c.1.x, m02 = c.2.x, m03 = c.3.x
        let m10 = c.0.y, m11 = c.1.y, m12 = c.2.y, m13 = c.3.y
        let m20 = c.0.z, m21 = c.1.z, m22 = c.2.z, m23 = c.3.z
        let m30 = c.0.w, m31 = c.1.w, m32 = c.2.w, m33 = c.3.w

        // Cofactor expansion of the adjugate, row by row of the inverse.
        let i00 = m11 * m22 * m33 - m11 * m23 * m32 - m21 * m12 * m33 + m21 * m13 * m32
            + m31 * m12 * m23 - m31 * m13 * m22
        let i10 = -m10 * m22 * m33 + m10 * m23 * m32 + m20 * m12 * m33 - m20 * m13 * m32
            - m30 * m12 * m23 + m30 * m13 * m22
        let i20 = m10 * m21 * m33 - m10 * m23 * m31 - m20 * m11 * m33 + m20 * m13 * m31
            + m30 * m11 * m23 - m30 * m13 * m21
        let i30 = -m10 * m21 * m32 + m10 * m22 * m31 + m20 * m11 * m32 - m20 * m12 * m31
            - m30 * m11 * m22 + m30 * m12 * m21

        let i01 = -m01 * m22 * m33 + m01 * m23 * m32 + m21 * m02 * m33 - m21 * m03 * m32
            - m31 * m02 * m23 + m31 * m03 * m22
        let i11 = m00 * m22 * m33 - m00 * m23 * m32 - m20 * m02 * m33 + m20 * m03 * m32
            + m30 * m02 * m23 - m30 * m03 * m22
        let i21 = -m00 * m21 * m33 + m00 * m23 * m31 + m20 * m01 * m33 - m20 * m03 * m31
            - m30 * m01 * m23 + m30 * m03 * m21
        let i31 = m00 * m21 * m32 - m00 * m22 * m31 - m20 * m01 * m32 + m20 * m02 * m31
            + m30 * m01 * m22 - m30 * m02 * m21

        let i02 = m01 * m12 * m33 - m01 * m13 * m32 - m11 * m02 * m33 + m11 * m03 * m32
            + m31 * m02 * m13 - m31 * m03 * m12
        let i12 = -m00 * m12 * m33 + m00 * m13 * m32 + m10 * m02 * m33 - m10 * m03 * m32
            - m30 * m02 * m13 + m30 * m03 * m12
        let i22 = m00 * m11 * m33 - m00 * m13 * m31 - m10 * m01 * m33 + m10 * m03 * m31
            + m30 * m01 * m13 - m30 * m03 * m11
        let i32 = -m00 * m11 * m32 + m00 * m12 * m31 + m10 * m01 * m32 - m10 * m02 * m31
            - m30 * m01 * m12 + m30 * m02 * m11

        let i03 = -m01 * m12 * m23 + m01 * m13 * m22 + m11 * m02 * m23 - m11 * m03 * m22
            - m21 * m02 * m13 + m21 * m03 * m12
        let i13 = m00 * m12 * m23 - m00 * m13 * m22 - m10 * m02 * m23 + m10 * m03 * m22
            + m20 * m02 * m13 - m20 * m03 * m12
        let i23 = -m00 * m11 * m23 + m00 * m13 * m21 + m10 * m01 * m23 - m10 * m03 * m21
            - m20 * m01 * m13 + m20 * m03 * m11
        let i33 = m00 * m11 * m22 - m00 * m12 * m21 - m10 * m01 * m22 + m10 * m02 * m21
            + m20 * m01 * m12 - m20 * m02 * m11

        let det = m00 * i00 + m01 * i10 + m02 * i20 + m03 * i30
        guard abs(det) > 1e-20 else { return nil }

        let scale = 1.0 / det

        // The inverse is the adjugate transposed, so column J of the result is built
        // from the cofactors of row J.
        return Mat4(columns: (
            SIMD4<Float>(i00, i10, i20, i30) * scale,
            SIMD4<Float>(i01, i11, i21, i31) * scale,
            SIMD4<Float>(i02, i12, i22, i32) * scale,
            SIMD4<Float>(i03, i13, i23, i33) * scale
        ))
    }

    /// The normal matrix: the inverse-transpose of the upper-left 3×3.
    ///
    /// Using the plain 3×3 to transform normals is only correct under uniform scale.
    /// With non-uniform scale, normals must be transformed by the inverse-transpose or
    /// lighting is subtly wrong on any scaled object.
    public var normalMatrix: Mat3? {
        guard let inverse = inverse else { return nil }
        return Mat3(inverse).transposed
    }
}
