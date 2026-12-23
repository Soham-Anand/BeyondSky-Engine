/// Finding the SDK folder that new projects are made from.
///
/// The editor is a local tool that runs from the engine repository, so by default the
/// SDK is the `SDK` folder at the top of that repository. It can be overridden with
/// the `BEYONDSKY_SDK` environment variable or in the editor's settings.

import Foundation

enum SDKLocator {
    static let overrideKey = "BeyondSkyEditor.SDKPath"

    /// The top of the engine repository, worked out from where this source file lives:
    /// Editor/Sources/App/SDKLocator.swift.
    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // App
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // Editor
            .deletingLastPathComponent() // repository
    }

    static var sdk: SDKLocation {
        let fm = FileManager.default
        if let path = ProcessInfo.processInfo.environment["BEYONDSKY_SDK"], !path.isEmpty {
            return SDKLocation(root: URL(fileURLWithPath: path))
        }
        if let path = UserDefaults.standard.string(forKey: overrideKey), !path.isEmpty {
            return SDKLocation(root: URL(fileURLWithPath: path))
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("SDK", isDirectory: true),
           fm.fileExists(atPath: bundled.appendingPathComponent("version.json").path) {
            return SDKLocation(root: bundled)
        }
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("BeyondSky/SDK", isDirectory: true),
           fm.fileExists(atPath: appSupport.appendingPathComponent("version.json").path) {
            return SDKLocation(root: appSupport)
        }
        return SDKLocation(root: repositoryRoot.appendingPathComponent("SDK", isDirectory: true))
    }

    /// The sample project shipped with the editor, for trying it out.
    static var sampleProject: URL {
        repositoryRoot.appendingPathComponent("Editor/Fixtures/SampleProject", isDirectory: true)
    }
}
