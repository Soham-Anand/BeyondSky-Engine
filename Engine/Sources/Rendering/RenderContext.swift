/// The Metal device, queue, and what the hardware can do.
///
/// `RenderContext` is the single place that knows about Metal. Everything above it
/// talks in engine types, so the renderer stays swappable in principle and readable
/// in practice.

import Foundation
import Metal

/// What the current GPU can do.
///
/// Feature differences are expressed as **data**, not as branching on a backend
/// enum. That keeps the hot path free of abstraction tax and makes a capability
/// difference a value you can read off a struct rather than a code path you have to
/// trace.
public struct RenderCapabilities: Sendable {
    /// The marketing name of the GPU.
    public let deviceName: String
    /// The Apple GPU family, which gates Metal 3 features.
    public let gpuFamily: Int
    /// The maximum dimension of a 1D or 2D texture.
    public let maximumTextureDimension: Int
    /// The maximum size of a single buffer, in bytes.
    public let maximumBufferLength: Int
    /// The recommended working set size for the GPU, in bytes.
    ///
    /// The renderer uses this as the residency budget: the total size of resident
    /// GPU resources should stay inside it.
    public let recommendedWorkingSetSize: UInt64
    /// Whether the device supports the `Apple4` family (Metal 3).
    public var supportsMetal3: Bool { gpuFamily >= 4 }
    /// Whether the device is currently in Low Power Mode.
    public let isLowPowerModeEnabled: Bool
    /// Whether the system is thermally constrained.
    public let isThermallyConstrained: Bool

    public init(
        deviceName: String,
        gpuFamily: Int,
        maximumTextureDimension: Int,
        maximumBufferLength: Int,
        recommendedWorkingSetSize: UInt64,
        isLowPowerModeEnabled: Bool,
        isThermallyConstrained: Bool
    ) {
        self.deviceName = deviceName
        self.gpuFamily = gpuFamily
        self.maximumTextureDimension = maximumTextureDimension
        self.maximumBufferLength = maximumBufferLength
        self.recommendedWorkingSetSize = recommendedWorkingSetSize
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isThermallyConstrained = isThermallyConstrained
    }

    /// Reads the capabilities of a Metal device.
    public static func describe(_ device: MTLDevice) -> RenderCapabilities {
        var family = 1
        if device.supportsFamily(.apple4) { family = 4 }
        else if device.supportsFamily(.apple3) { family = 3 }
        else if device.supportsFamily(.apple2) { family = 2 }

        let processInfo = ProcessInfo.processInfo

        return RenderCapabilities(
            deviceName: device.name,
            gpuFamily: family,
            maximumTextureDimension: 16_384, // the floor every Metal GPU supports
            maximumBufferLength: 2 * 1024 * 1024 * 1024,
            recommendedWorkingSetSize: device.recommendedMaxWorkingSetSize,
            isLowPowerModeEnabled: processInfo.isLowPowerModeEnabled,
            isThermallyConstrained: processInfo.thermalState == .serious
                || processInfo.thermalState == .critical
        )
    }
}

/// The Metal device, command queue, and the formats the renderer works in.
public final class RenderContext: @unchecked Sendable {
    /// The Metal device.
    public let device: MTLDevice
    /// The command queue all command buffers are submitted to.
    public let commandQueue: MTLCommandQueue
    /// What the hardware can do.
    public let capabilities: RenderCapabilities

    /// The format of the swapchain.
    public let colorPixelFormat: MTLPixelFormat
    /// The format of the depth buffer.
    public let depthPixelFormat: MTLPixelFormat
    /// The sample count of the swapchain.
    public let sampleCount: Int

    /// The size of the drawable, in pixels.
    public private(set) var drawableSize: CGSize = .zero

    /// The scale applied to the render target, used for dynamic resolution.
    public var renderScale: Float = 1.0

    /// Creates a render context.
    ///
    /// - Parameters:
    ///   - device: the device to use. Pass the same device the drawable layer is
    ///     bound to — a layer and its renderer must agree, or `nextDrawable()`
    ///     yields nothing.
    ///   - sampleCount: the MSAA sample count of the swapchain.
    /// - Returns: nil if the machine has no usable Metal device.
    public init?(device: MTLDevice? = nil, sampleCount: Int = 1) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue()
        else {
            throw BSError(.deviceFailure, "No Metal device could be created on this system")
        }

        self.device = device
        self.commandQueue = commandQueue
        self.capabilities = RenderCapabilities.describe(device)
        self.colorPixelFormat = .bgra8Unorm
        self.depthPixelFormat = .depth32Float
        self.sampleCount = sampleCount

        DiagnosticHub.shared.info("Rendering", "Metal device: \(device.name)")
    }

    /// The size of the render target, in pixels, after the render scale is applied.
    public var scaledDrawableSize: CGSize {
        CGSize(
            width: max(1, (drawableSize.width * CGFloat(renderScale)).rounded()),
            height: max(1, (drawableSize.height * CGFloat(renderScale)).rounded())
        )
    }

    /// Updates the drawable size.
    public func setDrawableSize(_ size: CGSize) {
        drawableSize = size
    }

    /// Creates a command buffer.
    public func makeCommandBuffer() -> MTLCommandBuffer? {
        commandQueue.makeCommandBuffer()
    }

    /// Creates a shader library from Metal source compiled at runtime.
    ///
    /// The library is cached by source hash so repeated loads are free.
    public func makeLibrary(source: String, name: String = "default") throws -> MTLLibrary {
        let cacheKey = "\(name):\(source.hashValue)"

        if let cached = Self.libraryCache[cacheKey] {
            return cached
        }

        let options = MTLCompileOptions()
        options.fastMathEnabled = true

        do {
            let library = try device.makeLibrary(source: source, options: options)
            Self.libraryCache[cacheKey] = library
            return library
        } catch {
            throw BSError(.deviceFailure, "Metal compilation failed: \(error)", context: name)
        }
    }

    /// Creates a shader library from a `.metal` file in the bundle.
    public func makeLibrary(fileNamed name: String, in bundle: Bundle) throws -> MTLLibrary {
        let cacheKey = "file:\(name)"

        if let cached = Self.libraryCache[cacheKey] {
            return cached
        }

        guard let url = bundle.url(forResource: name, withExtension: "metallib"),
              let library = try? device.makeLibrary(URL: url)
        else {
            throw BSError(.notFound, "Metal library '\(name).metallib' not found in the bundle")
        }

        Self.libraryCache[cacheKey] = library
        return library
    }

    private static let libraryCache: NSLockBox = NSLockBox()

    /// A small mutex for the library cache.
    private final class NSLockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: MTLLibrary] = [:]

        subscript(key: String) -> MTLLibrary? {
            get {
                lock.lock()
                defer { lock.unlock() }
                return storage[key]
            }
            set {
                lock.lock()
                storage[key] = newValue
                lock.unlock()
            }
        }
    }
}
