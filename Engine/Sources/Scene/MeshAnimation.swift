/// Skeletal-free submesh & whole-mesh animation: physics-driven vehicle wheel rigs,
/// keyframe tracks, and mathematical/curve graph animation clips.

import Foundation
import simd

// MARK: - Vehicle Wheel Rig

/// The four corners of a vehicle matching `RaycastVehicle.state.wheels[0..<4]`.
public enum WheelSlot: Int, Codable, Sendable, CaseIterable, Identifiable {
    case frontLeft = 0
    case frontRight = 1
    case rearLeft = 2
    case rearRight = 3

    public var id: Int { rawValue }
    public var isFront: Bool { self == .frontLeft || self == .frontRight }

    public var shortLabel: String {
        switch self {
        case .frontLeft: "FL"
        case .frontRight: "FR"
        case .rearLeft: "RL"
        case .rearRight: "RR"
        }
    }

    public var label: String {
        switch self {
        case .frontLeft: "Front Left (FL)"
        case .frontRight: "Front Right (FR)"
        case .rearLeft: "Rear Left (RL)"
        case .rearRight: "Rear Right (RR)"
        }
    }
}

/// Submesh assignment and hub pivot (in model space) for one wheel corner.
public struct WheelGroupBinding: Codable, Sendable, Equatable {
    public var submeshIndices: [Int]
    public var pivot: Vec3

    public init(submeshIndices: [Int] = [], pivot: Vec3 = .zero) {
        self.submeshIndices = submeshIndices
        self.pivot = pivot
    }
}

/// Drives visual wheel spin, Ackermann front steering, and suspension travel from `WheelState`.
public struct VehicleWheelRig: Codable, Sendable, Equatable {
    public var enabled: Bool = true
    public var frontLeft = WheelGroupBinding()
    public var frontRight = WheelGroupBinding()
    public var rearLeft = WheelGroupBinding()
    public var rearRight = WheelGroupBinding()
    /// +1 matches `-Z` forward vehicle physics; set -1 to flip spin direction if needed.
    public var spinDirection: Float = 1
    /// +1 matches right-hand steering convention; set -1 to flip steer direction.
    public var steerDirection: Float = 1
    public var steerScale: Float = 1.0
    /// Visual vertical suspension bounce amplitude in metres.
    public var suspensionTravel: Float = 0.06

    public init() {}

    public subscript(slot: WheelSlot) -> WheelGroupBinding {
        get {
            switch slot {
            case .frontLeft: frontLeft
            case .frontRight: frontRight
            case .rearLeft: rearLeft
            case .rearRight: rearRight
            }
        }
        set {
            switch slot {
            case .frontLeft: frontLeft = newValue
            case .frontRight: frontRight = newValue
            case .rearLeft: rearLeft = newValue
            case .rearRight: rearRight = newValue
            }
        }
    }

    public var isEmpty: Bool {
        WheelSlot.allCases.allSatisfy { self[$0].submeshIndices.isEmpty }
    }

    /// Recomputes unified hub pivots for each non-empty wheel corner from `model.submeshes`.
    public mutating func recomputePivots(from model: ImportedModel) {
        for slot in WheelSlot.allCases {
            let validIndices = self[slot].submeshIndices.filter { model.submeshes.indices.contains($0) }
            self[slot].submeshIndices = validIndices
            if !validIndices.isEmpty {
                var box = AABB.empty
                for idx in validIndices {
                    box.expand(toInclude: model.submeshes[idx].bounds)
                }
                self[slot].pivot = box.isEmpty ? model.submeshes[validIndices[0]].pivot : box.center
            }
        }
    }

