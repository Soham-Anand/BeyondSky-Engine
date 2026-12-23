/// A BeyondSky project on disk.
///
/// A project is a folder with a `BeyondSky.project.json` file at the top:
///
///     MyGame/
///       BeyondSky.project.json
///       MyGame.xcodeproj
///       Sources/            your game code (the editor never touches it)
///       Content/Maps/       maps (.bsmap folders)
///       Content/Models/     .usdz models
///       Content/Vehicles/   vehicle presets (.bsvehicle)
///       Engine/             the prebuilt engine
///       Optional/           engine and editor source, for reading only

import BeyondSky
import Foundation

public struct ProjectFile: Codable, Sendable, Equatable {
    public static let fileName = "BeyondSky.project.json"
    public static let currentVersion = 1

    public var formatVersion: Int = ProjectFile.currentVersion
    public var name: String
    public var bundleIdentifier: String
    /// The engine version the project was created or last updated with.
    public var engineVersion: String
    /// The map the game opens first, relative to the project folder.
    public var defaultMap: String
    /// The default player vehicle asset (`builtin:car` or `model:Models/...`).
    public var defaultCarAsset: String?
    /// Explicit visual scale for `defaultCarAsset` (nil = auto-fit 4.4 m).
    public var defaultCarScale: Float?
    /// Local visual yaw offset in degrees (for example 180 when a model faces +Z).
    public var defaultCarYawDegrees: Float?
    /// Optional default vehicle handling preset (for example `"Rally AWD"`).
    public var defaultVehiclePreset: String?

    public init(name: String, bundleIdentifier: String, engineVersion: String,
                defaultMap: String = "Content/Maps/Main.bsmap",
                defaultCarAsset: String? = nil,
                defaultCarScale: Float? = nil,
                defaultCarYawDegrees: Float? = nil,
                defaultVehiclePreset: String? = nil) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.engineVersion = engineVersion
        self.defaultMap = defaultMap
        self.defaultCarAsset = defaultCarAsset
        self.defaultCarScale = defaultCarScale
        self.defaultCarYawDegrees = defaultCarYawDegrees
        self.defaultVehiclePreset = defaultVehiclePreset
    }

    public static func load(fromProjectFolder folder: URL) -> BSResult<ProjectFile, BSError> {
        let url = folder.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else {
            return .failure(BSError(.notFound, "This folder is not a BeyondSky project (no \(fileName)).",
                                    context: folder.path))
        }
        do {
            let file = try BSJSON.decode(ProjectFile.self, from: data)
            guard file.formatVersion <= currentVersion else {
                return .failure(BSError(.unsupported, "This project was made by a newer BeyondSky Editor.",
                                        context: folder.path))
            }
            return .success(file)
        } catch {
            return .failure(BSError(.corruptData, "\(fileName) could not be read: \(error)", context: folder.path))
        }
    }

    public func save(toProjectFolder folder: URL) -> BSResult<Void, BSError> {
        do {
            try BSJSON.encode(self).write(to: folder.appendingPathComponent(Self.fileName), options: .atomic)
            return .success(())
        } catch {
            return .failure(BSError(.ioFailure, "Could not save the project file: \(error)", context: folder.path))
        }
    }
}

/// An open project: where it is, and what its file says.
public struct EditorProject: Sendable, Equatable {
    public var folder: URL
    public var file: ProjectFile

    public init(folder: URL, file: ProjectFile) {
        self.folder = folder
        self.file = file
    }

    public var mapsFolder: URL { folder.appendingPathComponent("Content/Maps", isDirectory: true) }
    public var modelsFolder: URL { folder.appendingPathComponent("Content/Models", isDirectory: true) }
    public var vehiclesFolder: URL { folder.appendingPathComponent("Content/Vehicles", isDirectory: true) }
    public var defaultMapURL: URL { folder.appendingPathComponent(file.defaultMap, isDirectory: true) }
    public var xcodeprojURL: URL { folder.appendingPathComponent("\(file.name).xcodeproj", isDirectory: true) }

    /// Resolves a user-chosen URL (the project folder itself, `BeyondSky.project.json`,
    /// or `<Name>.xcodeproj` inside the project folder) to the project root directory.
    public static func resolveProjectFolder(_ url: URL) -> URL {
        let standardized = url.standardizedFileURL
        if standardized.lastPathComponent == ProjectFile.fileName || standardized.pathExtension == "xcodeproj" {
            return standardized.deletingLastPathComponent()
        }
        return standardized
    }

    public static func open(_ folder: URL) -> BSResult<EditorProject, BSError> {
        let resolved = resolveProjectFolder(folder)
        return ProjectFile.load(fromProjectFolder: resolved).map { EditorProject(folder: resolved, file: $0) }
    }

    /// The maps in the project, by name.
    public func maps() -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: mapsFolder, includingPropertiesForKeys: nil)) ?? []
        return contents.filter { $0.pathExtension == MapStore.fileExtension }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// The `.usdz` (and other supported) models in `Content/Models`.
    public func models() -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: modelsFolder, includingPropertiesForKeys: nil)
        else { return [] }
        var found: [URL] = []
        for case let url as URL in enumerator where ModelImporter.canImport(url) {
            found.append(url)
        }
        return found.sorted { $0.path < $1.path }
    }

    /// The asset id a model file is stored under in a map: `model:Models/car.usdz`.
    public func assetID(forModel url: URL) -> String {
        let content = folder.appendingPathComponent("Content").standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let relative = path.hasPrefix(content + "/") ? String(path.dropFirst(content.count + 1)) : url.lastPathComponent
        return "model:\(relative)"
    }

    /// The file behind a `model:` asset id.
    public func modelURL(forAssetID assetID: String) -> URL? {
        guard assetID.hasPrefix("model:") else { return nil }
        return folder.appendingPathComponent("Content").appendingPathComponent(String(assetID.dropFirst(6)))
    }
}

/// Recently opened projects, newest first.
public struct RecentProjects: Sendable, Equatable {
    public static let limit = 10
    public private(set) var paths: [String]

    public init(paths: [String] = []) {
        self.paths = Array(paths.prefix(Self.limit))
    }

    /// Moves a project to the top of the list.
    public mutating func add(_ folder: URL) {
        let path = folder.standardizedFileURL.path
        paths.removeAll { $0 == path }
        paths.insert(path, at: 0)
        if paths.count > Self.limit { paths.removeLast(paths.count - Self.limit) }
    }

    public mutating func remove(_ path: String) {
        paths.removeAll { $0 == path }
    }

    /// Drops projects that no longer exist.
    public mutating func prune(fileExists: (String) -> Bool) {
        paths.removeAll { !fileExists($0) }
    }

    // MARK: Storage

    private static let key = "BeyondSkyEditor.RecentProjects"

    public static func load(from defaults: UserDefaults) -> RecentProjects {
        RecentProjects(paths: defaults.stringArray(forKey: key) ?? [])
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(paths, forKey: Self.key)
    }
}
