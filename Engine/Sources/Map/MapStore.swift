/// Saving and loading maps.
///
/// A map is a folder named `Something.bsmap`:
///
///     Coastal.bsmap/
///       map.json          everything except the big number grids (readable text)
///       terrain.height    terrain heights   (binary grid)
///       terrain.splat     terrain paint     (binary grid)
///
/// Saving never damages an existing map. The new copy is written to a temporary
/// folder first and only swapped in once every file was written successfully.

import Foundation

public enum MapStore {
    public static let fileExtension = "bsmap"
    static let jsonName = "map.json"
    static let heightName = "terrain.height"
    static let splatName = "terrain.splat"

    // MARK: Load

    public static func load(from url: URL) -> BSResult<MapDocument, BSError> {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .failure(BSError(.notFound, "Map folder not found", context: url.path))
        }

        let jsonData: Data
        do {
            jsonData = try Data(contentsOf: url.appendingPathComponent(jsonName))
        } catch {
            return .failure(BSError(.notFound, "map.json is missing or unreadable", context: url.path))
        }

        var document: MapDocument
        do {
            document = try BSJSON.decode(MapDocument.self, from: jsonData)
        } catch {
            return .failure(BSError(.corruptData, "map.json could not be read: \(error)", context: url.path))
        }

        guard document.formatVersion <= MapDocument.currentVersion else {
            return .failure(BSError(
                .unsupported,
                "This map was saved by a newer editor (format \(document.formatVersion)). Update BeyondSky.",
                context: url.path))
        }

        guard var terrain = document.terrain else { return .success(document) }

        let heights: [Float]
        let splat: [UInt8]
        switch readGrid(url.appendingPathComponent(heightName)) {
        case .failure(let error): return .failure(error)
        case .success(let grid):
            guard grid.kind == .float32, grid.width == terrain.resolution,
                  grid.height == terrain.resolution, grid.channels == 1,
                  case .success(let values) = grid.floatValues() else {
                return .failure(BSError(.corruptData, "terrain.height does not match the terrain size",
                                        context: url.path))
            }
            heights = values
        }
        switch readGrid(url.appendingPathComponent(splatName)) {
        case .failure(let error): return .failure(error)
        case .success(let grid):
            guard grid.kind == .uint8, grid.width == terrain.resolution,
                  grid.height == terrain.resolution, grid.channels == 4,
                  case .success(let values) = grid.byteValues() else {
                return .failure(BSError(.corruptData, "terrain.splat does not match the terrain size",
                                        context: url.path))
            }
            splat = values
        }

        terrain.heights = heights
        terrain.splat = splat
        document.terrain = terrain
        return .success(document)
    }

    private static func readGrid(_ url: URL) -> BSResult<GridFile, BSError> {
        guard let data = try? Data(contentsOf: url) else {
            return .failure(BSError(.notFound, "\(url.lastPathComponent) is missing", context: url.path))
        }
        switch GridFile.decode(data) {
        case .success(let grid): return .success(grid)
        case .failure(var error):
            error = BSError(error.kind, "\(url.lastPathComponent): \(error.message)", context: url.path)
            return .failure(error)
        }
    }

    // MARK: Save

    public static func save(_ document: MapDocument, to url: URL) -> BSResult<Void, BSError> {
        let fileManager = FileManager.default
        let parent = url.deletingLastPathComponent()
        let temporary = parent.appendingPathComponent(".\(url.lastPathComponent).saving-\(UUID().uuidString)")

        do {
            try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        } catch {
            return .failure(BSError(.ioFailure, "Could not create a folder to save into: \(error)",
                                    context: parent.path))
        }

        do {
            try write(document, into: temporary)
            if fileManager.fileExists(atPath: url.path) {
                _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: url)
            }
            return .success(())
        } catch let error as BSError {
            try? fileManager.removeItem(at: temporary)
            return .failure(error)
        } catch {
            try? fileManager.removeItem(at: temporary)
            return .failure(BSError(.ioFailure, "Saving failed: \(error)", context: url.path))
        }
    }

    private static func write(_ document: MapDocument, into folder: URL) throws {
        let json = try BSJSON.encode(document)
        try json.write(to: folder.appendingPathComponent(jsonName))

        guard let terrain = document.terrain else { return }

        switch GridFile.floats(width: terrain.resolution, height: terrain.resolution,
                               channels: 1, values: terrain.heights) {
        case .success(let grid):
            try grid.encoded().write(to: folder.appendingPathComponent(heightName))
        case .failure(let error):
            throw error
        }
        switch GridFile.bytes(width: terrain.resolution, height: terrain.resolution,
                              channels: 4, values: terrain.splat) {
        case .success(let grid):
            try grid.encoded().write(to: folder.appendingPathComponent(splatName))
        case .failure(let error):
            throw error
        }
    }
}