    /// Automatically detects wheel submeshes and assigns them to FL / FR / RL / RR
    /// based on name/material/path hints and spatial corner layout after `assetRotation`.
    public static func autoDetect(model: ImportedModel, assetRotation: Quat = .identity) -> VehicleWheelRig {
        var rig = VehicleWheelRig()
        let submeshes = model.submeshes
        guard !submeshes.isEmpty else { return rig }

        // 1. Exact built-in or explicit slot names first.
        var assignedExplicit = false
        for (idx, sub) in submeshes.enumerated() {
            let n = sub.name.lowercased()
            if n == "wheel_fl" { rig.frontLeft.submeshIndices.append(idx); assignedExplicit = true }
            else if n == "wheel_fr" { rig.frontRight.submeshIndices.append(idx); assignedExplicit = true }
            else if n == "wheel_rl" { rig.rearLeft.submeshIndices.append(idx); assignedExplicit = true }
            else if n == "wheel_rr" { rig.rearRight.submeshIndices.append(idx); assignedExplicit = true }
        }
        if assignedExplicit {
            rig.recomputePivots(from: model)
            return rig
        }

        // 2. Semantic keyword search across node path, submesh name, and material name.
        let includeKeywords = ["wheel", "tire", "tyre", "rim", "rotor", "brakedisc", "brake_disc", "mag", "hub"]
        let excludeKeywords = ["steering", "spare", "well", "arch", "fender", "flare"]

        var candidates = [Int]()
        for (idx, sub) in submeshes.enumerated() {
            let combined = "\(sub.nodePath) \(sub.name) \(sub.material.name)".lowercased()
            if excludeKeywords.contains(where: { combined.contains($0) }) { continue }
            if includeKeywords.contains(where: { combined.contains($0) }) {
                candidates.append(idx)
            }
        }

        // 3. Geometric corner fallback if semantic tags are absent.
        if candidates.isEmpty {
            let modelHeight = max(model.bounds.size.y, 1e-4)
            let lowThreshold = model.bounds.min.y + modelHeight * 0.48
            candidates = submeshes.indices.filter { idx in
                let b = submeshes[idx].bounds
                return b.min.y <= lowThreshold
                    && b.size.x < model.bounds.size.x * 0.45
                    && b.size.z < model.bounds.size.z * 0.45
            }
        }

        guard candidates.count >= 4 else { return rig }

        // Transform candidate pivots into vehicle space (-Z forward, +X right) for corner assignment.
        let vehiclePivots = candidates.map { ($0, assetRotation.rotate(submeshes[$0].pivot)) }
        var minX = Float.greatestFiniteMagnitude, maxX = -Float.greatestFiniteMagnitude
        var minZ = Float.greatestFiniteMagnitude, maxZ = -Float.greatestFiniteMagnitude
        for (_, vp) in vehiclePivots {
            minX = min(minX, vp.x); maxX = max(maxX, vp.x)
            minZ = min(minZ, vp.z); maxZ = max(maxZ, vp.z)
        }
        guard (maxX - minX) > 1e-4, (maxZ - minZ) > 1e-4 else { return rig }

        let midX = (minX + maxX) * 0.5
        let midZ = (minZ + maxZ) * 0.5

        for (idx, vp) in vehiclePivots {
            let isFront = vp.z < midZ
            let isRight = vp.x >= midX
            let slot: WheelSlot = switch (isFront, isRight) {
            case (true, false): .frontLeft
            case (true, true): .frontRight
            case (false, false): .rearLeft
            case (false, true): .rearRight
            }
            rig[slot].submeshIndices.append(idx)
        }

        rig.recomputePivots(from: model)
        return rig
    }

