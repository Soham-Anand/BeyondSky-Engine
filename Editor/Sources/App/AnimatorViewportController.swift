/// 3D studio stage and live evaluation controller for the Mesh Animator window.

import AppKit
import BeyondSky
import Metal
import Observation

enum AnimatorCameraPreset: String, CaseIterable, Identifiable {
    case threeQuarter = "3/4 View"
    case side = "Side"
    case front = "Front"
    case wheel = "Wheel Close-up"
    case top = "Top"

    var id: String { rawValue }
}

enum AnimatorPreset: String, CaseIterable, Identifiable {
    case spinWheelsGraph = "Continuous Wheel Spin (Graph)"
    case steerSweepGraph = "Front Wheel Steer Sweep (Graph)"
    case bounceGraph = "Suspension Bounce (Graph)"
    case turntableKeyframes = "360° Turntable (Keyframes)"

    var id: String { rawValue }
}

@MainActor
@Observable
final class AnimatorController {
    @ObservationIgnored let view: BSMetalView
    @ObservationIgnored private weak var editorState: EditorState?
    @ObservationIgnored private var context: RenderContext?
    @ObservationIgnored private var renderer: SceneRenderer?
    @ObservationIgnored private var registeredKey: String = ""

    private static let studioFloorAsset = "builtin:__animator_stage_floor__"

    // Loaded asset & display transform
    var assetID: String = ProceduralAssets.car
    var autoFit: Bool = false
    var explicitScale: Float = 0.02
    var yawDegrees: Float = 180
    private(set) var model: ImportedModel?
    private(set) var setupError: String?

    // Animation clip & selection
    var clip = MeshAnimationClip(assetID: ProceduralAssets.car)
    var selectedSubmeshIndex: Int?
    var selectedWheelSlot: WheelSlot?
    var selectedTrackID: UUID?
    var selectedKeyframeID: UUID?
    var selectedGraphPointID: UUID?

    // Playback transport
    var isPlaying: Bool = true
    var playheadTime: Float = 0
    var playbackSpeed: Float = 1.0

    // Live wheel drive preview (composable with tracks)
    var previewWheelsEnabled: Bool = true
    var wheelPreviewSpeedKPH: Float = 28
    var wheelPreviewSteerDegrees: Float = 0
    var wheelPreviewBounceMM: Float = 0
    @ObservationIgnored private var wheelSpinAngle: Float = 0

    // Studio orbit camera
    @ObservationIgnored private var orbitYaw: Float = 0.65
    @ObservationIgnored private var orbitPitch: Float = 0.24
    @ObservationIgnored private var orbitDistance: Float = 6.2
    @ObservationIgnored private var orbitTarget = Vec3(0, 0.75, 0)
    @ObservationIgnored private var elapsedTime: Double = 0

    init(state: EditorState) {
        self.editorState = state
        view = BSMetalView(frame: NSRect(x: 0, y: 0, width: 640, height: 380))

        do {
            guard let context = try RenderContext(device: view.metalDevice) else {
                throw BSError(.deviceFailure, "No Metal device")
            }
            self.context = context
            let renderer = try SceneRenderer(context: context)
            renderer.environment = Self.studioEnvironment()
            renderer.registerMesh(Self.makeStudioStageMesh(), forAsset: Self.studioFloorAsset)
            self.renderer = renderer
        } catch let error as BSError {
            setupError = error.message
        } catch {
            setupError = "\(error)"
        }

        view.onFrame = { [weak self] info in self?.frame(info) }
        view.onMouse = { [weak self] event in self?.mouse(event) }
        view.onKey = { [weak self] event in self?.key(event) ?? false }

        loadAsset(state.animatorAssetID, from: state)
    }

    // MARK: - Studio Setup

    private static func studioEnvironment() -> EnvironmentSettings {
        var env = EnvironmentSettings()
        env.sunYawDegrees = 215
        env.sunElevationDegrees = 42
        env.sunColor = Vec3(1.0, 0.94, 0.86)
        env.sunIntensity = 2.6
        env.skyZenithColor = Vec3(0.11, 0.14, 0.20)
        env.skyHorizonColor = Vec3(0.22, 0.25, 0.32)
        env.ambientIntensity = 0.72
        env.fogColor = Vec3(0.18, 0.20, 0.26)
        env.fogDensity = 0.0
        env.shadowsEnabled = true
        env.shadowStrength = 0.75
        env.waterEnabled = false
        return env
    }

