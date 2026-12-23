/// A road as geometry: its curve, its width and banking along the curve, and fast
/// "where is this point relative to the road" queries.

import Foundation

/// The road's coordinate frame at one place along it.
public struct RoadFrame: Sendable, Equatable {
    /// Centre of the driving surface.
    public var position: Vec3
    /// Direction of travel.
    public var forward: Vec3
    /// Points to the right of the direction of travel, tilted by the banking.
    public var right: Vec3
    /// Points up from the road surface, tilted by the banking.
    public var up: Vec3
    /// Full width of the driving surface.
    public var width: Float
    /// Banking in radians.
    public var bank: Float
    /// Distance along the road.
    public var distance: Float
}

/// Where a point is relative to a road.
public struct RoadHit: Sendable, Equatable {
    /// Distance along the road of the closest point.
    public var distanceAlong: Float
    /// Sideways distance from the centre line. Positive is to the right.
    public var lateral: Float
    /// Straight-line distance across the ground to the centre line.
    public var horizontalDistance: Float
    /// Height of the road surface at the point's sideways position.
    public var surfaceHeight: Float
    /// The frame at the closest point.
    public var frame: RoadFrame

    /// Whether the point is over the driving surface.
    public var isOnRoad: Bool { abs(lateral) <= frame.width * 0.5 }
}

public struct RoadGeometry: Sendable {
    public let spline: Spline
    public let closed: Bool
    public let surface: SurfaceKind
    /// Width of the driving surface at each spline sample.
    public private(set) var widths: [Float] = []
    /// Banking at each spline sample.
    public private(set) var banks: [Float] = []

    /// Cells of a lookup grid that lists which samples are nearby.
    private let cellSize: Float = 16
    private var grid: [Int64: [Int32]] = [:]

    public var length: Float { spline.length }
    public var isUsable: Bool { spline.sampleCount >= 2 && spline.length > 0.01 }

    public init(road: RoadObject, maximumSampleSpacing: Float = 2) {
        spline = Spline(points: road.points.map(\.position), closed: road.closed,
                        maximumSampleSpacing: maximumSampleSpacing)
        closed = spline.closed
        surface = road.surface

        let points = road.points
        guard spline.sampleCount > 0, !points.isEmpty else { return }

        for index in 0..<spline.sampleCount {
            let segment = spline.segmentIndices[index]
            let fraction = smoothstep(0, 1, spline.segmentFractions[index])
            let a = points[min(segment, points.count - 1)]
            let b = points[min(spline.closed ? (segment + 1) % points.count : segment + 1,
                               points.count - 1)]
            widths.append(lerp(a.width, b.width, fraction))
            banks.append(lerp(a.bank, b.bank, fraction))
        }

        for index in 0..<spline.sampleCount {
            let position = spline.positions[index]
            grid[cellKey(position.x, position.z), default: []].append(Int32(index))
        }
    }

    private func cellKey(_ x: Float, _ z: Float) -> Int64 {
        key(Int((x / cellSize).rounded(.down)), Int((z / cellSize).rounded(.down)))
    }

