/// Draws a 3D scene: sky, terrain, roads, props, water and tool overlays.
///
/// The renderer keeps GPU copies of the map's meshes. The app tells it what changed
/// (`setTerrain`, `setRoads`, `setProps`...) and then asks for a frame with `encode`.
/// All drawing goes into one multisampled pass; the finished picture is resolved into
/// the texture the caller provides.

import Foundation
import Metal
import simd

/// What one frame cost, for the telemetry display.
public struct SceneRenderStats: Sendable, Equatable {
    public var drawCalls = 0
    public var triangles = 0
    public var instances = 0

    public init() {}
}

/// An object drawn for a single frame: a car, a marker model.
public struct SceneObject: Sendable {
    public var assetID: String
    public var variant: Int
    public var transform: Mat4
    public var tint: SIMD4<Float>
    /// Optional local transform overrides per submesh index (applied in model space before `transform`).
    public var submeshTransforms: [Int: Mat4]

    public init(
        assetID: String,
        variant: Int = 0,
        transform: Mat4,
        tint: SIMD4<Float> = SIMD4<Float>(1, 1, 1, 1),
        submeshTransforms: [Int: Mat4] = [:]
    ) {
        self.assetID = assetID
        self.variant = variant
        self.transform = transform
        self.tint = tint
        self.submeshTransforms = submeshTransforms
    }
}

/// The meshes of one road.
public struct RoadRenderItem: Sendable {
    public var id: UUID
    public var surface: MeshData
    public var barriers: MeshData

    public init(id: UUID, surface: MeshData, barriers: MeshData = MeshData()) {
        self.id = id
        self.surface = surface
        self.barriers = barriers
    }
}

// MARK: - Data shared with the shaders

/// Mirrors `Frame` in the shader. Everything is a 4-wide vector or a 4x4 matrix so the
/// Swift and Metal layouts cannot disagree about padding.
struct FrameUniforms {
    var viewProjection: simd_float4x4
    var inverseViewProjection: simd_float4x4
    var lightViewProjection: simd_float4x4
    var cameraTime: SIMD4<Float>
    var sun: SIMD4<Float>
    var sunColorAmbient: SIMD4<Float>
    var skyZenith: SIMD4<Float>
    var skyHorizon: SIMD4<Float>
    var fogColorWater: SIMD4<Float>
    var deepWater: SIMD4<Float>
    var shallowWater: SIMD4<Float>
    var terrain: SIMD4<Float>
    var extra: SIMD4<Float>
}

/// Mirrors `Instance` in the shader.
struct InstanceData {
    var model: simd_float4x4
    var tint: SIMD4<Float>
}

/// Mirrors `Material` in the shader.
struct MaterialUniforms {
    var baseColor: SIMD4<Float>
    /// x roughness, y metallic, z/w reserved
    var properties: SIMD4<Float>
}

@MainActor
public final class SceneRenderer {
    public let context: RenderContext
    /// Samples per pixel for smoothing jagged edges.
    public let sampleCount: Int
    public var environment = EnvironmentSettings()
    /// Objects drawn only this frame. The app refreshes this every frame.
    public var dynamicObjects: [SceneObject] = []
    public private(set) var stats = SceneRenderStats()

    private var device: MTLDevice { context.device }

    // Pipelines
    private let shadowPipeline: MTLRenderPipelineState
    private let shadowCutoutPipeline: MTLRenderPipelineState
    private let skyPipeline: MTLRenderPipelineState
    private let terrainPipeline: MTLRenderPipelineState
    private let roadPipeline: MTLRenderPipelineState
    private let propPipeline: MTLRenderPipelineState
    private let texturedPipeline: MTLRenderPipelineState
    private let texturedCutoutPipeline: MTLRenderPipelineState
    private let texturedTranslucentPipeline: MTLRenderPipelineState
    private let waterPipeline: MTLRenderPipelineState
    private let debugPipeline: MTLRenderPipelineState

    // Depth rules
    private let shadowDepthState: MTLDepthStencilState
    private let opaqueDepth: MTLDepthStencilState
    private let skyDepth: MTLDepthStencilState
    private let readOnlyDepth: MTLDepthStencilState
    private let overlayDepth: MTLDepthStencilState

    // Render targets, rebuilt when the window size changes
    private var multisampleColor: MTLTexture?
    private var depthTexture: MTLTexture?
    private let shadowMap: MTLTexture
    private let shadowSampler: MTLSamplerState
    private static let shadowMapSize = 2048

    // Scene contents
    private var terrainChunks: [TerrainChunkID: GPUMesh] = [:]
    private var heightTexture: MTLTexture
    private var terrainInfo = SIMD4<Float>(0, 0, 0, 0)
    private var roadMeshes: [UUID: (surface: GPUMesh?, barriers: GPUMesh?)] = [:]
    private struct PropGroup {
        var assetID: String
        var variant: Int
        var transforms: [Transform]
        var instances: [InstanceData]
        var spheres: [(center: Vec3, radius: Float)]
    }
    private var propGroups: [PropGroup] = []
    private struct ImportedGPUPart {
        var lods: [GPUMesh] // [LOD0, LOD1?, LOD2?], sorted coarse-last
        var material: ImportedMaterial
        var baseColorTexture: MTLTexture?
        var normalTexture: MTLTexture?

        var primaryMesh: GPUMesh { lods[0] }
    }
    private var importedAssets: [String: [ImportedGPUPart]] = [:]
    private var importedBounds: [String: AABB] = [:]
    private var meshCache: [String: GPUMesh] = [:]
    private var instanceRings: [MTLBuffer] = []
    private var frameIndex = 0
    private let textureSampler: MTLSamplerState
    private var flatNormalTexture: MTLTexture!
    private var flatColorTexture: MTLTexture!
    private let identityInstance: MTLBuffer

