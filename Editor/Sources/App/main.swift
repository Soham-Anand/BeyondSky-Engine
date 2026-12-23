/// The editor starts here.
///
/// Normally it opens its window. Run from a terminal with `--new-project`, it creates a
/// project and quits, which is how `Scripts/test-template.sh` checks the template:
///
///     "BeyondSky Editor" --new-project "My Game" ~/Projects [com.me.mygame] [--empty]

import BeyondSky
import Foundation

let arguments = CommandLine.arguments

if let index = arguments.firstIndex(of: "--new-project") {
    var rest = Array(arguments[(index + 1)...])
    let empty = rest.contains("--empty")
    rest.removeAll { $0 == "--empty" }
    guard rest.count >= 2 else {
        print("usage: --new-project <name> <folder> [bundle-id] [--empty]")
        exit(2)
    }
    let name = rest[0]
    let request = NewProjectRequest(
        name: name, location: URL(fileURLWithPath: (rest[1] as NSString).expandingTildeInPath),
        bundleIdentifier: rest.count > 2 ? rest[2] : ProjectGenerator.suggestedBundleIdentifier(for: name),
        starterMap: empty ? .empty : .sampleIsland)
    switch ProjectGenerator.create(request, sdk: SDKLocator.sdk) {
    case .success(let project):
        print(project.folder.path)
        exit(0)
    case .failure(let error):
        FileHandle.standardError.write(Data("error: \(error.message)\n".utf8))
        exit(1)
    }
}

EditorApp.main()
