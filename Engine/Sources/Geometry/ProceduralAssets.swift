/// Scenery that the engine draws from code, so a project needs no model files.
///
/// Each asset has a few slightly different variants. A prop picks its variant from its
/// seed, so a forest does not look like one tree stamped over and over, while all
/// trees of one variant can still be drawn together in a single instanced draw call.

import Foundation

public enum ProceduralAssets {
    public static let rock = "builtin:rock"
    public static let pine = "builtin:pine"
    public static let palm = "builtin:palm"
    public static let barrier = "builtin:barrier"
    public static let cone = "builtin:cone"
    public static let sign = "builtin:sign"
    public static let arch = "builtin:arch"
    public static let car = "builtin:car"

    /// Everything the Content Browser lists, in order.
    public static let all: [String] = [rock, pine, palm, barrier, cone, sign, arch, car]

    /// How many shape variants each asset has.
    public static let variantCount = 4

    public static func isBuiltin(_ assetID: String) -> Bool {
        assetID.hasPrefix("builtin:")
    }

    public static func displayName(_ assetID: String) -> String {
        switch assetID {
        case rock: "Rock"
        case pine: "Pine Tree"
        case palm: "Palm Tree"
        case barrier: "Concrete Barrier"
        case cone: "Traffic Cone"
        case sign: "Road Sign"
        case arch: "Checkpoint Arch"
        case car: "Test Car"
        default: assetID.split(separator: "/").last.map(String.init) ?? assetID
        }
    }

    /// Which variant a prop with this seed uses.
    public static func variant(forSeed seed: UInt64) -> Int {
        Int(seed % UInt64(variantCount))
    }

    /// The mesh for an asset, or nil if the id is not a built-in asset.
    public static func mesh(for assetID: String, variant: Int = 0) -> MeshData? {
        let index = ((variant % variantCount) + variantCount) % variantCount
        var random = DeterministicRandom(seed: "\(assetID)#\(index)")
        switch assetID {
        case rock: return makeRock(&random)
        case pine: return makePine(&random)
        case palm: return makePalm(&random)
        case barrier: return makeBarrier()
        case cone: return makeCone()
        case sign: return makeSign()
        case arch: return makeArch()
        case car: return makeCar()
        default: return nil
        }
    }

    // MARK: Shapes

    private static func makeRock(_ random: inout DeterministicRandom) -> MeshData {
        var builder = MeshBuilder()
        let grey = random.nextFloat(in: 0.36...0.5)
        let color = SIMD4<Float>(grey, grey * 0.97, grey * 0.92, 1)

        // Draw all the random numbers first so the lumps do not depend on loop order.
        let rings = 5
        let segments = 8
        var lumps: [Float] = []
        for _ in 0..<((rings + 1) * segments) {
            lumps.append(random.nextFloat(in: 0.74...1.18))
        }
        let size = Vec3(random.nextFloat(in: 0.9...1.3), random.nextFloat(in: 0.6...0.85),
                        random.nextFloat(in: 0.9...1.3))
        builder.addSphere(center: Vec3(0, size.y * 0.55, 0), radius: size, segments: segments,
                          rings: rings, color: color) { ring, segment in
            lumps[ring * segments + segment]
        }
        return builder.mesh
    }

    private static func makePine(_ random: inout DeterministicRandom) -> MeshData {
        var builder = MeshBuilder()
        let trunk = SIMD4<Float>(0.30, 0.20, 0.12, 1)
        let tint = random.nextFloat(in: -0.04...0.05)
        let leaves = SIMD4<Float>(0.07 + tint, 0.26 + tint * 2, 0.14 + tint, 1)

        let height = random.nextFloat(in: 6.5...9.5)
        builder.addFrustum(base: .zero, axis: .up, length: height * 0.3, baseRadius: 0.32,
                           topRadius: 0.2, segments: 6, color: trunk, capBase: false, capTop: false)

        var y = height * 0.18
        var radius = height * 0.27
        let tiers = 4
        for tier in 0..<tiers {
            let tierHeight = height * 0.28 * (1 - Float(tier) * 0.12)
            builder.addFrustum(base: Vec3(0, y, 0), axis: .up, length: tierHeight, baseRadius: radius,
                               topRadius: 0, segments: 8, color: leaves, capBase: true)
            y += tierHeight * 0.55
            radius *= 0.74
        }
        return builder.mesh
    }

