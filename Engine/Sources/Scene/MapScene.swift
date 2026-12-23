/// Keeps the renderer in step with a map.
///
/// The editor and every game load a `MapDocument` the same way: hand it to a
/// `MapScene`, which builds the road geometry and uploads everything to the renderer.
/// After an edit, tell it which parts changed so only those are rebuilt.

import Foundation

@MainActor
public final class MapScene {
    /// Which parts of the map changed.
    public struct Change: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let terrain = Change(rawValue: 1 << 0)
        public static let roads = Change(rawValue: 1 << 1)
        public static let props = Change(rawValue: 1 << 2)
        public static let environment = Change(rawValue: 1 << 3)
        public static let all: Change = [.terrain, .roads, .props, .environment]
    }

    public let renderer: SceneRenderer
    public private(set) var document: MapDocument
    /// The geometry of every road, by road id.
    public private(set) var roadGeometries: [UUID: RoadGeometry] = [:]

    public init(renderer: SceneRenderer, document: MapDocument = MapDocument()) {
        self.renderer = renderer
        self.document = document
        apply(document, changes: .all)
    }

    /// Replaces the whole map.
    public func load(_ document: MapDocument) {
        apply(document, changes: .all)
    }

    /// Applies an edited map.
    ///
    /// - Parameter terrainChunks: for terrain edits, the chunks that changed. Pass nil
    ///   to rebuild the whole terrain.
    public func apply(_ document: MapDocument, changes: Change, terrainChunks: [TerrainChunkID]? = nil) {
        self.document = document

        if changes.contains(.terrain) {
            if let terrain = document.terrain, let terrainChunks {
                renderer.updateTerrain(terrain, chunks: terrainChunks)
            } else {
                renderer.setTerrain(document.terrain)
            }
        }
        if changes.contains(.roads) {
            rebuildRoads()
        }
        if changes.contains(.props) {
            renderer.setProps(document.props)
        }
        if changes.contains(.environment) {
            renderer.environment = document.environment
        }
    }

    private func rebuildRoads() {
        roadGeometries.removeAll()
        var items: [RoadRenderItem] = []
        for road in document.roads {
            let geometry = RoadGeometry(road: road)
            roadGeometries[road.id] = geometry
            guard geometry.isUsable else { continue }
            items.append(RoadRenderItem(
                id: road.id, surface: RoadMeshBuilder.build(geometry),
                barriers: road.barriers ? RoadMeshBuilder.buildBarriers(geometry) : MeshData()))
        }
        renderer.setRoads(items)
    }
}
