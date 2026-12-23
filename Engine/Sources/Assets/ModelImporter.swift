/// Loading 3D models from files such as `.usdz`, `.usda` and `.obj`.
///
/// Apple's ModelIO framework reads the file. The importer then flattens every mesh into
/// one `MeshData` with the material's base colour baked into each vertex, which is all
/// the scene renderer needs. Results are cached by file path and modification date.

import Foundation
import ModelIO
import simd

/// Pixel data extracted from an embedded USDZ texture. The renderer uploads this to
/// Metal when the asset is registered; the importer itself stays GPU-free.
public struct ImportedTextureData: Sendable, Equatable {
    public var width: Int
    public var height: Int
    /// RGBA8 pixels, top-left origin.
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

/// How a material's alpha channel should be rendered.
public enum MaterialAlphaMode: Sendable, Equatable {
    case opaque
    case cutout
    case translucent
}

/// The material properties preserved from ModelIO.
public struct ImportedMaterial: Sendable, Equatable {
    public var name: String
    public var baseColor: SIMD4<Float>
    public var roughness: Float
    public var metallic: Float
    public var opacity: Float
    public var alphaMode: MaterialAlphaMode
    public var baseColorTexture: ImportedTextureData?
    public var normalTexture: ImportedTextureData?

    public var hasBaseColorTexture: Bool { baseColorTexture != nil }
    public var hasNormalTexture: Bool { normalTexture != nil }
    public var isTranslucent: Bool { alphaMode == .translucent }
    public var isAlphaCutout: Bool { alphaMode == .cutout }

    public init(name: String, baseColor: SIMD4<Float>, roughness: Float, metallic: Float,
                opacity: Float = 1.0, alphaMode: MaterialAlphaMode = .opaque,
                baseColorTexture: ImportedTextureData? = nil, normalTexture: ImportedTextureData? = nil) {
        self.name = name
        self.baseColor = baseColor
        self.roughness = roughness
        self.metallic = metallic
        self.opacity = opacity
        self.alphaMode = alphaMode
        self.baseColorTexture = baseColorTexture
        self.normalTexture = normalTexture
    }
}

/// One imported submesh and the material applied to it.
public struct ImportedSubmesh: Sendable, Equatable {
    public var name: String
    public var nodePath: String
    public var mesh: MeshData
    public var material: ImportedMaterial
    public var bounds: AABB
    public var pivot: Vec3

    public init(
        name: String = "",
        nodePath: String = "",
        mesh: MeshData,
        material: ImportedMaterial,
        bounds: AABB? = nil,
        pivot: Vec3? = nil
    ) {
        self.name = name
        self.nodePath = nodePath
        self.mesh = mesh
        self.material = material
        let resolvedBounds = bounds ?? mesh.bounds
        self.bounds = resolvedBounds
        self.pivot = pivot ?? resolvedBounds.center
    }
}

/// A model loaded from a file.
public struct ImportedModel: Sendable {
    /// The combined mesh, useful for bounds and simple previews.
    public var mesh: MeshData
    /// Separate material-bearing parts for the renderer.
    public var submeshes: [ImportedSubmesh]
    /// Names of the parts, which is how wheels can be found later.
    public var partNames: [String]
    /// Materials in submesh order.
    public var materials: [ImportedMaterial]
    /// The box around the model, after scaling.
    public var bounds: AABB

    public init(
        mesh: MeshData,
        submeshes: [ImportedSubmesh],
        partNames: [String],
        materials: [ImportedMaterial],
        bounds: AABB
    ) {
        self.mesh = mesh
        self.submeshes = submeshes
        self.partNames = partNames
        self.materials = materials
        self.bounds = bounds
    }
}

public enum ModelImporter {
    public static let supportedExtensions: Set<String> = ["usdz", "usda", "usdc", "usd", "obj"]

    public static func canImport(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var models: [String: (date: Date, model: ImportedModel)] = [:]
    }
    private static let cache = Cache()

