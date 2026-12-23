/// The world: entity storage, archetype management, and queries.
///
/// The storage model is described in full in `docs/architecture/ecs.md`. In short:
/// entities are grouped into **archetypes** by their exact component signature, and
/// each component type is stored as a **column** — a contiguous array of values.
/// Bulk iteration walks one contiguous array, which is what makes the simulation fast.
///
/// This implementation stores column values in `ContiguousArray`, which is
/// contiguous and supports zero-copy access through `withUnsafeBufferPointer`. It
/// trades a few percent of theoretical throughput against a large reduction in
/// lifetime-management complexity. If profiling ever demands it, the storage behind
/// `TypedColumn` can be swapped for a raw allocation without changing anything
/// above it.

import Foundation

/// The number of entities in one iteration chunk.
///
/// A chunk is the unit of iteration, of parallel dispatch, and of change detection.
/// 256 is large enough that per-chunk overhead amortizes, and small enough that a
/// chunk's component data stays cache-resident.
public let entityChunkSize = 256

// MARK: - Column storage

/// Type-erased storage for one component type inside an archetype.
protocol AnyColumnStorage: AnyObject {
    var componentTypeID: ComponentTypeID { get }
    var count: Int { get }

    /// Appends a default-initialised value and returns its row.
    func appendDefault() -> Int

    /// Copies a value from another column of the same type.
    func copyRow(from source: AnyColumnStorage, sourceRow: Int, toRow: Int)

    /// Swaps two rows.
    func swapRows(_ a: Int, _ b: Int)

    /// Removes the last row.
    func removeLast()
}

/// A column of values of one component type.
final class TypedColumn<T: Component>: AnyColumnStorage {
    let componentTypeID: ComponentTypeID
    private var values: ContiguousArray<T>

    init(componentTypeID: ComponentTypeID) {
        self.componentTypeID = componentTypeID
        self.values = ContiguousArray()
        self.values.reserveCapacity(256)
    }

    var count: Int { values.count }

    func appendDefault() -> Int {
        values.append(T())
        return values.count - 1
    }

    func copyRow(from source: AnyColumnStorage, sourceRow: Int, toRow: Int) {
        guard let source = source as? TypedColumn<T> else { return }
        values[toRow] = source.values[sourceRow]
    }

    func swapRows(_ a: Int, _ b: Int) {
        guard a != b, a < values.count, b < values.count else { return }
        values.swapAt(a, b)
    }

    func removeLast() {
        guard !values.isEmpty else { return }
        values.removeLast()
    }

    /// Typed, zero-copy access to a row range.
    ///
    /// The pointer is only valid for the duration of `body`.
    func withRows<R>(
        _ range: Range<Int>,
        _ body: (UnsafeMutableBufferPointer<T>) -> R
    ) -> R {
        values.withUnsafeMutableBufferPointer { (buffer: inout UnsafeMutableBufferPointer<T>) in
            let slice = UnsafeMutableBufferPointer(
                start: buffer.baseAddress!.advanced(by: range.lowerBound),
                count: range.count
            )
            return body(slice)
        }
    }

    /// Typed, zero-copy access to the whole column.
    func withAll<R>(_ body: (UnsafeMutableBufferPointer<T>) -> R) -> R {
        values.withUnsafeMutableBufferPointer { (buffer: inout UnsafeMutableBufferPointer<T>) in
            body(buffer)
        }
    }
}

// MARK: - Archetype

/// A group of entities that share an exact component signature.
public final class Archetype {
    /// The component types present, sorted by identifier.
    public let signature: [ComponentTypeID]

    /// The entity in each row.
    private(set) var entities: ContiguousArray<Entity>

    /// One column per non-tag component type, keyed by type identifier.
    private var columns: [ComponentTypeID: AnyColumnStorage]

    /// Per-chunk change stamps, one per component type, per chunk.
    ///
    /// A chunk whose stamp for a type is unchanged since the last query can be
    /// skipped entirely, which is what makes `Changed<T>` queries cheap.
    private var chunkVersions: [ComponentTypeID: [UInt32]]

    /// The current version of each component type.
    private var currentVersions: [ComponentTypeID: UInt32] = [:]

    /// The archetype's identifier.
    public let id: Int

    init(id: Int, signature: [ComponentTypeID]) {
        self.id = id
        self.signature = signature
        self.entities = ContiguousArray()
        self.entities.reserveCapacity(256)
        self.columns = [:]
        self.chunkVersions = [:]

        for typeID in signature {
            chunkVersions[typeID] = []
            currentVersions[typeID] = 0
        }
    }

    /// The number of entities in the archetype.
    public var count: Int { entities.count }

