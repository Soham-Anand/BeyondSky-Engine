/// Creating new game projects, and updating the engine inside existing ones.
///
/// A new project is made from the SDK folder that `Scripts/build-sdk.sh` produces:
///
///     SDK/
///       version.json                  which engine build this is
///       Engine/BeyondSky.xcframework  the prebuilt engine XCFramework
///       Optional/Engine, Optional/Editor   source, for reading only
///       Template/                     the project template
///
/// The template's text files contain placeholders such as `__PROJECT_NAME__`, which
/// are replaced with the real values. Binary files are copied untouched.

import BeyondSky
import Foundation

/// Where the SDK is, and what is in it.
public struct SDKLocation: Sendable, Equatable {
    public var root: URL

    public init(root: URL) { self.root = root }

    public var frameworkFolder: URL { root.appendingPathComponent("Engine", isDirectory: true) }
    public var xcframeworkURL: URL { frameworkFolder.appendingPathComponent("BeyondSky.xcframework", isDirectory: true) }
    public var optionalFolder: URL { root.appendingPathComponent("Optional", isDirectory: true) }
    public var templateFolder: URL { root.appendingPathComponent("Template", isDirectory: true) }
    public var versionFile: URL { root.appendingPathComponent("version.json") }

    public struct Version: Codable, Sendable, Equatable {
        public var engineVersion: String
        public var built: String

        public init(engineVersion: String, built: String) {
            self.engineVersion = engineVersion
            self.built = built
        }
    }

    /// Checks that the SDK has everything a project needs.
    public func validate() -> BSResult<Version, BSError> {
        let fileManager = FileManager.default
        func exists(_ url: URL) -> Bool { fileManager.fileExists(atPath: url.path) }
        guard exists(root) else {
            return .failure(BSError(.notFound,
                "The SDK folder is missing. Run Scripts/build-sdk.sh in the engine repository first.",
                context: root.path))
        }
        for (url, what) in [(xcframeworkURL, "the engine XCFramework"),
                            (templateFolder, "the project template"), (optionalFolder, "the optional source"),
                            (versionFile, "version.json")] where !exists(url) {
            return .failure(BSError(.notFound,
                "The SDK is missing \(what). Run Scripts/build-sdk.sh again.", context: url.path))
        }
        guard let data = try? Data(contentsOf: versionFile),
              let version = try? BSJSON.decode(Version.self, from: data) else {
            return .failure(BSError(.corruptData, "The SDK's version.json could not be read.", context: versionFile.path))
        }
        return .success(version)
    }
}

/// The map a new project starts with.
public enum StarterMap: String, Sendable, CaseIterable {
    case empty
    case sampleIsland

    public var label: String {
        switch self {
        case .empty: "Empty map"
        case .sampleIsland: "Sample island"
        }
    }
}

public struct NewProjectRequest: Sendable, Equatable {
    public var name: String
    /// The folder the project folder is created in.
    public var location: URL
    public var bundleIdentifier: String
    public var starterMap: StarterMap

    public init(name: String, location: URL, bundleIdentifier: String, starterMap: StarterMap = .sampleIsland) {
        self.name = name
        self.location = location
        self.bundleIdentifier = bundleIdentifier
        self.starterMap = starterMap
    }

    /// Where the new project will be.
    public var projectFolder: URL { location.appendingPathComponent(name, isDirectory: true) }
}

public enum ProjectGenerator {
    public static let projectNamePlaceholder = "__PROJECT_NAME__"
    public static let moduleNamePlaceholder = "__MODULE_NAME__"
    public static let bundleIDPlaceholder = "__BUNDLE_ID__"
    public static let engineVersionPlaceholder = "__ENGINE_VERSION__"

    /// File types that may contain placeholders. Everything else is copied untouched.
    static let textExtensions: Set<String> = [
        "swift", "pbxproj", "xcscheme", "xcworkspacedata", "plist", "json", "md", "txt", "entitlements", "strings",
    ]

    // MARK: Checking names

