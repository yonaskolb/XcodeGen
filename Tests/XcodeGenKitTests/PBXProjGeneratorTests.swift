import Yams
import XCTest
import Spectre
import PathKit
import XcodeProj
import ProjectSpec
import XcodeGenKit
import TestSupport

extension Project {

    func generateXcodeProject(validate: Bool = true, file: String = #file, line: Int = #line) throws -> XcodeProj {
        try doThrowing(file: file, line: line) {
            if validate {
                try self.validate()
            }
            let generator = ProjectGenerator(project: self)
            return try generator.generateXcodeProject(userName: "someUser")
        }
    }

    func generatePbxProj(specValidate: Bool = true, projectValidate: Bool = true, file: String = #file, line: Int = #line) throws -> PBXProj {
        try doThrowing(file: file, line: line) {
            let xcodeProject = try generateXcodeProject(validate: specValidate).pbxproj
            if projectValidate {
                try xcodeProject.validate()
            }
            return xcodeProject
        }
    }

}

extension PBXProj {

    // validates that a PBXProj is correct
    // TODO: Use xclint?
    func validate() throws {
        let mainGroup = try getMainGroup()

        func validateGroup(_ group: PBXGroup) throws {

            // check for duplicte children
            let dictionary = Dictionary(grouping: group.children) { $0.hashValue }
            let mostChildren = dictionary.sorted { $0.value.count > $1.value.count }
            if let first = mostChildren.first, first.value.count > 1 {
                throw failure("Group \"\(group.nameOrPath)\" has duplicated children:\n - \(group.children.map { $0.nameOrPath }.joined(separator: "\n - "))")
            }
            for child in group.children {
                if let group = child as? PBXGroup {
                    try validateGroup(group)
                }
            }
        }
        try validateGroup(mainGroup)
    }

    func getMainGroup(function: String = #function, file: String = #file, line: Int = #line) throws -> PBXGroup {
        guard let mainGroup = projects.first?.mainGroup else {
            throw failure("Couldn't find main group", file: file, line: line)
        }
        return mainGroup
    }

}

class PBXProjGeneratorTests: XCTestCase {