    /// Evaluates per-submesh local matrices for all bound wheels.
    public func submeshTransforms(
        wheels: [WheelState],
        assetRotation: Quat = .identity,
        assetScale: Vec3 = .one
    ) -> [Int: Mat4] {
        guard enabled, wheels.count == 4 else { return [:] }
        var result: [Int: Mat4] = [:]
        let safeScaleY = max(abs(assetScale.y), 1e-4)

        for slot in WheelSlot.allCases {
            let binding = self[slot]
            guard !binding.submeshIndices.isEmpty else { continue }
            let wheel = wheels[slot.rawValue]
            let steerAngle = slot.isFront ? (-wheel.steerAngle * steerDirection * steerScale) : 0
            let spinAngle = -wheel.spin * spinDirection

            // Spin around vehicle +right first, then steer around vertical +up.
            let qVehicle = (Quat(axis: .up, angle: steerAngle) * Quat(axis: .right, angle: spinAngle)).normalized
            // Express the vehicle-space rotation inside pre-`assetRotation` model space.
            let qModel = (assetRotation.conjugate * qVehicle * assetRotation).normalized

            let heaveMeters = clamp((wheel.compression - 0.35) * suspensionTravel, -0.05, 0.05)
            let heaveModel = Vec3(0, heaveMeters / safeScaleY, 0)
            let m = Mat4.translation(binding.pivot + heaveModel)
                * Mat4.rotation(qModel)
                * Mat4.translation(-binding.pivot)

            for subIndex in binding.submeshIndices {
                result[subIndex] = m
            }
        }
        return result
    }
}

// MARK: - Procedural Built-in Car Model Adapter

public extension ProceduralAssets {
    /// Exposes the built-in test car as multi-part `ImportedModel` so its wheels animate too.
    static func importedCarModel() -> ImportedModel {
        let parts = carParts()
        let material = ImportedMaterial(
            name: "VertexColor",
            baseColor: SIMD4<Float>(1, 1, 1, 1),
            roughness: 0.45,
            metallic: 0.25
        )
        var combined = MeshData()
        var submeshes: [ImportedSubmesh] = []
        var names: [String] = []
        for part in parts {
            combined.append(part.mesh)
            names.append(part.name)
            submeshes.append(ImportedSubmesh(
                name: part.name,
                nodePath: part.name,
                mesh: part.mesh,
                material: material,
                bounds: part.mesh.bounds,
                pivot: part.mesh.bounds.center
            ))
        }
        return ImportedModel(
            mesh: combined,
            submeshes: submeshes,
            partNames: names,
            materials: Array(repeating: material, count: submeshes.count),
            bounds: combined.bounds
        )
    }
}

// MARK: - Keyframe & Curve Graph Mesh Animation

/// Which mesh node or group an animation track drives.
public enum AnimationTarget: Codable, Sendable, Equatable, Hashable {
    case wholeMesh
    case submesh(index: Int, name: String)
    case submeshGroup(name: String, indices: [Int], pivot: Vec3)

    public var id: String {
        switch self {
        case .wholeMesh:
            return "wholeMesh"
        case .submesh(let index, _):
            return "submesh:\(index)"
        case .submeshGroup(let name, let indices, _):
            return "group:\(name):\(indices.map(String.init).joined(separator: ","))"
        }
    }

    public var displayName: String {
        switch self {
        case .wholeMesh: "Whole Mesh"
        case .submesh(let index, let name): name.isEmpty ? "Part \(index)" : name
        case .submeshGroup(let name, _, _): name
        }
    }
}

/// One scalar transform channel animated over time.
public enum AnimationProperty: String, Codable, Sendable, CaseIterable, Identifiable {
    case positionX
    case positionY
    case positionZ
    case rotationX
    case rotationY
    case rotationZ
    case scaleX
    case scaleY
    case scaleZ

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .positionX: "Position X"
        case .positionY: "Position Y"
        case .positionZ: "Position Z"
        case .rotationX: "Rotation X (Pitch)"
        case .rotationY: "Rotation Y (Yaw)"
        case .rotationZ: "Rotation Z (Roll)"
        case .scaleX: "Scale X"
        case .scaleY: "Scale Y"
        case .scaleZ: "Scale Z"
        }
    }

    public var shortLabel: String {
        switch self {
        case .positionX: "Pos X"
        case .positionY: "Pos Y"
        case .positionZ: "Pos Z"
        case .rotationX: "Rot X"
        case .rotationY: "Rot Y"
        case .rotationZ: "Rot Z"
        case .scaleX: "Scale X"
        case .scaleY: "Scale Y"
        case .scaleZ: "Scale Z"
        }
    }

    public var unit: String {
        switch self {
        case .positionX, .positionY, .positionZ: "m"
        case .rotationX, .rotationY, .rotationZ: "°"
        case .scaleX, .scaleY, .scaleZ: "×"
        }
    }

    public var defaultValue: Float {
        switch self {
        case .scaleX, .scaleY, .scaleZ: 1
        default: 0
        }
    }
}