    private static func makePalm(_ random: inout DeterministicRandom) -> MeshData {
        var builder = MeshBuilder()
        let trunk = SIMD4<Float>(0.45, 0.34, 0.22, 1)
        let leaf = SIMD4<Float>(0.14, 0.42, 0.18, 1)

        let height = random.nextFloat(in: 5.5...8)
        let leanAngle = random.nextFloat(in: 0...(2 * .pi))
        let lean = random.nextFloat(in: 0.8...2.2)
        let leanDirection = Vec3(cos(leanAngle), 0, sin(leanAngle))

        // The trunk bends smoothly: a short run of tapered tubes.
        let segments = 6
        var previous = Vec3.zero
        for index in 1...segments {
            let t = Float(index) / Float(segments)
            let point = Vec3(0, height * t, 0) + leanDirection * (lean * t * t)
            let axis = point - previous
            builder.addFrustum(base: previous, axis: axis, length: axis.length,
                               baseRadius: 0.26 - 0.1 * (Float(index - 1) / Float(segments)),
                               topRadius: 0.26 - 0.1 * t, segments: 6, color: trunk,
                               capBase: false, capTop: false)
            previous = point
        }

        // Fronds spread out from the crown and droop at the tips.
        let crown = previous
        let fronds = 8
        for index in 0..<fronds {
            let angle = Float(index) / Float(fronds) * 2 * .pi + random.nextFloat(in: -0.2...0.2)
            let outward = Vec3(cos(angle), 0, sin(angle))
            let side = Vec3(-outward.z, 0, outward.x)
            let reach = random.nextFloat(in: 2.6...3.4)
            let middle = crown + outward * (reach * 0.5) + Vec3(0, 0.5, 0)
            let tip = crown + outward * reach + Vec3(0, -0.9, 0)
            let left = middle + side * 0.55
            let right = middle - side * 0.55
            builder.addQuad(crown, left, tip, right, color: leaf)
            builder.addQuad(right, tip, left, crown, color: leaf)
        }
        return builder.mesh
    }

    private static func makeBarrier() -> MeshData {
        var builder = MeshBuilder()
        let concrete = SIMD4<Float>(0.62, 0.62, 0.60, 1)
        // Long side along X.
        builder.addBox(center: Vec3(0, 0.2, 0), size: Vec3(2.0, 0.4, 0.62), color: concrete)
        builder.addBox(center: Vec3(0, 0.6, 0), size: Vec3(2.0, 0.4, 0.36), color: concrete)
        builder.addBox(center: Vec3(0, 0.82, 0), size: Vec3(2.0, 0.06, 0.28),
                       color: SIMD4<Float>(0.55, 0.55, 0.53, 1))
        return builder.mesh
    }

    private static func makeCone() -> MeshData {
        var builder = MeshBuilder()
        let orange = SIMD4<Float>(0.95, 0.35, 0.05, 1)
        let white = SIMD4<Float>(0.95, 0.95, 0.92, 1)
        builder.addBox(center: Vec3(0, 0.03, 0), size: Vec3(0.4, 0.06, 0.4), color: orange)
        builder.addFrustum(base: Vec3(0, 0.06, 0), axis: .up, length: 0.7, baseRadius: 0.17,
                           topRadius: 0.035, segments: 10, color: orange, capBase: false)
        // A reflective band: the cone's radius at height h is 0.17 - 0.19 * h / 0.7.
        func radius(_ h: Float) -> Float { 0.17 - 0.135 * h / 0.7 + 0.004 }
        builder.addFrustum(base: Vec3(0, 0.06 + 0.25, 0), axis: .up, length: 0.14,
                           baseRadius: radius(0.25), topRadius: radius(0.39), segments: 10,
                           color: white, capBase: false, capTop: false)
        return builder.mesh
    }

