/// Everything in a map.
///
/// A `MapDocument` is plain data. The editor edits it, `MapStore` saves and loads it,
/// and `MapInstantiator` turns it into a running scene. Every object has a UUID so
/// the editor can refer to it across edits, undo and redo.

import Foundation

// MARK: - Environment

/// Sky, sun, fog and water.
public struct EnvironmentSettings: Codable, Sendable, Equatable {
    /// Compass direction of the sun, in degrees.
    public var sunYawDegrees: Float = 215
    /// Height of the sun above the horizon, in degrees.
    public var sunElevationDegrees: Float = 18
    public var sunColor: Vec3 = Vec3(1.0, 0.80, 0.58)
    public var sunIntensity: Float = 3.2
    public var skyZenithColor: Vec3 = Vec3(0.10, 0.22, 0.48)
    public var skyHorizonColor: Vec3 = Vec3(0.96, 0.62, 0.40)
    public var ambientIntensity: Float = 0.55
    public var fogColor: Vec3 = Vec3(0.86, 0.66, 0.52)
    public var fogDensity: Float = 0.0005
    public var exposure: Float = 1.0
    public var shadowsEnabled: Bool = true
    public var shadowStrength: Float = 0.85
    public var waterEnabled: Bool = true
    public var waterLevel: Float = 0
    public var waterColor: Vec3 = Vec3(0.02, 0.18, 0.28)
    public var shallowWaterColor: Vec3 = Vec3(0.18, 0.55, 0.58)
    /// Wave height in metres.
    public var waterWaveAmplitude: Float = 0.18
    /// Wave length scale. Larger values make broader swells.
    public var waterWaveScale: Float = 0.35
    /// Animation speed multiplier.
    public var waterWaveSpeed: Float = 1.0
    /// Width of the foamy shoreline band in metres.
    public var waterFoamWidth: Float = 1.8

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EnvironmentSettings()
        sunYawDegrees = try c.decodeIfPresent(Float.self, forKey: .sunYawDegrees) ?? d.sunYawDegrees
        sunElevationDegrees = try c.decodeIfPresent(Float.self, forKey: .sunElevationDegrees) ?? d.sunElevationDegrees
        sunColor = try c.decodeIfPresent(Vec3.self, forKey: .sunColor) ?? d.sunColor
        sunIntensity = try c.decodeIfPresent(Float.self, forKey: .sunIntensity) ?? d.sunIntensity
        skyZenithColor = try c.decodeIfPresent(Vec3.self, forKey: .skyZenithColor) ?? d.skyZenithColor
        skyHorizonColor = try c.decodeIfPresent(Vec3.self, forKey: .skyHorizonColor) ?? d.skyHorizonColor
        ambientIntensity = try c.decodeIfPresent(Float.self, forKey: .ambientIntensity) ?? d.ambientIntensity
        fogColor = try c.decodeIfPresent(Vec3.self, forKey: .fogColor) ?? d.fogColor
        fogDensity = try c.decodeIfPresent(Float.self, forKey: .fogDensity) ?? d.fogDensity
        exposure = try c.decodeIfPresent(Float.self, forKey: .exposure) ?? d.exposure
        shadowsEnabled = try c.decodeIfPresent(Bool.self, forKey: .shadowsEnabled) ?? d.shadowsEnabled
        shadowStrength = try c.decodeIfPresent(Float.self, forKey: .shadowStrength) ?? d.shadowStrength
        waterEnabled = try c.decodeIfPresent(Bool.self, forKey: .waterEnabled) ?? d.waterEnabled
        waterLevel = try c.decodeIfPresent(Float.self, forKey: .waterLevel) ?? d.waterLevel
        waterColor = try c.decodeIfPresent(Vec3.self, forKey: .waterColor) ?? d.waterColor
        shallowWaterColor = try c.decodeIfPresent(Vec3.self, forKey: .shallowWaterColor) ?? d.shallowWaterColor
        waterWaveAmplitude = try c.decodeIfPresent(Float.self, forKey: .waterWaveAmplitude) ?? d.waterWaveAmplitude
        waterWaveScale = try c.decodeIfPresent(Float.self, forKey: .waterWaveScale) ?? d.waterWaveScale
        waterWaveSpeed = try c.decodeIfPresent(Float.self, forKey: .waterWaveSpeed) ?? d.waterWaveSpeed
        waterFoamWidth = try c.decodeIfPresent(Float.self, forKey: .waterFoamWidth) ?? d.waterFoamWidth
    }

    /// The unit vector that points from the scene towards the sun.
    public var sunDirection: Vec3 {
        let yaw = sunYawDegrees.degreesToRadians
        let elevation = sunElevationDegrees.degreesToRadians
        return Vec3(cos(elevation) * sin(yaw), sin(elevation), cos(elevation) * cos(yaw)).normalized
    }
}