public enum AnimationTrackMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case keyframes = "Keyframes"
    case graph = "Graph"
    public var id: String { rawValue }
}

public enum KeyframeInterpolation: String, Codable, Sendable, CaseIterable, Identifiable {
    case linear = "Linear"
    case easeInOut = "Ease"
    case step = "Step"
    case bezier = "Bezier"
    public var id: String { rawValue }
}

public struct AnimationKeyframe: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var time: Float
    public var value: Float
    public var interpolation: KeyframeInterpolation
    public var inTangent: Float
    public var outTangent: Float

    public init(
        id: UUID = UUID(),
        time: Float,
        value: Float,
        interpolation: KeyframeInterpolation = .easeInOut,
        inTangent: Float = 0,
        outTangent: Float = 0
    ) {
        self.id = id
        self.time = time
        self.value = value
        self.interpolation = interpolation
        self.inTangent = inTangent
        self.outTangent = outTangent
    }
}

public struct GraphControlPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var time: Float
    public var value: Float

    public init(id: UUID = UUID(), time: Float, value: Float) {
        self.id = id
        self.time = time
        self.value = value
    }
}

public enum AnimationGraphKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case customCurve = "Curve Points"
    case linear = "Linear Ramp"
    case sine = "Sine Wave"
    case cosine = "Cosine Wave"
    case triangle = "Triangle Wave"
    case sawtooth = "Sawtooth"
    case bounce = "Bounce"
    case formula = "Math Formula"

    public var id: String { rawValue }
}

/// Evaluates curve-based or procedural waveform/formula animation without keyframes.
public struct AnimationGraphSpec: Codable, Sendable, Equatable {
    public var kind: AnimationGraphKind = .sine
    public var points: [GraphControlPoint] = [
        GraphControlPoint(time: 0, value: 0),
        GraphControlPoint(time: 1, value: 90),
        GraphControlPoint(time: 2, value: 0),
    ]
    public var amplitude: Float = 45
    public var frequency: Float = 1
    public var phase: Float = 0
    public var offset: Float = 0
    /// Rate per second for `.linear` (`offset + slope * t`).
    public var slope: Float = 360
    public var formula: String = "sin(t * 2 * pi) * 45"

    public init() {}

    public init(
        kind: AnimationGraphKind,
        points: [GraphControlPoint] = [],
        amplitude: Float = 45,
        frequency: Float = 1,
        phase: Float = 0,
        offset: Float = 0,
        slope: Float = 360,
        formula: String = "sin(t * 2 * pi) * 45"
    ) {
        self.kind = kind
        if !points.isEmpty { self.points = points }
        self.amplitude = amplitude
        self.frequency = frequency
        self.phase = phase
        self.offset = offset
        self.slope = slope
        self.formula = formula
    }

    public func evaluate(at time: Float) -> Float {
        let t = time
        switch kind {
        case .customCurve:
            return Self.evaluateCurve(points, at: t)
        case .linear:
            return offset + slope * t
        case .sine:
            return offset + amplitude * sin(2 * .pi * frequency * t + phase)
        case .cosine:
            return offset + amplitude * cos(2 * .pi * frequency * t + phase)
        case .triangle:
            let cycle = (frequency * t + phase / (2 * .pi))
            let frac = cycle - floor(cycle)
            let wave = 1 - 4 * abs(frac - 0.5)
            return offset + amplitude * wave
        case .sawtooth:
            let cycle = (frequency * t + phase / (2 * .pi))
            let frac = cycle - floor(cycle)
            return offset + amplitude * (frac * 2 - 1)
        case .bounce:
            return offset + amplitude * abs(sin(.pi * frequency * t + phase * 0.5))
        case .formula:
            return MathExpression.evaluate(formula, t: Double(t)) ?? offset
        }
    }

