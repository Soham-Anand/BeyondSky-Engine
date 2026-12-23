import BeyondSky

/// A world transform, stored as a component.
///
/// This is the canonical component: it is present on almost every entity, it is
/// written every frame, and it is the archetype column the renderer reads.
struct TransformComponent: Component {
    var position: Vec3 = .zero
    var rotation: Quat = .identity
    var scale: Vec3 = .one

    init() {}
}

/// Marks an entity as a vehicle in the race.
struct VehicleComponent: Component {
    /// The car's index in the grid.
    var index: Int = 0
    /// Whether this is the player's car.
    var isPlayer: Bool = false
    /// Progress along the racing line, in `0...1`.
    var lapProgress: Float = 0
    /// The current lap.
    var lap: Int = 1
    /// The car's speed, in metres per second.
    var speed: Float = 0

    init() {}
}

/// Marks an entity as scenery that is drawn but not simulated.
struct SceneryComponent: Component {
    /// The index of the mesh to draw.
    var meshIndex: Int = 0
    /// The index of the material to draw it with.
    var materialIndex: Int = 0
    /// A per-instance scale factor.
    var variation: Float = 1

    init() {}
}