    private static func makeStudioStageMesh() -> MeshData {
        var builder = MeshBuilder()
        builder.addFrustum(
            base: Vec3(0, -0.06, 0),
            axis: .up,
            length: 0.06,
            baseRadius: 7.5,
            topRadius: 7.5,
            segments: 48,
            color: SIMD4<Float>(0.16, 0.17, 0.19, 1)
        )
        return builder.mesh
    }

    // MARK: - Asset & Clip Loading

    var effectiveScale: Float {
        autoFit ? 1.0 : max(0.001, explicitScale)
    }

    var effectiveRotation: Quat {
        Quat.heading(yawDegrees.degreesToRadians)
    }

    func loadAsset(_ id: String, from state: EditorState? = nil) {
        let editor = state ?? editorState
        assetID = id
        if let editor, id == editor.carAsset {
            autoFit = editor.carScale == nil
            explicitScale = editor.carScale ?? 0.02
            yawDegrees = editor.carYawDegrees
        } else if !ProceduralAssets.isBuiltin(id) {
            autoFit = true
            explicitScale = 1.0
            yawDegrees = 0
        } else {
            autoFit = false
            explicitScale = 1.0
            yawDegrees = 0
        }

        reloadModel(preserveClip: false, editor: editor)
        setCameraPreset(.threeQuarter)
    }

    func reloadModel(preserveClip: Bool = true, editor: EditorState? = nil) {
        let state = editor ?? editorState
        let targetLength: Float? = (!ProceduralAssets.isBuiltin(assetID) && autoFit) ? 4.4 : nil
        let loaded = state?.loadModelForAnimator(assetID: assetID, targetLength: targetLength)
        model = loaded
        if let loaded, let renderer {
            let key = "\(assetID)|\(targetLength ?? -1)"
            if registeredKey != key {
                renderer.registerImportedModel(loaded, forAsset: assetID)
                registeredKey = key
            }
        }

        if preserveClip {
            clip.assetID = assetID
        } else if let saved = state?.animationClips[assetID] {
            clip = saved
            selectedTrackID = clip.tracks.first?.id
            selectedKeyframeID = clip.tracks.first?.keyframes.first?.id
            selectedGraphPointID = clip.tracks.first?.graph.points.first?.id
        } else {
            let detectedRig = state?.resolvedWheelRig(for: assetID, model: loaded, yawDegrees: yawDegrees)
                ?? loaded.flatMap {
                    let r = VehicleWheelRig.autoDetect(model: $0, assetRotation: effectiveRotation)
                    return r.isEmpty ? nil : r
                }
            var defaultTracks: [AnimationTrack] = []
            if let detectedRig, !detectedRig.isEmpty {
                let allWheelIndices = WheelSlot.allCases.flatMap { detectedRig[$0].submeshIndices }
                if !allWheelIndices.isEmpty {
                    let spinGraph = AnimationGraphSpec(
                        kind: .linear,
                        offset: 0,
                        slope: 360
                    )
                    defaultTracks.append(AnimationTrack(
                        target: .wholeMesh,
                        property: .rotationY,
                        mode: .keyframes,
                        isEnabled: false,
                        keyframes: [
                            AnimationKeyframe(time: 0, value: 0, interpolation: .linear),
                            AnimationKeyframe(time: 2, value: 360, interpolation: .linear),
                        ],
                        graph: spinGraph
                    ))
                }
            } else {
                defaultTracks.append(AnimationTrack(
                    target: .wholeMesh,
                    property: .rotationY,
                    mode: .keyframes,
                    isEnabled: true,
                    keyframes: [
                        AnimationKeyframe(time: 0, value: 0, interpolation: .easeInOut),
                        AnimationKeyframe(time: 2, value: 360, interpolation: .easeInOut),
                    ]
                ))
            }
            clip = MeshAnimationClip(
                name: "\(ProceduralAssets.displayName(assetID)) Anim",
                assetID: assetID,
                duration: 2.0,
                isLooping: true,
                tracks: defaultTracks,
                wheelRig: detectedRig
            )
            selectedTrackID = clip.tracks.first?.id
            selectedKeyframeID = clip.tracks.first?.keyframes.first?.id
        }

        playheadTime = 0
        wheelSpinAngle = 0
        selectedSubmeshIndex = nil
        selectedWheelSlot = nil
    }

    // MARK: - Wheel Rig Editing

