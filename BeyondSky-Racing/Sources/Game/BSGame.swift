/// The game layer: everything specific to *this* game, built on the engine.
///
/// The engine (`BSCore` … `BSRendering`) knows nothing about cars, terrain, or
/// gameplay. This module is where those concepts live, which keeps the engine
/// reusable and makes the game's code read as game code rather than engine code.
///
/// Responsibilities:
/// - World generation: the deterministic, seeded terrain and its scattering.
/// - Vehicle simulation: the arcade driving model and the camera that follows it.
/// - Gameplay systems: the rules, the HUD, and the state that ties them together.
///
/// Layer 6 of the BeyondSky module hierarchy.
public enum BSGameModule {
    /// Semantic version of the game module.
    public static let version = "0.1.0"

    /// The module's position in the layering DAG. A module may import only modules at
    /// strictly lower layers.
    public static let layer = 6
}
