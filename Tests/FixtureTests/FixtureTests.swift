import PathKit
import ProjectSpec
import Spectre
@testable import XcodeGenCLI
import XcodeGenKit
import XcodeProj
import XCTest
import TestSupport

class FixtureTests: XCTestCase {

    func testCacheRestoresMissingGeneratedPlists() throws {
        let directory = try Path.uniqueTemporary()
        defer { try? directory.delete() }
        let spec = directory + "project.yml"
        try spec.write("""
        name: Example
        targets:
          App:
            type: application
            platform: iOS
            info:
              path: Generated/Info.plist
            entitlements:
              path: Generated/App.entitlements
        """)

        func generate(_ extraArguments: [String] = []) {
            let cli = XcodeGenCLI(version: .init(1, 0, 0))
            let arguments = ["generate", "--spec", spec.string, "--cache-path", (directory + "cache").string]
            XCTAssertEqual(cli.cli.go(with: arguments + extraArguments), 0)
        }

        generate()
        XCTAssertTrue((directory + "cache").exists)
        let info = directory + "Generated/Info.plist"
        try info.delete()
        generate()
        XCTAssertTrue(info.exists)

        let entitlements = directory + "Generated/App.entitlements"
        try entitlements.delete()
        generate(["--only-plists"])
        XCTAssertTrue(entitlements.exists)
    }

    func testProjectFixture() throws {
        try skipIfNecessary()
        describe {
            $0.it("generates Test Project") {
                try generateXcodeProject(specPath: fixturePath + "TestProject/AnotherProject/project.yml")
                try generateXcodeProject(specPath: fixturePath + "TestProject/project.yml")
            }
            $0.it("generates Carthage Project") {
                try generateXcodeProject(specPath: fixturePath + "CarthageProject/project.yml")
            }
            $0.it("generates SPM Project") {
                try generateXcodeProject(specPath: fixturePath + "SPM/project.yml")
            }
            $0.it("generates xcproj Project") {
                try generateXcodeProject(specPath: fixturePath + "XCProjProject/project.yml")
            }
        }
    }
}

private func generateXcodeProject(specPath: Path, file: String = #file, line: Int = #line) throws {
    let project = try Project(path: specPath)
    let generator = ProjectGenerator(project: project)
    let writer = FileWriter(project: project)
    let xcodeProject = try generator.generateXcodeProject(userName: "someUser")
    try expectSingleParents(xcodeProject.pbxproj, file: file, line: line)
    try writer.writeXcodeProject(xcodeProject)
    try writer.writePlists()
}