    var activeWheelRig: VehicleWheelRig {
        get { clip.wheelRig ?? VehicleWheelRig() }
        set {
            clip.wheelRig = newValue
            editorState?.wheelRigs[assetID] = newValue
        }
    }

    func autoDetectWheels() {
        guard let model else { return }
        var detected = VehicleWheelRig.autoDetect(model: model, assetRotation: effectiveRotation)
        detected.enabled = true
        activeWheelRig = detected
        editorState?.log("Auto-detected \(WheelSlot.allCases.reduce(0) { $0 + detected[$1].submeshIndices.count }) wheel part(s)")
    }

    func assignSelectedSubmesh(to slot: WheelSlot, replace: Bool = false) {
        guard let subIndex = selectedSubmeshIndex, let model else { return }
        var rig = activeWheelRig
        for other in WheelSlot.allCases where other != slot {
            rig[other].submeshIndices.removeAll { $0 == subIndex }
        }
        if replace {
            rig[slot].submeshIndices = [subIndex]
        } else if !rig[slot].submeshIndices.contains(subIndex) {
            rig[slot].submeshIndices.append(subIndex)
        }
        rig.recomputePivots(from: model)
        rig.enabled = true
        activeWheelRig = rig
        selectedWheelSlot = slot
    }

    func clearWheelSlot(_ slot: WheelSlot) {
        guard let model else { return }
        var rig = activeWheelRig
        rig[slot].submeshIndices.removeAll()
        rig[slot].pivot = .zero
        rig.recomputePivots(from: model)
        activeWheelRig = rig
    }

    func applyWheelRigToTestDrive() {
        guard let editorState else { return }
        editorState.wheelRigs[assetID] = clip.wheelRig
        if assetID == editorState.carAsset {
            editorState.carScale = autoFit ? nil : explicitScale
            editorState.carYawDegrees = yawDegrees
        }
        editorState.saveAnimationClip(clip)
    }

    func saveClip() {
        editorState?.saveAnimationClip(clip)
    }

    // MARK: - Tracks, Keyframes & Graphs

    var selectedTrackIndex: Int? {
        guard let selectedTrackID else { return nil }
        return clip.tracks.firstIndex { $0.id == selectedTrackID }
    }

    func addTrack(target: AnimationTarget, property: AnimationProperty, mode: AnimationTrackMode) {
        var track = AnimationTrack(
            target: target,
            property: property,
            mode: mode,
            isEnabled: true
        )
        let d = max(0.5, clip.duration)
        let base = property.defaultValue
        track.keyframes = [
            AnimationKeyframe(time: 0, value: base, interpolation: .easeInOut),
            AnimationKeyframe(time: d * 0.5, value: base + defaultAmplitude(for: property), interpolation: .easeInOut),
            AnimationKeyframe(time: d, value: base, interpolation: .easeInOut),
        ]
        track.graph = AnimationGraphSpec(
            kind: mode == .graph ? .sine : .customCurve,
            points: [
                GraphControlPoint(time: 0, value: base),
                GraphControlPoint(time: d * 0.5, value: base + defaultAmplitude(for: property)),
                GraphControlPoint(time: d, value: base),
            ],
            amplitude: defaultAmplitude(for: property),
            frequency: 1.0 / d,
            phase: 0,
            offset: base,
            slope: property == .rotationX || property == .rotationY || property == .rotationZ ? 360 : 1
        )
        clip.tracks.append(track)
        selectedTrackID = track.id
        selectedKeyframeID = track.keyframes.first?.id
        selectedGraphPointID = track.graph.points.first?.id
    }

    func deleteTrack(id: UUID) {
        clip.tracks.removeAll { $0.id == id }
        if selectedTrackID == id {
            selectedTrackID = clip.tracks.first?.id
            selectedKeyframeID = clip.tracks.first?.keyframes.first?.id
        }
    }

    func addKeyframeAtPlayhead(value: Float? = nil, interpolation: KeyframeInterpolation = .easeInOut) {
        guard let idx = selectedTrackIndex else { return }
        let t = clamp(playheadTime, 0, clip.duration)
        let v = value ?? clip.tracks[idx].evaluate(at: t)
        clip.tracks[idx].mode = .keyframes
        clip.tracks[idx].setKeyframe(at: t, value: v, interpolation: interpolation)
        selectedKeyframeID = clip.tracks[idx].keyframes.min(by: { abs($0.time - t) < abs($1.time - t) })?.id
    }

