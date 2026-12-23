/// The map being edited, with undo, redo and unsaved-change tracking.
///
/// Every edit goes through `edit(...)`, which records a snapshot of the map before and
/// after. Maps are value types whose big arrays are shared until changed, so a snapshot
/// is cheap. Continuous edits (a drag, a brush stroke) are recorded as one step.

import BeyondSky
import Foundation

/// Something the user can select.
public enum SelectionItem: Hashable, Sendable {
    case prop(UUID)
    case road(UUID)
    case roadPoint(road: UUID, point: UUID)
    case spawn(UUID)
    case checkpoint(UUID)
    case camera(UUID)
    case trigger(UUID)
    case racingLine(UUID)
}

/// One step that can be undone.
struct UndoEntry {
    var name: String
    var before: MapDocument
    var after: MapDocument
    var mergeKey: String?
    var time: Date
}

public final class EditorSession {
    public private(set) var document: MapDocument
    public var selection: [SelectionItem] = []

    private var undoEntries: [UndoEntry] = []
    private var redoEntries: [UndoEntry] = []
    /// Changes since the map was last saved: +1 per edit, -1 per undo.
    private var revision = 0
    private var savedRevision = 0
    /// Set when an undo history branch that included the saved state was thrown away.
    private var savedStateLost = false

    private var strokeStart: (name: String, document: MapDocument)?

    public static let historyLimit = 100
    /// Edits with the same merge key closer together than this become one step.
    public static let mergeWindow: TimeInterval = 1.0

    /// Makes `Date()` replaceable in tests.
    var now: () -> Date = Date.init

    public init(document: MapDocument) {
        self.document = document
    }

    // MARK: Status

    public var isDirty: Bool { savedStateLost || revision != savedRevision }
    public var canUndo: Bool { !undoEntries.isEmpty && strokeStart == nil }
    public var canRedo: Bool { !redoEntries.isEmpty && strokeStart == nil }
    public var undoName: String? { undoEntries.last?.name }
    public var redoName: String? { redoEntries.last?.name }
    public var isInStroke: Bool { strokeStart != nil }

    /// Call after saving.
    public func markSaved() {
        savedRevision = revision
        savedStateLost = false
    }

    /// Replaces the map completely (opening another map). Clears the history.
    public func replaceDocument(_ document: MapDocument) {
        self.document = document
        undoEntries.removeAll()
        redoEntries.removeAll()
        revision = 0
        savedRevision = 0
        savedStateLost = false
        strokeStart = nil
        selection.removeAll()
    }

    // MARK: Editing

    /// Makes a change and records it as one undo step.
    ///
    /// - Parameter mergeKey: consecutive edits with the same key (within a second) are
    ///   merged into a single step, so typing into a number field is undone in one go.
    @discardableResult
    public func edit(_ name: String, mergeKey: String? = nil, _ change: (inout MapDocument) -> Void) -> MapScene.Change {
        let before = document
        change(&document)
        let changes = Self.difference(before, document)
        guard !changes.isEmpty || before != document else { return [] }

        if strokeStart != nil { return changes } // recorded when the stroke ends

        let time = now()
        if let mergeKey, var last = undoEntries.last, last.mergeKey == mergeKey,
           time.timeIntervalSince(last.time) < Self.mergeWindow, redoEntries.isEmpty {
            last.after = document
            last.time = time
            undoEntries[undoEntries.count - 1] = last
        } else {
            push(UndoEntry(name: name, before: before, after: document, mergeKey: mergeKey, time: time))
        }
        return changes
    }

    /// Starts a continuous edit, such as a brush stroke or a drag.
    public func beginStroke(_ name: String) {
        guard strokeStart == nil else { return }
        strokeStart = (name, document)
    }

    /// Changes the map during a stroke without recording a step.
    @discardableResult
    public func strokeEdit(_ change: (inout MapDocument) -> Void) -> MapScene.Change {
        if strokeStart == nil { beginStroke("Edit") }
        let before = document
        change(&document)
        return Self.difference(before, document)
    }

    /// Finishes a stroke and records it as one step (if anything changed).
    public func endStroke() {
        guard let start = strokeStart else { return }
        strokeStart = nil
        guard start.document != document else { return }
        push(UndoEntry(name: start.name, before: start.document, after: document, mergeKey: nil, time: now()))
    }

    /// Abandons a stroke and puts the map back the way it was.
    @discardableResult
    public func cancelStroke() -> MapScene.Change {
        guard let start = strokeStart else { return [] }
        strokeStart = nil
        let changes = Self.difference(document, start.document)
        document = start.document
        return changes
    }

    private func push(_ entry: UndoEntry) {
        if !redoEntries.isEmpty, savedRevision > revision {
            // The saved state was only reachable by redoing; that path is gone now.
            savedStateLost = true
        }
        redoEntries.removeAll()
        undoEntries.append(entry)
        if undoEntries.count > Self.historyLimit {
            undoEntries.removeFirst(undoEntries.count - Self.historyLimit)
        }
        revision += 1
    }

    // MARK: Undo

    @discardableResult
    public func undo() -> MapScene.Change {
        guard strokeStart == nil, let entry = undoEntries.popLast() else { return [] }
        let changes = Self.difference(document, entry.before)
        document = entry.before
        redoEntries.append(entry)
        revision -= 1
        pruneSelection()
        return changes
    }

    @discardableResult
    public func redo() -> MapScene.Change {
        guard strokeStart == nil, let entry = redoEntries.popLast() else { return [] }
        let changes = Self.difference(document, entry.after)
        document = entry.after
        undoEntries.append(entry)
        revision += 1
        pruneSelection()
        return changes
    }

    /// What kinds of thing differ between two maps, so only those are rebuilt.
    public static func difference(_ a: MapDocument, _ b: MapDocument) -> MapScene.Change {
        var changes: MapScene.Change = []
        if a.terrain != b.terrain { changes.insert(.terrain) }
        if a.roads != b.roads { changes.insert(.roads) }
        if a.props != b.props { changes.insert(.props) }
        if a.environment != b.environment { changes.insert(.environment) }
        return changes
    }

    // MARK: Selection helpers

    /// Removes selected items that no longer exist.
    public func pruneSelection() {
        selection = selection.filter { document.contains($0) }
    }
}

public extension MapDocument {
    /// Whether an item is still in the map.
    func contains(_ item: SelectionItem) -> Bool {
        switch item {
        case .prop(let id): props.contains { $0.id == id }
        case .road(let id): roads.contains { $0.id == id }
        case .roadPoint(let road, let point): roads.first { $0.id == road }?.points.contains { $0.id == point } ?? false
        case .spawn(let id): spawnPoints.contains { $0.id == id }
        case .checkpoint(let id): checkpoints.contains { $0.id == id }
        case .camera(let id): cameraPoints.contains { $0.id == id }
        case .trigger(let id): triggerZones.contains { $0.id == id }
        case .racingLine(let id): racingLines.contains { $0.id == id }
        }
    }
}