    /// A problem with a project name, or nil if it is fine.
    public static func problem(withName name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Give the project a name." }
        if trimmed != name { return "The name can't start or end with a space." }
        if name.count > 40 { return "Keep the name to 40 characters or fewer." }
        guard let first = name.unicodeScalars.first, CharacterSet.letters.contains(first) else {
            return "The name has to start with a letter."
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -"))
        if name.unicodeScalars.contains(where: { !allowed.contains($0) || !$0.isASCII }) {
            return "Use only English letters, numbers, spaces and hyphens."
        }
        return nil
    }

    /// The Swift module name for a project: its name without spaces or hyphens.
    public static func moduleName(for name: String) -> String {
        let cleaned = name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
        let result = String(String.UnicodeScalarView(cleaned))
        return result.isEmpty ? "Game" : result
    }

    /// A suggested bundle identifier.
    public static func suggestedBundleIdentifier(for name: String) -> String {
        "com.example.\(moduleName(for: name).lowercased())"
    }

    /// A problem with a bundle identifier, or nil if it is fine.
    public static func problem(withBundleIdentifier identifier: String) -> String? {
        let parts = identifier.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count < 2 { return "Use a reverse-domain form, like com.yourname.game." }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-"))
        for part in parts {
            if part.isEmpty { return "The bundle identifier has an empty part (two dots in a row)." }
            if part.unicodeScalars.contains(where: { !allowed.contains($0) || !$0.isASCII }) {
                return "Use only English letters, numbers and hyphens between the dots."
            }
        }
        return nil
    }

    // MARK: Creating

    /// Creates a new project from the SDK.
    public static func create(_ request: NewProjectRequest, sdk: SDKLocation) -> BSResult<EditorProject, BSError> {
        if let problem = problem(withName: request.name) {
            return .failure(BSError(.invalidArgument, problem))
        }
        if let problem = problem(withBundleIdentifier: request.bundleIdentifier) {
            return .failure(BSError(.invalidArgument, problem))
        }
        let version: SDKLocation.Version
        switch sdk.validate() {
        case .success(let value): version = value
        case .failure(let error): return .failure(error)
        }

        let fileManager = FileManager.default
        let destination = request.projectFolder
        if fileManager.fileExists(atPath: destination.path) {
            let contents = (try? fileManager.contentsOfDirectory(atPath: destination.path)) ?? []
            if !contents.filter({ $0 != ".DS_Store" }).isEmpty {
                return .failure(BSError(.invalidArgument,
                    "A folder named \(request.name) already exists there and isn't empty. Pick another name or place.",
                    context: destination.path))
            }
        }

        let replacements = [
            projectNamePlaceholder: request.name,
            moduleNamePlaceholder: moduleName(for: request.name),
            bundleIDPlaceholder: request.bundleIdentifier,
            engineVersionPlaceholder: version.engineVersion,
        ]

        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            try copyContents(of: sdk.templateFolder, into: destination)
            try renamePlaceholders(in: destination, replacements: replacements)
            try replacePlaceholders(in: destination, replacements: replacements)
            try copyEngine(from: sdk, into: destination)

            for folder in ["Content/Maps", "Content/Models", "Content/Vehicles"] {
                try fileManager.createDirectory(at: destination.appendingPathComponent(folder),
                                                withIntermediateDirectories: true)
            }

            let file = ProjectFile(name: request.name, bundleIdentifier: request.bundleIdentifier,
                                   engineVersion: version.engineVersion)
            if case .failure(let error) = file.save(toProjectFolder: destination) { throw error }

            let project = EditorProject(folder: destination, file: file)
            let map = starterDocument(request.starterMap)
            if case .failure(let error) = MapStore.save(map, to: project.defaultMapURL) { throw error }
            return .success(project)
        } catch let error as BSError {
            return .failure(error)
        } catch {
            return .failure(BSError(.ioFailure, "Creating the project failed: \(error)", context: destination.path))
        }
    }

