/// A smooth curve through a list of points.
///
/// The curve is a centripetal Catmull-Rom spline: it passes exactly through every
/// control point and does not loop or overshoot at tight corners. It is turned into a
/// dense list of samples once, and everything else (position at a distance, tangent,
/// nearest point) is answered from those samples.

import Foundation

public struct Spline: Sendable {
    /// Whether the last point connects back to the first.
    public let closed: Bool
    public let controlPoints: [Vec3]

    /// The dense samples along the curve.
    public private(set) var positions: [Vec3] = []
    /// Distance along the curve at each sample.
    public private(set) var distances: [Float] = []
    /// Which control segment each sample lies on.
    public private(set) var segmentIndices: [Int] = []
    /// How far along its control segment each sample is, in `0...1`.
    public private(set) var segmentFractions: [Float] = []
    /// Total length, including the closing segment of a closed curve.
    public private(set) var length: Float = 0

    /// The sample index where each control point sits.
    public private(set) var controlSampleIndices: [Int] = []

    public var sampleCount: Int { positions.count }

    /// Builds the curve. `maximumSampleSpacing` is the largest gap between samples.
    public init(points: [Vec3], closed: Bool, maximumSampleSpacing: Float = 2) {
        let isClosed = closed && points.count >= 3
        controlPoints = points
        self.closed = isClosed

        guard points.count >= 1 else { return }
        if points.count == 1 {
            positions = [points[0]]
            distances = [0]
            segmentIndices = [0]
            segmentFractions = [0]
            controlSampleIndices = [0]
            return
        }

        let count = points.count
        let segmentTotal = isClosed ? count : count - 1

        func point(_ index: Int) -> Vec3 {
            if isClosed {
                return points[((index % count) + count) % count]
            }
            if index < 0 { return points[0] * 2 - points[1] }
            if index >= count { return points[count - 1] * 2 - points[count - 2] }
            return points[index]
        }

        for segment in 0..<segmentTotal {
            let p0 = point(segment - 1)
            let p1 = point(segment)
            let p2 = point(segment + 1)
            let p3 = point(segment + 2)

            let chord = Vec3.distance(p1, p2)
            let steps = chord < 1e-4 ? 1 : clamp(Int((chord / maximumSampleSpacing).rounded(.up)), 4, 400)

            controlSampleIndices.append(positions.count)
            for step in 0..<steps {
                let t = Float(step) / Float(steps)
                positions.append(Self.catmullRom(p0, p1, p2, p3, t))
                segmentIndices.append(segment)
                segmentFractions.append(t)
            }
        }

        if !isClosed {
            controlSampleIndices.append(positions.count)
            positions.append(points[count - 1])
            segmentIndices.append(max(0, count - 2))
            segmentFractions.append(1)
        }

        var total: Float = 0
        distances = [0]
        for index in 1..<positions.count {
            total += Vec3.distance(positions[index - 1], positions[index])
            distances.append(total)
        }
        if isClosed {
            total += Vec3.distance(positions[positions.count - 1], positions[0])
        }
        length = total
    }

    /// Centripetal Catmull-Rom (Barry-Goldman form) between `p1` and `p2`.
    static func catmullRom(_ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3, _ u: Float) -> Vec3 {
        func step(_ a: Vec3, _ b: Vec3) -> Float {
            max(Vec3.distance(a, b).squareRoot(), 1e-3)
        }
        let t0: Float = 0
        let t1 = t0 + step(p0, p1)
        let t2 = t1 + step(p1, p2)
        let t3 = t2 + step(p2, p3)
        let t = t1 + (t2 - t1) * u

        let a1 = p0 * ((t1 - t) / (t1 - t0)) + p1 * ((t - t0) / (t1 - t0))
        let a2 = p1 * ((t2 - t) / (t2 - t1)) + p2 * ((t - t1) / (t2 - t1))
        let a3 = p2 * ((t3 - t) / (t3 - t2)) + p3 * ((t - t2) / (t3 - t2))
        let b1 = a1 * ((t2 - t) / (t2 - t0)) + a2 * ((t - t0) / (t2 - t0))
        let b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
        return b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1))
    }

    // MARK: Queries

    /// Wraps (closed) or clamps (open) a distance into the valid range.
    public func normalizedDistance(_ distance: Float) -> Float {
        guard length > 0 else { return 0 }
        if closed {
            let wrapped = distance.truncatingRemainder(dividingBy: length)
            return wrapped < 0 ? wrapped + length : wrapped
        }
        return clamp(distance, 0, length)
    }

    /// The index of the sample at or before `distance`, and how far to the next one.
    public func locate(distance: Float) -> (index: Int, fraction: Float) {
        guard positions.count > 1, length > 0 else { return (0, 0) }
        let d = normalizedDistance(distance)

        // Binary search for the last sample whose distance is <= d.
        var low = 0
        var high = positions.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if distances[middle] <= d { low = middle } else { high = middle - 1 }
        }

        let nextDistance: Float
        if low + 1 < positions.count {
            nextDistance = distances[low + 1]
        } else if closed {
            nextDistance = length
        } else {
            return (low, 0)
        }
        let span = nextDistance - distances[low]
        return (low, span > 1e-6 ? clamp((d - distances[low]) / span, 0, 1) : 0)
    }

    /// The index of the sample after `index`, wrapping on a closed curve.
    public func nextIndex(after index: Int) -> Int {
        if index + 1 < positions.count { return index + 1 }
        return closed ? 0 : index
    }

    public func position(atDistance distance: Float) -> Vec3 {
        guard !positions.isEmpty else { return .zero }
        let (index, fraction) = locate(distance: distance)
        return Vec3.lerp(positions[index], positions[nextIndex(after: index)], fraction)
    }

    /// The direction of travel at a sample, smoothed over its neighbours.
    public func tangent(atSample index: Int) -> Vec3 {
        guard positions.count > 1 else { return .forward }
        let previous: Int
        let next: Int
        if closed {
            previous = (index - 1 + positions.count) % positions.count
            next = (index + 1) % positions.count
        } else {
            previous = max(0, index - 1)
            next = min(positions.count - 1, index + 1)
        }
        let direction = (positions[next] - positions[previous]).normalized
        return direction == .zero ? .forward : direction
    }

    public func tangent(atDistance distance: Float) -> Vec3 {
        guard positions.count > 1 else { return .forward }
        let (index, fraction) = locate(distance: distance)
        let a = tangent(atSample: index)
        let b = tangent(atSample: nextIndex(after: index))
        let blended = Vec3.lerp(a, b, fraction).normalized
        return blended == .zero ? a : blended
    }

    /// The distance along the curve where a control point sits.
    public func distanceOfControlPoint(_ index: Int) -> Float {
        guard index >= 0, index < controlSampleIndices.count else { return 0 }
        return distances[controlSampleIndices[index]]
    }
}
