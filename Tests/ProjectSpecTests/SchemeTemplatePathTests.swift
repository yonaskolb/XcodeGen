import PathKit
import ProjectSpec
import TestSupport
import XCTest

final class SchemeTemplatePathTests: XCTestCase {

    func testTestPlanInIncludedSchemeTemplateIsRelativeToIncludedSpec() throws {
        let specLoader = SpecLoader(version: "1.1.0")
        let project = try specLoader.loadProject(path: fixturePath + "scheme_template_paths/project.yml")

        XCTAssertEqual(project.schemes.first?.test?.testPlans, [TestPlan(path: "included/TestPlan.xctestplan")])
        XCTAssertEqual(specLoader.unusedKeys.map(\.description), [])
    }
}