    public func bakeToKeyframes(sampleCount: Int, duration: Float, interpolation: KeyframeInterpolation = .linear) -> [AnimationKeyframe] {
        let count = max(2, sampleCount)
        let span = max(duration, 0.01)
        return (0..<count).map { idx in
            let t = Float(idx) / Float(count - 1) * span
            return AnimationKeyframe(time: t, value: evaluate(at: t), interpolation: interpolation)
        }
    }

    private static func evaluateCurve(_ rawPoints: [GraphControlPoint], at time: Float) -> Float {
        let pts = rawPoints.sorted { $0.time < $1.time }
        guard let first = pts.first else { return 0 }
        guard pts.count > 1 else { return first.value }
        if time <= first.time { return first.value }
        if let last = pts.last, time >= last.time { return last.value }

        for i in 0..<(pts.count - 1) {
            let p1 = pts[i]
            let p2 = pts[i + 1]
            guard time >= p1.time && time <= p2.time else { continue }
            let dt = p2.time - p1.time
            if dt <= 1e-6 { return p2.value }
            let u = clamp((time - p1.time) / dt, 0, 1)
            let p0 = i > 0 ? pts[i - 1] : p1
            let p3 = i + 2 < pts.count ? pts[i + 2] : p2
            // Catmull-Rom spline evaluation
            let u2 = u * u
            let u3 = u2 * u
            return 0.5 * (
                (2 * p1.value)
                + (-p0.value + p2.value) * u
                + (2 * p0.value - 5 * p1.value + 4 * p2.value - p3.value) * u2
                + (-p0.value + 3 * p1.value - 3 * p2.value + p3.value) * u3
            )
        }
        return first.value
    }
}

