/// Vector primitives.
///
/// All vectors are `Float32` and backed by `SIMD` storage, so arithmetic maps directly
/// to `vaddv` / `vsubv` / `vmulv` and the compiler can vectorise loops over them.
///
/// The coordinate system is right-handed, Y-up, with `-Z` pointing forward in view
/// space (the Metal/OpenGL convention). Angles are always radians.

import Foundation
import simd

// MARK: - Vec2

/// A 2D vector.
@frozen
public struct Vec2: Sendable, Equatable, Hashable {
    public var components: SIMD2<Float>

    @inlinable public var x: Float {
        get { components.x }
        set { components.x = newValue }
    }

    @inlinable public var y: Float {
        get { components.y }
        set { components.y = newValue }
    }

    @inlinable public init(_ x: Float, _ y: Float) {
        components = SIMD2<Float>(x, y)
    }

    @inlinable public init(_ components: SIMD2<Float>) {
        self.components = components
    }

    public static let zero = Vec2(0, 0)
    public static let one = Vec2(1, 1)

    @inlinable public static func + (a: Vec2, b: Vec2) -> Vec2 {
        Vec2(a.components + b.components)
    }

    @inlinable public static func - (a: Vec2, b: Vec2) -> Vec2 {
        Vec2(a.components - b.components)
    }

    @inlinable public static func * (a: Vec2, b: Float) -> Vec2 {
        Vec2(a.components * b)
    }

    @inlinable public static func * (a: Float, b: Vec2) -> Vec2 {
        Vec2(a * b.components)
    }

    @inlinable public static func / (a: Vec2, b: Float) -> Vec2 {
        Vec2(a.components / b)
    }

    @inlinable public static func += (a: inout Vec2, b: Vec2) { a = a + b }
    @inlinable public static func -= (a: inout Vec2, b: Vec2) { a = a - b }
    @inlinable public static func *= (a: inout Vec2, b: Float) { a = a * b }
    @inlinable public static func /= (a: inout Vec2, b: Float) { a = a / b }

    @inlinable public static prefix func - (a: Vec2) -> Vec2 {
        Vec2(-a.components)
    }

    @inlinable public var lengthSquared: Float {
        components.x * components.x + components.y * components.y
    }

    @inlinable public var length: Float {
        lengthSquared.squareRoot()
    }

    @inlinable public var normalized: Vec2 {
        let len = length
        guard len > 0 else { return .zero }
        return self / len
    }

    @inlinable public static func dot(_ a: Vec2, _ b: Vec2) -> Float {
        a.components.x * b.components.x + a.components.y * b.components.y
    }

    /// The z component of the 3D cross product. Positive when `b` is counter-clockwise
    /// from `a`.
    @inlinable public static func cross(_ a: Vec2, _ b: Vec2) -> Float {
        a.components.x * b.components.y - a.components.y * b.components.x
    }

    @inlinable public static func distance(_ a: Vec2, _ b: Vec2) -> Float {
        (b - a).length
    }

    @inlinable public static func lerp(_ a: Vec2, _ b: Vec2, _ t: Float) -> Vec2 {
        a + (b - a) * t
    }
}

// MARK: - Vec3

/// A 3D vector.
@frozen
public struct Vec3: Sendable, Equatable, Hashable {
    public var components: SIMD3<Float>

    @inlinable public var x: Float {
        get { components.x }
        set { components.x = newValue }
    }

    @inlinable public var y: Float {
        get { components.y }
        set { components.y = newValue }
    }

    @inlinable public var z: Float {
        get { components.z }
        set { components.z = newValue }
    }

    @inlinable public init(_ x: Float, _ y: Float, _ z: Float) {
        components = SIMD3<Float>(x, y, z)
    }

    @inlinable public init(_ components: SIMD3<Float>) {
        self.components = components
    }

    public static let zero = Vec3(0, 0, 0)
    public static let one = Vec3(1, 1, 1)
    public static let up = Vec3(0, 1, 0)
    public static let forward = Vec3(0, 0, -1)
    public static let right = Vec3(1, 0, 0)

    @inlinable public static func + (a: Vec3, b: Vec3) -> Vec3 {
        Vec3(a.components + b.components)
    }