    func testGroupOrdering() {
        describe {
            let directoryPath = Path("TestDirectory")

            func createDirectories(_ directories: String) throws {
                let yaml = try Yams.load(yaml: directories)!

                func getFiles(_ file: Any, path: Path) -> [Path] {
                    if let array = file as? [Any] {
                        return array.flatMap { getFiles($0, path: path) }
                    } else if let string = file as? String {
                        return [path + string]
                    } else if let dictionary = file as? [String: Any] {
                        var array: [Path] = []
                        for (key, value) in dictionary {
                            array += getFiles(value, path: path + key)
                        }
                        return array
                    } else {
                        return []
                    }
                }

                let files = getFiles(yaml, path: directoryPath).filter { $0.extension != nil }
                for file in files {
                    try file.parent().mkpath()
                    try file.write("")
                }
            }

            func removeDirectories() {
                try? directoryPath.delete()
            }

            $0.before {
                removeDirectories()
            }

            $0.after {
                removeDirectories()
            }

            $0.it("setups group ordering with groupSortPosition = .top") {
                var options = SpecOptions()
                options.groupSortPosition = .top
                options.groupOrdering = [
                    GroupOrdering(
                        order: [
                            "Sources",
                            "Resources",
                            "Tests",
                            "Support files",
                            "Configurations",
                        ]
                    ),
                    GroupOrdering(
                        pattern: "^.*Screen$",
                        order: [
                            "View",
                            "Presenter",
                            "Interactor",
                            "Entities",
                            "Assembly",
                        ]
                    ),
                ]

                let directories = """
                    Configurations:
                      - file.swift
                    Resources:
                      - file.swift
                    Sources:
                      - MainScreen:
                        - mainScreen1.swift
                        - mainScreen2.swift
                        - Assembly:
                            - file.swift
                        - Entities:
                            - file.swift
                        - Interactor:
                            - file.swift
                        - Presenter:
                            - file.swift
                        - View:
                            - file.swift
                    Support files:
                      - file.swift
                    Tests:
                      - file.swift
                    UITests:
                      - file.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Configurations", "Resources", "Sources", "Support files", "Tests", "UITests"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)
                let projGenerator = PBXProjGenerator(project: project)

                let pbxProj = try project.generatePbxProj()
                let group = try pbxProj.getMainGroup()

                projGenerator.setupGroupOrdering(group: group)

                let mainGroups = group.children.map { $0.nameOrPath }
                try expect(mainGroups) == ["Sources", "Resources", "Tests", "Support files", "Configurations", "UITests", "Products"]

                let screenGroups = group.children
                    .first { $0.nameOrPath == "Sources" }
                    .flatMap { $0 as? PBXGroup }?
                    .children
                    .first { $0.nameOrPath == "MainScreen" }
                    .flatMap { $0 as? PBXGroup }?
                    .children
                    .map { $0.nameOrPath }
                try expect(screenGroups) == ["View", "Presenter", "Interactor", "Entities", "Assembly", "mainScreen1.swift", "mainScreen2.swift"]
            }

            $0.it("setups group ordering with groupSortPosition = .bottom") {
                var options = SpecOptions()
                options.groupSortPosition = .bottom
                options.groupOrdering = [
                    GroupOrdering(
                        order: [
                            "Sources",
                            "Resources",
                            "Tests",
                            "Support files",
                            "Configurations",
                        ]
                    ),
                    GroupOrdering(
                        pattern: "^.*Screen$",
                        order: [
                            "View",
                            "Presenter",
                            "Interactor",
                            "Entities",
                            "Assembly",
                        ]
                    ),
                ]

                let directories = """
                    Configurations:
                      - file.swift
                    Resources:
                      - file.swift
                    Sources:
                      - MainScreen:
                        - mainScreen1.swift
                        - mainScreen2.swift
                        - Assembly:
                            - file.swift
                        - Entities:
                            - file.swift
                        - Interactor:
                            - file.swift
                        - Presenter:
                            - file.swift
                        - View:
                            - file.swift
                    Support files:
                      - file.swift
                    Tests:
                      - file.swift
                    UITests:
                      - file.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Configurations", "Resources", "Sources", "Support files", "Tests", "UITests"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)
                let projGenerator = PBXProjGenerator(project: project)

                let pbxProj = try project.generatePbxProj()
                let group = try pbxProj.getMainGroup()

                projGenerator.setupGroupOrdering(group: group)

                let mainGroups = group.children.map { $0.nameOrPath }
                try expect(mainGroups) == ["Sources", "Resources", "Tests", "Support files", "Configurations", "UITests", "Products"]

                let screenGroups = group.children
                    .first { $0.nameOrPath == "Sources" }
                    .flatMap { $0 as? PBXGroup }?
                    .children
                    .first { $0.nameOrPath == "MainScreen" }
                    .flatMap { $0 as? PBXGroup }?
                    .children
                    .map { $0.nameOrPath }
                try expect(screenGroups) == ["mainScreen1.swift", "mainScreen2.swift", "View", "Presenter", "Interactor", "Entities", "Assembly"]
            }
            
            $0.it("sorts SPM packages") {
                var options = SpecOptions()
                options.groupSortPosition = .top
                options.groupOrdering = [
                    GroupOrdering(
                        order: [
                            "Sources",
                            "Resources",
                            "Tests",
                            "Packages",
                            "Support files",
                            "Configurations",
                        ]
                    ),
                    GroupOrdering(
                        pattern: "Packages",
                        order: [
                            "FeatureA",
                            "FeatureB",
                            "Common",
                        ]
                    ),
                ]

                let directories = """
                    Configurations:
                      - file.swift
                    Resources:
                      - file.swift
                    Sources:
                      - MainScreen:
                        - mainScreen1.swift
                        - mainScreen2.swift
                        - Assembly:
                            - file.swift
                        - Entities:
                            - file.swift
                        - Interactor:
                            - file.swift
                        - Presenter:
                            - file.swift
                        - View:
                            - file.swift
                    Support files:
                      - file.swift
                    Packages:
                      - Common:
                        - Package.swift
                      - FeatureA:
                        - Package.swift
                      - FeatureB:
                        - Package.swift
                    Tests:
                      - file.swift
                    UITests:
                      - file.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Configurations", "Resources", "Sources", "Support files", "Tests", "UITests"])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    packages: [
                        "Common": .local(path: "Packages/Common", group: nil, excludeFromProject: false),
                        "FeatureA": .local(path: "Packages/FeatureA", group: nil, excludeFromProject: false),
                        "FeatureB": .local(path: "Packages/FeatureB", group: nil, excludeFromProject: false),
                    ],
                    options: options
                )
                let projGenerator = PBXProjGenerator(project: project)

                let pbxProj = try project.generatePbxProj()
                let group = try pbxProj.getMainGroup()

                projGenerator.setupGroupOrdering(group: group)

                let mainGroups = group.children.map { $0.nameOrPath }
                try expect(mainGroups) == ["Sources", "Resources", "Tests", "Packages", "Support files", "Configurations", "UITests", "Products"]

                let packages = group.children
                    .first { $0.nameOrPath == "Packages" }
                    .flatMap { $0 as? PBXGroup }?
                    .children
                    .map(\.nameOrPath)

                try expect(packages) == ["FeatureA", "FeatureB", "Common"]
            }

            $0.it("sorts synced folders alongside groups") {
                var options = SpecOptions()
                options.groupSortPosition = .top
                options.groupOrdering = [
                    GroupOrdering(
                        order: [
                            "Sources",
                            "SyncedSources",
                            "Resources",
                        ]
                    ),
                ]

                let directories = """
                    Resources:
                      - file.swift
                    Sources:
                      - file.swift
                    SyncedSources:
                      - file.swift
                """
                try createDirectories(directories)

                let target = Target(
                    name: "Test",
                    type: .application,
                    platform: .iOS,
                    sources: [
                        "Sources",
                        .init(path: "SyncedSources", type: .syncedFolder),
                        "Resources",
                    ]
                )
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)
                let projGenerator = PBXProjGenerator(project: project)

                let pbxProj = try project.generatePbxProj()
                let group = try pbxProj.getMainGroup()

                projGenerator.setupGroupOrdering(group: group)

                let mainGroups = group.children.map { $0.nameOrPath }
                try expect(mainGroups) == ["Sources", "SyncedSources", "Resources", "Products"]
            }
        }
    }

    func testTargetOrdering() {
        describe {
            $0.it("honors declaration order in the generated pbxproj") {
                let project = try Project(
                    jsonDictionary: [
                        "name": "Test",
                        "targets": [
                            "A": ["type": "framework", "platform": "iOS"],
                            "B": ["type": "framework", "platform": "iOS"],
                            "C": ["type": "framework", "platform": "iOS"],
                        ],
                    ],
                    targetDeclarationOrder: ["C", "A", "B"]
                )

                let pbxProj = try project.generatePbxProj()
                let targetNames = pbxProj.projects.first?.targets.map { $0.name }
                try expect(targetNames) == ["C", "A", "B"]
            }

            $0.it("preserves the order of targets in a programmatically-built project") {
                let c = Target(name: "C", type: .framework, platform: .iOS)
                let a = Target(name: "A", type: .framework, platform: .iOS)
                let b = Target(name: "B", type: .framework, platform: .iOS)
                let project = Project(name: "Test", targets: [c, a, b])

                let pbxProj = try project.generatePbxProj()
                let targetNames = pbxProj.projects.first?.targets.map { $0.name }
                try expect(targetNames) == ["C", "A", "B"]
            }

            $0.it("places aggregate targets after native targets") {
                let app = Target(name: "App", type: .application, platform: .iOS)
                let framework = Target(name: "Framework", type: .framework, platform: .iOS)
                let aggregate = AggregateTarget(name: "Agg", targets: ["App"])
                let project = Project(
                    name: "Test",
                    targets: [app, framework],
                    aggregateTargets: [aggregate]
                )

                let pbxProj = try project.generatePbxProj()
                let targetNames = pbxProj.projects.first?.targets.map { $0.name }
                try expect(targetNames) == ["App", "Framework", "Agg"]
            }
        }
    }

    func testCopyFilesPhaseOrdering() throws {
        let directoryPath = Path("TestDirectory")
        try? directoryPath.delete()
        defer { try? directoryPath.delete() }

        let destinations: [BuildPhaseSpec.CopyFilesSettings.Destination] = [.wrapper, .sharedSupport, .resources, .plugins, .frameworks, .executables]
        let copyPhases = destinations.map { BuildPhaseSpec.CopyFilesSettings(destination: $0, subpath: "", phaseOrder: .postCompile) }

        try directoryPath.mkpath()
        for destination in destinations {
            try (directoryPath + "\(destination).txt").write("")
        }

        let frameworks = destinations.map { Target(name: "Framework_\($0)", type: .framework, platform: .macOS) }
        let app = Target(
            name: "App",
            type: .application,
            platform: .macOS,
            sources: copyPhases.map { TargetSource(path: "\($0.destination).txt", buildPhase: .copyFiles($0)) },
            dependencies: zip(frameworks, copyPhases).map { Dependency(type: .target, reference: $0.name, link: false, copyPhase: $1) }
        )
        let project = Project(basePath: directoryPath, name: "Test", targets: [app] + frameworks)

        let pbxProj = try project.generatePbxProj()
        let target = try XCTUnwrap(pbxProj.nativeTargets.first { $0.name == app.name })
        let phases = target.buildPhases.compactMap { $0 as? PBXCopyFilesBuildPhase }
        let expected: [PBXCopyFilesBuildPhase.SubFolder] = [.executables, .frameworks, .plugins, .resources, .sharedSupport, .wrapper]

        XCTAssertEqual(phases.filter { $0.name == nil }.map(\.dstSubfolderSpec), expected)
        XCTAssertEqual(phases.filter { $0.name == "Embed Dependencies" }.map(\.dstSubfolderSpec), expected)
    }

    func testDefaultLastUpgradeCheckWhenUserDidSpecifyInvalidValue() throws {
        let lastUpgradeKey = "LastUpgradeCheck"
        let attributes: [String: Any] = [lastUpgradeKey: 1234]
        let project = Project(name: "Test", attributes: attributes)
        let projGenerator = PBXProjGenerator(project: project)
        
        let pbxProj = try projGenerator.generate()
        
        for pbxProject in pbxProj.projects {
            XCTAssertEqual(pbxProject.attributes[lastUpgradeKey]?.stringValue, project.xcodeVersion)
        }
    }
    
    func testOverrideLastUpgradeCheckWhenUserDidSpecifyValue() throws {
        let lastUpgradeKey = "LastUpgradeCheck"
        let lastUpgradeValue = "1234"
        let attributes: [String: Any] = [lastUpgradeKey: lastUpgradeValue]
        let project = Project(name: "Test", attributes: attributes)
        let projGenerator = PBXProjGenerator(project: project)
        
        let pbxProj = try projGenerator.generate()
        
        for pbxProject in pbxProj.projects {
            XCTAssertEqual(pbxProject.attributes[lastUpgradeKey]?.stringValue, lastUpgradeValue)
        }
    }

    func testNestedTargetAttributesAreGeneratedAsDictionaries() throws {
        let target = Target(
            name: "App",
            type: .application,
            platform: .iOS,
            attributes: [
                "SystemCapabilities": [
                    "com.apple.HealthKit": ["enabled": 1],
                ],
            ]
        )
        let pbxProj = try Project(name: "Test", targets: [target]).generatePbxProj()
        let pbxProject = try XCTUnwrap(pbxProj.projects.first)
        let pbxTarget = try XCTUnwrap(pbxProject.targets.first)

        XCTAssertEqual(
            pbxProject.targetAttributes[pbxTarget]?["SystemCapabilities"],
            .attributeDictionary([
                "com.apple.HealthKit": ["enabled": .string("1")],
            ])
        )
    }
    
    func testDefaultLastUpgradeCheckWhenUserDidNotSpecifyValue() throws {
        let lastUpgradeKey = "LastUpgradeCheck"
        let project = Project(name: "Test")
        let projGenerator = PBXProjGenerator(project: project)
        
        let pbxProj = try projGenerator.generate()
        
        XCTAssertEqual(project.xcodeVersion, "1600")
        for pbxProject in pbxProj.projects {
            XCTAssertEqual(pbxProject.attributes[lastUpgradeKey]?.stringValue, "1600")
        }
    }

    func testDefaultProjectFormat() throws {
        let project = Project(name: "Test")

        let pbxProj = try PBXProjGenerator(project: project).generate()
        let pbxProject = try XCTUnwrap(pbxProj.rootObject)

        XCTAssertEqual(project.projectFormat, .xcode16_0)
        XCTAssertEqual(pbxProj.objectVersion, 77)
        XCTAssertEqual(pbxProject.preferredProjectObjectVersion, 77)
        XCTAssertNil(pbxProject.compatibilityVersion)
    }

    func testXcode27_0ProjectFormat() throws {
        let project = Project(name: "Test", options: SpecOptions(projectFormat: "xcode27_0"))

        let pbxProj = try PBXProjGenerator(project: project).generate()
        let pbxProject = try XCTUnwrap(pbxProj.rootObject)

        XCTAssertEqual(project.projectFormat, .xcode27_0)
        XCTAssertEqual(pbxProj.objectVersion, 110)
        XCTAssertEqual(pbxProject.preferredProjectObjectVersion, 110)
        XCTAssertNil(pbxProject.compatibilityVersion)
    }

    func testXcode26_3ProjectFormat() throws {
        let project = Project(name: "Test", options: SpecOptions(projectFormat: "xcode26_3"))

        let pbxProj = try PBXProjGenerator(project: project).generate()
        let pbxProject = try XCTUnwrap(pbxProj.rootObject)

        XCTAssertEqual(project.projectFormat, .xcode26_3)
        XCTAssertEqual(pbxProj.objectVersion, 100)
        XCTAssertEqual(pbxProject.preferredProjectObjectVersion, 100)
        XCTAssertNil(pbxProject.compatibilityVersion)
    }

    func testProductsGroupIsSet() throws {
        let target = Target(name: "TestApp", type: .application, platform: .iOS)
        let project = Project(name: "Test", targets: [target])
        let projGenerator = PBXProjGenerator(project: project)

        let pbxProj = try projGenerator.generate()

        let pbxProject = try XCTUnwrap(pbxProj.projects.first)
        let productsGroup = try XCTUnwrap(pbxProject.productsGroup)

        XCTAssertEqual(productsGroup.name, "Products")
        XCTAssertEqual(productsGroup.children.count, 1)

        let productReference = try XCTUnwrap(productsGroup.children.first as? PBXFileReference)
        XCTAssertEqual(productReference.path, "TestApp.app")
    }

    func testProductsGroupIsSetWithMultipleTargets() throws {
        let appTarget = Target(name: "TestApp", type: .application, platform: .iOS)
        let frameworkTarget = Target(name: "TestFramework", type: .framework, platform: .iOS)
        let project = Project(name: "Test", targets: [appTarget, frameworkTarget])
        let projGenerator = PBXProjGenerator(project: project)

        let pbxProj = try projGenerator.generate()

        let pbxProject = try XCTUnwrap(pbxProj.projects.first)
        let productsGroup = try XCTUnwrap(pbxProject.productsGroup)

        XCTAssertEqual(productsGroup.name, "Products")
        XCTAssertEqual(productsGroup.children.count, 2)

        let productNames = productsGroup.children
            .compactMap { $0 as? PBXFileReference }
            .compactMap { $0.path }
            .sorted()
        XCTAssertEqual(productNames, ["TestApp.app", "TestFramework.framework"])
    }

    func testProductsGroupIsSetWithNoTargets() throws {
        let project = Project(name: "Test")
        let projGenerator = PBXProjGenerator(project: project)

        let pbxProj = try projGenerator.generate()

        let pbxProject = try XCTUnwrap(pbxProj.projects.first)
        let productsGroup = try XCTUnwrap(pbxProject.productsGroup)

        XCTAssertEqual(productsGroup.name, "Products")
        XCTAssertEqual(productsGroup.children.count, 0)
    }

    func testPlatformDependencies() {
        describe {
            let directoryPath = Path("TestDirectory")

            func createDirectories(_ directories: String) throws {
                let yaml = try Yams.load(yaml: directories)!

                func getFiles(_ file: Any, path: Path) -> [Path] {
                    if let array = file as? [Any] {
                        return array.flatMap { getFiles($0, path: path) }
                    } else if let string = file as? String {
                        return [path + string]
                    } else if let dictionary = file as? [String: Any] {
                        var array: [Path] = []
                        for (key, value) in dictionary {
                            array += getFiles(value, path: path + key)
                        }
                        return array
                    } else {
                        return []
                    }
                }

                let files = getFiles(yaml, path: directoryPath).filter { $0.extension != nil }
                for file in files {
                    try file.parent().mkpath()
                    try file.write("")
                }
            }

            func removeDirectories() {
                try? directoryPath.delete()
            }

            $0.before {
                removeDirectories()
            }

            $0.after {
                removeDirectories()
            }

            $0.it("setups target with different dependencies") {
                let directories = """
                    Sources:
                      - MainScreen:
                        - Entities:
                            - file.swift
                """
                try createDirectories(directories)
                let target1 = Target(name: "TestAll", type: .application, platform: .iOS, sources: ["Sources"])
                let target2 = Target(name: "TestiOS", type: .application, platform: .iOS, sources: ["Sources"])
                let target3 = Target(name: "TestmacOS", type: .application, platform: .iOS, sources: ["Sources"])
                let dependency1 = Dependency(type: .target, reference: "TestAll", platformFilter: .all)
                let dependency2 = Dependency(type: .target, reference: "TestiOS", platformFilter: .iOS)
                let dependency3 = Dependency(type: .target, reference: "TestmacOS", platformFilter: .macOS)
                let dependency4 = Dependency(type: .package(products: ["Swinject"]), reference: "Swinject", platformFilter: .iOS)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"], dependencies: [dependency1, dependency2, dependency3, dependency4])
                let swinjectPackage = SwiftPackage.remote(url: "https://github.com/Swinject/Swinject", versionRequirement: .exact("2.8.0"))
                let project = Project(basePath: directoryPath, name: "Test", targets: [target, target1, target2, target3], packages: ["Swinject": swinjectPackage])

                let pbxProj = try project.generatePbxProj()

                let targets = pbxProj.projects.first?.targets
                let testTarget = pbxProj.projects.first?.targets.first(where: { $0.name == "Test" })
                let testTargetDependencies = testTarget?.dependencies
                try expect(targets?.count) == 4
                try expect(testTargetDependencies?.count) == 3
                try expect(testTargetDependencies?[0].platformFilter).beNil()
                try expect(testTargetDependencies?[1].platformFilter) == "ios"
                try expect(testTargetDependencies?[2].platformFilter) == "maccatalyst"
                try expect(testTarget?.frameworksBuildPhase()?.files?.count) == 1
                try expect(testTarget?.frameworksBuildPhase()?.files?[0].platformFilter) == "ios"
            }

            $0.it("places resources before sources buildPhase") {
                let directories = """
                    Sources:
                      - MainScreen:
                        - Entities:
                            - file.swift
                            - image.jpg
                """
                try createDirectories(directories)
                let target1 = Target(
                    name: "TestAll",
                    type: .application,
                    platform: .iOS,
                    sources: ["Sources"],
                    putResourcesBeforeSourcesBuildPhase: true
                )
                let target2 = Target(
                    name: "TestiOS",
                    type: .application,
                    platform: .iOS,
                    sources: ["Sources"],
                    putResourcesBeforeSourcesBuildPhase: false
                )

                let project = Project(basePath: directoryPath, name: "Test", targets: [target1, target2])

                let pbxProj = try project.generatePbxProj()

                let targets = pbxProj.projects.first?.targets
                try expect(targets?.count) == 2
                try expect(targets?.first?.buildPhases.first).to.beOfType(PBXResourcesBuildPhase.self)
                try expect(targets?.first?.buildPhases.last).to.beOfType(PBXSourcesBuildPhase.self)

                try expect(targets?.last?.buildPhases.first).to.beOfType(PBXSourcesBuildPhase.self)
                try expect(targets?.last?.buildPhases.last).to.beOfType(PBXResourcesBuildPhase.self)
            }
        }
    }

    func testProductFilenameRespectsWrapperExtension() {
        describe {
            $0.it("uses WRAPPER_EXTENSION from target, settingGroups, and project settings") {
                let driver = Target(
                    name: "MyAudioPlugin",
                    type: .bundle,
                    platform: .macOS,
                    settings: Settings(buildSettings: ["WRAPPER_EXTENSION": "driver"])
                )
                let groupedPlugin = Target(
                    name: "GroupedPlugin",
                    type: .bundle,
                    platform: .macOS,
                    settings: Settings(groups: ["DriverGroup"])
                )
                let kext = Target(
                    name: "MyKext",
                    type: .bundle,
                    platform: .macOS,
                    settings: Settings(buildSettings: ["WRAPPER_EXTENSION": "kext"])
                )
                let project = Project(
                    name: "AudioPlugins",
                    targets: [driver, groupedPlugin, kext],
                    settingGroups: ["DriverGroup": Settings(buildSettings: ["WRAPPER_EXTENSION": "driver"])]
                )

                let pbxProj = try project.generatePbxProj()

                let driverProduct = try unwrap(pbxProj.targets(named: "MyAudioPlugin").first?.product)
                try expect(driverProduct.path) == "MyAudioPlugin.driver"
                try expect(driverProduct.explicitFileType) == "wrapper.cfbundle"

                let groupedProduct = try unwrap(pbxProj.targets(named: "GroupedPlugin").first?.product)
                try expect(groupedProduct.path) == "GroupedPlugin.driver"
                try expect(groupedProduct.explicitFileType) == "wrapper.cfbundle"

                let kextProduct = try unwrap(pbxProj.targets(named: "MyKext").first?.product)
                try expect(kextProduct.path) == "MyKext.kext"
                try expect(kextProduct.explicitFileType) == "wrapper.kernel-extension"
            }

            $0.it("applies project WRAPPER_EXTENSION only to wrapper product types") {
                let audioUnit = Target(
                    name: "MyAudioUnit",
                    type: .bundle,
                    platform: .macOS
                )
                let tool = Target(
                    name: "MyTool",
                    type: .commandLineTool,
                    platform: .macOS
                )
                let project = Project(
                    name: "ProjectWrapperExt",
                    targets: [audioUnit, tool],
                    settings: Settings(buildSettings: ["WRAPPER_EXTENSION": "component"])
                )

                let pbxProj = try project.generatePbxProj()

                let audioUnitProduct = try unwrap(pbxProj.targets(named: "MyAudioUnit").first?.product)
                try expect(audioUnitProduct.path) == "MyAudioUnit.component"
                try expect(audioUnitProduct.explicitFileType) == "wrapper.cfbundle"

                let toolProduct = try unwrap(pbxProj.targets(named: "MyTool").first?.product)
                try expect(toolProduct.path) == "MyTool"
            }
        }
    }

}