// MARK: - Roads

/// One control point of a road.
public struct RoadPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var position: Vec3
    /// Full width of the driving surface here, in metres.
    public var width: Float
    /// Banking in radians. Positive leans the road to the right (left edge higher).
    public var bank: Float

    public init(id: UUID = UUID(), position: Vec3, width: Float = 9, bank: Float = 0) {
        self.id = id
        self.position = position
        self.width = width
        self.bank = bank
    }
}

/// A road: a smooth curve through its points.
public struct RoadObject: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var points: [RoadPoint]
    /// Whether the last point connects back to the first.
    public var closed: Bool
    /// Whether guard rails are generated along both edges.
    public var barriers: Bool
    /// Flat margin beside the road, in metres, that the terrain is levelled to.
    public var shoulder: Float
    /// Surface material & physics type (`.road` for tarmac, `.dirt` or `.rock` for gravel trails).
    public var surface: SurfaceKind

    public init(id: UUID = UUID(), name: String = "Road", points: [RoadPoint] = [],
                closed: Bool = false, barriers: Bool = false, shoulder: Float = 3,
                surface: SurfaceKind = .road) {
        self.id = id
        self.name = name
        self.points = points
        self.closed = closed
        self.barriers = barriers
        self.shoulder = shoulder
        self.surface = surface
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, points, closed, barriers, shoulder, surface
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        points = try c.decode([RoadPoint].self, forKey: .points)
        closed = try c.decode(Bool.self, forKey: .closed)
        barriers = try c.decode(Bool.self, forKey: .barriers)
        shoulder = try c.decode(Float.self, forKey: .shoulder)
        surface = try c.decodeIfPresent(SurfaceKind.self, forKey: .surface) ?? .road
    }
}

// MARK: - Props and scatter

/// A single placed object, such as a rock or a tree.
public struct PropObject: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// Which asset to draw: `builtin:rock`, `builtin:pine`, or `model:Models/car.usdz`.
    public var assetID: String
    public var transform: Transform
    /// Seed for the small random variations (shape and colour).
    public var seed: UInt64

    public init(id: UUID = UUID(), assetID: String, transform: Transform = .identity, seed: UInt64 = 1) {
        self.id = id
        self.assetID = assetID
        self.transform = transform
        self.seed = seed
    }
}

/// Saved settings for the foliage brush.
public struct ScatterLayer: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var assetID: String
    /// Objects per 100 square metres.
    public var density: Float
    /// Smallest distance between two objects, in metres.
    public var minimumSpacing: Float
    public var minimumScale: Float
    public var maximumScale: Float
    /// Whether objects tilt to match the ground.
    public var alignToSlope: Bool
    /// Steepest slope that gets objects, in degrees.
    public var maximumSlopeDegrees: Float

    public init(id: UUID = UUID(), name: String = "Layer", assetID: String = "builtin:rock",
                density: Float = 6, minimumSpacing: Float = 2.5,
                minimumScale: Float = 0.8, maximumScale: Float = 1.4,
                alignToSlope: Bool = false, maximumSlopeDegrees: Float = 40) {
        self.id = id
        self.name = name
        self.assetID = assetID
        self.density = density
        self.minimumSpacing = minimumSpacing
        self.minimumScale = minimumScale
        self.maximumScale = maximumScale
        self.alignToSlope = alignToSlope
        self.maximumSlopeDegrees = maximumSlopeDegrees
    }
}

// MARK: - Gameplay markers

/// Where a car starts.
public struct SpawnPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var position: Vec3
    /// Facing, as a heading in radians (see `Quat.heading`).
    public var heading: Float

    public init(id: UUID = UUID(), name: String = "Spawn", position: Vec3 = .zero, heading: Float = 0) {
        self.id = id
        self.name = name
        self.position = position
        self.heading = heading
    }
}

/// A gate across the road that cars must pass through, in order.
public struct Checkpoint: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var position: Vec3
    public var heading: Float
    /// Gate width in metres.
    public var width: Float

    public init(id: UUID = UUID(), position: Vec3 = .zero, heading: Float = 0, width: Float = 12) {
        self.id = id
        self.position = position
        self.heading = heading
        self.width = width
    }
}

/// A named camera position, for replays and cut scenes.
public struct CameraPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var position: Vec3
    public var target: Vec3

    public init(id: UUID = UUID(), name: String = "Camera", position: Vec3 = Vec3(0, 5, 0), target: Vec3 = .zero) {
        self.id = id
        self.name = name
        self.position = position
        self.target = target
    }
}