    @inlinable public static func - (a: Vec3, b: Vec3) -> Vec3 {
        Vec3(a.components - b.components)
    }

    @inlinable public static func * (a: Vec3, b: Float) -> Vec3 {
        Vec3(a.components * b)
    }

    @inlinable public static func * (a: Float, b: Vec3) -> Vec3 {
        Vec3(a * b.components)
    }

    @inlinable public static func / (a: Vec3, b: Float) -> Vec3 {
        Vec3(a.components / b)
    }

    @inlinable public static func / (a: Vec3, b: Vec3) -> Vec3 {
        Vec3(a.components / b.components)
    }

    @inlinable public static func += (a: inout Vec3, b: Vec3) { a = a + b }
    @inlinable public static func -= (a: inout Vec3, b: Vec3) { a = a - b }
    @inlinable public static func *= (a: inout Vec3, b: Float) { a = a * b }
    @inlinable public static func /= (a: inout Vec3, b: Float) { a = a / b }

    @inlinable public static prefix func - (a: Vec3) -> Vec3 {
        Vec3(-a.components)
    }

    @inlinable public var lengthSquared: Float {
        components.x * components.x + components.y * components.y + components.z * components.z
    }

    @inlinable public var length: Float {
        lengthSquared.squareRoot()
    }

    @inlinable public var normalized: Vec3 {
        let len = length
        guard len > 0 else { return .zero }
        return self / len
    }

    @inlinable public var xy: Vec2 { Vec2(x, y) }

    @inlinable public static func dot(_ a: Vec3, _ b: Vec3) -> Float {
        simd_dot(a.components, b.components)
    }

    @inlinable public static func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
        Vec3(simd_cross(a.components, b.components))
    }

    @inlinable public static func distance(_ a: Vec3, _ b: Vec3) -> Float {
        (b - a).length
    }

    @inlinable public static func lerp(_ a: Vec3, _ b: Vec3, _ t: Float) -> Vec3 {
        a + (b - a) * t
    }

    /// Reflects `incident` about `normal`.
    ///
    /// `normal` is expected to be unit-length.
    @inlinable public static func reflect(_ incident: Vec3, about normal: Vec3) -> Vec3 {
        incident - normal * (2.0 * dot(incident, normal))
    }

    /// Projects `vector` onto `on`.
    ///
    /// `on` is expected to be unit-length.
    @inlinable public static func project(_ vector: Vec3, onto on: Vec3) -> Vec3 {
        on * dot(vector, on)
    }
}

// MARK: - Vec4

/// A 4D vector. Used for homogeneous coordinates and RGBA colour.
@frozen
public struct Vec4: Sendable, Equatable, Hashable {
    public var components: SIMD4<Float>

    @inlinable public var x: Float {
        get { components.x }
        set { components.x = newValue }
    }

    @inlinable public var y: Float {
        get { components.y }
        set { components.y = newValue }
    }

    @inlinable public var z: Float {
        get { components.z }
        set { components.z = newValue }
    }

    @inlinable public var w: Float {
        get { components.w }
        set { components.w = newValue }
    }

    @inlinable public init(_ x: Float, _ y: Float, _ z: Float, _ w: Float) {
        components = SIMD4<Float>(x, y, z, w)
    }

    @inlinable public init(_ components: SIMD4<Float>) {
        self.components = components
    }

    public static let zero = Vec4(0, 0, 0, 0)
    public static let one = Vec4(1, 1, 1, 1)

    @inlinable public var xyz: Vec3 { Vec3(x, y, z) }

    @inlinable public static func + (a: Vec4, b: Vec4) -> Vec4 {
        Vec4(a.components + b.components)
    }

    @inlinable public static func - (a: Vec4, b: Vec4) -> Vec4 {
        Vec4(a.components - b.components)
    }

    @inlinable public static func * (a: Vec4, b: Float) -> Vec4 {
        Vec4(a.components * b)
    }

    @inlinable public static func * (a: Float, b: Vec4) -> Vec4 {
        Vec4(a * b.components)
    }

    @inlinable public static func / (a: Vec4, b: Float) -> Vec4 {
        Vec4(a.components / b)
    }

    @inlinable public static func dot(_ a: Vec4, _ b: Vec4) -> Float {
        simd_dot(a.components, b.components)
    }
}
