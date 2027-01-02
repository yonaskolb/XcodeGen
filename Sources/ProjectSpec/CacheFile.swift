import Foundation
import PathKit
import XcodeGenCore
import Version

public class CacheFile {

    public let string: String

    init?(version: Version, projectDictionary: [String: Any], project: Project) throws {

        guard #available(OSX 10.13, *) else { return nil }

        let files = Set(project.allTrackedFiles)
            .map { ((try? $0.relativePath(from: project.basePath)) ?? $0).string }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .joined(separator: "\n")

        // the content of these files ends up in the generated project, so it has to be part of the cache
        func contentHashes(of paths: [Path]) -> String {
            paths
                .map { path -> String in
                    let relativePath = ((try? path.relativePath(from: project.basePath)) ?? path).string
                    let content: String = (try? path.read()) ?? ""
                    return "\(relativePath) \(content.md5)"
                }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .joined(separator: "\n")
        }
        let configFiles = contentHashes(of: project.allConfigFiles)
        let buildScriptFiles = contentHashes(of: project.allBuildScriptFiles)

        let data = try JSONSerialization.data(withJSONObject: projectDictionary, options: [.sortedKeys, .prettyPrinted])
        let spec = String(data: data, encoding: .utf8)!

        string = """
        # XCODEGEN VERSION
        \(version)

        # SPEC
        \(spec)

        # FILES
        \(files)

        # CONFIG FILES
        \(configFiles)"

        # BUILD SCRIPT FILES
        \(buildScriptFiles)

        """
    }
}