    func deleteSelectedKeyframe() {
        guard let idx = selectedTrackIndex, let keyID = selectedKeyframeID else { return }
        clip.tracks[idx].keyframes.removeAll { $0.id == keyID }
        selectedKeyframeID = clip.tracks[idx].keyframes.first?.id
    }

    func bakeSelectedGraphToKeyframes(samples: Int = 12) {
        guard let idx = selectedTrackIndex else { return }
        let keys = clip.tracks[idx].graph.bakeToKeyframes(sampleCount: samples, duration: clip.duration, interpolation: .linear)
        clip.tracks[idx].keyframes = keys
        clip.tracks[idx].mode = .keyframes
        selectedKeyframeID = keys.first?.id
    }

    func applyPreset(_ preset: AnimatorPreset) {
        let rig = clip.wheelRig
        switch preset {
        case .spinWheelsGraph:
            if let rig, !rig.isEmpty {
                for slot in WheelSlot.allCases where !rig[slot].submeshIndices.isEmpty {
                    let target = AnimationTarget.submeshGroup(
                        name: "Wheel \(slot.shortLabel)",
                        indices: rig[slot].submeshIndices,
                        pivot: rig[slot].pivot
                    )
                    clip.tracks.removeAll { $0.target.id == target.id && $0.property == .rotationX }
                    let track = AnimationTrack(
                        target: target,
                        property: .rotationX,
                        mode: .graph,
                        graph: AnimationGraphSpec(kind: .linear, offset: 0, slope: -360)
                    )
                    clip.tracks.append(track)
                    selectedTrackID = track.id
                }
                previewWheelsEnabled = false
            } else {
                addTrack(target: .wholeMesh, property: .rotationX, mode: .graph)
                if let idx = selectedTrackIndex {
                    clip.tracks[idx].graph.kind = .linear
                    clip.tracks[idx].graph.slope = 360
                }
            }
        case .steerSweepGraph:
            if let rig, !rig.frontLeft.submeshIndices.isEmpty || !rig.frontRight.submeshIndices.isEmpty {
                for slot in [WheelSlot.frontLeft, .frontRight] where !rig[slot].submeshIndices.isEmpty {
                    let target = AnimationTarget.submeshGroup(
                        name: "Wheel \(slot.shortLabel)",
                        indices: rig[slot].submeshIndices,
                        pivot: rig[slot].pivot
                    )
                    clip.tracks.removeAll { $0.target.id == target.id && $0.property == .rotationY }
                    let track = AnimationTrack(
                        target: target,
                        property: .rotationY,
                        mode: .graph,
                        graph: AnimationGraphSpec(kind: .sine, amplitude: 28, frequency: 0.5, offset: 0)
                    )
                    clip.tracks.append(track)
                    selectedTrackID = track.id
                }
                previewWheelsEnabled = false
            } else {
                addTrack(target: .wholeMesh, property: .rotationY, mode: .graph)
            }
        case .bounceGraph:
            let track = AnimationTrack(
                target: .wholeMesh,
                property: .positionY,
                mode: .graph,
                graph: AnimationGraphSpec(kind: .bounce, amplitude: 0.35, frequency: 1.0, offset: 0)
            )
            clip.tracks.removeAll { $0.target == .wholeMesh && $0.property == .positionY }
            clip.tracks.append(track)
            selectedTrackID = track.id
        case .turntableKeyframes:
            clip.tracks.removeAll { $0.target == .wholeMesh && $0.property == .rotationY }
            let d = clip.duration
            let track = AnimationTrack(
                target: .wholeMesh,
                property: .rotationY,
                mode: .keyframes,
                keyframes: [
                    AnimationKeyframe(time: 0, value: 0, interpolation: .linear),
                    AnimationKeyframe(time: d * 0.5, value: 180, interpolation: .linear),
                    AnimationKeyframe(time: d, value: 360, interpolation: .linear),
                ]
            )
            clip.tracks.append(track)
            selectedTrackID = track.id
            selectedKeyframeID = track.keyframes.first?.id
        }
        isPlaying = true
    }

    private func defaultAmplitude(for property: AnimationProperty) -> Float {
        switch property {
        case .rotationX, .rotationY, .rotationZ: 45
        case .positionX, .positionY, .positionZ: 0.4
        case .scaleX, .scaleY, .scaleZ: 0.25
        }
    }

    // MARK: - Camera Presets & Orbit

