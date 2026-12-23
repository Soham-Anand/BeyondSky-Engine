/// How vehicles see the ground.
///
/// The physics never looks at maps directly. It asks a `SurfaceQuery`: "what is the
/// ground like at this spot?" A map answers from its terrain and roads; a test can
/// answer with a flat plane. That keeps the vehicle code reusable for any vehicle game.

import Foundation

/// What the ground is made of, which decides how much grip tyres get.
public enum SurfaceKind: Int, Sendable, Codable, CaseIterable {
    case road
    case grass
    case rock
    case sand
    case dirt
    case water

    /// A short label suitable for telemetry and editor panels.
    public var name: String {
        switch self {
        case .road: "road"
        case .grass: "grass"
        case .rock: "rock"
        case .sand: "sand"
        case .dirt: "dirt"
        case .water: "water"
        }
    }

    /// How well tyres grip, compared with tarmac.
    public var grip: Float {
        switch self {
        case .road: 1.0
        case .rock: 0.85
        case .dirt: 0.7
        case .grass: 0.55
        case .sand: 0.45
        case .water: 0.35
        }
    }
}

/// The ground at one spot.
public struct SurfaceSample: Sendable, Equatable {
    /// The spot that was sampled.
    public var x: Float
    public var z: Float
    public var height: Float
    public var normal: Vec3
    public var kind: SurfaceKind
    /// Grip multiplier. Usually `kind.grip`, but a test can override it.
    public var grip: Float

    public init(x: Float, z: Float, height: Float, normal: Vec3 = .up, kind: SurfaceKind = .road,
                grip: Float? = nil) {
        self.x = x
        self.z = z
        self.height = height
        self.normal = normal
        self.kind = kind
        self.grip = grip ?? kind.grip
    }
}

public protocol SurfaceQuery: Sendable {
    /// The ground at (x, z). `nearY` is where the asker is, so a surface with bridges
    /// or tunnels could pick the right layer.
    func sample(x: Float, z: Float, nearY: Float) -> SurfaceSample
}

/// A flat plane, for tests and empty maps.
public struct FlatSurface: SurfaceQuery {
    public var height: Float
    public var kind: SurfaceKind
    public var gripOverride: Float?

    public init(height: Float = 0, kind: SurfaceKind = .road, grip: Float? = nil) {
        self.height = height
        self.kind = kind
        self.gripOverride = grip
    }

    public func sample(x: Float, z: Float, nearY: Float) -> SurfaceSample {
        SurfaceSample(x: x, z: z, height: height, normal: .up, kind: kind, grip: gripOverride)
    }
}

/// The ground of a map: its terrain, with roads laid on top.
public struct MapSurface: SurfaceQuery {
    public let terrain: TerrainField?
    public let roads: [RoadGeometry]
    public let waterLevel: Float?

    public init(terrain: TerrainField?, roads: [RoadGeometry], waterLevel: Float? = nil) {
        self.terrain = terrain
        self.roads = roads
        self.waterLevel = waterLevel
    }

    public init(document: MapDocument, roads: [RoadGeometry]) {
        self.init(terrain: document.terrain, roads: roads,
                  waterLevel: document.environment.waterEnabled ? document.environment.waterLevel : nil)
    }

    public func sample(x: Float, z: Float, nearY: Float) -> SurfaceSample {
        let probe = Vec3(x, nearY, z)

        // A road wins if the point is over its driving surface (plus a small kerb) and
        // the road is close to the asker's height.
        var best: (hit: RoadHit, roadSurface: SurfaceKind, error: Float)?
        for road in roads {
            guard let hit = road.nearest(to: probe), abs(hit.lateral) <= hit.frame.width * 0.5 + 0.3 else { continue }
            let error = abs(hit.surfaceHeight - nearY)
            if best == nil || error < best!.error { best = (hit, road.surface, error) }
        }
        if let best {
            // Compacted gravel rally tracks (`dirt`/`rock`) keep snappy controlled slide (`0.82`)
            // compared to loose un-packed terrain off the road (`0.55–0.70`).
            let roadGrip: Float = best.roadSurface == .road ? 1.0 : max(0.82, best.roadSurface.grip)
            return SurfaceSample(x: x, z: z, height: best.hit.surfaceHeight + RoadMeshBuilder.surfaceLift,
                                 normal: best.hit.frame.up, kind: best.roadSurface, grip: roadGrip)
        }

        guard let terrain else {
            return SurfaceSample(x: x, z: z, height: 0, normal: .up, kind: .grass)
        }

        let height = terrain.height(x: x, z: z)
        var kind: SurfaceKind
        switch terrain.dominantLayer(x: x, z: z) {
        case .grass: kind = .grass
        case .rock: kind = .rock
        case .sand: kind = .sand
        case .dirt: kind = .dirt
        }
        if let waterLevel, height < waterLevel { kind = .water }
        return SurfaceSample(x: x, z: z, height: height, normal: terrain.normal(x: x, z: z), kind: kind)
    }
}