    /// The map a new project starts with.
    public static func starterDocument(_ starter: StarterMap) -> MapDocument {
        switch starter {
        case .empty:
            var document = MapDocument(name: "Main")
            document.terrain = TerrainField(size: 512, resolution: 129, baseHeight: 2)
            document.spawnPoints = [SpawnPoint(name: "Start", position: Vec3(0, 2, 0), heading: 0)]
            return document
        case .sampleIsland:
            var document = MapDocument.sample()
            document.name = "Main"
            if let road = document.roads.first {
                let geometry = RoadGeometry(road: road)
                document.spawnPoints = MarkerTools.spawnGrid(on: geometry, count: 5)
                document.checkpoints = MarkerTools.checkpoints(along: geometry, count: 8)
                document.racingLines = [RacingLine(roadID: road.id)]
            }
            return document
        }
    }

    // MARK: Updating

    /// Replaces the engine and optional source inside a project with the SDK's. The
    /// project's own `Sources` and `Content` are never touched.
    public static func updateEngine(in project: EditorProject, sdk: SDKLocation) -> BSResult<EditorProject, BSError> {
        let version: SDKLocation.Version
        switch sdk.validate() {
        case .success(let value): version = value
        case .failure(let error): return .failure(error)
        }
        do {
            let fileManager = FileManager.default
            for name in ["Engine", "Optional"] {
                let target = project.folder.appendingPathComponent(name)
                if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
            }
            try copyEngine(from: sdk, into: project.folder)
            var updated = project
            updated.file.engineVersion = version.engineVersion
            if case .failure(let error) = updated.file.save(toProjectFolder: project.folder) { throw error }
            return .success(updated)
        } catch let error as BSError {
            return .failure(error)
        } catch {
            return .failure(BSError(.ioFailure, "Updating the engine failed: \(error)", context: project.folder.path))
        }
    }

    // MARK: File helpers

    private static func copyEngine(from sdk: SDKLocation, into destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.copyItem(at: sdk.frameworkFolder, to: destination.appendingPathComponent("Engine"))
        try fileManager.copyItem(at: sdk.optionalFolder, to: destination.appendingPathComponent("Optional"))
    }

    private static func copyContents(of source: URL, into destination: URL) throws {
        let fileManager = FileManager.default
        for name in try fileManager.contentsOfDirectory(atPath: source.path) where name != ".DS_Store" {
            try fileManager.copyItem(at: source.appendingPathComponent(name),
                                     to: destination.appendingPathComponent(name))
        }
    }

    /// Renames files and folders whose names contain placeholders, deepest first.
    private static func renamePlaceholders(in folder: URL, replacements: [String: String]) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(at: folder, includingPropertiesForKeys: nil) else { return }
        var paths: [URL] = []
        for case let url as URL in enumerator where replacements.keys.contains(where: url.lastPathComponent.contains) {
            paths.append(url)
        }
        for url in paths.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            var name = url.lastPathComponent
            for (key, value) in replacements { name = name.replacingOccurrences(of: key, with: value) }
            try fileManager.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
        }
    }

    /// Fills in placeholders inside text files.
    private static func replacePlaceholders(in folder: URL, replacements: [String: String]) throws {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        else { return }
        for case let url as URL in enumerator {
            guard textExtensions.contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var updated = text
            for (key, value) in replacements { updated = updated.replacingOccurrences(of: key, with: value) }
            if updated != text { try updated.write(to: url, atomically: true, encoding: .utf8) }
        }
    }

    /// Whether any placeholder is left in the project's templated text files (used by tests).
    /// Skips the read-only `Engine` and `Optional` reference folders.
    public static func remainingPlaceholders(in folder: URL) -> [String] {
        var found: [String] = []
        let all = [projectNamePlaceholder, moduleNamePlaceholder, bundleIDPlaceholder, engineVersionPlaceholder]
        let rootPath = folder.standardizedFileURL.path
        let skippedPrefixes = [
            rootPath + "/Optional/",
            rootPath + "/Engine/",
        ]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { return [] }
        for case let url as URL in enumerator {
            let stdPath = url.standardizedFileURL.path
            if skippedPrefixes.contains(where: { stdPath.hasPrefix($0) }) { continue }
            if all.contains(where: url.lastPathComponent.contains) { found.append(url.path) }
            guard textExtensions.contains(url.pathExtension.lowercased()),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if all.contains(where: text.contains) { found.append(url.path) }
        }
        return found
    }
}