    /// The number of chunks in the archetype.
    public var chunkCount: Int {
        (entities.count + entityChunkSize - 1) / entityChunkSize
    }

    /// Whether the archetype has a component type.
    public func has(_ typeID: ComponentTypeID) -> Bool {
        signature.contains(typeID)
    }

    /// The column for a component type, or nil for a tag.
    func column(for typeID: ComponentTypeID) -> AnyColumnStorage? {
        columns[typeID]
    }

    /// Installs a column for its own component type.
    func install(_ column: AnyColumnStorage) {
        columns[column.componentTypeID] = column
    }

    /// The row of an entity, or nil if it is not in this archetype.
    func row(of entity: Entity) -> Int? {
        entities.firstIndex(of: entity)
    }

    /// Appends an entity with a default-initialised value for every component.
    @discardableResult
    func appendEntity(_ entity: Entity) -> Int {
        let row = entities.count
        entities.append(entity)

        for typeID in signature {
            _ = columns[typeID]?.appendDefault()
        }
        return row
    }

    /// Removes the entity at `row`, moving the last row into its place.
    ///
    /// Swap-removal is O(1). The trade is that entity order within an archetype is
    /// not stable — which is why iteration order is defined by row index and not by
    /// entity identity. The returned entity is the one moved into `row`, if any.
    @discardableResult
    func removeEntity(at row: Int) -> Entity? {
        precondition(row >= 0 && row < entities.count, "row out of bounds")

        let last = entities.count - 1
        var movedEntity: Entity?
        if row != last {
            entities.swapAt(row, last)
            movedEntity = entities[row]
            for typeID in signature {
                columns[typeID]?.swapRows(row, last)
            }
        }

        entities.removeLast()
        for typeID in signature {
            columns[typeID]?.removeLast()
        }
        return movedEntity
    }

    /// Marks a component type as modified in the chunk containing `row`.
    func markChanged(_ typeID: ComponentTypeID, row: Int) {
        currentVersions[typeID, default: 0] &+= 1
        let version = currentVersions[typeID]!

        let chunk = row / entityChunkSize
        var stamps = chunkVersions[typeID] ?? []
        while stamps.count <= chunk {
            stamps.append(0)
        }
        stamps[chunk] = version
        chunkVersions[typeID] = stamps
    }

    /// The version of a component type in the chunk containing `row`.
    public func version(of typeID: ComponentTypeID, row: Int) -> UInt32 {
        let chunk = row / entityChunkSize
        guard let stamps = chunkVersions[typeID], chunk < stamps.count else { return 0 }
        return stamps[chunk]
    }
}

// MARK: - Entity records

private struct EntityRecord {
    var generation: UInt32 = 1
    var archetypeID: Int = -1
    var row: Int = -1
}

// MARK: - World

/// The simulation world: entity storage, component storage, and queries.
public final class World: @unchecked Sendable {
    private var records: ContiguousArray<EntityRecord> = []
    private var freeIndices: [UInt32] = []
    private var archetypes: [Archetype] = []

    /// Maps a component signature to its archetype.
    private var archetypeIndex: [[ComponentTypeID]: Int] = [:]

    /// Cached query plans, invalidated when the archetype set changes.
    private var queryCache: [QuerySignature: [QueryChunk]] = [:]

    /// The number of entities created over the lifetime of the world.
    public private(set) var totalCreated: UInt64 = 0

    public init() {
        records.reserveCapacity(1024)
        _ = makeArchetype(signature: [])
    }

    // MARK: Entity lifetime

    /// Creates an entity in the empty archetype.
    public func createEntity() -> Entity {
        totalCreated &+= 1

        if let recycled = freeIndices.popLast() {
            let index = Int(recycled)
            records[index].generation &+= 1
            let entity = Entity(index: recycled, generation: records[index].generation)
            let row = archetypes[0].appendEntity(entity)
            records[index].archetypeID = archetypes[0].id
            records[index].row = row
            queryCache.removeAll()
            return entity
        }

        let index = UInt32(records.count)
        let entity = Entity(index: index, generation: 1)
        records.append(EntityRecord())
        let row = archetypes[0].appendEntity(entity)
        records[Int(index)].archetypeID = archetypes[0].id
        records[Int(index)].row = row
        queryCache.removeAll()
        return entity
    }

    /// Destroys an entity.
    ///
    /// The entity's index is recycled; the generation increments so that any stale
    /// handle fails its lookup instead of addressing a different entity.
    public func destroyEntity(_ entity: Entity) {
        guard isAlive(entity) else { return }

        let index = Int(entity.index)
        let record = records[index]
        removeEntity(from: archetypes[record.archetypeID], at: record.row)

        records[index].archetypeID = -1
        records[index].row = -1
        freeIndices.append(entity.index)
    }