    /// Loads a model and makes it sit on the ground (lowest point at y = 0), centred,
    /// facing -Z.
    ///
    /// - Parameter targetLength: if given, the model is scaled so its longest side has
    ///   this length in metres. Useful when a file uses centimetres.
    public static func load(_ url: URL, targetLength: Float? = nil) -> BSResult<ImportedModel, BSError> {
        let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date.distantPast
        let key = "\(url.path)|\(targetLength ?? 0)"
        cache.lock.lock()
        if let cached = cache.models[key], cached.date == date {
            cache.lock.unlock()
            return .success(cached.model)
        }
        cache.lock.unlock()

        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failure(BSError(.notFound, "Model file not found", context: url.path))
        }
        guard canImport(url) else {
            return .failure(BSError(.unsupported, "BeyondSky can't read .\(url.pathExtension) models", context: url.path))
        }

        let asset = MDLAsset(url: url)
        asset.loadTextures()
        var mesh = MeshData()
        var submeshes: [ImportedSubmesh] = []
        var names: [String] = []
        var materials: [ImportedMaterial] = []

        func visit(_ object: MDLObject, parent: Mat4, path: String) {
            var world = parent
            if let transform = object.transform {
                let local = Mat4(matrix: transform.matrix)
                world = transform.resetsTransform ? local : parent * local
            }
            let currentPath = path.isEmpty ? object.name : (object.name.isEmpty ? path : "\(path)/\(object.name)")
            if !object.name.isEmpty { names.append(object.name) }
            if let mdlMesh = object as? MDLMesh {
                append(mdlMesh, name: object.name, nodePath: currentPath,
                       transform: world, startTime: asset.startTime,
                       into: &mesh, submeshes: &submeshes, materials: &materials)
            }
            for child in object.children.objects {
                visit(child, parent: world, path: currentPath)
            }
        }
        for index in 0..<asset.count {
            visit(asset.object(at: index), parent: .identity, path: "")
        }

        guard !mesh.isEmpty else {
            return .failure(BSError(.corruptData, "The model file has no meshes", context: url.path))
        }

        // Centre on X and Z and put the lowest point on the ground.
        var box = mesh.bounds
        var scale: Float = 1
        if let targetLength, targetLength > 0 {
            let longest = max(box.size.x, box.size.y, box.size.z)
            if longest > 1e-6 { scale = targetLength / longest }
        }
        let offset = Vec3(-box.center.x, -box.min.y, -box.center.z)
        normalize(&mesh, offset: offset, scale: scale)
        for index in submeshes.indices {
            normalize(&submeshes[index].mesh, offset: offset, scale: scale)
            let subBox = submeshes[index].mesh.bounds
            submeshes[index].bounds = subBox
            submeshes[index].pivot = subBox.center
        }
        box = mesh.bounds

        let model = ImportedModel(mesh: mesh, submeshes: submeshes, partNames: names, materials: materials, bounds: box)
        cache.lock.lock()
        cache.models[key] = (date, model)
        cache.lock.unlock()
        return .success(model)
    }

    private static func normalize(_ mesh: inout MeshData, offset: Vec3, scale: Float) {
        for index in mesh.vertices.indices {
            let p = (Vec3(mesh.vertices[index].position) + offset) * scale
            mesh.vertices[index].position = p.components
        }
    }