/// Safe mathematical expression parser/evaluator for procedural animation graphs.
public enum MathExpression {
    public static func evaluate(_ source: String, t: Double) -> Float? {
        let tokens = tokenize(source)
        guard !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens, t: t)
        guard let result = parser.parseExpression(), parser.isAtEnd, result.isFinite else { return nil }
        return Float(result)
    }

    private enum Token: Equatable {
        case number(Double)
        case ident(String)
        case op(Character)
        case lparen, rparen, comma
    }

    private static func tokenize(_ s: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch.isWhitespace { i += 1; continue }
            if ch.isNumber || ch == "." {
                var j = i
                var seenDot = false
                while j < chars.count && (chars[j].isNumber || (!seenDot && chars[j] == ".")) {
                    if chars[j] == "." { seenDot = true }
                    j += 1
                }
                if let val = Double(String(chars[i..<j])) { tokens.append(.number(val)) }
                i = j
                continue
            }
            if ch.isLetter || ch == "_" {
                var j = i
                while j < chars.count && (chars[j].isLetter || chars[j].isNumber || chars[j] == "_") { j += 1 }
                tokens.append(.ident(String(chars[i..<j]).lowercased()))
                i = j
                continue
            }
            switch ch {
            case "(": tokens.append(.lparen)
            case ")": tokens.append(.rparen)
            case ",": tokens.append(.comma)
            case "+", "-", "*", "/", "^": tokens.append(.op(ch))
            default: return []
            }
            i += 1
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        let t: Double
        var pos = 0

        var isAtEnd: Bool { pos >= tokens.count }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while pos < tokens.count, case .op(let ch) = tokens[pos], ch == "+" || ch == "-" {
                pos += 1
                guard let rhs = parseTerm() else { return nil }
                lhs = ch == "+" ? lhs + rhs : lhs - rhs
            }
            return lhs
        }

        mutating func parseTerm() -> Double? {
            guard var lhs = parsePower() else { return nil }
            while pos < tokens.count, case .op(let ch) = tokens[pos], ch == "*" || ch == "/" {
                pos += 1
                guard let rhs = parsePower() else { return nil }
                if ch == "*" { lhs *= rhs }
                else { lhs = abs(rhs) > 1e-12 ? lhs / rhs : 0 }
            }
            return lhs
        }

        mutating func parsePower() -> Double? {
            guard var base = parseUnary() else { return nil }
            if pos < tokens.count, case .op("^") = tokens[pos] {
                pos += 1
                guard let exp = parsePower() else { return nil }
                base = Foundation.pow(base, exp)
            }
            return base
        }

        mutating func parseUnary() -> Double? {
            if pos < tokens.count, case .op(let ch) = tokens[pos], ch == "+" || ch == "-" {
                pos += 1
                guard let v = parseUnary() else { return nil }
                return ch == "-" ? -v : v
            }
            return parsePrimary()
        }

        mutating func parsePrimary() -> Double? {
            guard pos < tokens.count else { return nil }
            switch tokens[pos] {
            case .number(let v):
                pos += 1
                return v
            case .lparen:
                pos += 1
                guard let inside = parseExpression(), pos < tokens.count, tokens[pos] == .rparen else { return nil }
                pos += 1
                return inside
            case .ident(let name):
                pos += 1
                if pos < tokens.count && tokens[pos] == .lparen {
                    pos += 1
                    var args: [Double] = []
                    if pos < tokens.count && tokens[pos] != .rparen {
                        while true {
                            guard let arg = parseExpression() else { return nil }
                            args.append(arg)
                            if pos < tokens.count && tokens[pos] == .comma { pos += 1 } else { break }
                        }
                    }
                    guard pos < tokens.count, tokens[pos] == .rparen else { return nil }
                    pos += 1
                    return evalFunc(name, args: args)
                }
                switch name {
                case "t", "time": return t
                case "pi": return .pi
                case "tau": return .pi * 2
                case "e": return M_E
                default: return nil
                }
            default:
                return nil
            }
        }

        func evalFunc(_ name: String, args: [Double]) -> Double? {
            switch (name, args.count) {
            case ("sin", 1): return sin(args[0])
            case ("cos", 1): return cos(args[0])
            case ("tan", 1): return tan(args[0])
            case ("abs", 1): return abs(args[0])
            case ("sqrt", 1): return args[0] >= 0 ? sqrt(args[0]) : 0
            case ("floor", 1): return floor(args[0])
            case ("ceil", 1): return ceil(args[0])
            case ("fract", 1): return args[0] - floor(args[0])
            case ("deg", 1): return args[0] * 180.0 / .pi
            case ("rad", 1): return args[0] * .pi / 180.0
            case ("pow", 2): return pow(args[0], args[1])
            case ("min", 2): return min(args[0], args[1])
            case ("max", 2): return max(args[0], args[1])
            case ("mod", 2): return abs(args[1]) > 1e-12 ? args[0].truncatingRemainder(dividingBy: args[1]) : 0
            case ("clamp", 3): return min(max(args[0], args[1]), args[2])
            default: return nil
            }
        }
    }
}

