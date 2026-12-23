import Foundation
import Metal
import Testing
@testable import BeyondSky

private let hasGPU = MTLCreateSystemDefaultDevice() != nil

/// Where to write screenshots, if the person running the tests asked for them.
private var snapshotFolder: URL? {
    ProcessInfo.processInfo.environment["BEYONDSKY_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
}

private func writeSnapshot(_ pixels: [UInt8], width: Int, height: Int, name: String) {
    guard let folder = snapshotFolder else { return }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    ImageExport.writePNG(bgra: pixels, width: width, height: height,
                         to: folder.appendingPathComponent("\(name).png"))
}

@Suite("Shader data layout")
struct ShaderLayoutTests {
    @Test func frameUniformsMatchTheShader() {
        // 3 matrices of 64 bytes and 10 vectors of 16 bytes.
        #expect(MemoryLayout<FrameUniforms>.stride == 3 * 64 + 10 * 16)
        #expect(MemoryLayout<FrameUniforms>.offset(of: \.cameraTime) == 192)
    }

    @Test func instanceDataMatchesTheShader() {
        #expect(MemoryLayout<InstanceData>.stride == 80)
        #expect(MemoryLayout<InstanceData>.offset(of: \.tint) == 64)
    }

    @Test func debugVertexMatchesTheShader() {
        #expect(MemoryLayout<DebugVertex>.stride == 32)
        #expect(MemoryLayout<DebugVertex>.offset(of: \.color) == 16)
    }
}

@Suite("Scene renderer", .serialized)
@MainActor
struct SceneRendererTests {
    private func makeRenderer() throws -> SceneRenderer {
        let context = try #require(try RenderContext())
        return try SceneRenderer(context: context)
    }

    @Test(.enabled(if: hasGPU))
    func shadersCompileAndPipelinesBuild() throws {
        _ = try makeRenderer()
    }

    @Test(.enabled(if: hasGPU))
    func emptySceneDrawsOnlySky() throws {
        let renderer = try makeRenderer()
        renderer.environment.waterEnabled = false
        var camera = Camera(position: Vec3(0, 5, 0), target: Vec3(0, 20, -100), aspect: 1)
        camera.update()
        let pixels = try #require(renderer.renderToPixels(width: 64, height: 64, camera: camera))

        // Pixels are BGRA. Looking up at the sky, the picture is not black and the blue
        // channel is not zero.
        let top = pixels[(2 * 64 + 32) * 4 ..< (2 * 64 + 32) * 4 + 3]
        #expect(top.reduce(0) { $0 + Int($1) } > 60)
        #expect(renderer.stats.drawCalls == 1)
    }

    @Test(.enabled(if: hasGPU))
    func sampleMapRendersTerrainRoadAndProps() throws {
        let renderer = try makeRenderer()
        let scene = MapScene(renderer: renderer, document: .sample())

        var camera = Camera(position: Vec3(0, 170, 340), target: Vec3(0, 8, 0),
                            far: 3000, aspect: 16.0 / 9.0)
        camera.update()
        let width = 640
        let height = 360
        let pixels = try #require(renderer.renderToPixels(width: width, height: height, camera: camera, time: 1))
        writeSnapshot(pixels, width: width, height: height, name: "sample-map")

        // A lot of different colours means real geometry was drawn, not a flat fill.
        var colours = Set<UInt32>()
        for index in stride(from: 0, to: pixels.count, by: 4) {
            colours.insert(UInt32(pixels[index]) << 16 | UInt32(pixels[index + 1]) << 8 | UInt32(pixels[index + 2]))
        }
        #expect(colours.count > 500)
        #expect(renderer.stats.triangles > 10_000)
        #expect(renderer.stats.instances > 100)
        _ = scene
    }

    @Test(.enabled(if: hasGPU))
    func debugShapesAppearOnTop() throws {
        let renderer = try makeRenderer()
        renderer.environment.waterEnabled = false
        var camera = Camera(position: Vec3(0, 0, 10), target: .zero, aspect: 1)
        camera.update()

        let red = SIMD4<Float>(1, 0, 0, 1)
        var debug = DebugDraw()
        debug.solidBox(center: .zero, size: Vec3(6, 6, 6), color: red, overlay: true)

        let pixels = try #require(renderer.renderToPixels(width: 64, height: 64, camera: camera, debug: debug))
        let centre = (32 * 64 + 32) * 4
        // BGRA: blue and green are 0, red is full.
        #expect(pixels[centre] == 0)
        #expect(pixels[centre + 1] == 0)
        #expect(pixels[centre + 2] == 255)
    }

    @Test(.enabled(if: hasGPU))
    func terrainEditsUpdateOnlyTheChosenChunks() throws {
        let renderer = try makeRenderer()
        var terrain = TerrainField(size: 200, resolution: 65, baseHeight: 2)
        renderer.setTerrain(terrain)
        terrain.heights[terrain.index(x: 40, z: 10)] = 20
        renderer.updateTerrain(terrain, chunks: [TerrainChunkID(x: 1, z: 0)])

        var camera = Camera(position: Vec3(0, 60, 120), target: .zero, aspect: 1)
        camera.update()
        #expect(renderer.renderToPixels(width: 32, height: 32, camera: camera) != nil)
        #expect(renderer.stats.drawCalls >= 4)
    }
}


@Suite("Imported material rendering", .serialized)
@MainActor
struct ImportedMaterialRenderingTests {
    @Test(.enabled(if: hasGPU))
    func importedBaseColorTextureIsRendered() throws {
        let context = try #require(try RenderContext())
        let renderer = try SceneRenderer(context: context, sampleCount: 1)
        renderer.environment.waterEnabled = false

        let vertices = [
            MeshVertex(position: SIMD3<Float>(-2, -2, 0), normal: SIMD3<Float>(0, 0, 1), uv: SIMD2<Float>(0, 1), color: SIMD4<Float>(1, 1, 1, 1)),
            MeshVertex(position: SIMD3<Float>( 2, -2, 0), normal: SIMD3<Float>(0, 0, 1), uv: SIMD2<Float>(1, 1), color: SIMD4<Float>(1, 1, 1, 1)),
            MeshVertex(position: SIMD3<Float>( 2,  2, 0), normal: SIMD3<Float>(0, 0, 1), uv: SIMD2<Float>(1, 0), color: SIMD4<Float>(1, 1, 1, 1)),
            MeshVertex(position: SIMD3<Float>(-2,  2, 0), normal: SIMD3<Float>(0, 0, 1), uv: SIMD2<Float>(0, 0), color: SIMD4<Float>(1, 1, 1, 1)),
        ]
        let mesh = MeshData(vertices: vertices, indices: [0, 1, 2, 0, 2, 3])
        let texture = ImportedTextureData(width: 1, height: 1, pixels: [255, 30, 20, 255])
        let material = ImportedMaterial(name: "Red", baseColor: SIMD4<Float>(1, 1, 1, 1),
                                        roughness: 0.4, metallic: 0, baseColorTexture: texture)
        let model = ImportedModel(mesh: mesh, submeshes: [ImportedSubmesh(mesh: mesh, material: material)],
                                  partNames: ["Body"], materials: [material], bounds: mesh.bounds)
        renderer.registerImportedModel(model, forAsset: "model:test-red")
        renderer.dynamicObjects = [SceneObject(assetID: "model:test-red", transform: Mat4.identity)]

        var camera = Camera(position: Vec3(0, 0, 8), target: .zero, near: 0.1, far: 100, aspect: 1)
        camera.update()
        let pixels = try #require(renderer.renderToPixels(width: 64, height: 64, camera: camera))
        let center = (32 * 64 + 32) * 4
        // BGRA output: red is the third byte.
        #expect(pixels[center + 2] > pixels[center])
        #expect(renderer.stats.triangles == 2)
    }

    @Test(.enabled(if: hasGPU))
    func submeshTransformsRenderCleanlyOnBuiltinCar() throws {
        let context = try #require(try RenderContext())
        let renderer = try SceneRenderer(context: context, sampleCount: 1)
        renderer.environment.waterEnabled = false

        let rig = VehicleWheelRig.autoDetect(model: ProceduralAssets.importedCarModel(), assetRotation: .identity)
        var wheels = Array(repeating: WheelState(), count: 4)
        wheels[0].spin = 1.0
        wheels[0].steerAngle = 0.4
        let subTransforms = rig.submeshTransforms(wheels: wheels, assetRotation: .identity, assetScale: .one)
        renderer.dynamicObjects = [
            SceneObject(assetID: ProceduralAssets.car, transform: .identity, submeshTransforms: subTransforms)
        ]

        var camera = Camera(position: Vec3(0, 2, 6), target: Vec3(0, 0.6, 0), near: 0.1, far: 100, aspect: 1.5)
        camera.update()
        let pixels = try #require(renderer.renderToPixels(width: 96, height: 64, camera: camera))
        #expect(!pixels.isEmpty)
        #expect(renderer.stats.triangles > 50)
    }
}