/// A box that tells the game when something enters it.
public struct TriggerZone: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var tag: String
    public var position: Vec3
    public var heading: Float
    /// Full size of the box.
    public var size: Vec3

    public init(id: UUID = UUID(), name: String = "Trigger", tag: String = "", position: Vec3 = .zero,
                heading: Float = 0, size: Vec3 = Vec3(10, 6, 10)) {
        self.id = id
        self.name = name
        self.tag = tag
        self.position = position
        self.heading = heading
        self.size = size
    }
}

/// Settings for the line AI drivers follow along a road.
public struct RacingLine: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    /// The road this line follows.
    public var roadID: UUID
    /// Distance between samples along the road, in metres.
    public var spacing: Float
    /// Sideways shift at each sample in metres (positive is right). Empty means the
    /// builder chooses the offsets automatically.
    public var offsets: [Float]

    public init(id: UUID = UUID(), name: String = "Racing Line", roadID: UUID,
                spacing: Float = 6, offsets: [Float] = []) {
        self.id = id
        self.name = name
        self.roadID = roadID
        self.spacing = spacing
        self.offsets = offsets
    }
}

// MARK: - The document

public struct MapDocument: Sendable, Equatable {
    /// The file format version this build writes.
    public static let currentVersion = 1

    public var formatVersion: Int = MapDocument.currentVersion
    public var name: String
    public var environment: EnvironmentSettings
    public var terrain: TerrainField?
    public var roads: [RoadObject]
    public var props: [PropObject]
    public var scatterLayers: [ScatterLayer]
    public var spawnPoints: [SpawnPoint]
    public var checkpoints: [Checkpoint]
    public var cameraPoints: [CameraPoint]
    public var triggerZones: [TriggerZone]
    public var racingLines: [RacingLine]

    public init(name: String = "Untitled") {
        self.name = name
        environment = EnvironmentSettings()
        terrain = nil
        roads = []
        props = []
        scatterLayers = []
        spawnPoints = []
        checkpoints = []
        cameraPoints = []
        triggerZones = []
        racingLines = []
    }

    /// The road with an id, if there is one.
    public func road(withID id: UUID) -> RoadObject? {
        roads.first { $0.id == id }
    }
}

// MARK: - JSON

/// What the JSON says about the terrain. The numbers themselves live in separate
/// binary files next to `map.json`.
struct TerrainHeader: Codable, Equatable {
    var size: Float
    var resolution: Int
}

extension MapDocument: Codable {
    private enum CodingKeys: String, CodingKey {
        case formatVersion, name, environment, terrain, roads, props, scatterLayers
        case spawnPoints, checkpoints, cameraPoints, triggerZones, racingLines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try container.decode(Int.self, forKey: .formatVersion)
        name = try container.decode(String.self, forKey: .name)
        environment = try container.decode(EnvironmentSettings.self, forKey: .environment)
        // The header only; MapStore fills in the real numbers from the binary files.
        if let header = try container.decodeIfPresent(TerrainHeader.self, forKey: .terrain),
           header.resolution >= 2, header.resolution <= 4097, header.size > 0 {
            terrain = TerrainField(size: header.size, resolution: header.resolution)
        } else {
            terrain = nil
        }
        roads = try container.decode([RoadObject].self, forKey: .roads)
        props = try container.decode([PropObject].self, forKey: .props)
        scatterLayers = try container.decode([ScatterLayer].self, forKey: .scatterLayers)
        spawnPoints = try container.decode([SpawnPoint].self, forKey: .spawnPoints)
        checkpoints = try container.decode([Checkpoint].self, forKey: .checkpoints)
        cameraPoints = try container.decode([CameraPoint].self, forKey: .cameraPoints)
        triggerZones = try container.decode([TriggerZone].self, forKey: .triggerZones)
        racingLines = try container.decode([RacingLine].self, forKey: .racingLines)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(formatVersion, forKey: .formatVersion)
        try container.encode(name, forKey: .name)
        try container.encode(environment, forKey: .environment)
        if let terrain {
            try container.encode(TerrainHeader(size: terrain.size, resolution: terrain.resolution),
                                 forKey: .terrain)
        }
        try container.encode(roads, forKey: .roads)
        try container.encode(props, forKey: .props)
        try container.encode(scatterLayers, forKey: .scatterLayers)
        try container.encode(spawnPoints, forKey: .spawnPoints)
        try container.encode(checkpoints, forKey: .checkpoints)
        try container.encode(cameraPoints, forKey: .cameraPoints)
        try container.encode(triggerZones, forKey: .triggerZones)
        try container.encode(racingLines, forKey: .racingLines)
    }
}