/// One animated channel binding a target part/mesh property to either Keyframes or a Graph.
public struct AnimationTrack: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var target: AnimationTarget
    public var property: AnimationProperty
    public var mode: AnimationTrackMode
    public var isEnabled: Bool
    public var keyframes: [AnimationKeyframe]
    public var graph: AnimationGraphSpec

    public init(
        id: UUID = UUID(),
        target: AnimationTarget = .wholeMesh,
        property: AnimationProperty = .rotationY,
        mode: AnimationTrackMode = .keyframes,
        isEnabled: Bool = true,
        keyframes: [AnimationKeyframe] = [],
        graph: AnimationGraphSpec = AnimationGraphSpec()
    ) {
        self.id = id
        self.target = target
        self.property = property
        self.mode = mode
        self.isEnabled = isEnabled
        self.keyframes = keyframes.sorted { $0.time < $1.time }
        self.graph = graph
    }

    public func evaluate(at time: Float) -> Float {
        guard isEnabled else { return property.defaultValue }
        switch mode {
        case .keyframes:
            return Self.evaluateKeyframes(keyframes, at: time, defaultValue: property.defaultValue)
        case .graph:
            return graph.evaluate(at: time)
        }
    }

    public mutating func setKeyframe(
        at time: Float,
        value: Float,
        interpolation: KeyframeInterpolation = .easeInOut
    ) {
        if let idx = keyframes.firstIndex(where: { abs($0.time - time) < 0.005 }) {
            keyframes[idx].value = value
            keyframes[idx].interpolation = interpolation
        } else {
            keyframes.append(AnimationKeyframe(time: max(0, time), value: value, interpolation: interpolation))
            keyframes.sort { $0.time < $1.time }
        }
    }

    public static func evaluateKeyframes(
        _ keys: [AnimationKeyframe],
        at time: Float,
        defaultValue: Float
    ) -> Float {
        let sorted = keys.sorted { $0.time < $1.time }
        guard let first = sorted.first else { return defaultValue }
        if sorted.count == 1 || time <= first.time { return first.value }
        if let last = sorted.last, time >= last.time { return last.value }

        for i in 0..<(sorted.count - 1) {
            let k0 = sorted[i]
            let k1 = sorted[i + 1]
            guard time >= k0.time && time <= k1.time else { continue }
            let span = k1.time - k0.time
            if span <= 1e-6 { return k1.value }
            let u = clamp((time - k0.time) / span, 0, 1)
            switch k0.interpolation {
            case .step:
                return k0.value
            case .linear:
                return lerp(k0.value, k1.value, u)
            case .easeInOut:
                let s = smoothstep(0, 1, u)
                return lerp(k0.value, k1.value, s)
            case .bezier:
                // Cubic Hermite spline using explicit tangents scaled by segment span.
                let u2 = u * u
                let u3 = u2 * u
                let h00 = 2 * u3 - 3 * u2 + 1
                let h10 = u3 - 2 * u2 + u
                let h01 = -2 * u3 + 3 * u2
                let h11 = u3 - u2
                return h00 * k0.value + h10 * (k0.outTangent * span) + h01 * k1.value + h11 * (k1.inTangent * span)
            }
        }
        return first.value
    }
}

/// Output transforms produced by evaluating a `MeshAnimationClip`.
public struct EvaluatedMeshPose: Sendable {
    public var rootDelta: Mat4
    public var submeshTransforms: [Int: Mat4]

    public init(rootDelta: Mat4 = .identity, submeshTransforms: [Int: Mat4] = [:]) {
        self.rootDelta = rootDelta
        self.submeshTransforms = submeshTransforms
    }
}