    public init(context: RenderContext, sampleCount: Int = 4) throws {
        self.context = context
        let device = context.device
        let samples = device.supportsTextureSampleCount(sampleCount) ? sampleCount : 1
        self.sampleCount = samples

        let library = try context.makeLibrary(source: SceneShaders.source, name: "BeyondSkyScene")

        func pipeline(_ vertex: String, _ fragment: String, blend: Bool, label: String) throws -> MTLRenderPipelineState {
            guard let vertexFunction = library.makeFunction(name: vertex),
                  let fragmentFunction = library.makeFunction(name: fragment) else {
                throw BSError(.notFound, "Shader function missing: \(vertex) / \(fragment)")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunction = vertexFunction
            descriptor.fragmentFunction = fragmentFunction
            descriptor.rasterSampleCount = samples
            descriptor.depthAttachmentPixelFormat = context.depthPixelFormat
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = context.colorPixelFormat
            if blend {
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .sourceAlpha
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            do {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                throw BSError(.deviceFailure, "Could not build pipeline \(label): \(error)")
            }
        }

        func shadowPipe(_ fragment: String?, label: String) throws -> MTLRenderPipelineState {
            guard let vertexFunction = library.makeFunction(name: "vs_shadow") else {
                throw BSError(.notFound, "Shader function missing: vs_shadow")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = label
            descriptor.vertexFunction = vertexFunction
            if let fragment {
                guard let fn = library.makeFunction(name: fragment) else {
                    throw BSError(.notFound, "Shader function missing: \(fragment)")
                }
                descriptor.fragmentFunction = fn
            }
            descriptor.rasterSampleCount = 1
            descriptor.depthAttachmentPixelFormat = .depth32Float
            descriptor.colorAttachments[0].pixelFormat = .invalid
            do {
                return try device.makeRenderPipelineState(descriptor: descriptor)
            } catch {
                throw BSError(.deviceFailure, "Could not build pipeline \(label): \(error)")
            }
        }

        shadowPipeline = try shadowPipe(nil, label: "Shadow")
        shadowCutoutPipeline = try shadowPipe("fs_shadow_cutout", label: "Shadow Cutout")
        skyPipeline = try pipeline("vs_sky", "fs_sky", blend: false, label: "Sky")
        terrainPipeline = try pipeline("vs_mesh", "fs_terrain", blend: false, label: "Terrain")
        roadPipeline = try pipeline("vs_mesh", "fs_road", blend: false, label: "Road")
        propPipeline = try pipeline("vs_mesh", "fs_prop", blend: false, label: "Props")
        texturedPipeline = try pipeline("vs_mesh", "fs_textured", blend: false, label: "Textured Props")
        texturedCutoutPipeline = try pipeline("vs_mesh", "fs_textured_cutout", blend: false, label: "Cutout Props")
        texturedTranslucentPipeline = try pipeline("vs_mesh", "fs_textured", blend: true, label: "Translucent Props")
        waterPipeline = try pipeline("vs_water", "fs_water", blend: true, label: "Water")
        debugPipeline = try pipeline("vs_debug", "fs_debug", blend: true, label: "Debug")

        func depthState(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let descriptor = MTLDepthStencilDescriptor()
            descriptor.depthCompareFunction = compare
            descriptor.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: descriptor) else {
                throw BSError(.deviceFailure, "Could not create a depth state")
            }
            return state
        }
        shadowDepthState = try depthState(.less, write: true)
        opaqueDepth = try depthState(.less, write: true)
        skyDepth = try depthState(.always, write: false)
        readOnlyDepth = try depthState(.lessEqual, write: false)
        overlayDepth = try depthState(.always, write: false)

        let shadowDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: Self.shadowMapSize, height: Self.shadowMapSize, mipmapped: false)
        shadowDesc.usage = [.renderTarget, .shaderRead]
        shadowDesc.storageMode = .private
        guard let shadowMap = device.makeTexture(descriptor: shadowDesc) else {
            throw BSError(.deviceFailure, "Could not create shadow map texture")
        }
        self.shadowMap = shadowMap

        let shadowSamplerDesc = MTLSamplerDescriptor()
        shadowSamplerDesc.minFilter = .linear
        shadowSamplerDesc.magFilter = .linear
        shadowSamplerDesc.compareFunction = .lessEqual
        shadowSamplerDesc.sAddressMode = .clampToEdge
        shadowSamplerDesc.tAddressMode = .clampToEdge
        guard let shadowSampler = device.makeSamplerState(descriptor: shadowSamplerDesc) else {
            throw BSError(.deviceFailure, "Could not create shadow sampler")
        }
        self.shadowSampler = shadowSampler

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .linear
        samplerDescriptor.sAddressMode = .repeat
        samplerDescriptor.tAddressMode = .repeat
        guard let textureSampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw BSError(.deviceFailure, "Could not create the material sampler")
        }
        self.textureSampler = textureSampler
        guard let flatColorTexture = Self.makeTexture(device: device, commandQueue: context.commandQueue,
                                                       data: ImportedTextureData(width: 1, height: 1,
                                                                                  pixels: [255, 255, 255, 255])) else {
            throw BSError(.deviceFailure, "Could not create the default color texture")
        }
        self.flatColorTexture = flatColorTexture
        guard let flatNormalTexture = Self.makeTexture(device: device, commandQueue: context.commandQueue,
                                                       data: ImportedTextureData(width: 1, height: 1,
                                                                                  pixels: [128, 128, 255, 255])) else {
            throw BSError(.deviceFailure, "Could not create the default normal texture")
        }
        self.flatNormalTexture = flatNormalTexture

        var identity = InstanceData(model: Mat4.identity.matrix, tint: SIMD4<Float>(1, 1, 1, 1))
        guard let identityBuffer = device.makeBuffer(bytes: &identity, length: MemoryLayout<InstanceData>.stride,
                                                     options: .storageModeShared) else {
            throw BSError(.deviceFailure, "Could not allocate GPU memory")
        }
        identityInstance = identityBuffer

        guard let empty = SceneRenderer.makeHeightTexture(device: device, size: 2) else {
            throw BSError(.deviceFailure, "Could not allocate the height texture")
        }
        heightTexture = empty
        registerBuiltinCarParts()
    }

    private func registerBuiltinCarParts() {
        let parts = ProceduralAssets.carParts()
        let material = ImportedMaterial(name: "VertexColor", baseColor: SIMD4<Float>(1, 1, 1, 1), roughness: 0.45, metallic: 0.25)
        var gpuParts: [ImportedGPUPart] = []
        var bounds = AABB.empty
        for part in parts {
            if let gpu = GPUMesh(device: device, mesh: part.mesh, label: part.name) {
                gpuParts.append(ImportedGPUPart(lods: [gpu], material: material, baseColorTexture: nil, normalTexture: nil))
                bounds.expand(toInclude: gpu.bounds)
            }
        }
        if !gpuParts.isEmpty {
            importedAssets[ProceduralAssets.car] = gpuParts
            importedBounds[ProceduralAssets.car] = bounds
        }
    }

