/// Error transport for the whole engine.
///
/// The engine never throws on an expected failure. Every recoverable condition is
/// returned as a value, so the hot path stays branch-predictable and allocation-free,
/// and so a failure can never take down a frame.

import Foundation

/// A type-erased engine error.
///
/// Erasing the concrete error type at module boundaries means `BSCore` does not need
/// to know about every error in the engine, and a caller can still inspect a `kind`
/// to decide what to do without string matching.
public struct BSError: Error, Sendable, CustomStringConvertible {
    /// The category of the failure.
    public enum Kind: Sendable, Hashable {
        case notFound
        case invalidArgument
        case unsupported
        case ioFailure
        case corruptData
        case outOfRange
        case deviceFailure
        case internalFailure
    }

    public let kind: Kind
    public let message: String
    /// The file or resource the failure refers to, when there is one.
    public let context: String?

    public init(_ kind: Kind, _ message: String, context: String? = nil) {
        self.kind = kind
        self.message = message
        self.context = context
    }

    public var description: String {
        if let context {
            return "[\(kind)] \(message) (\(context))"
        }
        return "[\(kind)] \(message)"
    }
}

/// The result of an operation that can fail in an expected way.
public enum BSResult<Success, Failure: Error> {
    case success(Success)
    case failure(Failure)

    public var value: Success? {
        guard case .success(let value) = self else { return nil }
        return value
    }

    public var error: Failure? {
        guard case .failure(let error) = self else { return nil }
        return error
    }

    public var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

extension BSResult where Failure == BSError {
    /// Transforms a successful value, leaving a failure untouched.
    public func map<T>(_ transform: (Success) -> T) -> BSResult<T, BSError> {
        switch self {
        case .success(let value): .success(transform(value))
        case .failure(let error): .failure(error)
        }
    }

    /// Transforms a successful value into another result.
    public func flatMap<T>(_ transform: (Success) -> BSResult<T, BSError>) -> BSResult<T, BSError> {
        switch self {
        case .success(let value): transform(value)
        case .failure(let error): .failure(error)
        }
    }
}

extension BSResult {
    /// Returns the value, or `nil` on failure.
    public func valueOrNil() -> Success? {
        guard case .success(let value) = self else { return nil }
        return value
    }
}
