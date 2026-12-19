import PathKit
import ProjectSpec
import XcodeGenKit
import XCTest
import TestSupport

class FileWriterTests: XCTestCase {

    func testMissingSharedSchemes() throws {
        let basePath = try Path.processUniqueTemporary() + "MissingSchemes"
        try basePath.mkpath()
        defer { try? basePath.delete() }

        let spec = basePath + "project.yml"
        try spec.write("""
        name: Sample
        configs:
          Dev Debug: debug
          Dev Release: release
        targets:
          App:
            type: application
            platform: iOS
            scheme:
              configVariants: [Dev]
          Library:
            type: framework
            platform: iOS
            scheme: {}
        schemes:
          Release:
            build:
              targets:
                App: all
          Local:
            management:
              shared: false
            build:
              targets:
                App: all
        """)
        let project = try Project(path: spec)
        let writer = FileWriter(project: project)
        let path = basePath + "Output.xcodeproj"
        let xcodeProject = try ProjectGenerator(project: project).generateXcodeProject(userName: "someUser")
        try writer.writeXcodeProject(xcodeProject, to: path)
        XCTAssertEqual(writer.missingOutputs(projectPath: path), [])

        for name in ["App Dev", "Library", "Release"] {
            let scheme = path + "xcshareddata/xcschemes/\(name).xcscheme"
            try scheme.delete()
            XCTAssertEqual(writer.missingOutputs(projectPath: path), [scheme])
            try writer.writeXcodeProject(xcodeProject, to: path)
        }
    }

    func testMissingOutputs() throws {
        let basePath = try Path.processUniqueTemporary() + "FileWriterMissingOutputs"
        try? basePath.delete()
        try basePath.mkpath()
        defer { try? basePath.delete() }

        let project = Project(
            basePath: basePath,
            name: "Example",
            targets: [
                Target(
                    name: "App",
                    type: .application,
                    platform: .iOS,
                    info: Plist(path: "Generated/Info.plist"),
                    entitlements: Plist(path: "Generated/App.entitlements")
                ),
            ]
        )
        let writer = FileWriter(project: project)
        let projectFile = basePath + "Example.xcodeproj/project.pbxproj"
        let info = basePath + "Generated/Info.plist"
        let entitlements = basePath + "Generated/App.entitlements"

        XCTAssertEqual(writer.outputPaths(), [projectFile, info, entitlements])
        XCTAssertEqual(writer.missingOutputs(), [projectFile, info, entitlements])

        // everything that gets written counts as an output
        try writer.writePlists()
        let xcodeProject = try ProjectGenerator(project: project).generateXcodeProject(userName: "someUser")
        try writer.writeXcodeProject(xcodeProject)
        XCTAssertEqual(writer.missingOutputs(), [])

        try info.delete()
        XCTAssertEqual(writer.missingOutputs(), [info])

        try entitlements.delete()
        XCTAssertEqual(writer.missingOutputs(), [info, entitlements])

        try writer.writePlists()
        XCTAssertEqual(writer.missingOutputs(), [])

        // a custom project path is checked instead of the default one
        let otherProjectFile = basePath + "Other/Example.xcodeproj/project.pbxproj"
        XCTAssertEqual(writer.missingOutputs(projectPath: basePath + "Other/Example.xcodeproj"), [otherProjectFile])
    }
}
