import AppKit
import BeyondSky
import Metal
import simd

/// The game's runtime: the world, the renderer, the clock, and the frame loop.
///
/// This is the layer where the engine and the game meet. It owns the engine's
/// services, drives the fixed-step simulation, and renders the frame.
@MainActor
final class GameRuntime: ObservableObject {
    /// The simulation world.
    let world = World()

    /// The circuit the race takes place on.
    private(set) var circuit: Circuit

    /// The race state: laps, positions, timing.
    private(set) var race = RaceState()

    /// Whether the in-race HUD is drawn.
    var isHUDVisible = true

    /// Live engine statistics, read by the telemetry window.
    @Published private(set) var stats = EngineStats()

    private var context: RenderContext?
    private var overlay: OverlayRenderer?
    private var skyPipeline: MTLRenderPipelineState?
    private var clock = FrameClock()
    private var skyUniforms = SkyUniforms()
    private var lastFrameTime: CFTimeInterval = 0

    /// The HUD's display state, updated by the simulation.
    private var hud = RaceHUD()

    init() {
        circuit = Circuit(seed: "BEYONDSKY")
        circuit.generate()
        populateWorld()
    }

    // MARK: - Setup

    /// Wires the runtime to the view and builds the render pipelines.
    func attach(to view: GameView) {
        // The runtime keeps a weak reference to the view it draws into. Without this,
        // `frame()` bails on the first line and nothing ever renders.
        self.view = view

        guard let context = try? RenderContext(device: view.device) else { return }
        self.context = context

        // The overlay needs a glyph atlas, which needs a device.
        guard let atlas = GlyphAtlas(device: context.device) else { return }
        guard let overlay = OverlayRenderer(device: context.device, atlas: atlas) else { return }
        self.overlay = overlay

        // Compile the shader library from the app bundle.
        do {
            let library = try context.makeLibrary(fileNamed: "default", in: .main)
            try configurePipelines(library: library, context: context)
        } catch {
            DiagnosticHub.shared.error("Runtime", "Shader setup failed: \(error)")
        }

        context.setDrawableSize(view.metalLayer.drawableSize)
        lastFrameTime = CACurrentMediaTime()
    }

    private func configurePipelines(library: MTLLibrary, context: RenderContext) throws {
        // The sky pipeline.
        if let vertexFunction = library.makeFunction(name: "bs_sky_vertex"),
           let fragmentFunction = library.makeFunction(name: "bs_sky_fragment") {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.colorAttachments[0].pixelFormat = context.colorPixelFormat

            skyPipeline = try context.device.makeRenderPipelineState(descriptor: descriptor)
        } else {
            DiagnosticHub.shared.error("Runtime", "Sky shader functions not found")
        }

        // The overlay pipeline.
        try overlay?.configure(library: library, pixelFormat: context.colorPixelFormat)
    }

    // MARK: - Frame

    /// Advances the simulation and renders one frame.
    func frame() {
        guard let context, let view = view else { return }

        let now = CACurrentMediaTime()
        let delta = now - lastFrameTime
        lastFrameTime = now

        let steps = clock.advance()
        for _ in 0..<steps {
            simulate(dt: clock.fixedDeltaTime)
        }

        render(context: context, view: view, delta: delta)
        updateStats(delta: delta)
    }

    /// The view the runtime draws into.
    weak var view: GameView?

    // MARK: - Simulation

    private func simulate(dt: Float) {
        race.update(dt: dt)
        hud.update(from: race, world: world)
    }

    // MARK: - Rendering

    private func render(context: RenderContext, view: GameView, delta: CFTimeInterval) {
        guard let drawable = view.metalLayer.nextDrawable(),
              let commandBuffer = context.makeCommandBuffer()
        else {
            return
        }

        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(
            red: 0.043, green: 0.055, blue: 0.098, alpha: 1
        )

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            return
        }

        // The sky.
        if let skyPipeline {
            updateSkyUniforms(delta: delta)
            encoder.setRenderPipelineState(skyPipeline)
            encoder.setFragmentBytes(
                &skyUniforms,
                length: MemoryLayout<SkyUniforms>.stride,
                index: 0
            )
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        // The HUD.
        if isHUDVisible, let overlay {
            let size = view.metalLayer.drawableSize
            overlay.begin(surfaceSize: size)
            hud.draw(into: overlay, in: size)
            overlay.encode(into: encoder)
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func updateSkyUniforms(delta: CFTimeInterval) {
        // A slow orbit of the sun, so the sky visibly changes over a session.
        let elapsed = Float(CACurrentMediaTime())
        let angle = elapsed * 0.02

        let raw = SIMD3<Float>(
            cos(angle) * 0.6,
            max(0.05, sin(angle * 0.6) * 0.5 + 0.18),
            -0.75
        )
        let len = (raw.x * raw.x + raw.y * raw.y + raw.z * raw.z).squareRoot()
        skyUniforms.sunDirection = len > 0 ? raw / len : SIMD3(0, 1, 0)
        skyUniforms.zenithColor = SIMD3(0.055, 0.13, 0.30)
        skyUniforms.horizonColor = SIMD3(0.95, 0.55, 0.28)
        skyUniforms.sunColor = SIMD3(1.0, 0.86, 0.68)
        skyUniforms.sunIntensity = 1.0
        skyUniforms.time = elapsed
        skyUniforms.exposure = 1.0
    }

    // MARK: - Statistics

    private func updateStats(delta: CFTimeInterval) {
        stats.frameTimeMilliseconds = delta * 1000
        stats.framesPerSecond = delta > 0 ? 1 / delta : 0
        stats.entityCount = world.entityCount
        stats.archetypeCount = world.archetypeCount
        stats.simulationTicks = clock.tick
        stats.chunkCount = world.allArchetypes.reduce(0) { $0 + $1.chunkCount }
        stats.update(from: world)

        if let overlay, let view = self.view {
            stats.drawableWidth = Int(view.metalLayer.drawableSize.width)
            stats.drawableHeight = Int(view.metalLayer.drawableSize.height)
            stats.overlayVertexCount = overlay.vertexCount
            stats.overlayDrawCalls = overlay.drawCallCount
            stats.glyphCount = overlay.atlas.glyphCount
        }
    }

    // MARK: - Commands

    func startRace() {
        race.reset(circuit: circuit)
        clock.reset()
    }

    func restartRace() {
        startRace()
    }

    func newSeed() {
        let seed = String(UUID().uuidString.prefix(8)).uppercased()
        circuit = Circuit(seed: seed)
        circuit.generate()
        populateWorld()
        startRace()
    }

    /// Populates the world with the entities the simulation operates on.
    ///
    /// This is a stand-in for the streamed world: the real version will create
    /// hundreds of thousands of instanced objects as the circuit is generated.
    private func populateWorld() {
        let cars = 5
        for index in 0..<cars {
            let entity = world.createEntity()
            var vehicle = VehicleComponent()
            vehicle.index = index
            world.set(vehicle, for: entity)
            world.set(TransformComponent(), for: entity)
        }
    }
}

/// Mirrors the Metal `SkyUniforms` struct.
///
/// The layouts must match exactly, or the sky will render garbage. Both use
/// `float3` members, which are 16-byte aligned in both languages, so the offsets
/// line up.
struct SkyUniforms {
    var sunDirection: SIMD3<Float> = .zero
    var zenithColor: SIMD3<Float> = .zero
    var horizonColor: SIMD3<Float> = .zero
    var sunColor: SIMD3<Float> = .zero
    var sunIntensity: Float = 1
    var time: Float = 0
    var exposure: Float = 1
    var _padding: Float = 0
}