    // MARK: - Terrain

    /// Replaces the whole terrain (or removes it).
    public func setTerrain(_ terrain: TerrainField?) {
        terrainChunks.removeAll()
        guard let terrain else {
            terrainInfo = .zero
            return
        }
        for chunk in TerrainMeshBuilder.allChunks(for: terrain) {
            rebuild(chunk: chunk, of: terrain)
        }
        uploadHeights(terrain)
    }

    /// Rebuilds only some chunks after an edit.
    public func updateTerrain(_ terrain: TerrainField, chunks: [TerrainChunkID]) {
        if terrainInfo.y != Float(terrain.resolution) || terrainInfo.x != terrain.size {
            setTerrain(terrain)
            return
        }
        for chunk in chunks {
            rebuild(chunk: chunk, of: terrain)
        }
        uploadHeights(terrain)
    }

    private func rebuild(chunk: TerrainChunkID, of terrain: TerrainField) {
        let mesh = TerrainMeshBuilder.buildChunk(terrain, chunk: chunk)
        terrainChunks[chunk] = GPUMesh(device: device, mesh: mesh, label: "Terrain \(chunk.x),\(chunk.z)")
    }

    private func uploadHeights(_ terrain: TerrainField) {
        if heightTexture.width != terrain.resolution || heightTexture.height != terrain.resolution,
           let texture = SceneRenderer.makeHeightTexture(device: device, size: terrain.resolution) {
            heightTexture = texture
        }
        terrain.heights.withUnsafeBytes { bytes in
            heightTexture.replace(
                region: MTLRegionMake2D(0, 0, terrain.resolution, terrain.resolution), mipmapLevel: 0,
                withBytes: bytes.baseAddress!, bytesPerRow: terrain.resolution * MemoryLayout<Float>.stride)
        }
        terrainInfo = SIMD4<Float>(terrain.size, Float(terrain.resolution), terrain.cellSize, 0)
    }

    private static func makeHeightTexture(device: MTLDevice, size: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: size, height: size, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        return device.makeTexture(descriptor: descriptor)
    }

    // MARK: - Roads and props

    public func setRoads(_ items: [RoadRenderItem]) {
        roadMeshes.removeAll()
        for item in items {
            roadMeshes[item.id] = (
                GPUMesh(device: device, mesh: item.surface, label: "Road"),
                GPUMesh(device: device, mesh: item.barriers, label: "Barriers"))
        }
    }

    public func setProps(_ props: [PropObject]) {
        var groups: [String: (assetID: String, variant: Int, transforms: [Transform], instances: [InstanceData], spheres: [(Vec3, Float)])] = [:]
        for prop in props {
            let variant = ProceduralAssets.isBuiltin(prop.assetID) ? ProceduralAssets.variant(forSeed: prop.seed) : 0
            let key = meshKey(assetID: prop.assetID, variant: variant)
            var random = DeterministicRandom(seed: prop.seed)
            let shade = 0.86 + 0.28 * random.nextFloat()
            let instance = InstanceData(model: prop.transform.matrix.matrix,
                                        tint: SIMD4<Float>(shade, shade, shade, 1))
            let sphere = boundingSphere(forAsset: prop.assetID, variant: variant, transform: prop.transform)
            var entry = groups[key] ?? (prop.assetID, variant, [], [], [])
            entry.transforms.append(prop.transform)
            entry.instances.append(instance)
            entry.spheres.append(sphere)
            groups[key] = entry
        }

        propGroups = groups.values.map {
            PropGroup(assetID: $0.assetID, variant: $0.variant, transforms: $0.transforms,
                      instances: $0.instances, spheres: $0.spheres)
        }
    }

    private func boundingSphere(forAsset assetID: String, variant: Int, transform: Transform) -> (center: Vec3, radius: Float) {
        let box: AABB?
        if let imported = importedBounds[assetID] {
            box = imported
        } else if ProceduralAssets.isBuiltin(assetID) {
            box = gpuMesh(assetID: assetID, variant: variant)?.bounds
        } else {
            box = nil
        }
        guard let box, !box.isEmpty else {
            return (transform.position, -1) // unknown bounds: never cull
        }
        let scaledCenter = Vec3(
            box.center.x * transform.scale.x,
            box.center.y * transform.scale.y,
            box.center.z * transform.scale.z
        )
        let worldCenter = transform.position + transform.rotation.rotate(scaledCenter)
        let maxScale = max(abs(transform.scale.x), max(abs(transform.scale.y), abs(transform.scale.z)))
        return (worldCenter, box.halfExtents.length * maxScale)
    }

    /// Registers every material-bearing part of an imported USDZ model. Textures are
    /// converted to Metal textures here, at the GPU boundary, not in the file importer.
    public func registerImportedModel(_ model: ImportedModel, forAsset assetID: String) {
        var parts: [ImportedGPUPart] = []
        for imported in model.submeshes {
            guard let lods = buildLODs(for: imported.mesh, label: assetID) else { continue }
            parts.append(ImportedGPUPart(lods: lods, material: imported.material,
                                         baseColorTexture: makeTexture(imported.material.baseColorTexture),
                                         normalTexture: makeTexture(imported.material.normalTexture)))
        }
        if parts.isEmpty, let lods = buildLODs(for: model.mesh, label: assetID) {
            let material = model.materials.first ?? ImportedMaterial(name: "Default", baseColor: SIMD4<Float>(1, 1, 1, 1), roughness: 0.75, metallic: 0)
            parts = [ImportedGPUPart(lods: lods, material: material,
                                     baseColorTexture: makeTexture(material.baseColorTexture),
                                     normalTexture: makeTexture(material.normalTexture))]
        }
        importedAssets[assetID] = parts
        importedBounds[assetID] = model.bounds
        meshCache.removeValue(forKey: meshKey(assetID: assetID, variant: 0))
        for idx in propGroups.indices where propGroups[idx].assetID == assetID {
            propGroups[idx].spheres = propGroups[idx].transforms.map {
                boundingSphere(forAsset: assetID, variant: propGroups[idx].variant, transform: $0)
            }
        }
    }