    func setCameraPreset(_ preset: AnimatorCameraPreset) {
        let modelSize = (model?.bounds.size ?? Vec3(2, 1.5, 4)) * effectiveScale
        let radius = max(modelSize.length * 0.65, 2.2)
        orbitTarget = Vec3(0, modelSize.y * 0.42, 0)
        switch preset {
        case .threeQuarter:
            orbitYaw = 0.65
            orbitPitch = 0.24
            orbitDistance = radius * 1.45
        case .side:
            orbitYaw = .pi * 0.5
            orbitPitch = 0.08
            orbitDistance = radius * 1.4
        case .front:
            orbitYaw = 0
            orbitPitch = 0.10
            orbitDistance = radius * 1.4
        case .wheel:
            if let fl = clip.wheelRig?.frontLeft, !fl.submeshIndices.isEmpty {
                let p = effectiveRotation.rotate(fl.pivot) * effectiveScale
                orbitTarget = p
                orbitYaw = 1.15
                orbitPitch = 0.14
                orbitDistance = max(radius * 0.55, 1.8)
            } else {
                orbitYaw = 1.15
                orbitPitch = 0.14
                orbitDistance = radius * 0.75
            }
        case .top:
            orbitYaw = 0
            orbitPitch = 1.35
            orbitDistance = radius * 1.6
        }
    }

    // MARK: - Render Loop & Input

    private func currentCamera() -> Camera {
        let size = view.pixelSize
        let aspect = size.height > 0 ? Float(size.width / size.height) : 1.6
        let horiz = cos(orbitPitch)
        let eye = orbitTarget + Vec3(sin(orbitYaw) * horiz, sin(orbitPitch), cos(orbitYaw) * horiz) * orbitDistance
        var camera = Camera(position: eye, target: orbitTarget, up: .up, fieldOfViewY: Float(46).degreesToRadians,
                            near: 0.08, far: 500, aspect: aspect)
        camera.update()
        return camera
    }

