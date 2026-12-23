/// Bump allocation for per-frame scratch data.
///
/// Everything that would otherwise allocate during a frame — visibility lists, draw
/// batches, culling results, particle state — comes from here. Resetting the arena
/// at the top of each frame is a single pointer assignment, so the engine's
/// steady-state allocation rate is effectively zero.
///
/// The arena only ever holds **trivial, non-owning** types. If something in the
/// arena needs `deinit` to run, it does not belong in the arena — put it in a real
/// allocation instead.

import Foundation

/// A bump allocator for short-lived, frame-scoped memory.
///
/// Not thread-safe: use one arena per thread.
public final class FrameArena {
    private let storage: UnsafeMutableRawPointer
    private let capacity: Int
    private var offset: Int = 0

    /// The number of bytes handed out since the last reset.
    public private(set) var bytesUsed: Int = 0

    /// The number of bytes the arena can hold.
    public let capacityBytes: Int

    /// Creates an arena with the given capacity in bytes.
    public init(capacityBytes: Int = 2 * 1024 * 1024) {
        self.capacityBytes = capacityBytes
        self.capacity = capacityBytes
        self.storage = UnsafeMutableRawPointer.allocate(
            byteCount: capacityBytes,
            alignment: 64
        )
    }

    deinit {
        storage.deallocate()
    }

    /// Allocates uninitialized memory for `count` elements of `type`.
    ///
    /// - Returns: a buffer over the allocation, or `nil` if the arena is full.
    public func allocate<T>(
        count: Int,
        of type: T.Type = T.self
    ) -> UnsafeMutableBufferPointer<T>? {
        let byteCount = count * MemoryLayout<T>.stride
        let alignment = MemoryLayout<T>.alignment

        // Align the offset so the returned pointer meets the type's alignment.
        let aligned = (offset + alignment - 1) & ~(alignment - 1)

        guard aligned + byteCount <= capacity else {
            DiagnosticHub.shared.warning(
                "FrameArena",
                "Out of space: needed \(byteCount) bytes, \(capacity - aligned) available"
            )
            return nil
        }

        offset = aligned + byteCount
        bytesUsed = offset

        return UnsafeMutableBufferPointer<T>(
            start: storage.advanced(by: aligned).assumingMemoryBound(to: T.self),
            count: count
        )
    }

    /// Allocates initialized memory for `count` elements of `type`.
    public func allocateInitialized<T>(
        count: Int,
        of type: T.Type = T.self,
        defaultValue: T
    ) -> UnsafeMutableBufferPointer<T>? {
        guard let buffer = allocate(count: count, of: type) else { return nil }
        buffer.initialize(repeating: defaultValue)
        return buffer
    }

    /// Discards every allocation, keeping the backing storage for reuse.
    public func reset() {
        offset = 0
        bytesUsed = 0
    }

    /// The number of bytes still available.
    public var remainingBytes: Int { capacity - offset }
}