    private func buildLODs(for mesh: MeshData, label: String) -> [GPUMesh]? {
        guard let lod0 = GPUMesh(device: device, mesh: mesh, label: label) else { return nil }
        var lods: [GPUMesh] = [lod0]
        if mesh.triangleCount >= 1200 {
            let m1 = mesh.simplified(gridResolution: 20, preserveUVSeams: true, uvBuckets: 4)
            if m1.triangleCount < mesh.triangleCount * 3 / 4,
               let gpu1 = GPUMesh(device: device, mesh: m1, label: "\(label) LOD1") {
                lods.append(gpu1)
            }
            let prevCount = lods.last?.indexCount ?? (mesh.triangleCount * 3)
            let m2 = mesh.simplified(gridResolution: 10, preserveUVSeams: true, uvBuckets: 2)
            if m2.triangleCount < (prevCount / 3) * 3 / 4,
               let gpu2 = GPUMesh(device: device, mesh: m2, label: "\(label) LOD2") {
                lods.append(gpu2)
            }
        }
        return lods
    }

    private func makeTexture(_ data: ImportedTextureData?) -> MTLTexture? {
        Self.makeTexture(device: device, commandQueue: context.commandQueue, data: data)
    }

    private static func makeTexture(device: MTLDevice, commandQueue: MTLCommandQueue,
                                    data: ImportedTextureData?) -> MTLTexture? {
        guard let data, data.pixels.count == data.width * data.height * 4 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb,
                                                                  width: data.width, height: data.height,
                                                                  mipmapped: true)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        data.pixels.withUnsafeBytes { bytes in
            texture.replace(region: MTLRegionMake2D(0, 0, data.width, data.height), mipmapLevel: 0,
                            withBytes: bytes.baseAddress!, bytesPerRow: data.width * 4)
        }
        // A 1×1 texture has only its base mip level. Metal asserts if asked to
        // generate a mip chain that does not exist, which affects the fallback
        // textures used when a USDZ has no image maps.
        guard texture.mipmapLevelCount > 1 else { return texture }
        if let commandBuffer = commandQueue.makeCommandBuffer(),
           let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
        }
        return texture
    }

    /// Registers a single already-built mesh (used by procedural and test assets).
    public func registerMesh(_ mesh: MeshData, forAsset assetID: String) {
        meshCache[meshKey(assetID: assetID, variant: 0)] = GPUMesh(device: device, mesh: mesh, label: assetID)
    }

    private func meshKey(assetID: String, variant: Int) -> String {
        ProceduralAssets.isBuiltin(assetID) ? "\(assetID)#\(variant % ProceduralAssets.variantCount)" : assetID
    }

    /// The GPU mesh for an asset. Built-in assets are made on first use. Unknown
    /// assets get a small placeholder box so a missing model is visible, not silent.
    func gpuMesh(assetID: String, variant: Int) -> GPUMesh? {
        let key = meshKey(assetID: assetID, variant: variant)
        if let cached = meshCache[key] { return cached }

        let mesh: MeshData
        if ProceduralAssets.isBuiltin(assetID), let built = ProceduralAssets.mesh(for: assetID, variant: variant) {
            mesh = built
        } else {
            var builder = MeshBuilder()
            builder.addBox(center: Vec3(0, 0.5, 0), size: .one, color: SIMD4<Float>(0.9, 0.1, 0.8, 1))
            mesh = builder.mesh
        }
        let gpu = GPUMesh(device: device, mesh: mesh, label: key)
        meshCache[key] = gpu
        return gpu
    }

    // MARK: - Frame

    private func ensureTargets(width: Int, height: Int) {
        if let depthTexture, depthTexture.width == width, depthTexture.height == height { return }

        let depth = MTLTextureDescriptor()
        depth.textureType = sampleCount > 1 ? .type2DMultisample : .type2D
        depth.pixelFormat = context.depthPixelFormat
        depth.width = width
        depth.height = height
        depth.sampleCount = sampleCount
        depth.usage = .renderTarget
        depth.storageMode = .private
        depthTexture = device.makeTexture(descriptor: depth)

        if sampleCount > 1 {
            let color = MTLTextureDescriptor()
            color.textureType = .type2DMultisample
            color.pixelFormat = context.colorPixelFormat
            color.width = width
            color.height = height
            color.sampleCount = sampleCount
            color.usage = .renderTarget
            color.storageMode = .private
            multisampleColor = device.makeTexture(descriptor: color)
        } else {
            multisampleColor = nil
        }
    }

    private func makeLightViewProjection(camera: Camera) -> Mat4 {
        let sunDir = environment.sunDirection
        guard sunDir.y > 0.02 else { return .identity }
        let halfExtent: Float = 130
        let forward = Vec3(camera.forward.x, 0, camera.forward.z)
        let forwardFlat = forward.lengthSquared > 1e-4 ? forward.normalized : .forward
        var focus = camera.position + forwardFlat * 55
        // Snap focus to shadow texel increments in light space to prevent shimmering.
        let upRef: Vec3 = abs(sunDir.y) > 0.99 ? .forward : .up
        let lightView = Mat4.lookAt(eye: focus + sunDir * 180, target: focus, up: upRef)
        let texelSize = (halfExtent * 2) / Float(Self.shadowMapSize)
        let focusLS = lightView.transformPoint(focus)
        let snappedLS = Vec3((focusLS.x / texelSize).rounded() * texelSize,
                             (focusLS.y / texelSize).rounded() * texelSize,
                             focusLS.z)
        if let invLight = lightView.inverse {
            focus = invLight.transformPoint(snappedLS)
        }
        let view = Mat4.lookAt(eye: focus + sunDir * 180, target: focus, up: upRef)
        let proj = Mat4.orthographic(left: -halfExtent, right: halfExtent,
                                     bottom: -halfExtent, top: halfExtent,
                                     near: 10, far: 420)
        return proj * view
    }

    private func makeFrameUniforms(camera: Camera, time: Float, lightViewProjection: Mat4) -> FrameUniforms {
        let env = environment
        let inverse = camera.viewProjection.inverse?.matrix ?? Mat4.identity.matrix
        func vec4(_ v: Vec3, _ w: Float) -> SIMD4<Float> { SIMD4<Float>(v.x, v.y, v.z, w) }
        let shadowStrength = env.shadowsEnabled ? clamp(env.shadowStrength, 0, 1) : 0
        let terrainPacked = SIMD4<Float>(terrainInfo.x, terrainInfo.y, terrainInfo.z, shadowStrength)

        return FrameUniforms(
            viewProjection: camera.viewProjection.matrix,
            inverseViewProjection: inverse,
            lightViewProjection: lightViewProjection.matrix,
            cameraTime: vec4(camera.position, time),
            sun: vec4(env.sunDirection, env.sunIntensity),
            sunColorAmbient: vec4(env.sunColor, env.ambientIntensity),
            skyZenith: vec4(env.skyZenithColor, env.exposure),
            skyHorizon: vec4(env.skyHorizonColor, env.fogDensity),
            fogColorWater: vec4(env.fogColor, env.waterLevel),
            deepWater: vec4(env.waterColor, env.waterEnabled ? 1 : 0),
            shallowWater: vec4(env.shallowWaterColor, env.waterWaveAmplitude),
            terrain: terrainPacked,
            extra: SIMD4<Float>(camera.far * 1.2, env.waterFoamWidth, env.waterWaveScale, env.waterWaveSpeed))
    }

    private func makeDebugBuffer(_ vertices: [DebugVertex]) -> MTLBuffer? {
        guard !vertices.isEmpty else { return nil }
        return vertices.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    // MARK: - Culling, LODs & Frame Buffers

    private struct Frustum {
        let planes: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

        /// Extracts 6 inward-pointing normalized planes from a Metal [0, 1] view-projection matrix.
        init(_ vp: Mat4) {
            let c = vp.columns
            let r0 = SIMD4<Float>(c.0.x, c.1.x, c.2.x, c.3.x)
            let r1 = SIMD4<Float>(c.0.y, c.1.y, c.2.y, c.3.y)
            let r2 = SIMD4<Float>(c.0.z, c.1.z, c.2.z, c.3.z)
            let r3 = SIMD4<Float>(c.0.w, c.1.w, c.2.w, c.3.w)

            func norm(_ p: SIMD4<Float>) -> SIMD4<Float> {
                let len = simd_length(SIMD3<Float>(p.x, p.y, p.z))
                return len > 1e-8 ? p / len : SIMD4<Float>(0, 1, 0, 1e6)
            }
            planes = (norm(r3 + r0), norm(r3 - r0), norm(r3 + r1), norm(r3 - r1), norm(r2), norm(r3 - r2))
        }

        func intersects(center: Vec3, radius: Float) -> Bool {
            if radius < 0 { return true }
            let p = center.components
            @inline(__always) func test(_ plane: SIMD4<Float>) -> Bool {
                simd_dot(SIMD3<Float>(plane.x, plane.y, plane.z), p) + plane.w >= -radius
            }
            return test(planes.0) && test(planes.1) && test(planes.2)
                && test(planes.3) && test(planes.4) && test(planes.5)
        }

        func intersects(_ box: AABB) -> Bool {
            guard !box.isEmpty else { return true }
            return intersects(center: box.center, radius: box.halfExtents.length)
        }
    }

    private struct InstanceSlice {
        var offset: Int
        var count: Int
    }

    private struct PreparedImportedDraw {
        var part: ImportedGPUPart
        var mesh: GPUMesh
        var slice: InstanceSlice
    }

    private struct PreparedBuiltinDraw {
        var mesh: GPUMesh
        var slice: InstanceSlice
    }

    private var stagingInstances: [InstanceData] = []
    private var lod0Instances: [InstanceData] = []
    private var lod1Instances: [InstanceData] = []
    private var lod2Instances: [InstanceData] = []

    private func stageInstances(_ instances: [InstanceData]) -> InstanceSlice? {
        guard !instances.isEmpty else { return nil }
        let start = stagingInstances.count
        stagingInstances.append(contentsOf: instances)
        return InstanceSlice(offset: start * MemoryLayout<InstanceData>.stride, count: instances.count)
    }

    private func acquireInstanceBuffer() -> MTLBuffer? {
        let neededBytes = max(1, stagingInstances.count) * MemoryLayout<InstanceData>.stride
        let slot = frameIndex % 4
        frameIndex &+= 1
        while instanceRings.count <= slot {
            instanceRings.append(device.makeBuffer(length: max(neededBytes, 64 * 1024), options: .storageModeShared)!)
        }
        if instanceRings[slot].length < neededBytes {
            let grown = max(neededBytes, instanceRings[slot].length * 2)
            guard let buf = device.makeBuffer(length: grown, options: .storageModeShared) else { return nil }
            instanceRings[slot] = buf
        }
        let buffer = instanceRings[slot]
        if !stagingInstances.isEmpty {
            stagingInstances.withUnsafeBytes { bytes in
                _ = memcpy(buffer.contents(), bytes.baseAddress!, bytes.count)
            }
        }
        return buffer
    }

    private func encodeShadowPass(
        into commandBuffer: MTLCommandBuffer,
        frame: inout FrameUniforms,
        instanceBuffer: MTLBuffer,
        lightFrustum: Frustum,
        shadowBuiltinProps: [PreparedBuiltinDraw],
        shadowImportedProps: [PreparedImportedDraw],
        dynamicImported: [PreparedImportedDraw],
        dynamicBuiltin: [PreparedBuiltinDraw]
    ) {
        let shadowPass = MTLRenderPassDescriptor()
        shadowPass.depthAttachment.texture = shadowMap
        shadowPass.depthAttachment.loadAction = .clear
        shadowPass.depthAttachment.clearDepth = 1.0
        shadowPass.depthAttachment.storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: shadowPass) else { return }
        encoder.label = "ShadowPass"
        encoder.setFrontFacing(.counterClockwise)
        encoder.setDepthStencilState(shadowDepthState)
        encoder.setCullMode(.back)
        encoder.setDepthBias(1.5, slopeScale: 2.0, clamp: 0.02)
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setRenderPipelineState(shadowPipeline)

        for chunk in terrainChunks.values where lightFrustum.intersects(chunk.bounds) {
            drawShadowMesh(chunk, instanceBuffer: identityInstance, offset: 0, count: 1, encoder: encoder)
        }
        for road in roadMeshes.values {
            if let surface = road.surface, lightFrustum.intersects(surface.bounds) {
                drawShadowMesh(surface, instanceBuffer: identityInstance, offset: 0, count: 1, encoder: encoder)
            }
            if let barriers = road.barriers, lightFrustum.intersects(barriers.bounds) {
                drawShadowMesh(barriers, instanceBuffer: identityInstance, offset: 0, count: 1, encoder: encoder)
            }
        }
        for item in shadowBuiltinProps {
            drawShadowMesh(item.mesh, instanceBuffer: instanceBuffer, offset: item.slice.offset, count: item.slice.count, encoder: encoder)
        }
        for item in shadowImportedProps where !item.part.material.isTranslucent {
            drawShadowImported(item.part, mesh: item.mesh, instanceBuffer: instanceBuffer, offset: item.slice.offset, count: item.slice.count, encoder: encoder)
        }
        for item in dynamicImported where !item.part.material.isTranslucent {
            drawShadowImported(item.part, mesh: item.mesh, instanceBuffer: instanceBuffer, offset: item.slice.offset, count: item.slice.count, encoder: encoder)
        }
        for item in dynamicBuiltin {
            drawShadowMesh(item.mesh, instanceBuffer: instanceBuffer, offset: item.slice.offset, count: item.slice.count, encoder: encoder)
        }
        encoder.endEncoding()
    }

    private func drawShadowMesh(_ mesh: GPUMesh, instanceBuffer: MTLBuffer, offset: Int, count: Int,
                                encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(instanceBuffer, offset: offset, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: mesh.indexBuffer, indexBufferOffset: 0, instanceCount: count)
    }

    private func drawShadowImported(_ part: ImportedGPUPart, mesh: GPUMesh, instanceBuffer: MTLBuffer,
                                    offset: Int, count: Int, encoder: MTLRenderCommandEncoder) {
        if part.material.isAlphaCutout {
            encoder.setRenderPipelineState(shadowCutoutPipeline)
            encoder.setCullMode(.none)
            encoder.setFragmentTexture(part.baseColorTexture ?? flatColorTexture, index: 0)
            encoder.setFragmentSamplerState(textureSampler, index: 0)
            let hasNormal: Float = part.normalTexture != nil ? 1.0 : 0.0
            var material = MaterialUniforms(baseColor: part.material.baseColor,
                                            properties: SIMD4<Float>(part.material.roughness, part.material.metallic, part.material.opacity, hasNormal))
            encoder.setFragmentBytes(&material, length: MemoryLayout<MaterialUniforms>.stride, index: 1)
            drawShadowMesh(mesh, instanceBuffer: instanceBuffer, offset: offset, count: count, encoder: encoder)
            encoder.setRenderPipelineState(shadowPipeline)
            encoder.setCullMode(.back)
        } else {
            drawShadowMesh(mesh, instanceBuffer: instanceBuffer, offset: offset, count: count, encoder: encoder)
        }
    }

    /// Records a frame into `commandBuffer`.
    ///
    /// - Parameters:
    ///   - target: where the finished picture goes. Must use the context's colour format.
    ///   - debug: tool shapes to draw on top of the scene.
    public func encode(
        into commandBuffer: MTLCommandBuffer, camera: Camera, target: MTLTexture, time: Float,
        debug: DebugDraw? = nil
    ) {
        ensureTargets(width: target.width, height: target.height)
        guard let depthTexture else { return }
        stats = SceneRenderStats()
        stagingInstances.removeAll(keepingCapacity: true)

        let cameraFrustum = Frustum(camera.viewProjection)
        let lightVP = makeLightViewProjection(camera: camera)
        let lightFrustum = Frustum(lightVP)
        let tanHalfFov = max(tan(camera.fieldOfViewY * 0.5), 0.1)
        let shadowsActive = environment.shadowsEnabled && environment.sunDirection.y > 0.02

        var sceneBuiltinProps: [PreparedBuiltinDraw] = []
        var sceneImportedProps: [PreparedImportedDraw] = []
        var shadowBuiltinProps: [PreparedBuiltinDraw] = []
        var shadowImportedProps: [PreparedImportedDraw] = []

        for group in propGroups {
            if let parts = importedAssets[group.assetID] {
                lod0Instances.removeAll(keepingCapacity: true)
                lod1Instances.removeAll(keepingCapacity: true)
                lod2Instances.removeAll(keepingCapacity: true)

                for i in group.instances.indices {
                    let s = group.spheres[i]
                    guard cameraFrustum.intersects(center: s.center, radius: s.radius) else { continue }
                    if s.radius < 0 {
                        lod0Instances.append(group.instances[i])
                        continue
                    }
                    let dist = max(Vec3.distance(camera.position, s.center), 1)
                    let screenFraction = s.radius / (dist * tanHalfFov)
                    if screenFraction < 0.0022 { continue }
                    if screenFraction >= 0.085 {
                        lod0Instances.append(group.instances[i])
                    } else if screenFraction >= 0.022 {
                        lod1Instances.append(group.instances[i])
                    } else {
                        lod2Instances.append(group.instances[i])
                    }
                }

                let s0 = stageInstances(lod0Instances)
                let s1 = stageInstances(lod1Instances)
                let s2 = stageInstances(lod2Instances)
                for part in parts {
                    if let s0 { sceneImportedProps.append(PreparedImportedDraw(part: part, mesh: part.lods[0], slice: s0)) }
                    if let s1 {
                        let m = part.lods.count >= 2 ? part.lods[1] : part.lods[0]
                        sceneImportedProps.append(PreparedImportedDraw(part: part, mesh: m, slice: s1))
                    }
                    if let s2 {
                        let m = part.lods.last ?? part.lods[0]
                        sceneImportedProps.append(PreparedImportedDraw(part: part, mesh: m, slice: s2))
                    }
                }

                if shadowsActive {
                    lod0Instances.removeAll(keepingCapacity: true)
                    lod1Instances.removeAll(keepingCapacity: true)
                    lod2Instances.removeAll(keepingCapacity: true)
                    for i in group.instances.indices {
                        let s = group.spheres[i]
                        guard lightFrustum.intersects(center: s.center, radius: s.radius) else { continue }
                        let dist = max(Vec3.distance(camera.position, s.center), 1)
                        if s.radius >= 0 && (dist > 145 || (s.radius < 1.1 && dist > 75)) { continue }
                        if dist <= 24 || s.radius < 0 {
                            lod0Instances.append(group.instances[i])
                        } else if dist <= 60 {
                            lod1Instances.append(group.instances[i])
                        } else {
                            lod2Instances.append(group.instances[i])
                        }
                    }
                    let sh0 = stageInstances(lod0Instances)
                    let sh1 = stageInstances(lod1Instances)
                    let sh2 = stageInstances(lod2Instances)
                    for part in parts where !part.material.isTranslucent {
                        if let sh0 { shadowImportedProps.append(PreparedImportedDraw(part: part, mesh: part.lods[0], slice: sh0)) }
                        if let sh1 {
                            let m = part.lods.count >= 2 ? part.lods[1] : part.lods[0]
                            shadowImportedProps.append(PreparedImportedDraw(part: part, mesh: m, slice: sh1))
                        }
                        if let sh2 {
                            let m = part.lods.last ?? part.lods[0]
                            shadowImportedProps.append(PreparedImportedDraw(part: part, mesh: m, slice: sh2))
                        }
                    }
                }
            } else if let mesh = gpuMesh(assetID: group.assetID, variant: group.variant) {
                lod0Instances.removeAll(keepingCapacity: true)
                for i in group.instances.indices {
                    let s = group.spheres[i]
                    guard cameraFrustum.intersects(center: s.center, radius: s.radius) else { continue }
                    if s.radius > 0 {
                        let dist = max(Vec3.distance(camera.position, s.center), 1)
                        if s.radius / (dist * tanHalfFov) < 0.002 { continue }
                    }
                    lod0Instances.append(group.instances[i])
                }
                if let slice = stageInstances(lod0Instances) {
                    sceneBuiltinProps.append(PreparedBuiltinDraw(mesh: mesh, slice: slice))
                }
                if shadowsActive {
                    lod0Instances.removeAll(keepingCapacity: true)
                    for i in group.instances.indices {
                        let s = group.spheres[i]
                        if lightFrustum.intersects(center: s.center, radius: s.radius) {
                            lod0Instances.append(group.instances[i])
                        }
                    }
                    if let slice = stageInstances(lod0Instances) {
                        shadowBuiltinProps.append(PreparedBuiltinDraw(mesh: mesh, slice: slice))
                    }
                }
            }
        }

        var dynamicImported: [PreparedImportedDraw] = []
        var dynamicBuiltin: [PreparedBuiltinDraw] = []
        if !dynamicObjects.isEmpty {
            var grouped: [String: (assetID: String, variant: Int, objects: [SceneObject])] = [:]
            for object in dynamicObjects {
                let key = meshKey(assetID: object.assetID, variant: object.variant)
                grouped[key, default: (object.assetID, object.variant, [])].objects.append(object)
            }
            for (_, group) in grouped {
                if let parts = importedAssets[group.assetID] {
                    let hasSubmeshAnim = group.objects.contains { !$0.submeshTransforms.isEmpty }
                    if !hasSubmeshAnim {
                        let instances = group.objects.map { InstanceData(model: $0.transform.matrix, tint: $0.tint) }
                        if let slice = stageInstances(instances) {
                            for part in parts {
                                dynamicImported.append(PreparedImportedDraw(part: part, mesh: part.primaryMesh, slice: slice))
                            }
                        }
                    } else {
                        let baseInstances = group.objects.map { InstanceData(model: $0.transform.matrix, tint: $0.tint) }
                        let sharedSlice = stageInstances(baseInstances)
                        for (partIndex, part) in parts.enumerated() {
                            let overridesAny = group.objects.contains { $0.submeshTransforms[partIndex] != nil }
                            if !overridesAny, let sharedSlice {
                                dynamicImported.append(PreparedImportedDraw(part: part, mesh: part.primaryMesh, slice: sharedSlice))
                            } else {
                                let partInstances = group.objects.map { obj in
                                    let mat = obj.submeshTransforms[partIndex].map { obj.transform * $0 } ?? obj.transform
                                    return InstanceData(model: mat.matrix, tint: obj.tint)
                                }
                                if let slice = stageInstances(partInstances) {
                                    dynamicImported.append(PreparedImportedDraw(part: part, mesh: part.primaryMesh, slice: slice))
                                }
                            }
                        }
                    }
                } else if let mesh = gpuMesh(assetID: group.assetID, variant: group.variant) {
                    let instances = group.objects.map { InstanceData(model: $0.transform.matrix, tint: $0.tint) }
                    if let slice = stageInstances(instances) {
                        dynamicBuiltin.append(PreparedBuiltinDraw(mesh: mesh, slice: slice))
                    }
                }
            }
        }

        guard let instanceBuffer = acquireInstanceBuffer() else { return }
        var frame = makeFrameUniforms(camera: camera, time: time, lightViewProjection: lightVP)

        if shadowsActive {
            encodeShadowPass(
                into: commandBuffer,
                frame: &frame,
                instanceBuffer: instanceBuffer,
                lightFrustum: lightFrustum,
                shadowBuiltinProps: shadowBuiltinProps,
                shadowImportedProps: shadowImportedProps,
                dynamicImported: dynamicImported,
                dynamicBuiltin: dynamicBuiltin
            )
        }

        let pass = MTLRenderPassDescriptor()
        if let multisampleColor {
            pass.colorAttachments[0].texture = multisampleColor
            pass.colorAttachments[0].resolveTexture = target
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].storeAction = .store
        }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1)
        pass.depthAttachment.texture = depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Scene"

        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        encoder.setFragmentTexture(shadowMap, index: 2)
        encoder.setFragmentSamplerState(shadowSampler, index: 1)
        encoder.setFrontFacing(.counterClockwise)

        // Sky
        encoder.setRenderPipelineState(skyPipeline)
        encoder.setDepthStencilState(skyDepth)
        encoder.setCullMode(.none)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        stats.drawCalls += 1

        // Solid things
        encoder.setDepthStencilState(opaqueDepth)
        encoder.setCullMode(.back)

        encoder.setRenderPipelineState(terrainPipeline)
        for chunk in terrainChunks.values where cameraFrustum.intersects(chunk.bounds) {
            draw(chunk, instanceBuffer: identityInstance, offset: 0, count: 1, encoder: encoder)
        }

        encoder.setRenderPipelineState(roadPipeline)
        for road in roadMeshes.values {
            if let surface = road.surface, cameraFrustum.intersects(surface.bounds) {
                draw(surface, instanceBuffer: identityInstance, offset: 0, count: 1, encoder: encoder)
            }
        }

        encoder.setRenderPipelineState(propPipeline)
        for road in roadMeshes.values {
            if let barriers = road.barriers, cameraFrustum.intersects(barriers.bounds) {
                draw(barriers, instanceBuffer: identityInstance, offset: 0, count: 1, encoder: encoder)
            }
        }
        for item in sceneBuiltinProps {
            draw(item.mesh, instanceBuffer: instanceBuffer, offset: item.slice.offset, count: item.slice.count, encoder: encoder)
        }

        var translucentParts: [PreparedImportedDraw] = []
        for item in sceneImportedProps {
            if item.part.material.isTranslucent {
                translucentParts.append(item)
            } else {
                drawImported(item.part, mesh: item.mesh, instanceBuffer: instanceBuffer,
                             offset: item.slice.offset, count: item.slice.count,
                             translucent: false, encoder: encoder)
            }
        }
        for item in dynamicImported {
            if item.part.material.isTranslucent {
                translucentParts.append(item)
            } else {
                drawImported(item.part, mesh: item.mesh, instanceBuffer: instanceBuffer,
                             offset: item.slice.offset, count: item.slice.count,
                             translucent: false, encoder: encoder)
            }
        }
        if !dynamicBuiltin.isEmpty {
            encoder.setRenderPipelineState(propPipeline)
            encoder.setCullMode(.back)
            for item in dynamicBuiltin {
                draw(item.mesh, instanceBuffer: instanceBuffer, offset: item.slice.offset, count: item.slice.count, encoder: encoder)
            }
        }

        // Water is see-through, so it comes after everything solid.
        if environment.waterEnabled {
            encoder.setRenderPipelineState(waterPipeline)
            encoder.setDepthStencilState(readOnlyDepth)
            encoder.setCullMode(.none)
            encoder.setFragmentTexture(heightTexture, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            stats.drawCalls += 1
            stats.triangles += 2
        }

        // Translucent imported materials (glass, windshields, semi-transparent textures).
        if !translucentParts.isEmpty {
            encoder.setDepthStencilState(readOnlyDepth)
            encoder.setCullMode(.none)
            for item in translucentParts {
                drawImported(item.part, mesh: item.mesh, instanceBuffer: instanceBuffer,
                             offset: item.slice.offset, count: item.slice.count,
                             translucent: true, encoder: encoder)
            }
        }

        if let debug, !debug.isEmpty {
            drawDebug(debug, encoder: encoder)
        }
        encoder.endEncoding()
    }

    private func draw(_ mesh: GPUMesh, instanceBuffer: MTLBuffer, offset: Int, count: Int,
                      encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(instanceBuffer, offset: offset, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: mesh.indexBuffer, indexBufferOffset: 0, instanceCount: count)
        stats.drawCalls += 1
        stats.triangles += mesh.indexCount / 3 * count
        stats.instances += count
    }

    private func drawImported(_ part: ImportedGPUPart, mesh: GPUMesh, instanceBuffer: MTLBuffer,
                              offset: Int, count: Int, translucent: Bool,
                              encoder: MTLRenderCommandEncoder) {
        if translucent {
            encoder.setRenderPipelineState(texturedTranslucentPipeline)
            encoder.setCullMode(.none)
        } else if part.material.isAlphaCutout {
            encoder.setRenderPipelineState(texturedCutoutPipeline)
            encoder.setCullMode(.none)
        } else {
            encoder.setRenderPipelineState(texturedPipeline)
            encoder.setCullMode(.back)
        }
        encoder.setFragmentTexture(part.baseColorTexture ?? flatColorTexture, index: 0)
        encoder.setFragmentTexture(part.normalTexture ?? flatNormalTexture, index: 1)
        encoder.setFragmentSamplerState(textureSampler, index: 0)
        let hasNormal: Float = part.normalTexture != nil ? 1.0 : 0.0
        var material = MaterialUniforms(baseColor: part.material.baseColor,
                                        properties: SIMD4<Float>(part.material.roughness, part.material.metallic, part.material.opacity, hasNormal))
        encoder.setFragmentBytes(&material, length: MemoryLayout<MaterialUniforms>.stride, index: 1)
        encoder.setVertexBuffer(mesh.vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBuffer(instanceBuffer, offset: offset, index: 2)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                      indexBuffer: mesh.indexBuffer, indexBufferOffset: 0, instanceCount: count)
        stats.drawCalls += 1
        stats.triangles += mesh.indexCount / 3 * count
        stats.instances += count
    }

    private func drawDebug(_ debug: DebugDraw, encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(debugPipeline)
        encoder.setCullMode(.none)

        func submit(_ vertices: [DebugVertex], type: MTLPrimitiveType) {
            guard let buffer = makeDebugBuffer(vertices) else { return }
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: type, vertexStart: 0, vertexCount: vertices.count)
            stats.drawCalls += 1
        }

        encoder.setDepthStencilState(readOnlyDepth)
        submit(debug.triangles, type: .triangle)
        submit(debug.lines, type: .line)

        encoder.setDepthStencilState(overlayDepth)
        submit(debug.overlayTriangles, type: .triangle)
        submit(debug.overlayLines, type: .line)
    }

    // MARK: - Offscreen rendering

    /// Renders one frame into memory and returns the pixels (BGRA, 8 bits each, top row
    /// first). Used by tests and screenshots.
    public func renderToPixels(width: Int, height: Int, camera: Camera, time: Float = 0,
                               debug: DebugDraw? = nil) -> [UInt8]? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: context.colorPixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: descriptor),
              let commandBuffer = context.makeCommandBuffer() else { return nil }

        encode(into: commandBuffer, camera: camera, target: texture, time: time, debug: debug)

        if !device.hasUnifiedMemory, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else { return nil }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            texture.getBytes($0.baseAddress!, bytesPerRow: width * 4,
                             from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return pixels
    }
}