    private static func append(_ mdlMesh: MDLMesh, name: String, nodePath: String,
                               transform: Mat4, startTime: TimeInterval,
                               into mesh: inout MeshData, submeshes: inout [ImportedSubmesh],
                               materials: inout [ImportedMaterial]) {
        if mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal) == nil {
            mdlMesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
        }
        guard let positions = mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition,
                                                          as: .float3),
              let normals = mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
        else { return }
        let uvs = mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2)

        func read3(_ data: MDLVertexAttributeData, _ index: Int) -> SIMD3<Float> {
            let pointer = data.dataStart.advanced(by: index * data.stride).assumingMemoryBound(to: Float.self)
            return SIMD3<Float>(pointer[0], pointer[1], pointer[2])
        }
        func read2(_ data: MDLVertexAttributeData, _ index: Int) -> SIMD2<Float> {
            let pointer = data.dataStart.advanced(by: index * data.stride).assumingMemoryBound(to: Float.self)
            return SIMD2<Float>(pointer[0], pointer[1])
        }

        let normalMatrix = transform.normalMatrix ?? .identity
        let vertexCount = mdlMesh.vertexCount
        let skin = makeSkinContext(for: mdlMesh, startTime: startTime)

        // Pre-transform positions, normals, and UVs once per mesh instead of repeating per submesh.
        var transformedPositions = [SIMD3<Float>]()
        var transformedNormals = [SIMD3<Float>]()
        var flippedUVs = [SIMD2<Float>]()
        transformedPositions.reserveCapacity(vertexCount)
        transformedNormals.reserveCapacity(vertexCount)
        flippedUVs.reserveCapacity(vertexCount)

        for index in 0..<vertexCount {
            var localPos = read3(positions, index)
            var localNorm = read3(normals, index)
            if let skin {
                let m = skin.matrix(forVertex: index)
                let p4 = m * SIMD4<Float>(localPos, 1)
                localPos = SIMD3<Float>(p4.x, p4.y, p4.z)
                let upper = simd_float3x3(
                    SIMD3<Float>(m.columns.0.x, m.columns.0.y, m.columns.0.z),
                    SIMD3<Float>(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                    SIMD3<Float>(m.columns.2.x, m.columns.2.y, m.columns.2.z)
                )
                let nMat = upper.determinant.magnitude > 1e-8 ? upper.inverse.transpose : upper
                localNorm = nMat * localNorm
            }
            let worldPos = transform.transformPoint(Vec3(localPos)).components
            let worldNorm = (normalMatrix * Vec3(localNorm)).normalized.components
            let rawUV = uvs.map { read2($0, index) } ?? .zero
            transformedPositions.append(worldPos)
            transformedNormals.append(worldNorm)
            flippedUVs.append(SIMD2<Float>(rawUV.x, 1.0 - rawUV.y))
        }

        guard let mdlSubmeshes = mdlMesh.submeshes as? [MDLSubmesh] else { return }
        for submesh in mdlSubmeshes {
            guard submesh.geometryType == .triangles else { continue }
            let material = describe(submesh.material)
            materials.append(material)
            let vertexColor = material.baseColor
            // Submesh meshes are rendered with `fs_textured`, which multiplies by
            // `material.baseColor` in the material uniform buffer—keep vertex color
            // white here so `baseColor` is not multiplied twice.
            let submeshVertexColor = SIMD4<Float>(1, 1, 1, 1)
            var partMesh = MeshData()

            // Each submesh gets its own copy of the vertices so it can carry its colour.
            for index in 0..<vertexCount {
                let position = transformedPositions[index]
                let normal = transformedNormals[index]
                let uv = flippedUVs[index]
                mesh.vertices.append(MeshVertex(position: position, normal: normal,
                                                uv: uv, color: vertexColor))
                partMesh.vertices.append(MeshVertex(position: position, normal: normal,
                                                    uv: uv, color: submeshVertexColor))
            }

            let base = UInt32(mesh.vertices.count - vertexCount)
            let indexBuffer = submesh.indexBuffer(asIndexType: .uInt32)
            let map = indexBuffer.map()
            let indices = map.bytes.assumingMemoryBound(to: UInt32.self)
            var localIndices: [UInt32] = []
            localIndices.reserveCapacity(submesh.indexCount)
            for i in 0..<submesh.indexCount {
                let value = indices[i]
                guard value < UInt32(vertexCount) else { continue }
                localIndices.append(value)
                mesh.indices.append(base + value)
            }
            let extra = mesh.indices.count % 3
            if extra != 0 { mesh.indices.removeLast(extra) }
            if localIndices.count % 3 != 0 { localIndices.removeLast(localIndices.count % 3) }
            partMesh.indices = localIndices
            submeshes.append(ImportedSubmesh(name: name, nodePath: nodePath, mesh: partMesh, material: material))
        }
    }

    // MARK: - Skeletal skinning (bind-pose / rest-pose)

    private struct SkinContext {
        var jointMatrices: [simd_float4x4]
        var meshToSkeleton: [Int]
        var jointIndices: MDLVertexAttributeData?
        var jointWeights: MDLVertexAttributeData?

        func matrix(forVertex index: Int) -> simd_float4x4 {
            guard !jointMatrices.isEmpty else { return matrix_identity_float4x4 }
            guard let jointIndices, let jointWeights else {
                return jointMatrices[0]
            }
            let ids = readIndices(jointIndices, vertex: index)
            let weights = readWeights(jointWeights, vertex: index)
            var totalWeight: Float = 0
            var result = simd_float4x4(0)
            for lane in 0..<4 {
                let w = weights[lane]
                guard w > 1e-6 else { continue }
                let localID = Int(ids[lane])
                let skelID = localID < meshToSkeleton.count ? meshToSkeleton[localID] : localID
                guard skelID >= 0 && skelID < jointMatrices.count else { continue }
                result += jointMatrices[skelID] * w
                totalWeight += w
            }
            if totalWeight <= 1e-6 {
                return jointMatrices[0]
            }
            return abs(totalWeight - 1) > 1e-4 ? result * (1 / totalWeight) : result
        }

        private func readIndices(_ data: MDLVertexAttributeData, vertex: Int) -> SIMD4<UInt32> {
            let ptr = data.dataStart.advanced(by: vertex * data.stride)
            switch data.format {
            case .uChar, .char:
                let p = ptr.assumingMemoryBound(to: UInt8.self)
                return SIMD4<UInt32>(UInt32(p[0]), 0, 0, 0)
            case .uChar2, .char2:
                let p = ptr.assumingMemoryBound(to: UInt8.self)
                return SIMD4<UInt32>(UInt32(p[0]), UInt32(p[1]), 0, 0)
            case .uChar3, .char3:
                let p = ptr.assumingMemoryBound(to: UInt8.self)
                return SIMD4<UInt32>(UInt32(p[0]), UInt32(p[1]), UInt32(p[2]), 0)
            case .uChar4, .char4:
                let p = ptr.assumingMemoryBound(to: UInt8.self)
                return SIMD4<UInt32>(UInt32(p[0]), UInt32(p[1]), UInt32(p[2]), UInt32(p[3]))
            case .uShort, .short:
                let p = ptr.assumingMemoryBound(to: UInt16.self)
                return SIMD4<UInt32>(UInt32(p[0]), 0, 0, 0)
            case .uShort2, .short2:
                let p = ptr.assumingMemoryBound(to: UInt16.self)
                return SIMD4<UInt32>(UInt32(p[0]), UInt32(p[1]), 0, 0)
            case .uShort3, .short3:
                let p = ptr.assumingMemoryBound(to: UInt16.self)
                return SIMD4<UInt32>(UInt32(p[0]), UInt32(p[1]), UInt32(p[2]), 0)
            case .uShort4, .short4:
                let p = ptr.assumingMemoryBound(to: UInt16.self)
                return SIMD4<UInt32>(UInt32(p[0]), UInt32(p[1]), UInt32(p[2]), UInt32(p[3]))
            case .uInt, .int:
                let p = ptr.assumingMemoryBound(to: UInt32.self)
                return SIMD4<UInt32>(p[0], 0, 0, 0)
            case .uInt2, .int2:
                let p = ptr.assumingMemoryBound(to: UInt32.self)
                return SIMD4<UInt32>(p[0], p[1], 0, 0)
            case .uInt3, .int3:
                let p = ptr.assumingMemoryBound(to: UInt32.self)
                return SIMD4<UInt32>(p[0], p[1], p[2], 0)
            case .uInt4, .int4:
                let p = ptr.assumingMemoryBound(to: UInt32.self)
                return SIMD4<UInt32>(p[0], p[1], p[2], p[3])
            default:
                return .zero
            }
        }

        private func readWeights(_ data: MDLVertexAttributeData, vertex: Int) -> SIMD4<Float> {
            let ptr = data.dataStart.advanced(by: vertex * data.stride)
            switch data.format {
            case .float:
                let p = ptr.assumingMemoryBound(to: Float.self)
                return SIMD4<Float>(p[0], 0, 0, 0)
            case .float2:
                let p = ptr.assumingMemoryBound(to: Float.self)
                return SIMD4<Float>(p[0], p[1], 0, 0)
            case .float3:
                let p = ptr.assumingMemoryBound(to: Float.self)
                return SIMD4<Float>(p[0], p[1], p[2], 0)
            case .float4:
                let p = ptr.assumingMemoryBound(to: Float.self)
                return SIMD4<Float>(p[0], p[1], p[2], p[3])
            default:
                return SIMD4<Float>(1, 0, 0, 0)
            }
        }
    }

    private static func makeSkinContext(for mdlMesh: MDLMesh, startTime: TimeInterval) -> SkinContext? {
        guard let bind = mdlMesh.components.compactMap({ $0 as? MDLAnimationBindComponent }).first,
              let skeleton = bind.skeleton,
              !skeleton.jointPaths.isEmpty
        else { return nil }

        let jointCount = skeleton.jointPaths.count
        let bindTransforms = skeleton.jointBindTransforms.float4x4Array
        let restTransforms = skeleton.jointRestTransforms.float4x4Array

        // Build local rest transforms, preferring an attached packed joint animation at startTime.
        var localPoses = [simd_float4x4](repeating: matrix_identity_float4x4, count: jointCount)
        var animByPath: [String: simd_float4x4] = [:]
        if let anim = bind.jointAnimation as? MDLPackedJointAnimation {
            let t = anim.translations.float3Array(atTime: startTime)
            let r = anim.rotations.floatQuaternionArray(atTime: startTime)
            let s = anim.scales.float3Array(atTime: startTime)
            for (idx, path) in anim.jointPaths.enumerated() {
                let tv = idx < t.count ? t[idx] : .zero
                let rv = idx < r.count ? r[idx] : simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                let sv = idx < s.count ? s[idx] : SIMD3<Float>(1, 1, 1)
                var trans = matrix_identity_float4x4
                trans.columns.3 = SIMD4<Float>(tv, 1)
                let scale = simd_float4x4(diagonal: SIMD4<Float>(sv, 1))
                animByPath[path] = trans * simd_float4x4(rv) * scale
            }
        }
        for i in 0..<jointCount {
            let path = skeleton.jointPaths[i]
            if let pose = animByPath[path] {
                localPoses[i] = pose
            } else if i < restTransforms.count {
                localPoses[i] = restTransforms[i]
            }
        }

        // Resolve hierarchical skeleton-space pose transforms from joint paths ("parent/child").
        var indexByPath: [String: Int] = [:]
        for (i, path) in skeleton.jointPaths.enumerated() { indexByPath[path] = i }
        var poseWorld = [simd_float4x4?](repeating: nil, count: jointCount)
        func resolveWorld(_ idx: Int) -> simd_float4x4 {
            if let cached = poseWorld[idx] { return cached }
            let path = skeleton.jointPaths[idx]
            let parentPath = (path as NSString).deletingLastPathComponent
            let world: simd_float4x4
            if !parentPath.isEmpty && parentPath != path, let parentIdx = indexByPath[parentPath] {
                world = resolveWorld(parentIdx) * localPoses[idx]
            } else {
                world = localPoses[idx]
            }
            poseWorld[idx] = world
            return world
        }

        let g = bind.geometryBindTransform
        let geomBind = simd_float4x4(columns: (
            SIMD4<Float>(Float(g.columns.0.x), Float(g.columns.0.y), Float(g.columns.0.z), Float(g.columns.0.w)),
            SIMD4<Float>(Float(g.columns.1.x), Float(g.columns.1.y), Float(g.columns.1.z), Float(g.columns.1.w)),
            SIMD4<Float>(Float(g.columns.2.x), Float(g.columns.2.y), Float(g.columns.2.z), Float(g.columns.2.w)),
            SIMD4<Float>(Float(g.columns.3.x), Float(g.columns.3.y), Float(g.columns.3.z), Float(g.columns.3.w))
        ))

        var jointMatrices = [simd_float4x4](repeating: matrix_identity_float4x4, count: jointCount)
        for i in 0..<jointCount {
            let bindM = i < bindTransforms.count ? bindTransforms[i] : matrix_identity_float4x4
            let invBind = bindM.determinant.magnitude > 1e-8 ? bindM.inverse : matrix_identity_float4x4
            jointMatrices[i] = resolveWorld(i) * invBind * geomBind
        }

        let meshJoints = bind.jointPaths ?? []
        let meshToSkeleton: [Int] = meshJoints.isEmpty
            ? Array(0..<jointCount)
            : meshJoints.map { indexByPath[$0] ?? 0 }

        return SkinContext(
            jointMatrices: jointMatrices,
            meshToSkeleton: meshToSkeleton,
            jointIndices: mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeJointIndices),
            jointWeights: mdlMesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeJointWeights)
        )
    }

    /// Turns an embedded or external ModelIO texture into a portable RGBA8 image.
    private static func textureData(_ property: MDLMaterialProperty?) -> ImportedTextureData? {
        guard let texture = property?.textureSamplerValue?.texture else { return nil }
        if let image = texture.imageFromTexture()?.takeUnretainedValue() {
            return rgba8(image: image)
        }
        let dims = texture.dimensions
        let width = Int(dims.x)
        let height = Int(dims.y)
        guard width > 0, height > 0, let data = texture.texelDataWithTopLeftOrigin() else { return nil }
        if data.count == width * height * 4 {
            return ImportedTextureData(width: width, height: height, pixels: [UInt8](data))
        }
        return nil
    }

    private static func rgba8(image: CGImage) -> ImportedTextureData? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Un-premultiply RGB so straight-alpha blending and cutout don't get dark fringes.
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            if a > 0 && a < 255 {
                pixels[i] = UInt8(min(255, (Int(pixels[i]) * 255 + a / 2) / a))
                pixels[i + 1] = UInt8(min(255, (Int(pixels[i + 1]) * 255 + a / 2) / a))
                pixels[i + 2] = UInt8(min(255, (Int(pixels[i + 2]) * 255 + a / 2) / a))
            }
        }
        return ImportedTextureData(width: width, height: height, pixels: pixels)
    }

    /// Folds a separate USDZ opacity texture into the base colour's alpha channel.
    private static func applyOpacityMask(_ mask: ImportedTextureData, to base: ImportedTextureData?) -> ImportedTextureData {
        // When a USD material connects an RGBA texture's `.a` output to `opacity`, ModelIO
        // returns the full RGBA image where the cutout mask is in channel 3 rather than channel 0.
        let maskHasAlpha = stride(from: 3, to: mask.pixels.count, by: 4).contains { mask.pixels[$0] < 250 }
        let maskChannel = maskHasAlpha ? 3 : 0
        guard let base, base.width == mask.width, base.height == mask.height else {
            var out = [UInt8](repeating: 255, count: mask.width * mask.height * 4)
            for i in stride(from: 0, to: out.count, by: 4) {
                out[i + 3] = mask.pixels[i + maskChannel]
            }
            return ImportedTextureData(width: mask.width, height: mask.height, pixels: out)
        }
        var out = base.pixels
        for i in stride(from: 0, to: out.count, by: 4) {
            out[i + 3] = mask.pixels[i + maskChannel]
        }
        return ImportedTextureData(width: base.width, height: base.height, pixels: out)
    }

    private static func classifyAlpha(texture: ImportedTextureData?, opacity: Float, baseAlpha: Float) -> MaterialAlphaMode {
        if opacity < 0.99 || baseAlpha < 0.99 { return .translucent }
        guard let pixels = texture?.pixels else { return .opaque }
        var hasBinaryCutout = false
        var semiTransparentCount = 0
        var totalSampled = 0
        let step = max(1, (pixels.count / 4) / 2048) * 4
        for i in stride(from: 3, to: pixels.count, by: step) {
            let a = pixels[i]
            totalSampled += 1
            if a < 250 {
                if a > 15 { semiTransparentCount += 1 } else { hasBinaryCutout = true }
            }
        }
        if semiTransparentCount > max(2, totalSampled / 32) { return .translucent }
        if hasBinaryCutout || semiTransparentCount > 0 { return .cutout }
        return .opaque
    }

    /// The material's properties, including whether it refers to image textures.
    static func describe(_ material: MDLMaterial?) -> ImportedMaterial {
        var baseTexture = textureData(material?.property(with: .baseColor))
        let opacityProp = material?.property(with: .opacity)
        let opacityTexture = textureData(opacityProp)
        if let opacityTexture {
            baseTexture = applyOpacityMask(opacityTexture, to: baseTexture)
        }
        let scalarOpacity: Float = {
            guard let opacityProp else { return 1.0 }
            switch opacityProp.type {
            case .float: return clamp(opacityProp.floatValue, 0, 1)
            case .float3: return clamp(opacityProp.float3Value.x, 0, 1)
            case .float4: return clamp(opacityProp.float4Value.x, 0, 1)
            default: return 1.0
            }
        }()
        var base = baseTexture != nil ? SIMD4<Float>(1, 1, 1, 1) : baseColor(of: material)
        let alphaMode = classifyAlpha(texture: baseTexture, opacity: scalarOpacity, baseAlpha: base.w)
        base.w *= scalarOpacity
        let roughness = clamp(material?.property(with: .roughness)?.floatValue ?? 0.75, 0, 1)
        let metallic = clamp(material?.property(with: .metallic)?.floatValue ?? 0, 0, 1)
        let normalTexture = textureData(material?.property(with: .tangentSpaceNormal))
        return ImportedMaterial(name: material?.name ?? "Default", baseColor: base,
                                roughness: roughness, metallic: metallic,
                                opacity: scalarOpacity, alphaMode: alphaMode,
                                baseColorTexture: baseTexture, normalTexture: normalTexture)
    }

    /// The material's base colour, or light grey.
    static func baseColor(of material: MDLMaterial?) -> SIMD4<Float> {
        guard let property = material?.property(with: .baseColor) else {
            return SIMD4<Float>(0.8, 0.8, 0.8, 1)
        }
        switch property.type {
        case .float3:
            let c = property.float3Value
            return SIMD4<Float>(c.x, c.y, c.z, 1)
        case .float4:
            return property.float4Value
        case .color:
            if let raw = property.color {
                let srgbSpace = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
                let converted = raw.converted(to: srgbSpace, intent: .defaultIntent, options: nil) ?? raw
                if let components = converted.components {
                    if converted.numberOfComponents >= 3 {
                        return SIMD4<Float>(Float(components[0]), Float(components[1]), Float(components[2]), 1)
                    } else if converted.numberOfComponents >= 1 {
                        let v = Float(components[0])
                        return SIMD4<Float>(v, v, v, 1)
                    }
                }
            }
            return SIMD4<Float>(0.8, 0.8, 0.8, 1)
        default:
            // Textured materials: white multiplier lets the texture provide the full albedo.
            return SIMD4<Float>(1, 1, 1, 1)
        }
    }
}
