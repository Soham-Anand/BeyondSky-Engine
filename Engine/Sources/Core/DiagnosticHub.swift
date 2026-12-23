/// Structured logging and diagnostics.
///
/// The engine writes everything through `DiagnosticHub` rather than `print`. That
/// gives the editor a live console, gives CI something to assert on, and — crucially
/// — means the engine's own output is separable from the game's.

import Foundation

/// The severity of a diagnostic message.
public enum BSLogLevel: Int, Sendable, Comparable, CaseIterable {
    case debug = 0
    case info = 1
    case warning = 2
    case error = 3

    public static func < (lhs: BSLogLevel, rhs: BSLogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .debug: "DEBUG"
        case .info: "INFO "
        case .warning: "WARN "
        case .error: "ERROR"
        }
    }
}

/// A single diagnostic record.
public struct BSLogEntry: Sendable, Identifiable {
    public let id: UInt64
    public let level: BSLogLevel
    public let channel: String
    public let message: String
    /// Monotonic seconds since the hub was created.
    public let timestamp: Double

    public var formatted: String {
        "[\(level.label)] \(channel): \(message)"
    }
}

/// The engine's logging sink.
///
/// A ring buffer of recent entries backs the in-game console and the telemetry
/// window, so a frame-time spike can be correlated with what the engine logged.
public final class DiagnosticHub: @unchecked Sendable {
    /// The shared hub.
    public static let shared = DiagnosticHub()

    private let lock = NSLock()
    private var entries: [BSLogEntry] = []
    private var nextID: UInt64 = 0
    private var minimumLevel: BSLogLevel = .info
    private let capacity: Int

    /// The moment the hub was created, used as the timestamp origin.
    public let origin: DispatchTime

    public init(capacity: Int = 512) {
        self.capacity = capacity
        self.origin = .now()
    }

    /// Messages below this level are discarded.
    public var level: BSLogLevel {
        get {
            lock.lock()
            defer { lock.unlock() }
            return minimumLevel
        }
        set {
            lock.lock()
            minimumLevel = newValue
            lock.unlock()
        }
    }

    /// Records a message.
    public func log(_ level: BSLogLevel, _ channel: String, _ message: String) {
        guard level >= self.level else { return }

        lock.lock()
        defer { lock.unlock() }

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - origin.uptimeNanoseconds) / 1e9
        entries.append(
            BSLogEntry(id: nextID, level: level, channel: channel, message: message, timestamp: elapsed)
        )
        nextID &+= 1

        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    public func debug(_ channel: String, _ message: String) {
        log(.debug, channel, message)
    }

    public func info(_ channel: String, _ message: String) {
        log(.info, channel, message)
    }

    public func warning(_ channel: String, _ message: String) {
        log(.warning, channel, message)
    }

    public func error(_ channel: String, _ message: String) {
        log(.error, channel, message)
    }

    /// A snapshot of the recent entries, oldest first.
    public var recent: [BSLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }
}