    /// Whether an entity handle refers to a live entity.
    public func isAlive(_ entity: Entity) -> Bool {
        let index = Int(entity.index)
        guard index >= 0, index < records.count else { return false }
        let record = records[index]
        return record.generation == entity.generation && record.archetypeID >= 0
    }

    /// The number of live entities.
    public var entityCount: Int {
        records.count - freeIndices.count
    }

    /// The number of archetypes.
    public var archetypeCount: Int { archetypes.count }

    /// All archetypes, for inspection.
    public var allArchetypes: [Archetype] { archetypes }

    /// Destroys every entity and forgets every archetype.
    ///
    /// Old entity handles stay invalid: their slots are recycled with a higher
    /// generation, so a stale handle can never address a new entity.
    public func removeAll() {
        for index in records.indices {
            records[index].archetypeID = -1
            records[index].row = -1
        }
        freeIndices = (0..<records.count).reversed().map { UInt32($0) }
        archetypes.removeAll()
        archetypeIndex.removeAll()
        queryCache.removeAll()
        _ = makeArchetype(signature: [])
    }

    /// Removes a row and repairs the record for any entity moved by swap-removal.
    private func removeEntity(from archetype: Archetype, at row: Int) {
        let movedEntity = archetype.removeEntity(at: row)
        if let movedEntity {
            records[Int(movedEntity.index)].row = row
        }
        queryCache.removeAll()
    }

    // MARK: Components

    /// Adds or replaces a component on an entity.
    public func set<T: Component>(_ component: T, for entity: Entity) {
        let typeID = T.componentTypeID

        guard isAlive(entity) else { return }
        let record = records[Int(entity.index)]
        let archetype = archetypes[record.archetypeID]

        if archetype.has(typeID) {
            if let column = archetype.column(for: typeID) as? TypedColumn<T> {
                column.withAll { buffer in
                    buffer[record.row] = component
                }
            }
            archetype.markChanged(typeID, row: record.row)
            return
        }

        // The entity does not have this component: migrate it to the archetype that
        // does, carrying every component the two archetypes share.
        let destination = makeArchetype(signature: archetype.signature + [typeID])
        let newRow = destination.appendEntity(entity)

        for shared in archetype.signature {
            guard shared != typeID, let source = archetype.column(for: shared) else { continue }
            destination.column(for: shared)?.copyRow(
                from: source,
                sourceRow: record.row,
                toRow: newRow
            )
        }

        if let column = destination.column(for: typeID) as? TypedColumn<T> {
            column.withAll { buffer in
                buffer[newRow] = component
            }
        }
        destination.markChanged(typeID, row: newRow)

        removeEntity(from: archetype, at: record.row)
        records[Int(entity.index)].archetypeID = destination.id
        records[Int(entity.index)].row = newRow
    }

    /// Reads a component from an entity.
    public func get<T: Component>(_ type: T.Type, for entity: Entity) -> T? {
        guard isAlive(entity) else { return nil }
        let record = records[Int(entity.index)]
        let archetype = archetypes[record.archetypeID]

        guard let column = archetype.column(for: T.componentTypeID) as? TypedColumn<T> else {
            return nil
        }

        var result: T?
        column.withAll { buffer in
            result = buffer[record.row]
        }
        return result
    }

    /// Whether an entity has a component.
    public func has<T: Component>(_ type: T.Type, for entity: Entity) -> Bool {
        guard isAlive(entity) else { return false }
        let record = records[Int(entity.index)]
        return archetypes[record.archetypeID].has(T.componentTypeID)
    }

    /// Removes a component from an entity.
    public func remove<T: Component>(_ type: T.Type, for entity: Entity) {
        let typeID = T.componentTypeID

        guard isAlive(entity) else { return }
        let record = records[Int(entity.index)]
        let archetype = archetypes[record.archetypeID]

        guard archetype.has(typeID) else { return }

        let destination = makeArchetype(signature: archetype.signature.filter { $0 != typeID })
        let newRow = destination.appendEntity(entity)

        for shared in archetype.signature where shared != typeID {
            guard let source = archetype.column(for: shared) else { continue }
            destination.column(for: shared)?.copyRow(
                from: source,
                sourceRow: record.row,
                toRow: newRow
            )
        }

        removeEntity(from: archetype, at: record.row)
        records[Int(entity.index)].archetypeID = destination.id
        records[Int(entity.index)].row = newRow
    }

    // MARK: Archetypes