/// A full mesh animation asset supporting both keyframes, graph curves, and car wheel rigs.
public struct MeshAnimationClip: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var assetID: String
    public var duration: Float
    public var isLooping: Bool
    public var tracks: [AnimationTrack]
    public var wheelRig: VehicleWheelRig?

    public init(
        id: UUID = UUID(),
        name: String = "New Animation",
        assetID: String,
        duration: Float = 2.0,
        isLooping: Bool = true,
        tracks: [AnimationTrack] = [],
        wheelRig: VehicleWheelRig? = nil
    ) {
        self.id = id
        self.name = name
        self.assetID = assetID
        self.duration = max(0.1, duration)
        self.isLooping = isLooping
        self.tracks = tracks
        self.wheelRig = wheelRig
    }

    public func wrappedTime(for rawTime: Float) -> Float {
        let len = max(duration, 0.01)
        if isLooping {
            let m = rawTime.truncatingRemainder(dividingBy: len)
            return m >= 0 ? m : m + len
        }
        return clamp(rawTime, 0, len)
    }

    /// Evaluates tracks at `rawTime`, returning whole-mesh delta and per-submesh model-space matrices.
    public func evaluate(
        at rawTime: Float,
        model: ImportedModel?,
        assetRotation: Quat = .identity,
        assetScale: Vec3 = .one
    ) -> EvaluatedMeshPose {
        let t = wrappedTime(for: rawTime)
        struct TargetAccum {
            var indices: [Int]?
            var pivot: Vec3
            var pos = Vec3.zero
            var rotDeg = Vec3.zero
            var scale = Vec3.one
        }

        let safeScale = Vec3(
            max(abs(assetScale.x), 1e-4),
            max(abs(assetScale.y), 1e-4),
            max(abs(assetScale.z), 1e-4)
        )

        var accumulators: [String: TargetAccum] = [:]
        for track in tracks where track.isEnabled {
            let key = track.target.id
            if accumulators[key] == nil {
                let indices: [Int]?
                let pivot: Vec3
                switch track.target {
                case .wholeMesh:
                    indices = nil
                    pivot = model?.bounds.center ?? .zero
                case .submesh(let idx, _):
                    indices = [idx]
                    if let model, model.submeshes.indices.contains(idx) {
                        pivot = model.submeshes[idx].pivot
                    } else {
                        pivot = .zero
                    }
                case .submeshGroup(_, let groupIndices, let groupPivot):
                    indices = groupIndices
                    pivot = groupPivot
                }
                accumulators[key] = TargetAccum(indices: indices, pivot: pivot)
            }
            let val = track.evaluate(at: t)
            switch track.property {
            case .positionX: accumulators[key]!.pos.x = val
            case .positionY: accumulators[key]!.pos.y = val
            case .positionZ: accumulators[key]!.pos.z = val
            case .rotationX: accumulators[key]!.rotDeg.x = val
            case .rotationY: accumulators[key]!.rotDeg.y = val
            case .rotationZ: accumulators[key]!.rotDeg.z = val
            case .scaleX: accumulators[key]!.scale.x = val
            case .scaleY: accumulators[key]!.scale.y = val
            case .scaleZ: accumulators[key]!.scale.z = val
            }
        }

        var rootDelta = Mat4.identity
        var subTransforms: [Int: Mat4] = [:]

        for acc in accumulators.values {
            let qScene = Quat(
                yaw: acc.rotDeg.y.degreesToRadians,
                pitch: acc.rotDeg.x.degreesToRadians,
                roll: acc.rotDeg.z.degreesToRadians
            )
            let qModel = (assetRotation.conjugate * qScene * assetRotation).normalized
            let scenePos = assetRotation.conjugate.rotate(acc.pos)
            let modelPos = Vec3(scenePos.x / safeScale.x, scenePos.y / safeScale.y, scenePos.z / safeScale.z)

            let localMat = Mat4.translation(acc.pivot + modelPos)
                * Mat4.rotation(qModel)
                * Mat4.scale(acc.scale)
                * Mat4.translation(-acc.pivot)

            if let indices = acc.indices {
                for idx in indices {
                    if let existing = subTransforms[idx] {
                        subTransforms[idx] = existing * localMat
                    } else {
                        subTransforms[idx] = localMat
                    }
                }
            } else {
                // Whole-mesh tracks operate directly in scene/world space on top of baseTransform.
                rootDelta = Mat4.compose(translation: acc.pos, rotation: qScene, scale: acc.scale)
            }
        }

        return EvaluatedMeshPose(rootDelta: rootDelta, submeshTransforms: subTransforms)
    }
}

/// Persists animation clips under `Content/Animations/*.bsanim.json`.
public enum MeshAnimationStore {
    public static let fileExtension = "bsanim.json"

    public static func save(_ clip: MeshAnimationClip, to url: URL) -> BSResult<Void, BSError> {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try BSJSON.encode(clip)
            try data.write(to: url, options: .atomic)
            return .success(())
        } catch {
            return .failure(BSError(.ioFailure, "Could not save animation clip: \(error.localizedDescription)", context: url.path))
        }
    }

    public static func load(from url: URL) -> BSResult<MeshAnimationClip, BSError> {
        do {
            let data = try Data(contentsOf: url)
            let clip = try BSJSON.decode(MeshAnimationClip.self, from: data)
            return .success(clip)
        } catch {
            return .failure(BSError(.ioFailure, "Could not load animation clip: \(error.localizedDescription)", context: url.path))
        }
    }
}