    private func key(_ cellX: Int, _ cellZ: Int) -> Int64 {
        (Int64(cellX) << 32) ^ Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: cellZ)))
    }

    // MARK: Frames

    /// Builds a frame from a travel direction, banking, width and position.
    static func makeFrame(position: Vec3, forward rawForward: Vec3, bank: Float, width: Float,
                          distance: Float) -> RoadFrame {
        let forward = rawForward.normalized == .zero ? Vec3.forward : rawForward.normalized
        var right = Vec3.cross(forward, .up)
        if right.lengthSquared < 1e-8 { right = .right }
        right = right.normalized
        let up = Vec3.cross(right, forward).normalized

        // Lean the road: the right edge drops and the left edge rises for positive banking.
        let c = cos(bank)
        let s = sin(bank)
        return RoadFrame(position: position, forward: forward,
                         right: right * c - up * s, up: up * c + right * s,
                         width: width, bank: bank, distance: distance)
    }

    /// The frame at a sample.
    public func frame(atSample index: Int) -> RoadFrame {
        Self.makeFrame(position: spline.positions[index], forward: spline.tangent(atSample: index),
                       bank: banks[index], width: widths[index], distance: spline.distances[index])
    }

    /// The frame at a distance along the road.
    public func frame(atDistance distance: Float) -> RoadFrame {
        guard isUsable else {
            return RoadFrame(position: spline.positions.first ?? .zero, forward: .forward,
                             right: .right, up: .up, width: 9, bank: 0, distance: 0)
        }
        let (index, fraction) = spline.locate(distance: distance)
        let next = spline.nextIndex(after: index)
        return Self.makeFrame(
            position: Vec3.lerp(spline.positions[index], spline.positions[next], fraction),
            forward: Vec3.lerp(spline.tangent(atSample: index), spline.tangent(atSample: next), fraction),
            bank: lerp(banks[index], banks[next], fraction),
            width: lerp(widths[index], widths[next], fraction),
            distance: spline.normalizedDistance(distance))
    }

    // MARK: Nearest point

    /// Finds the closest point on the road centre line to `point` (measured across
    /// the ground) and describes where `point` is relative to it.
    public func nearest(to point: Vec3) -> RoadHit? {
        guard isUsable else { return nil }

        var best: (segment: Int, t: Float, distanceSquared: Float)?

        func consider(_ segment: Int) {
            let a = spline.positions[segment]
            let b = spline.positions[spline.nextIndex(after: segment)]
            let abx = b.x - a.x
            let abz = b.z - a.z
            let lengthSquared = abx * abx + abz * abz
            let t: Float = lengthSquared > 1e-9
                ? clamp(((point.x - a.x) * abx + (point.z - a.z) * abz) / lengthSquared, 0, 1)
                : 0
            let dx = point.x - (a.x + abx * t)
            let dz = point.z - (a.z + abz * t)
            let d2 = dx * dx + dz * dz
            if best == nil || d2 < best!.distanceSquared {
                best = (segment, t, d2)
            }
        }

        let cellX = Int((point.x / cellSize).rounded(.down))
        let cellZ = Int((point.z / cellSize).rounded(.down))
        var found = false
        for dz in -1...1 {
            for dx in -1...1 {
                guard let samples = grid[key(cellX + dx, cellZ + dz)] else { continue }
                for sample in samples {
                    let index = Int(sample)
                    consider(index)
                    consider((index - 1 + spline.sampleCount) % spline.sampleCount)
                    found = true
                }
            }
        }
        if !found {
            // Far from the road: check every segment.
            for index in 0..<spline.sampleCount { consider(index) }
        }

        guard let best else { return nil }

        let segmentCount = spline.sampleCount
        let lastSegment = closed ? segmentCount : segmentCount - 1
        var segment = best.segment
        var t = best.t
        if segment >= lastSegment { segment = lastSegment - 1; t = 1 }

        let next = spline.nextIndex(after: segment)
        let segmentLength = segment + 1 < segmentCount
            ? spline.distances[segment + 1] - spline.distances[segment]
            : spline.length - spline.distances[segment]
        let distance = spline.distances[segment] + segmentLength * t

        let center = Vec3.lerp(spline.positions[segment], spline.positions[next], t)
        let forward = Vec3.lerp(spline.tangent(atSample: segment), spline.tangent(atSample: next), t)
        let frame = Self.makeFrame(
            position: center, forward: forward,
            bank: lerp(banks[segment], banks[next], t),
            width: lerp(widths[segment], widths[next], t),
            distance: spline.normalizedDistance(distance))

        // Signed sideways distance, measured along the ground.
        let flatRight = Vec3(-frame.forward.z, 0, frame.forward.x).normalized
        let lateral = (point.x - center.x) * flatRight.x + (point.z - center.z) * flatRight.z
        let surface = center.y - lateral * tan(frame.bank)

        return RoadHit(distanceAlong: frame.distance, lateral: lateral,
                       horizontalDistance: best.distanceSquared.squareRoot(),
                       surfaceHeight: surface, frame: frame)
    }
}
