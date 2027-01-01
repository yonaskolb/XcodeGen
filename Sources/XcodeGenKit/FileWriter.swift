import Foundation
import PathKit
import ProjectSpec
import XcodeProj

public class FileWriter {

    let project: Project

    public init(project: Project) {
        self.project = project
    }

    public func writeXcodeProject(_ xcodeProject: XcodeProj, to projectPath: Path? = nil) throws {
        let projectPath = projectPath ?? project.defaultProjectPath
        let tempPath = try Path.processUniqueTemporary() + "XcodeGen"
        try? tempPath.delete()
        if projectPath.exists {
            try projectPath.copy(tempPath)
        }
        try xcodeProject.write(path: tempPath, override: true)
        // a project containing both a project.pbxproj and a project.xcproj is invalid, so remove the file of the other format
        let otherProjectFilePath = xcodeProject.projectFormat == .xcproj ? XcodeProj.pbxprojPath(tempPath) : XcodeProj.xcprojPath(tempPath)
        try? otherProjectFilePath.delete()
        try? projectPath.delete()
        try tempPath.copy(projectPath)
        try? tempPath.delete()
    }

    public func writePlists() throws {

        let infoPlistGenerator = InfoPlistGenerator()
        for target in project.targets {
            // write Info.plist
            if let plist = target.info {
                let properties = infoPlistGenerator.generateProperties(for: target).merged(plist.properties)
                try writePlist(properties, path: plist.path)
            }

            // write entitlements
            if let plist = target.entitlements {
                try writePlist(plist.properties, path: plist.path)
            }
        }
    }

    /// The project file, generated plists and shared schemes.
    public func outputPaths(projectPath: Path? = nil) -> [Path] {
        let projectPath = projectPath ?? project.defaultProjectPath
        let plistPaths = project.targets.flatMap { target in
            [target.info, target.entitlements].compactMap { $0 }.map { plistPath($0.path) }
        }
        let sharedData = XCSharedData.path(projectPath)
        var schemeNames = project.schemes.filter { $0.management?.shared != false }.map(\.name)
        for target in project.projectTargets {
            guard let scheme = target.scheme, scheme.management?.shared != false else { continue }
            if scheme.configVariants.isEmpty {
                schemeNames.append(target.name)
            } else {
                schemeNames += scheme.configVariants.map { "\(target.name) \($0)" }
            }
        }
        let schemePaths = schemeNames.map { XCScheme.path(sharedData, schemeName: $0) }
        return [project.projectFileFormat.projectFilePath(in: projectPath)] + plistPaths + schemePaths
    }

    /// The generated files that don't exist on disk. If any are missing the project needs to be generated, even if the spec hasn't changed
    public func missingOutputs(projectPath: Path? = nil) -> [Path] {
        outputPaths(projectPath: projectPath).filter { !$0.exists }
    }

    private func plistPath(_ path: String) -> Path {
        project.basePath + path
    }

    private func writePlist(_ plist: [String: Any], path: String) throws {
        let path = plistPath(path)
        if path.exists, let data: Data = try? path.read(),
            let existingPlist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any], NSDictionary(dictionary: plist).isEqual(to: existingPlist) {
            // file is the same
            return
        }
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try? path.delete()
        try path.parent().mkpath()
        try path.write(data)
    }
}