    /// Finds or creates the archetype with the given signature.
    private func makeArchetype(signature: [ComponentTypeID]) -> Archetype {
        let key = signature.sorted()
        if let existing = archetypeIndex[key] {
            return archetypes[existing]
        }

        let archetype = Archetype(id: archetypes.count, signature: key)
        archetypes.append(archetype)
        archetypeIndex[key] = archetype.id

        // Install a column for every non-tag component in the signature.
        for typeID in key {
            if let column = ComponentTypeRegistry.makeColumn(for: typeID) {
                archetype.install(column)
            }
        }

        queryCache.removeAll()
        return archetype
    }

    // MARK: Queries

    /// Creates a query over the given component types.
    public func query(_ types: [any Component.Type]) -> Query {
        Query(
            world: self,
            required: Set(types.map { ComponentTypeRegistry.id(of: $0) }),
            excluded: []
        )
    }

    /// Creates a query over one component type.
    public func query<A: Component>(_ type: A.Type) -> Query {
        Query(world: self, required: [A.componentTypeID], excluded: [])
    }

    /// Creates a query over two component types.
    public func query<A: Component, B: Component>(_ a: A.Type, _ b: B.Type) -> Query {
        Query(world: self, required: [A.componentTypeID, B.componentTypeID], excluded: [])
    }

    /// Creates a query over three component types.
    public func query<A: Component, B: Component, C: Component>(
        _ a: A.Type, _ b: B.Type, _ c: C.Type
    ) -> Query {
        Query(
            world: self,
            required: [A.componentTypeID, B.componentTypeID, C.componentTypeID],
            excluded: []
        )
    }

    /// Resolves the chunks matching a signature, using the cached plan when the
    /// archetype set has not changed.
    func resolveChunks(required: Set<ComponentTypeID>, excluded: Set<ComponentTypeID>) -> [QueryChunk] {
        let signature = QuerySignature(required: required, excluded: excluded)

        if let cached = queryCache[signature] {
            return cached
        }

        var chunks: [QueryChunk] = []

        for archetype in archetypes {
            let hasAllRequired = required.isSubset(of: Set(archetype.signature))
            let hasExcluded = !excluded.isDisjoint(with: Set(archetype.signature))
            guard hasAllRequired, !hasExcluded, archetype.count > 0 else { continue }

            var start = 0
            while start < archetype.count {
                let end = min(start + entityChunkSize, archetype.count)
                chunks.append(
                    QueryChunk(
                        archetype: archetype,
                        archetypeID: archetype.id,
                        rowRange: start..<end
                    )
                )
                start = end
            }
        }

        queryCache[signature] = chunks
        return chunks
    }
}

// MARK: - Query support

/// A query over the world: a required set of component types, and an excluded set.
public struct Query {
    let world: World
    let required: Set<ComponentTypeID>
    let excluded: Set<ComponentTypeID>

    init(world: World, required: Set<ComponentTypeID>, excluded: Set<ComponentTypeID>) {
        self.world = world
        self.required = required
        self.excluded = excluded
    }

    /// The chunks that match this query.
    public var chunks: [QueryChunk] {
        world.resolveChunks(required: required, excluded: excluded)
    }

    /// The number of matching chunks.
    public var chunkCount: Int { chunks.count }

    /// The total number of matching entities.
    public var matchCount: Int {
        chunks.reduce(0) { $0 + $1.count }
    }

    /// Iterates the matching chunks.
    public func forEach(_ body: (QueryChunk) -> Void) {
        for chunk in chunks {
            body(chunk)
        }
    }

    /// A query that additionally excludes a component type.
    public func without<T: Component>(_ type: T.Type) -> Query {
        Query(
            world: world,
            required: required,
            excluded: excluded.union([T.componentTypeID])
        )
    }
}

/// The cache key for a query plan.
struct QuerySignature: Hashable {
    let required: Set<ComponentTypeID>
    let excluded: Set<ComponentTypeID>
}

/// A contiguous run of entities within one archetype.
public struct QueryChunk {
    /// The archetype the chunk belongs to.
    public let archetype: Archetype
    /// The archetype's identifier, for lookup.
    public let archetypeID: Int
    /// The rows this chunk covers.
    public let rowRange: Range<Int>

    /// The number of entities in the chunk.
    public var count: Int { rowRange.count }

    /// The entities in the chunk.
    public var entities: ArraySlice<Entity> {
        archetype.entities[rowRange]
    }

    /// Accesses a typed column for the duration of `body`.
    ///
    /// The pointer is valid only inside `body`. This scoping is deliberate: it makes
    /// it impossible to hold a pointer across a structural change, which would
    /// otherwise be a use-after-free.
    public func withColumn<T: Component>(
        _ type: T.Type,
        _ body: (UnsafeMutableBufferPointer<T>) -> Void
    ) {
        guard let column = archetype.column(for: T.componentTypeID) as? TypedColumn<T> else {
            return
        }
        column.withRows(rowRange, body)
    }
}
