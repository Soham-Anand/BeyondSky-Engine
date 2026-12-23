/// Scalar and vector math helpers.
///
/// Everything in this file is `inline` and branch-free so it can be used inside the
/// simulation's hot loops without costing a function call per operation.

import Foundation

@inline(__always)
public func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T {
    value < lower ? lower : (value > upper ? upper : value)
}

@inline(__always)
public func saturate(_ value: Float) -> Float {
    clamp(value, 0.0, 1.0)
}

@inline(__always)
public func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
    a + (b - a) * t
}

@inline(__always)
public func inverseLerp(_ a: Float, _ b: Float, _ value: Float) -> Float {
    guard b != a else { return 0.0 }
    return (value - a) / (b - a)
}

/// Hermite interpolation between two edges.
///
/// `t` is clamped to `0...1`, so the result never overshoots the range.
@inline(__always)
public func smoothstep(_ edge0: Float, _ edge1: Float, _ t: Float) -> Float {
    let x = saturate(inverseLerp(edge0, edge1, t))
    return x * x * (3.0 - 2.0 * x)
}

/// Quintic interpolation with zero first *and* second derivatives at the edges.
///
/// Slightly more expensive than `smoothstep`, but it avoids visible acceleration
/// discontinuities — worth it for camera motion, where a jerk in the second derivative
/// is very readable as a "snap".
@inline(__always)
public func smootherstep(_ edge0: Float, _ edge1: Float, _ t: Float) -> Float {
    let x = saturate(inverseLerp(edge0, edge1, t))
    return x * x * x * (x * (x * 6.0 - 15.0) + 10.0)
}

/// Frame-rate independent exponential smoothing.
///
/// `halfLife` is the time in seconds for the value to close half the remaining distance.
/// This is the correct way to smooth a camera: a naive `lerp(current, target, 0.1)` is
/// frame-rate dependent and produces different motion at 60 Hz and 120 Hz.
@inline(__always)
public func damp(_ current: Float, _ target: Float, halfLife: Float, dt: Float) -> Float {
    guard halfLife > 0, dt > 0 else { return target }
    let factor = 1.0 - exp2(-dt / halfLife)
    return current + (target - current) * factor
}

public extension Float {
    /// This angle in radians.
    var degreesToRadians: Float { self * (Float.pi / 180.0) }
    /// This angle in degrees.
    var radiansToDegrees: Float { self * (180.0 / Float.pi) }
}

@inline(__always)
public func degreesToRadians(_ degrees: Float) -> Float {
    degrees * (Float.pi / 180.0)
}

@inline(__always)
public func radiansToDegrees(_ radians: Float) -> Float {
    radians * (180.0 / Float.pi)
}

@inline(__always)
public func approxEqual(_ a: Float, _ b: Float, tolerance: Float = 1e-5) -> Bool {
    abs(a - b) <= tolerance
}

/// The largest representable power of two less than or equal to `value`.
///
/// Used to snap shadow-cascade and light-cluster origins to texel increments, which
/// removes shimmer as the camera moves.
@inline(__always)
public func floorPowerOfTwo(_ value: Int) -> Int {
    guard value > 0 else { return 0 }
    return Int(bitPattern: UInt(value) & (~UInt(0) << UInt(value.nonzeroBitCount - 1)))
}