    private func frame(_ info: BSFrameInfo) {
        elapsedTime = info.time
        guard let renderer, let context else { return }
        let dt = info.deltaTime

        if isPlaying {
            let next = playheadTime + dt * playbackSpeed
            if clip.isLooping {
                let len = max(clip.duration, 0.05)
                let mod = next.truncatingRemainder(dividingBy: len)
                playheadTime = mod >= 0 ? mod : mod + len
            } else if next >= clip.duration {
                playheadTime = clip.duration
                isPlaying = false
            } else {
                playheadTime = next
            }
        }

        if previewWheelsEnabled {
            let speedMS = wheelPreviewSpeedKPH / 3.6
            wheelSpinAngle += (speedMS / 0.36) * dt
        }

        guard let drawable = view.nextDrawable(), let commandBuffer = context.makeCommandBuffer() else { return }
        let camera = currentCamera()

        let scaleVec = Vec3(effectiveScale, effectiveScale, effectiveScale)
        let evalPose = clip.evaluate(
            at: playheadTime,
            model: model,
            assetRotation: effectiveRotation,
            assetScale: scaleVec
        )

        var subTransforms = evalPose.submeshTransforms
        if previewWheelsEnabled, let rig = clip.wheelRig, !rig.isEmpty {
            let steerRad = wheelPreviewSteerDegrees.degreesToRadians
            let bounceComp = clamp(0.35 + wheelPreviewBounceMM / 60.0, 0, 1)
            let synthWheels: [WheelState] = (0..<4).map { idx in
                var w = WheelState()
                w.spin = wheelSpinAngle
                w.steerAngle = idx < 2 ? steerRad : 0
                w.compression = bounceComp
                return w
            }
            let wheelMats = rig.submeshTransforms(
                wheels: synthWheels,
                assetRotation: effectiveRotation,
                assetScale: scaleVec
            )
            for (subIdx, wheelMat) in wheelMats {
                if let animMat = subTransforms[subIdx] {
                    subTransforms[subIdx] = animMat * wheelMat
                } else {
                    subTransforms[subIdx] = wheelMat
                }
            }
        }

        let baseMat = Mat4.compose(translation: .zero, rotation: effectiveRotation, scale: scaleVec)
        let meshMat = evalPose.rootDelta * baseMat

        renderer.dynamicObjects = [
            SceneObject(assetID: Self.studioFloorAsset, transform: .identity),
            SceneObject(assetID: assetID, transform: meshMat, submeshTransforms: subTransforms),
        ]

        var debug = DebugDraw()
        drawStageGrid(into: &debug)
        drawSelectionHighlight(into: &debug, meshMatrix: meshMat, submeshTransforms: subTransforms)

        renderer.encode(into: commandBuffer, camera: camera, target: drawable.texture, time: Float(elapsedTime), debug: debug)
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    private func drawStageGrid(into debug: inout DebugDraw) {
        let minor = SIMD4<Float>(0.32, 0.34, 0.38, 0.45)
        let majorX = SIMD4<Float>(0.85, 0.30, 0.25, 0.8)
        let majorZ = SIMD4<Float>(0.25, 0.55, 0.95, 0.8)
        for i in -6...6 {
            let v = Float(i)
            debug.line(Vec3(v, 0.002, -6), Vec3(v, 0.002, 6), color: i == 0 ? majorZ : minor)
            debug.line(Vec3(-6, 0.002, v), Vec3(6, 0.002, v), color: i == 0 ? majorX : minor)
        }
    }

    private func drawSelectionHighlight(
        into debug: inout DebugDraw,
        meshMatrix: Mat4,
        submeshTransforms: [Int: Mat4]
    ) {
        guard let model else { return }
        let gold = SIMD4<Float>(1.0, 0.78, 0.15, 1.0)
        let cyan = SIMD4<Float>(0.2, 0.85, 1.0, 1.0)

        func drawBox(_ bounds: AABB, mat: Mat4, color: SIMD4<Float>) {
            let minP = bounds.min
            let maxP = bounds.max
            let corners = [
                Vec3(minP.x, minP.y, minP.z), Vec3(maxP.x, minP.y, minP.z),
                Vec3(maxP.x, maxP.y, minP.z), Vec3(minP.x, maxP.y, minP.z),
                Vec3(minP.x, minP.y, maxP.z), Vec3(maxP.x, minP.y, maxP.z),
                Vec3(maxP.x, maxP.y, maxP.z), Vec3(minP.x, maxP.y, maxP.z),
            ].map { mat.transformPoint($0) }
            let edges = [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),(0,4),(1,5),(2,6),(3,7)]
            for (a, b) in edges {
                debug.line(corners[a], corners[b], color: color, overlay: true)
            }
        }

        if let subIndex = selectedSubmeshIndex, model.submeshes.indices.contains(subIndex) {
            let m = meshMatrix * (submeshTransforms[subIndex] ?? .identity)
            drawBox(model.submeshes[subIndex].bounds, mat: m, color: gold)
        }
        if let slot = selectedWheelSlot, let rig = clip.wheelRig {
            for idx in rig[slot].submeshIndices where model.submeshes.indices.contains(idx) {
                let m = meshMatrix * (submeshTransforms[idx] ?? .identity)
                drawBox(model.submeshes[idx].bounds, mat: m, color: cyan)
            }
        }
    }

    private func mouse(_ event: BSMouseEvent) {
        switch event.kind {
        case .dragged:
            if event.button == .other(2) || (event.button == .left && event.modifiers.contains(.shift)) {
                let panScale = orbitDistance * 0.0022
                let right = Vec3(cos(orbitYaw), 0, -sin(orbitYaw))
                orbitTarget -= right * (event.delta.x * panScale)
                orbitTarget.y += event.delta.y * panScale
            } else {
                orbitYaw -= event.delta.x * 0.008
                orbitPitch = clamp(orbitPitch + event.delta.y * 0.008, -1.2, 1.48)
            }
        case .scrolled:
            if event.modifiers.contains(.shift) {
                orbitYaw -= event.scroll.x * 0.008
                orbitPitch = clamp(orbitPitch + event.scroll.y * 0.008, -1.2, 1.48)
            } else {
                let factor: Float = event.hasPreciseScrollingDeltas ? 0.01 : 0.08
                orbitDistance = clamp(orbitDistance * (1 - event.scroll.y * factor), 0.75, 45)
            }
        case .magnified:
            orbitDistance = clamp(orbitDistance * (1 - event.magnification), 0.75, 45)
        case .rotated:
            orbitYaw += event.rotation
        default:
            break
        }
    }

    private func key(_ event: BSKeyEvent) -> Bool {
        guard event.isDown, !event.isRepeat else { return false }
        if event.key == .space {
            isPlaying.toggle()
            return true
        }
        return false
    }
}