    private static func makeSign() -> MeshData {
        var builder = MeshBuilder()
        let metal = SIMD4<Float>(0.5, 0.5, 0.55, 1)
        builder.addFrustum(base: .zero, axis: .up, length: 3.0, baseRadius: 0.05, topRadius: 0.05,
                           segments: 6, color: metal)
        builder.addBox(center: Vec3(0, 2.8, 0), size: Vec3(1.3, 1.0, 0.05),
                       color: SIMD4<Float>(0.78, 0.1, 0.1, 1))
        builder.addBox(center: Vec3(0, 2.8, -0.02), size: Vec3(1.05, 0.75, 0.05),
                       color: SIMD4<Float>(0.96, 0.96, 0.94, 1))
        builder.addBox(center: Vec3(0, 2.8, -0.05), size: Vec3(0.2, 0.55, 0.04),
                       color: SIMD4<Float>(0.08, 0.08, 0.08, 1))
        return builder.mesh
    }

    /// A gate one unit wide; scale it along X to the width of the road.
    private static func makeArch() -> MeshData {
        var builder = MeshBuilder()
        let steel = SIMD4<Float>(0.85, 0.85, 0.88, 1)
        let stripe = SIMD4<Float>(0.9, 0.12, 0.12, 1)
        for side: Float in [-0.5, 0.5] {
            builder.addBox(center: Vec3(side, 3, 0), size: Vec3(0.02, 6, 0.3), color: steel)
        }
        builder.addBox(center: Vec3(0, 6.2, 0), size: Vec3(1.04, 0.7, 0.4), color: steel)
        builder.addBox(center: Vec3(0, 6.2, 0), size: Vec3(1.05, 0.2, 0.42), color: stripe)
        return builder.mesh
    }

    /// A small car, facing -Z, with its wheels touching y = 0.
    private static func makeCar() -> MeshData {
        var combined = MeshData()
        for part in carParts() {
            combined.append(part.mesh)
        }
        return combined
    }

    /// Separate named body and wheel submeshes for the built-in test car so wheel
    /// rotation and steering work on built-in vehicles as well as imported USDZ models.
    public static func carParts() -> [(name: String, mesh: MeshData, color: SIMD4<Float>)] {
        let paint = SIMD4<Float>(0.78, 0.08, 0.08, 1)
        let glass = SIMD4<Float>(0.08, 0.1, 0.14, 1)
        let tyre = SIMD4<Float>(0.05, 0.05, 0.05, 1)

        var body = MeshBuilder()
        body.addBox(center: Vec3(0, 0.58, 0), size: Vec3(1.9, 0.5, 4.3), color: paint)
        body.addBox(center: Vec3(0, 1.05, 0.35), size: Vec3(1.6, 0.46, 2.0), color: glass)
        body.addBox(center: Vec3(0, 1.3, 0.35), size: Vec3(1.5, 0.05, 1.9), color: paint)
        body.addBox(center: Vec3(0.7, 0.62, -2.16), size: Vec3(0.4, 0.14, 0.06),
                    color: SIMD4<Float>(1, 0.95, 0.7, 1))
        body.addBox(center: Vec3(-0.7, 0.62, -2.16), size: Vec3(0.4, 0.14, 0.06),
                    color: SIMD4<Float>(1, 0.95, 0.7, 1))
        body.addBox(center: Vec3(0, 0.78, 2.16), size: Vec3(1.7, 0.1, 0.06),
                    color: SIMD4<Float>(0.9, 0.1, 0.1, 1))

        var parts: [(name: String, mesh: MeshData, color: SIMD4<Float>)] = [("Body", body.mesh, paint)]
        let wheelSpecs: [(name: String, x: Float, z: Float)] = [
            ("Wheel_FL", -0.95, -1.35),
            ("Wheel_FR", 0.95, -1.35),
            ("Wheel_RL", -0.95, 1.35),
            ("Wheel_RR", 0.95, 1.35),
        ]
        for spec in wheelSpecs {
            var wheel = MeshBuilder()
            wheel.addFrustum(base: Vec3(spec.x - 0.14, 0.36, spec.z), axis: .right, length: 0.28,
                             baseRadius: 0.36, topRadius: 0.36, segments: 12, color: tyre)
            parts.append((spec.name, wheel.mesh, tyre))
        }
        return parts
    }
}
