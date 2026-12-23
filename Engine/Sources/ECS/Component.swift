/// Entities and components.
///
/// The storage model is described in full in `docs/architecture/ecs.md`. In short:
/// entities are grouped into **archetypes** by their exact component signature, and
/// each component type is stored as a **column** — a contiguous array of values.
/// Bulk iteration walks one contiguous array, which is what makes the simulation fast.

import Foundation

/// A stable reference to an entity.
///
/// Eight bytes: a 32-bit index and a 32-bit generation. The generation increments
/// when an index is recycled, so a stale handle fails its lookup instead of silently
/// addressing a different entity.
@frozen
public struct Entity: Sendable, Hashable, Comparable {
    @usableFromInline internal var index: UInt32
    @usableFromInline internal var generation: UInt32

    @inlinable
    public init(index: UInt32, generation: UInt32) {
        self.index = index
        self.generation = generation
    }

    /// The raw packed representation, useful for compact storage.
    @inlinable
    public var raw: UInt64 {
        (UInt64(generation) << 32) | UInt64(index)
    }

    public static func < (a: Entity, b: Entity) -> Bool {
        a.index == b.index ? a.generation < b.generation : a.index < b.index
    }
}

// MARK: - Component identity

/// A runtime identifier for a component type.
///
/// Assigned by the type registry on first use. Two runs of the engine may assign
/// different values; what matters is that the value is stable within a run.
public struct ComponentTypeID: Sendable, Hashable, Comparable {
    public let rawValue: UInt32

    init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static func < (a: ComponentTypeID, b: ComponentTypeID) -> Bool {
        a.rawValue < b.rawValue
    }
}

/// A piece of state that can be attached to an entity.
///
/// Components must be `Sendable` and should be value types. Reference-typed
/// components are permitted but defeat the purpose of columnar storage, because
/// iteration would chase a pointer per entity.
public protocol Component: Sendable {
    /// The runtime identity of this component type.
    static var componentTypeID: ComponentTypeID { get }

    /// Where instances of this component are stored.
    static var storage: ComponentStorage { get }

    /// Whether this component carries no payload.
    ///
    /// A tag contributes to an archetype's signature but allocates no column, which
    /// makes membership tests free.
    static var isTag: Bool { get }

    /// Creates a default-initialised instance.
    ///
    /// Components are default-constructed when an entity gains one, so a component
    /// that cannot be meaningfully default-initialised should be a tag, or should
    /// always be set in the same frame it is added.
    init()
}

/// Where a component's values live.
public enum ComponentStorage: Sendable {
    /// A column inside the archetype. The default, and the fastest to iterate.
    case archetype
    /// A sparse set. Opt in for tag-like components that are read as membership
    /// tests only.
    case sparseSet
}

public extension Component {
    static var storage: ComponentStorage { .archetype }
    static var isTag: Bool { false }
}

/// A component with no payload.
public protocol TagComponent: Component {}

public extension TagComponent {
    static var isTag: Bool { true }
}

// MARK: - Type registry

/// Assigns and caches runtime component type identifiers.
///
/// A component's identifier is derived from its Swift type identity, hashed into a
/// 32-bit value. The registry exists so that the same type always maps to the same
/// identifier within a run, even across module boundaries.
///
/// The registry also owns the **column factory** for each component type. An
/// archetype needs a column of the correct generic type, but it only knows component
/// *identifiers* — so the factory registered here is what bridges the two.
public enum ComponentTypeRegistry {
    /// The mutable state, behind a lock, in a Sendable box.
    ///
    /// Swift 6 forbids mutable global state, so the storage lives inside a class
    /// that is explicitly opted out of the check — justified because every access is
    /// serialised by the lock.
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var identifiers: [ObjectIdentifier: ComponentTypeID] = [:]
        var factories: [ComponentTypeID: () -> AnyColumnStorage] = [:]
        var tags: Set<ComponentTypeID> = []
        var next: UInt32 = 1
    }

    private static let storage = Storage()

    /// The identifier for a component type, registering its column factory if needed.
    static func register<T: Component>(_ type: T.Type) -> ComponentTypeID {
        let key = ObjectIdentifier(type)
        let storage = storage

        storage.lock.lock()
        defer { storage.lock.unlock() }

        let identifier: ComponentTypeID
        if let existing = storage.identifiers[key] {
            identifier = existing
        } else {
            identifier = ComponentTypeID(rawValue: storage.next)
            storage.next += 1
            storage.identifiers[key] = identifier
        }

        if storage.factories[identifier] == nil {
            storage.factories[identifier] = { TypedColumn<T>(componentTypeID: identifier) }
        }
        if T.isTag {
            storage.tags.insert(identifier)
        }

        return identifier
    }

    /// The identifier for a type, without registering a column factory.
    ///
    /// Used for query construction, where only the identity matters. If the type is
    /// later used as a component, `register` supplies the factory.
    public static func id(of type: Any.Type) -> ComponentTypeID {
        let key = ObjectIdentifier(type)
        let storage = storage

        storage.lock.lock()
        defer { storage.lock.unlock() }

        if let existing = storage.identifiers[key] {
            return existing
        }

        let identifier = ComponentTypeID(rawValue: storage.next)
        storage.next += 1
        storage.identifiers[key] = identifier
        return identifier
    }

    /// Creates a column for a component type, or returns nil for a tag.
    static func makeColumn(for identifier: ComponentTypeID) -> AnyColumnStorage? {
        let storage = storage

        storage.lock.lock()
        defer { storage.lock.unlock() }

        if storage.tags.contains(identifier) {
            return nil
        }
        return storage.factories[identifier]?()
    }

    /// Whether a component type carries no payload.
    static func isTag(_ identifier: ComponentTypeID) -> Bool {
        let storage = storage
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.tags.contains(identifier)
    }
}

public extension Component {
    static var componentTypeID: ComponentTypeID {
        ComponentTypeRegistry.register(Self.self)
    }
}
