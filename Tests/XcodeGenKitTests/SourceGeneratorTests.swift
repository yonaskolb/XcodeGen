import PathKit
import ProjectSpec
import Spectre
@testable import XcodeGenKit
import XcodeProj
import XCTest
import Yams
import TestSupport

class SourceGeneratorTests: XCTestCase {

    func testSourceGenerator() throws {
        try skipIfNecessary()
        describe {

            let directoryPath = Path("TestDirectory")
            let outOfRootPath = Path("OtherDirectory")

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

                let files = getFiles(yaml, path: directoryPath).filter { $0.extension != nil || $0.lastComponent.hasPrefix(".") }
                for file in files {
                    try file.parent().mkpath()
                    try file.write("")
                }
            }
            
            func createFile(at relativePath: Path, content: String) throws -> Path {
                let filePath = directoryPath + relativePath
                try filePath.parent().mkpath()
                try filePath.write(content)
                return filePath
            }

            func removeDirectories() {
                try? directoryPath.delete()
                try? outOfRootPath.delete()
            }

            $0.before {
                removeDirectories()
            }

            $0.after {
                removeDirectories()
            }

            $0.it("generates source groups") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                    - B:
                      - b.swift
                    - C2.0:
                      - c.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "A", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "A", "B", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "A", "C2.0", "c.swift"], buildPhase: .sources)
            }

            $0.it("generates a single parent for groups when a source is the base path") {
                let directories = """
                Module:
                  - Extension:
                    - a.swift
                  - Model:
                    - b.swift
                  - c.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Module", type: .framework, platform: .iOS, sources: ["../Module"])
                let project = Project(basePath: directoryPath + "Module", name: "Module", targets: [target])

                let generator = PBXProjGenerator(project: project, projectDirectory: directoryPath)
                let pbxProj = try generator.generate()

                try pbxProj.expectFile(paths: ["Module", "Extension", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Module", "Model", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Module", "c.swift"], buildPhase: .sources)
                try expectSingleParents(pbxProj)

                let mainGroupChildren = try pbxProj.getMainGroup().children.map(\.nameOrPath)
                try expect(mainGroupChildren.contains("Extension")) == false
                try expect(mainGroupChildren.contains("Model")) == false
            }

            $0.it("generates a single parent for a group first referenced as a top level file source") {
                let directories = """
                Sources:
                  - Pages:
                    - a.swift
                  - b.swift
                """
                try createDirectories(directories)

                // The file source creates Pages at the top level before the directory source reparents it.
                let fileTarget = Target(name: "A", type: .application, platform: .iOS, sources: ["Sources/Pages/a.swift"])
                let directoryTarget = Target(name: "B", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [fileTarget, directoryTarget])

                let pbxProj = try project.generatePbxProj()

                try pbxProj.expectFile(paths: ["Sources", "Pages", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "b.swift"], buildPhase: .sources)
                try expectSingleParents(pbxProj)

                let mainGroupChildren = try pbxProj.getMainGroup().children.map(\.nameOrPath)
                try expect(mainGroupChildren.contains("Sources/Pages")) == false
            }

            $0.it("keeps a subdirectory reachable when the base source excludes it and another source adds it") {
                let directories = """
                Module:
                  - Resources:
                    - a.json
                  - b.swift
                """
                try createDirectories(directories)

                // The excluded directory is skipped by its parent, then populated through a later source.
                let target = Target(name: "Module", type: .framework, platform: .iOS, sources: [
                    TargetSource(path: "../Module", excludes: ["Resources/**"]),
                    TargetSource(path: "Resources", buildPhase: .resources),
                ])
                let project = Project(basePath: directoryPath + "Module", name: "Module", targets: [target])

                let generator = PBXProjGenerator(project: project, projectDirectory: directoryPath)
                let pbxProj = try generator.generate()

                try pbxProj.expectFile(paths: ["Module", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Module/Resources", "a.json"], names: ["Resources", "a.json"], buildPhase: .resources)
                try expectSingleParents(pbxProj)
            }

            $0.it("generates synced folder") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [.init(path: "Sources", type: .syncedFolder)])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                try expect([syncedFolder]) == pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups
            }

            $0.it("generates synced folder with different projectDirectory") {
                let directories = """
                SubDir:
                  Sources:
                    - a.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [.init(path: "Sources", type: .syncedFolder)])
                let project = Project(basePath: directoryPath + "SubDir", name: "Test", targets: [target])

                let generator = PBXProjGenerator(project: project, projectDirectory: directoryPath)
                let pbxProj = try generator.generate()

                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                try expect(syncedFolder.path) == "SubDir/Sources"
                try expect([syncedFolder]) == pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups
            }

            $0.it("anchors configFiles inside synced folders with a different projectDirectory") {
                let directories = """
                SubDir:
                  Configs:
                    - Debug.xcconfig
                """
                try createDirectories(directories)

                let target = Target(
                    name: "App",
                    type: .application,
                    platform: .iOS,
                    configFiles: ["Debug": "Configs/Debug.xcconfig"],
                    sources: [TargetSource(path: "Configs", type: .syncedFolder)]
                )
                let project = Project(basePath: directoryPath + "SubDir", name: "Test", targets: [target])

                // the project generated above and below the spec, like with --project-root and --project
                for projectDirectory in [directoryPath, directoryPath + "SubDir/Build"] {
                    let pbxProj = try PBXProjGenerator(project: project, projectDirectory: projectDirectory).generate()
                    let syncedFolder = try unwrap(pbxProj.fileSystemSynchronizedRootGroups.first)
                    let config = try unwrap(pbxProj.nativeTargets.first?.buildConfigurationList?.buildConfigurations.first { $0.name == "Debug" })

                    try expect(config.baseConfigurationAnchor === syncedFolder) == true
                    try expect(config.baseConfigurationReferenceRelativePath) == "Debug.xcconfig"
                    try expect(pbxProj.groups.contains { $0.path?.hasSuffix("Configs") == true }) == false
                }
            }

            $0.it("doesn't treat configFiles in folders with an extension as synced when the type is implicit") {
                let directories = """
                Shared.d:
                  - Debug.xcconfig
                """
                try createDirectories(directories)

                // defaultSourceDirectoryType is syncedFolder, but a source path with an extension resolves to a file, not a synced folder
                let target = Target(
                    name: "App",
                    type: .application,
                    platform: .iOS,
                    configFiles: ["Debug": "Shared.d/Debug.xcconfig"],
                    sources: [TargetSource(path: "Shared.d")]
                )
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    options: SpecOptions(defaultSourceDirectoryType: .syncedFolder)
                )

                let pbxProj = try project.generatePbxProj()
                let config = try unwrap(pbxProj.nativeTargets.first?.buildConfigurationList?.buildConfigurations.first { $0.name == "Debug" })

                // a file path isn't a synced folder, so the config is a regular file reference in a group
                try expect(pbxProj.fileSystemSynchronizedRootGroups.isEmpty) == true
                try expect(config.baseConfigurationAnchor).to.beNil()
                try expect(pbxProj.fileReferences.filter { $0.path?.hasSuffix("Debug.xcconfig") == true }.allSatisfy { ref in
                    pbxProj.groups.contains { $0.children.contains(ref) }
                }) == true

                // with an explicit syncedFolder type, a folder with an extension is synced and the config is anchored to it
                let syncedTarget = Target(
                    name: "App",
                    type: .application,
                    platform: .iOS,
                    configFiles: ["Debug": "Shared.d/Debug.xcconfig"],
                    sources: [TargetSource(path: "Shared.d", type: .syncedFolder)]
                )
                let syncedPbxProj = try Project(basePath: directoryPath, name: "Test", targets: [syncedTarget]).generatePbxProj()
                let syncedFolder = try unwrap(syncedPbxProj.fileSystemSynchronizedRootGroups.first)
                let syncedConfig = try unwrap(syncedPbxProj.nativeTargets.first?.buildConfigurationList?.buildConfigurations.first { $0.name == "Debug" })
                try expect(syncedConfig.baseConfigurationAnchor === syncedFolder) == true
                try expect(syncedConfig.baseConfigurationReferenceRelativePath) == "Debug.xcconfig"
            }

            $0.it("generates synced folder with explicitFolders") {
                let directories = """
                Sources:
                  Images:
                    - image.png
                  MainSuite:
                    FeatureATests:
                      - __Snapshots__:
                        - snap.png
                    FeatureBTests:
                      - __Snapshots__:
                        - snap.png
                  NotATest:
                    - file.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", explicitFolders: ["Images", "**/*Tests"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                try expect(syncedFolder.explicitFolders) == ["Images", "MainSuite/FeatureATests", "MainSuite/FeatureBTests"]
            }

            $0.it("keeps a synced folder under its fileGroups parent without listing its files twice") {
                try createDirectories("""
                Modules:
                  - README.md
                  - Example:
                    - Sources:
                      - main.swift
                """)

                let source = TargetSource(path: "Modules/Example/Sources", type: .syncedFolder)
                let target = Target(name: "Example", type: .framework, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], fileGroups: ["Modules"])

                let pbxProj = try project.generatePbxProj()
                let root = try pbxProj.getMainGroup()
                let modules = try unwrap(root.children.first { $0.path == "Modules" } as? PBXGroup)
                let example = try unwrap(modules.children.first { $0.path == "Example" } as? PBXGroup)
                let folder = try unwrap(example.children.first as? PBXFileSystemSynchronizedRootGroup)

                try expect(example.children.count) == 1
                try expect(folder.path) == "Sources"
                try expect(root.children.contains { $0 === folder }) == false
                try expect(pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups?.first === folder) == true
                try expect(pbxProj.fileReferences.contains { $0.path == "main.swift" }) == false
                try pbxProj.expectFile(paths: ["Modules", "README.md"], buildPhase: nil)
                try expectSingleParents(pbxProj)
            }

            $0.it("nests an empty synced folder inferred from the default source type") {
                try (directoryPath + "Modules/Sources").mkpath()
                let target = Target(name: "Example", type: .framework, platform: .iOS, sources: ["Modules/Sources"])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    options: SpecOptions(defaultSourceDirectoryType: .syncedFolder),
                    fileGroups: ["Modules"]
                )

                let pbxProj = try project.generatePbxProj()
                let modules = try unwrap(pbxProj.getMainGroup().children.first { $0.path == "Modules" } as? PBXGroup)
                let folder = try unwrap(modules.children.first as? PBXFileSystemSynchronizedRootGroup)
                try expect(folder.path) == "Sources"
                try expect(pbxProj.fileSystemSynchronizedRootGroups.count) == 1
                try expectSingleParents(pbxProj)
            }

            $0.it("respects a synced folder's custom group when walking fileGroups") {
                try createDirectories("""
                Modules:
                  Example:
                    Sources:
                      - main.swift
                """)

                let source = TargetSource(path: "Modules/Example/Sources", group: "Library", type: .syncedFolder)
                let target = Target(name: "Example", type: .framework, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], fileGroups: ["Modules"])

                let pbxProj = try project.generatePbxProj()
                let library = try unwrap(pbxProj.getMainGroup().children.first { $0.name == "Library" } as? PBXGroup)
                let folder = try unwrap(library.children.first as? PBXFileSystemSynchronizedRootGroup)
                try expect(folder.path) == "Modules/Example/Sources"
                try expect(pbxProj.groups.contains { $0.path == "Example" }) == false
                try expectSingleParents(pbxProj)
            }

            $0.it("keeps the name of a synced folder listed directly in fileGroups") {
                try createDirectories("""
                Modules:
                  Sources:
                    - main.swift
                """)

                let source = TargetSource(path: "Modules/Sources", name: "Shared", type: .syncedFolder, createIntermediateGroups: true)
                let target = Target(name: "Example", type: .framework, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], fileGroups: ["Modules/Sources", "Modules/Sources/main.swift"])

                let pbxProj = try project.generatePbxProj()
                let folder = try unwrap(pbxProj.fileSystemSynchronizedRootGroups.first)
                try expect(folder.name) == "Shared"
                try expect(folder.path) == "Sources"
                try expect(pbxProj.groups.contains { $0.path == "Modules/Sources" || $0.path == "Sources" }) == false
                try expectSingleParents(pbxProj)
            }

            $0.it("generates synced folder with createIntermediateGroups") {
                let directories = """
                Parent:
                  Child:
                    - a.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [.init(path: "Parent/Child", type: .syncedFolder)])
                let options = SpecOptions(createIntermediateGroups: true)
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                let mainGroup = try pbxProj.getMainGroup()

                let rootSyncedFolders = mainGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                try expect(rootSyncedFolders.count) == 0

                let parentGroup = try unwrap(mainGroup.children.compactMap({ $0 as? PBXGroup }).first(where: { $0.nameOrPath == "Parent" }))
                let nestedSyncedFolders = parentGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(nestedSyncedFolders.first)

                try expect(syncedFolder.path) == "Child"
                try expect([syncedFolder]) == pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups
            }

            $0.it("respects defaultSourceDirectoryType") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: .init(defaultSourceDirectoryType: .syncedFolder))

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                try expect([syncedFolder]) == pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups
            }

            $0.it("generates intermediate groups for nested defaultSourceDirectoryType syncedFolder") {
                let directories = """
                Apps:
                  MyApp-iOS:
                    - ContentView.swift
                  Nested:
                    DeepApp:
                      - App.swift
                """
                try createDirectories(directories)

                let target = Target(name: "MyApp", type: .application, platform: .iOS, sources: [
                    "Apps/MyApp-iOS",
                    "Apps/Nested/DeepApp",
                ])
                let options = SpecOptions(createIntermediateGroups: true, defaultSourceDirectoryType: .syncedFolder)
                let project = Project(basePath: directoryPath, name: "MyApp", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                let mainGroup = try pbxProj.getMainGroup()

                try expect(mainGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.isEmpty) == true

                let appsGroup = try unwrap(mainGroup.children.compactMap { $0 as? PBXGroup }.first { $0.nameOrPath == "Apps" })
                try expect(appsGroup.path) == "Apps"
                try expect(appsGroup.sourceTree) == .group

                let appSyncedFolder = try unwrap(appsGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.first { $0.nameOrPath == "MyApp-iOS" })
                try expect(appSyncedFolder.path) == "MyApp-iOS"
                try expect(appSyncedFolder.sourceTree) == .group

                let nestedGroup = try unwrap(appsGroup.children.compactMap { $0 as? PBXGroup }.first { $0.nameOrPath == "Nested" })
                try expect(nestedGroup.path) == "Nested"
                try expect(nestedGroup.sourceTree) == .group

                let deepSyncedFolder = try unwrap(nestedGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.first { $0.nameOrPath == "DeepApp" })
                try expect(deepSyncedFolder.path) == "DeepApp"
                try expect(deepSyncedFolder.sourceTree) == .group

                let syncedGroups = try unwrap(pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups)
                try expect(syncedGroups.count) == 2
                try expect(syncedGroups.contains { $0 === appSyncedFolder }) == true
                try expect(syncedGroups.contains { $0 === deepSyncedFolder }) == true
            }

            $0.it("generates top-level syncedFolder with lastComponent name when createIntermediateGroups is false") {
                let directories = """
                Apps:
                  MyApp-iOS:
                    - ContentView.swift
                  MyApp-macOS:
                    - ContentView.swift
                """
                try createDirectories(directories)

                let target = Target(name: "MyApp", type: .application, platform: .iOS, sources: [
                    "Apps/MyApp-iOS",
                    TargetSource(path: "Apps/MyApp-macOS", createIntermediateGroups: false),
                ])
                let options = SpecOptions(createIntermediateGroups: false, defaultSourceDirectoryType: .syncedFolder)
                let project = Project(basePath: directoryPath, name: "MyApp", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                let mainGroup = try pbxProj.getMainGroup()

                try expect(mainGroup.children.compactMap { $0 as? PBXGroup }.contains { $0.nameOrPath == "Apps" }) == false

                let syncedFolders = mainGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                try expect(syncedFolders.count) == 2

                let iOSFolder = try unwrap(syncedFolders.first { $0.path == "Apps/MyApp-iOS" })
                try expect(iOSFolder.name) == "MyApp-iOS"
                try expect(iOSFolder.sourceTree) == .group

                let macOSFolder = try unwrap(syncedFolders.first { $0.path == "Apps/MyApp-macOS" })
                try expect(macOSFolder.name) == "MyApp-macOS"
                try expect(macOSFolder.sourceTree) == .group
            }

            $0.it("respects per-source createIntermediateGroups override for syncedFolder") {
                let directories = """
                Apps:
                  MyApp-iOS:
                    - ContentView.swift
                  MyApp-macOS:
                    - ContentView.swift
                """
                try createDirectories(directories)

                let target = Target(name: "MyApp", type: .application, platform: .iOS, sources: [
                    "Apps/MyApp-iOS",
                    TargetSource(path: "Apps/MyApp-macOS", createIntermediateGroups: false),
                ])
                let options = SpecOptions(createIntermediateGroups: true, defaultSourceDirectoryType: .syncedFolder)
                let project = Project(basePath: directoryPath, name: "MyApp", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                let mainGroup = try pbxProj.getMainGroup()

                let appsGroup = try unwrap(mainGroup.children.compactMap { $0 as? PBXGroup }.first { $0.nameOrPath == "Apps" })
                let iOSFolder = try unwrap(appsGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.first { $0.nameOrPath == "MyApp-iOS" })
                try expect(iOSFolder.path) == "MyApp-iOS"

                let macOSFolder = try unwrap(mainGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.first { $0.path == "Apps/MyApp-macOS" })
                try expect(macOSFolder.name) == "MyApp-macOS"
                try expect(macOSFolder.sourceTree) == .group
            }

            $0.it("adds excludes as membership exceptions for synced folder") {
                let directories = """
                Sources:
                  - a.swift
                  - b.swift
                  - Generated:
                    - c.generated.swift
                    - d.generated.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", excludes: ["b.swift", "Generated/*.generated.swift"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("b.swift")) == true
                try expect(exceptions.contains("Generated/c.generated.swift")) == true
                try expect(exceptions.contains("Generated/d.generated.swift")) == true
                try expect(exceptions.contains("a.swift")) == false
            }

            $0.it("excludes .xcconfig from synced folder membership without listing .DS_Store") {
                let directories = """
                Sources:
                  - a.swift
                  - .DS_Store
                  - config.xcconfig
                  - Subfolder:
                    - nested.xcconfig
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolder = try unwrap(pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("config.xcconfig")) == true
                try expect(exceptions.contains("Subfolder/nested.xcconfig")) == true
                try expect(exceptions.contains(".DS_Store")) == false
            }

            $0.it("adds membership exceptions for nested synced folder with intermediate groups") {
                let directories = """
                Sources:
                  Nested:
                    - a.swift
                    - b.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources/Nested", excludes: ["b.swift"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: .init(createIntermediateGroups: true))

                let pbxProj = try project.generatePbxProj()
                let sourcesGroup = try unwrap(try pbxProj.getMainGroup().children.first { $0.nameOrPath == "Sources" } as? PBXGroup)
                let syncedFolder = try unwrap(sourcesGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions) == ["b.swift"]
            }

            $0.it("auto-excludes Info.plist from synced folder membership") {
                let directories = """
                Sources:
                  - a.swift
                  - Info.plist
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(
                    name: "Test",
                    type: .application,
                    platform: .iOS,
                    settings: try Settings(jsonDictionary: ["INFOPLIST_FILE": "Sources/Info.plist"]),
                    sources: [source]
                )
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("Info.plist")) == true
            }

            $0.it("creates no exception set for synced folder without excludes") {
                let directories = """
                Sources:
                  - a.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                try expect(syncedFolder.exceptions?.isEmpty ?? true) == true
            }

            $0.it("doesn't add synced folder with no build phase to the target") {
                let directories = """
                Sources:
                  - a.swift
                Docs:
                  - b.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources", type: .syncedFolder),
                    TargetSource(path: "Docs", type: .syncedFolder, buildPhase: BuildPhaseSpec.none),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }

                try expect(syncedFolders.compactMap(\.path).sorted()) == ["Docs", "Sources"]
                try expect(pbxProj.nativeTargets.first?.fileSystemSynchronizedGroups?.compactMap(\.path)) == ["Sources"]
            }

            $0.it("adds empty resources build phase for synced folder") {
                let directories = """
                Sources:
                  - a.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let nativeTarget = try unwrap(pbxProj.nativeTargets.first)
                let hasResourcesPhase = nativeTarget.buildPhases.contains { $0 is PBXResourcesBuildPhase }
                try expect(hasResourcesPhase) == true
            }

            $0.it("deduplicates synced folders across targets") {
                let directories = """
                Sources:
                  - a.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target1 = Target(name: "Target1", type: .application, platform: .iOS, sources: [source])
                let target2 = Target(name: "Target2", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target1, target2])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }

                try expect(syncedFolders.count) == 1
            }

            $0.it("excludes xcconfig files from synced folder membership") {
                let directories = """
                Sources:
                  - a.swift
                  - Config.xcconfig
                  - Icon.icon
                """
                try createDirectories(directories)
                _ = try createFile(at: "Sources/README", content: "")

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("Config.xcconfig")) == true
                try expect(exceptions.contains("README")) == true
                try expect(exceptions.contains("a.swift")) == false
                try expect(exceptions.contains("Icon.icon")) == false
            }

            $0.it("excludes files without a build phase from synced folder membership") {
                let directories = """
                Sources:
                  - a.swift
                  - data.json
                  - .gitkeep
                  - Nested:
                    - .gitkeep
                """
                try createDirectories(directories)
                _ = try createFile(at: "Sources/LICENSE", content: "")
                _ = try createFile(at: "Sources/Nested/README", content: "")

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                // Xcode copies these into the bundle, while groups never add them to any build phase
                try expect(exceptions.contains("LICENSE")) == true
                try expect(exceptions.contains("Nested/README")) == true
                try expect(exceptions.contains(".gitkeep")) == true
                try expect(exceptions.contains("Nested/.gitkeep")) == true
                try expect(exceptions.contains("a.swift")) == false
                try expect(exceptions.contains("data.json")) == false
            }

            $0.it("excludes nested xcconfig files from synced folder membership") {
                let directories = """
                Sources:
                  Nested:
                    - a.swift
                    - Config.xcconfig
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("Nested/Config.xcconfig")) == true
                try expect(exceptions.contains("Nested/a.swift")) == false
            }

            $0.it("lists .orig files but not .DS_Store in synced folder membership exceptions") {
               let directories = """
               Sources:
                 - a.swift
                 - .DS_Store
                 - a.swift.orig
                 - Nested:
                   - .DS_Store
                   - b.swift
               """
               try createDirectories(directories)

               let source = TargetSource(path: "Sources", type: .syncedFolder)
               let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
               let project = Project(basePath: directoryPath, name: "Test", targets: [target])

               let pbxProj = try project.generatePbxProj()
               let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
               let syncedFolder = try unwrap(syncedFolders.first)

               let exceptionSets = try unwrap(syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet })
               let exceptionSet = try unwrap(exceptionSets.first)
               let exceptions = try unwrap(exceptionSet.membershipExceptions)
               try expect(exceptions.contains(".DS_Store")) == false
               try expect(exceptions.contains("Nested/.DS_Store")) == false
               try expect(exceptions.contains("a.swift.orig")) == true
            }
            $0.it("supports includes for synced folders") {
                let directories = """
                Sources:
                  - included.swift
                  - excluded.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", includes: ["included.swift"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("excluded.swift")) == true
                try expect(exceptions.contains("included.swift")) == false
            }

            $0.it("does not treat files whose names only start with an included name as included in synced folders") {
                let directories = """
                Sources:
                  - Foo.m
                  - Foo.mm
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", includes: ["Foo.mm"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                let exceptionSet = try unwrap(exceptionSets?.first)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("Foo.m")) == true
                try expect(exceptions.contains("Foo.mm")) == false
            }

            $0.it("adds destinationFilters as platform filters for synced folder files") {
                let directories = """
                Sources:
                  - a.swift
                  - excluded.swift
                  - Nested:
                    - b.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", excludes: ["excluded.swift"], type: .syncedFolder, destinationFilters: [.iOS])
                let target = Target(name: "Test", type: .application, platform: .auto, supportedDestinations: [.iOS, .tvOS], sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                try expect(exceptionSet.membershipExceptions) == ["excluded.swift"]
                try expect(exceptionSet.platformFiltersByRelativePath) == [
                    "a.swift": ["ios"],
                    "Nested/b.swift": ["ios"],
                ]
            }

            $0.it("infers platform filters by path for synced folder files") {
                let directories = """
                Sources:
                  - common.swift
                  - File_tvOS.swift
                  - iOS:
                    - a.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder, inferDestinationFiltersByPath: true)
                let target = Target(name: "Test", type: .application, platform: .auto, supportedDestinations: [.iOS, .tvOS], sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                try expect(exceptionSet.membershipExceptions).to.beNil()
                try expect(exceptionSet.platformFiltersByRelativePath) == [
                    "File_tvOS.swift": ["tvos"],
                    "iOS/a.swift": ["ios"],
                ]
            }

            $0.it("adds platform filters for explicit folders as a single item") {
                let directories = """
                Sources:
                  - a.swift
                  - Bundle:
                    - data.txt
                    - Nested:
                      - more.txt
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", explicitFolders: ["Bundle"], type: .syncedFolder, destinationFilters: [.iOS])
                let target = Target(name: "Test", type: .application, platform: .auto, supportedDestinations: [.iOS, .macOS], sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                try expect(exceptionSet.platformFiltersByRelativePath) == [
                    "a.swift": ["ios"],
                    "Bundle": ["ios"],
                ]
            }

            $0.it("adds platform filters for localized files in the variant group form") {
                let directories = """
                Sources:
                  - a.swift
                  - excluded.swift
                  - Resources:
                    - en.lproj:
                      - Localizable.strings
                      - Excluded.strings
                    - de.lproj:
                      - Localizable.strings
                      - Excluded.strings
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", excludes: ["excluded.swift", "Resources/*.lproj/Excluded.strings"], type: .syncedFolder, destinationFilters: [.iOS])
                let target = Target(name: "Test", type: .application, platform: .auto, supportedDestinations: [.iOS, .macOS], sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                try expect(exceptionSet.membershipExceptions) == [
                    "/Localized: Resources/Excluded.strings",
                    "excluded.swift",
                ]
                try expect(exceptionSet.platformFiltersByRelativePath) == [
                    "a.swift": ["ios"],
                    "/Localized: Resources/Localizable.strings": ["ios"],
                ]
            }

            $0.it("merges explicitFolders for synced folders across targets") {
                let directories = """
                Sources:
                  - a.swift
                  - FolderA:
                    - b.swift
                  - FolderB:
                    - c.swift
                """
                try createDirectories(directories)

                let source1 = TargetSource(path: "Sources", explicitFolders: ["FolderA"], type: .syncedFolder)
                let source2 = TargetSource(path: "Sources", explicitFolders: ["FolderB"], type: .syncedFolder)
                let target1 = Target(name: "Target1", type: .application, platform: .iOS, sources: [source1])
                let target2 = Target(name: "Target2", type: .application, platform: .iOS, sources: [source2])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target1, target2])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                try expect(syncedFolder.explicitFolders?.sorted()) == ["FolderA", "FolderB"]
            }

            $0.it("supports different includes for the same synced folder across targets") {
                let directories = """
                Sources:
                  - target1.swift
                  - target2.swift
                  - common.swift
                """
                try createDirectories(directories)

                let source1 = TargetSource(path: "Sources", includes: ["target1.swift", "common.swift"], type: .syncedFolder)
                let source2 = TargetSource(path: "Sources", includes: ["target2.swift", "common.swift"], type: .syncedFolder)
                let target1 = Target(name: "Target1", type: .application, platform: .iOS, sources: [source1])
                let target2 = Target(name: "Target2", type: .application, platform: .iOS, sources: [source2])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target1, target2])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSets = syncedFolder.exceptions?.compactMap { $0 as? PBXFileSystemSynchronizedBuildFileExceptionSet }
                try expect(exceptionSets?.count) == 2

                let t1Exceptions = try unwrap(exceptionSets?.first { $0.target?.name == "Target1" }?.membershipExceptions)
                try expect(t1Exceptions.contains("target2.swift")) == true
                try expect(t1Exceptions.contains("target1.swift")) == false
                try expect(t1Exceptions.contains("common.swift")) == false

                let t2Exceptions = try unwrap(exceptionSets?.first { $0.target?.name == "Target2" }?.membershipExceptions)
                try expect(t2Exceptions.contains("target1.swift")) == true
                try expect(t2Exceptions.contains("target2.swift")) == false
                try expect(t2Exceptions.contains("common.swift")) == false
            }

            $0.it("correctly identifies exceptions for nested directories in includes") {
                let directories = """
                Sources:
                  - a.swift
                  - Nested:
                    - b.swift
                    - c.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", includes: ["Nested/b.swift"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("a.swift")) == true
                try expect(exceptions.contains("Nested/c.swift")) == true
                try expect(exceptions.contains("Nested/b.swift")) == false
            }

            $0.it("excludes individual files in subdirectory when no files in it are included") {
                let directories = """
                Sources:
                  - a.swift
                  - ExcludedDir:
                    - x.swift
                    - y.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", includes: ["a.swift"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                // Xcode does not recursively exclude directory contents from membershipExceptions,
                // so individual files must be listed instead of the directory name
                try expect(exceptions.contains("ExcludedDir")) == false
                try expect(exceptions.contains("ExcludedDir/x.swift")) == true
                try expect(exceptions.contains("ExcludedDir/y.swift")) == true
                try expect(exceptions.contains("a.swift")) == false
            }

            $0.it("respects excludes when includes are also specified") {
                let directories = """
                Sources:
                  - a.swift
                  - b.swift
                  - c.swift
                """
                try createDirectories(directories)

                // includes a.swift and b.swift, but b.swift is also excluded → only a.swift is effectively included
                let source = TargetSource(path: "Sources", excludes: ["b.swift"], includes: ["a.swift", "b.swift"], type: .syncedFolder)
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let syncedFolders = try pbxProj.getMainGroup().children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                let syncedFolder = try unwrap(syncedFolders.first)

                let exceptionSet = try unwrap(syncedFolder.exceptions?.first as? PBXFileSystemSynchronizedBuildFileExceptionSet)
                let exceptions = try unwrap(exceptionSet.membershipExceptions)

                try expect(exceptions.contains("a.swift")) == false
                try expect(exceptions.contains("b.swift")) == true
                try expect(exceptions.contains("c.swift")) == true
            }

            $0.it("deduplicates synced folders and both targets reference the same group object") {
                let directories = """
                Sources:
                  - a.swift
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target1 = Target(name: "App", type: .application, platform: .iOS, sources: [source])
                let target2 = Target(name: "Tests", type: .unitTestBundle, platform: .iOS, sources: [source])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target1, target2])

                let pbxProj = try project.generatePbxProj()
                let nativeTargets = pbxProj.nativeTargets
                let appTarget = try unwrap(nativeTargets.first { $0.name == "App" })
                let testsTarget = try unwrap(nativeTargets.first { $0.name == "Tests" })

                let appGroup = try unwrap(appTarget.fileSystemSynchronizedGroups?.first)
                let testsGroup = try unwrap(testsTarget.fileSystemSynchronizedGroups?.first)
                try expect(appGroup === testsGroup) == true
            }

            $0.it("keeps the first custom parent for a synced folder shared by two targets") {
                // Reproduces #1663: the same synced folder is referenced under different groups.
                let directories = """
                Sources:
                  - Shared:
                    - a.swift
                AppOnly:
                  - b.swift
                """
                try createDirectories(directories)

                let app = Target(name: "App", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/Shared", group: "GroupA", type: .syncedFolder),
                    TargetSource(path: "AppOnly"),
                ])
                let ext = Target(name: "Extension", type: .appExtension, platform: .iOS, sources: [
                    TargetSource(path: "Sources/Shared", group: "GroupB", type: .syncedFolder),
                ])
                let project = Project(basePath: directoryPath, name: "Repro", targets: [app, ext], options: .init(createIntermediateGroups: false))
                let pbxProj = try project.generatePbxProj()

                let mainGroup = try pbxProj.getMainGroup()
                let groupA = try unwrap(mainGroup.children.first { $0.nameOrPath == "GroupA" } as? PBXGroup)
                let groupB = try unwrap(mainGroup.children.first { $0.nameOrPath == "GroupB" } as? PBXGroup)
                let shared = try unwrap(groupA.children.first as? PBXFileSystemSynchronizedRootGroup)

                try expect(groupA.children.filter { $0 === shared }.count) == 1
                try expect(groupB.children.contains { $0 === shared }) == false
                try expectSingleParents(pbxProj)

                let appTarget = try unwrap(pbxProj.nativeTargets.first { $0.name == "App" })
                let extTarget = try unwrap(pbxProj.nativeTargets.first { $0.name == "Extension" })
                try expect(appTarget.fileSystemSynchronizedGroups?.first === shared) == true
                try expect(extTarget.fileSystemSynchronizedGroups?.first === shared) == true
            }

            $0.it("keeps the first custom parent for a file shared by two targets") {
                let directories = """
                Sources:
                  - a.swift
                """
                try createDirectories(directories)

                let first = Target(name: "First", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/a.swift", group: "GroupA"),
                ])
                let second = Target(name: "Second", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/a.swift", group: "GroupB"),
                ])
                let project = Project(basePath: directoryPath, name: "Repro", targets: [first, second])
                let pbxProj = try project.generatePbxProj()

                let mainGroup = try pbxProj.getMainGroup()
                let groupA = try unwrap(mainGroup.children.first { $0.nameOrPath == "GroupA" } as? PBXGroup)
                let groupB = try unwrap(mainGroup.children.first { $0.nameOrPath == "GroupB" } as? PBXGroup)
                let file = try unwrap(groupA.children.first)

                try expect(groupB.children.contains { $0 === file }) == false
                try expectSingleParents(pbxProj)
            }

            $0.it("keeps a group source under its custom parent when creating intermediate groups") {
                let directories = """
                Sources:
                  - Shared:
                    - a.swift
                    - Nested:
                      - b.swift
                """
                try createDirectories(directories)

                let target = Target(name: "App", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/Shared", group: "GroupA"),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: .init(createIntermediateGroups: true))
                let pbxProj = try project.generatePbxProj()

                let mainGroup = try pbxProj.getMainGroup()
                try expect(mainGroup.children.contains { $0.nameOrPath == "Sources" }) == false
                let groupA = try unwrap(mainGroup.children.first { $0.nameOrPath == "GroupA" } as? PBXGroup)
                let shared = try unwrap(groupA.children.first as? PBXGroup)
                try expect(shared.path) == "Sources/Shared"
                try expect(shared.children.contains { $0.nameOrPath == "Nested" }) == true
                try expectSingleParents(pbxProj)
            }

            $0.it("keeps root config files in the main group with intermediate groups enabled") {
                _ = try createFile(at: "Debug.xcconfig", content: "")
                let target = Target(name: "App", type: .application, platform: .iOS, configFiles: ["Debug": "Debug.xcconfig"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: .init(createIntermediateGroups: true))

                for (output, path) in [(directoryPath, "Debug.xcconfig"), (directoryPath + "Build", "../Debug.xcconfig")] {
                    let pbxProj = try PBXProjGenerator(project: project, projectDirectory: output).generate()
                    let mainGroup = try pbxProj.getMainGroup()
                    let config = try unwrap(pbxProj.nativeTargets.first?.buildConfigurationList?.buildConfigurations.first { $0.name == "Debug" })
                    let reference = try unwrap(config.baseConfiguration)
                    try expect(mainGroup.children.contains { $0 === reference }) == true
                    try expect(reference.path) == path
                    try expectSingleParents(pbxProj)
                }
            }

            $0.it("does not create duplicate group for configFiles inside synced folder") {
                let directories = """
                Sources:
                  - a.swift
                  - Config:
                    - config.xcconfig
                """
                try createDirectories(directories)

                let source = TargetSource(path: "Sources", type: .syncedFolder)
                let target = Target(name: "Target1", type: .application, platform: .iOS, sources: [source])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    configFiles: ["Debug": "Sources/Config/config.xcconfig"]
                )

                let pbxProj = try project.generatePbxProj()
                let mainGroup = try pbxProj.getMainGroup()

                let sourcesChildren = mainGroup.children.filter { $0.path == "Sources" || $0.name == "Sources" }
                try expect(sourcesChildren.count) == 1

                let syncedFolders = mainGroup.children.compactMap { $0 as? PBXFileSystemSynchronizedRootGroup }
                try expect(syncedFolders.count) == 1
            }

            $0.it("anchors configFiles inside synced folders to the innermost synced folder") {
                let directories = """
                Configs:
                  - project.xcconfig
                  - Inner:
                    - target.xcconfig
                    - aggregate.xcconfig
                """
                try createDirectories(directories)

                // the synced folders belong to other targets than the ones using the configs
                let outerTarget = Target(name: "Outer", type: .framework, platform: .iOS, sources: [TargetSource(path: "Configs", type: .syncedFolder)])
                let innerTarget = Target(name: "Inner", type: .framework, platform: .iOS, sources: [TargetSource(path: "Configs/Inner", type: .syncedFolder)])
                let appTarget = Target(name: "App", type: .application, platform: .iOS, configFiles: ["Debug": "Configs/Inner/target.xcconfig"])
                let aggregateTarget = AggregateTarget(name: "Aggregate", targets: ["App"], configFiles: ["Debug": "Configs/Inner/aggregate.xcconfig"])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [appTarget, outerTarget, innerTarget],
                    aggregateTargets: [aggregateTarget],
                    configFiles: ["Debug": "Configs/project.xcconfig"]
                )

                let pbxProj = try project.generatePbxProj()
                let outerFolder = try unwrap(pbxProj.fileSystemSynchronizedRootGroups.first { $0.path == "Configs" })
                let innerFolder = try unwrap(pbxProj.fileSystemSynchronizedRootGroups.first { $0.path == "Configs/Inner" })
                let projectConfig = try unwrap(pbxProj.rootObject?.buildConfigurationList.buildConfigurations.first { $0.name == "Debug" })
                let targetConfig = try unwrap(pbxProj.nativeTargets.first { $0.name == "App" }?.buildConfigurationList?.buildConfigurations.first { $0.name == "Debug" })
                let aggregateConfig = try unwrap(pbxProj.aggregateTargets.first?.buildConfigurationList?.buildConfigurations.first { $0.name == "Debug" })

                try expect(projectConfig.baseConfigurationAnchor === outerFolder) == true
                try expect(projectConfig.baseConfigurationReferenceRelativePath) == "project.xcconfig"
                try expect(targetConfig.baseConfigurationAnchor === innerFolder) == true
                try expect(targetConfig.baseConfigurationReferenceRelativePath) == "target.xcconfig"
                try expect(aggregateConfig.baseConfigurationAnchor === innerFolder) == true
                try expect(aggregateConfig.baseConfigurationReferenceRelativePath) == "aggregate.xcconfig"
                try expect(pbxProj.fileReferences.contains { $0.path?.hasSuffix(".xcconfig") == true }) == false

                // file references outside of any group got a random UUID, which changed the project on every generation
                func writtenPbxProj() throws -> String {
                    let projectPath = directoryPath + "Test.xcodeproj"
                    try project.generateXcodeProject().write(path: projectPath, override: true)
                    return try (projectPath + "project.pbxproj").read()
                }
                let writtenProject = try writtenPbxProj()
                try expect(writtenProject.contains("TEMP_")) == false
                try expect(try writtenPbxProj()) == writtenProject
            }

            $0.it("supports frameworks in sources") {
                let directories = """
                Sources:
                  - Foo.framework
                  - Bar.swift
                """

                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])
                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "Bar.swift"], buildPhase: .sources)
                let buildPhase = pbxProj.copyFilesBuildPhases.first
                try expect(buildPhase?.dstSubfolderSpec) == .frameworks
                let fileReference = pbxProj.getFileReference(
                    paths: ["Sources", "Foo.framework"],
                    names: ["Sources", "Foo.framework"]
                )
                let buildFile = try unwrap(pbxProj.buildFiles
                    .first(where: { $0.file == fileReference }))
                try expect(buildPhase?.files?.count) == 1
                try expect(buildPhase?.files?.contains(buildFile)) == true
            }

            $0.it("generates core data models") {
                let directories = """
                Sources:
                    model.xcdatamodeld:
                        - .xccurrentversion
                        - model.xcdatamodel
                        - model1.xcdatamodel
                        - model2.xcdatamodel
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let fileReference = try unwrap(pbxProj.fileReferences.first(where: { $0.nameOrPath == "model2.xcdatamodel" }))
                let versionGroup = try unwrap(pbxProj.versionGroups.first)
                try expect(versionGroup.currentVersion) == fileReference
                try expect(versionGroup.children.count) == 3
                try expect(versionGroup.path) == "model.xcdatamodeld"
                try expect(fileReference.path) == "model2.xcdatamodel"
            }

            $0.it("generates core data mapping models") {
                let directories = """
                Sources:
                    model.xcmappingmodel:
                        - xcmapping.xml
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "model.xcmappingmodel"], buildPhase: .sources)
            }

            $0.it("generates variant groups") {
                let directories = """
                Sources:
                    Base.lproj:
                        - LocalizedStoryboard.storyboard
                    en.lproj:
                        - LocalizedStoryboard.strings
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()

                func getFileReferences(_ path: String) -> [PBXFileReference] {
                    pbxProj.fileReferences.filter { $0.path == path }
                }

                func getVariableGroups(_ name: String?) -> [PBXVariantGroup] {
                    pbxProj.variantGroups.filter { $0.name == name }
                }

                let resourceName = "LocalizedStoryboard.storyboard"
                let baseResource = "Base.lproj/LocalizedStoryboard.storyboard"
                let localizedResource = "en.lproj/LocalizedStoryboard.strings"

                let variableGroup = try unwrap(getVariableGroups(resourceName).first)

                do {
                    let refs = getFileReferences(baseResource)
                    try expect(refs.count) == 1
                    try expect(variableGroup.children.filter { $0 == refs.first }.count) == 1
                }

                do {
                    let refs = getFileReferences(localizedResource)
                    try expect(refs.count) == 1
                    try expect(variableGroup.children.filter { $0 == refs.first }.count) == 1
                }
            }

            $0.describe("localized files missing from the base localization") {
                func localizations(_ target: String, in pbxProj: PBXProj) throws -> [String: [String]] {
                    let pbxTarget = try unwrap(pbxProj.nativeTargets.first { $0.name == target })
                    let resources = try unwrap(pbxTarget.buildPhases.first { $0.buildPhase == .resources })
                    var paths: [String: [String]] = [:]
                    for buildFile in resources.files ?? [] {
                        let file = try unwrap(buildFile.file)
                        let files = (file as? PBXVariantGroup)?.children ?? [file]
                        paths[file is PBXVariantGroup ? file.nameOrPath : "loose", default: []] += files.compactMap { $0.path }.sorted()
                    }
                    return paths.mapValues { $0.sorted() }
                }

                func expectSingleParents(_ pbxProj: PBXProj) throws {
                    let children = (pbxProj.groups + pbxProj.variantGroups).flatMap { $0.children }
                    try expect(Set(children.map(ObjectIdentifier.init)).count) == children.count
                    for variantGroup in pbxProj.variantGroups {
                        try expect(children.contains { $0 === variantGroup }) == true
                    }
                }

                $0.it("groups them by file name") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        en.lproj:
                            - InfoPlist.strings
                            - Localizable.strings
                            - Localizable.stringsdict
                            - Main.strings
                        fr.lproj:
                            - InfoPlist.strings
                            - Localizable.strings
                            - Localizable.stringsdict
                            - Main.strings
                            - OnlyFrench.strings
                    """)
                    let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: [target]).generatePbxProj()

                    try expect(localizations("Test", in: pbxProj)) == [
                        "InfoPlist.strings": ["en.lproj/InfoPlist.strings", "fr.lproj/InfoPlist.strings"],
                        "Localizable.strings": ["en.lproj/Localizable.strings", "fr.lproj/Localizable.strings"],
                        "Localizable.stringsdict": ["en.lproj/Localizable.stringsdict", "fr.lproj/Localizable.stringsdict"],
                        "Main.storyboard": ["Base.lproj/Main.storyboard", "en.lproj/Main.strings", "fr.lproj/Main.strings"],
                        "OnlyFrench.strings": ["fr.lproj/OnlyFrench.strings"],
                    ]
                    let strings = try unwrap(pbxProj.variantGroups.first { $0.name == "Localizable.strings" })
                    try expect(strings.children.map { $0.name }) == ["en", "fr"]
                    try expectSingleParents(pbxProj)
                }

                $0.it("groups them when there is no base localization") {
                    try createDirectories("""
                    Sources:
                        de.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: [target]).generatePbxProj()

                    try expect(localizations("Test", in: pbxProj)) == [
                        "Localizable.strings": ["de.lproj/Localizable.strings", "fr.lproj/Localizable.strings"],
                    ]
                    try expectSingleParents(pbxProj)
                }

                $0.it("shares the group between targets with the same localizations") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        en.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    let targets = ["A", "B"].map { Target(name: $0, type: .application, platform: .iOS, sources: ["Sources"]) }
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: targets).generatePbxProj()

                    try expect(pbxProj.variantGroups.filter { $0.name == "Localizable.strings" }.count) == 1
                    try expect(localizations("A", in: pbxProj)) == localizations("B", in: pbxProj)
                    try expectSingleParents(pbxProj)
                }

                $0.it("keeps the localizations of each target") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        en.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    let all = TargetSource(path: "Sources")
                    let noFrench = TargetSource(path: "Sources", excludes: ["fr.lproj"])
                    let en = "en.lproj/Localizable.strings"
                    let fr = "fr.lproj/Localizable.strings"

                    for (first, second) in [(all, noFrench), (noFrench, all)] {
                        let targets = [("A", first), ("B", second)].map {
                            Target(name: $0.0, type: .application, platform: .iOS, sources: [$0.1])
                        }
                        let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: targets).generatePbxProj()

                        for (name, source) in [("A", first), ("B", second)] {
                            let files = try localizations(name, in: pbxProj).values.flatMap { $0 }.filter { $0.hasSuffix(".strings") }
                            try expect(files.sorted()) == (source.excludes.isEmpty ? [en, fr] : [en])
                        }
                        let frReference = try unwrap(pbxProj.fileReferences.first { $0.path == fr })
                        try expect(frReference.name) == (first.excludes.isEmpty ? "fr" : "Localizable.strings")
                        try expectSingleParents(pbxProj)
                    }
                }

                $0.it("adds files once when sources overlap") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        en.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    let all = TargetSource(path: "Sources")
                    let enFile = TargetSource(path: "Sources/en.lproj/Localizable.strings")
                    let onlyFr = TargetSource(path: "Sources", includes: ["fr.lproj/*"])
                    let onlyEn = TargetSource(path: "Sources", includes: ["en.lproj/*"])
                    let onlyStrings = TargetSource(path: "Sources", includes: ["**/*.strings"])

                    for sources in [[all, enFile], [enFile, all], [all, onlyFr], [onlyFr, all], [all, onlyEn], [all, onlyStrings], [onlyStrings, all]] {
                        let target = Target(name: "Test", type: .application, platform: .iOS, sources: sources)
                        let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: [target]).generatePbxProj()
                        let files = try localizations("Test", in: pbxProj).values.flatMap { $0 }.filter { $0.hasSuffix(".strings") }
                        try expect(files.map { Path($0).lastComponent }) == ["Localizable.strings", "Localizable.strings"]
                        try expectSingleParents(pbxProj)
                    }
                }

                $0.it("reuses the group when another target has no base localization") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        en.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    for excludes in [[[], ["**/*.storyboard"]], [["**/*.storyboard"], []]] {
                        let targets = zip(["A", "B"], excludes).map {
                            Target(name: $0, type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", excludes: $1)])
                        }
                        let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: targets).generatePbxProj()
                        for target in targets {
                            try expect(localizations(target.name, in: pbxProj)["Localizable.strings"]) == ["en.lproj/Localizable.strings", "fr.lproj/Localizable.strings"]
                        }
                        try expect(pbxProj.variantGroups.filter { $0.name == "Localizable.strings" }.count) == 1
                        try expectSingleParents(pbxProj)
                    }
                }

                $0.it("keeps a separately listed file that is in the base localization") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Localizable.strings
                        en.lproj:
                            - Localizable.strings
                    """)
                    let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                        TargetSource(path: "Sources"),
                        TargetSource(path: "Sources/en.lproj/Localizable.strings", resourceTags: ["tag"]),
                    ])
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: [target]).generatePbxProj()
                    try expect(localizations("Test", in: pbxProj)) == [
                        "Localizable.strings": ["Base.lproj/Localizable.strings", "en.lproj/Localizable.strings"],
                    ]
                    try expectSingleParents(pbxProj)
                }

                $0.it("groups localized folders that are also listed separately") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        en.lproj:
                            - Help:
                                - index.html
                        fr.lproj:
                            - Help:
                                - index.html
                    """)
                    let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                        TargetSource(path: "Sources/en.lproj/Help", type: .folder),
                        TargetSource(path: "Sources"),
                    ])
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: [target]).generatePbxProj()
                    try expectSingleParents(pbxProj)
                }

                $0.it("doesn't group an Info.plist") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Main.storyboard
                        de.lproj:
                            - Info.plist
                        en.lproj:
                            - Info.plist
                    """)
                    let target = Target(
                        name: "Test",
                        type: .application,
                        platform: .iOS,
                        settings: ["INFOPLIST_FILE": "Sources/en.lproj/Info.plist"],
                        sources: [TargetSource(path: "Sources", buildPhase: nil)]
                    )
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: [target]).generatePbxProj()
                    try expect(pbxProj.variantGroups.map { $0.name }) == ["Main.storyboard"]
                    try expectSingleParents(pbxProj)
                }

                $0.it("keeps base localization groups when another target excludes the base localization") {
                    try createDirectories("""
                    Sources:
                        Base.lproj:
                            - Localizable.strings
                        en.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    let targets = [("A", []), ("B", ["Base.lproj"])].map {
                        Target(name: $0.0, type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", excludes: $0.1)])
                    }
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: targets).generatePbxProj()
                    let base = "Base.lproj/Localizable.strings"
                    let en = "en.lproj/Localizable.strings"
                    let fr = "fr.lproj/Localizable.strings"
                    try expect(localizations("A", in: pbxProj)) == ["Localizable.strings": [base, en, fr]]
                    try expect(localizations("B", in: pbxProj)) == ["loose": [en, fr]]
                    try expectSingleParents(pbxProj)
                }

                $0.it("keeps groups with the same name and different localizations") {
                    try createDirectories("""
                    Sources:
                        de.lproj:
                            - Localizable.strings
                        fr.lproj:
                            - Localizable.strings
                    """)
                    let targets = [("A", "fr.lproj"), ("B", "de.lproj"), ("C", "fr.lproj")].map {
                        Target(name: $0.0, type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", excludes: [$0.1])])
                    }
                    let pbxProj = try Project(basePath: directoryPath, name: "Test", targets: targets).generatePbxProj()

                    try expect(localizations("A", in: pbxProj)) == ["Localizable.strings": ["de.lproj/Localizable.strings"]]
                    try expect(localizations("B", in: pbxProj)) == ["Localizable.strings": ["fr.lproj/Localizable.strings"]]
                    try expect(localizations("C", in: pbxProj)) == localizations("A", in: pbxProj)
                    try expectSingleParents(pbxProj)
                }
            }

            $0.it("handles localized resources") {
                let directories = """
                App:
                    Resources:
                        en-CA.lproj:
                            - empty.json
                            - Localizable.strings
                        en-US.lproj:
                            - empty.json
                            - Localizable.strings
                        en.lproj:
                            - empty.json
                            - Localizable.strings
                        fonts:
                            SFUI:
                                - SFUILight.ttf
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "App/Resources")])

                let options = SpecOptions(createIntermediateGroups: true)
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                let outputXcodeProj = try project.generateXcodeProject()
                try outputXcodeProj.write(path: directoryPath)

                let inputXcodeProj = try XcodeProj(path: directoryPath)
                let pbxProj = inputXcodeProj.pbxproj

                func getFileReferences(_ path: String) -> [PBXFileReference] {
                    pbxProj.fileReferences.filter { $0.path == path }
                }

                func getVariableGroups(_ name: String?) -> [PBXVariantGroup] {
                    pbxProj.variantGroups.filter { $0.name == name }
                }

                let stringsResourceName = "Localizable.strings"
                let jsonResourceName = "empty.json"

                let stringsVariableGroup = try unwrap(getVariableGroups(stringsResourceName).first)

                let jsonVariableGroup = try unwrap(getVariableGroups(jsonResourceName).first)

                let stringsResource = "en.lproj/Localizable.strings"
                let jsonResource = "en-CA.lproj/empty.json"

                do {
                    let refs = getFileReferences(stringsResource)
                    try expect(refs.count) == 1
                    try expect(refs.first!.uuid.hasPrefix("TEMP")) == false
                    try expect(stringsVariableGroup.children.filter { $0 == refs.first }.count) == 1
                }

                do {
                    let refs = getFileReferences(jsonResource)
                    try expect(refs.count) == 1
                    try expect(refs.first!.uuid.hasPrefix("TEMP")) == false
                    try expect(jsonVariableGroup.children.filter { $0 == refs.first }.count) == 1
                }
            }

            $0.it("handles duplicate names") {
                let directories = """
                Sources:
                  - a.swift
                  - a:
                    - a.swift
                    - a:
                      - a.swift

                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["Sources"])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    fileGroups: ["Sources"]
                )

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "a", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "a", "a", "a.swift"], buildPhase: .sources)
            }

            $0.it("renames sources") {
                let directories = """
                Sources:
                    - a.swift
                OtherSource:
                    - b.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources", name: "NewSource"),
                    TargetSource(path: "OtherSource/b.swift", name: "c.swift"),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "a.swift"], names: ["NewSource", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["OtherSource", "b.swift"], names: ["OtherSource", "c.swift"], buildPhase: .sources)
            }

            $0.it("excludes sources") {
                let directories = """
                Sources:
                  - A:
                    - a.swift
                    - B:
                      - b.swift
                      - b.ignored
                      - b.alsoIgnored
                    - a.ignored
                    - a.alsoIgnored
                  - B:
                    - b.swift
                  - D:
                    - d.h
                    - d.m
                  - E:
                    - e.jpg
                    - e.h
                    - e.m
                    - F:
                      - f.swift
                  - G:
                    - H:
                      - h.swift
                  - types:
                    - a.swift
                    - a.m
                    - a.h
                    - a.x
                  - numbers:
                    - file1.a
                    - file2.a
                    - file3.a
                    - file4.a
                  - partial:
                    - file_part
                  - ignore.file
                  - a.ignored
                  - project.xcodeproj:
                    - project.pbxproj
                  - a.playground:
                    - Sources:
                      - a.swift
                    - Resources
                """
                try createDirectories(directories)

                let excludes = [
                    "B",
                    "d.m",
                    "E/F/*.swift",
                    "G/H/",
                    "types/*.[hx]",
                    "numbers/file[2-3].a",
                    "partial/*_part",
                    "ignore.file",
                    "*.ignored",
                    "*.xcodeproj",
                    "*.playground",
                    "**/*.ignored",
                    "A/B/**/*.alsoIgnored",
                ]

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", excludes: excludes)])

                func test(generateEmptyDirectories: Bool) throws {
                    let options = SpecOptions(generateEmptyDirectories: generateEmptyDirectories)
                    let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)
                    let pbxProj = try project.generatePbxProj()
                    try pbxProj.expectFile(paths: ["Sources", "A", "a.swift"])
                    try pbxProj.expectFile(paths: ["Sources", "A", "a.alsoIgnored"])
                    try pbxProj.expectFile(paths: ["Sources", "D", "d.h"])
                    try pbxProj.expectFile(paths: ["Sources", "D", "d.m"])
                    try pbxProj.expectFile(paths: ["Sources", "E", "e.jpg"])
                    try pbxProj.expectFile(paths: ["Sources", "E", "e.m"])
                    try pbxProj.expectFile(paths: ["Sources", "E", "e.h"])
                    try pbxProj.expectFile(paths: ["Sources", "types", "a.swift"])
                    try pbxProj.expectFile(paths: ["Sources", "numbers", "file1.a"])
                    try pbxProj.expectFile(paths: ["Sources", "numbers", "file4.a"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "B", "b.swift"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "E", "F", "f.swift"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "G", "H", "h.swift"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "types", "a.h"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "types", "a.x"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "numbers", "file2.a"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "numbers", "file3.a"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "partial", "file_part"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "a.ignored"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "ignore.file"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "project.xcodeproj"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "a.playground"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "A", "a.ignored"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "A", "B", "b.ignored"])
                    try pbxProj.expectFileMissing(paths: ["Sources", "A", "B", "b.alsoIgnored"])
                }

                try test(generateEmptyDirectories: false)
                try test(generateEmptyDirectories: true)
            }

            $0.it("excludes certain ignored files") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                    - .DS_Store
                    - a.swift.orig
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "Sources")])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])
                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "A", "a.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "A", ".DS_Store"])
                try pbxProj.expectFileMissing(paths: ["Sources", "A", "a.swift.orig"])
            }

            $0.it("generates file sources") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                    - Assets.xcassets
                    - B:
                      - b.swift
                      - c.jpg
                    - D2.0:
                      - d.swift
                    - E.bundle:
                      - e.json
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "Sources/A/a.swift",
                    "Sources/A/B/b.swift",
                    "Sources/A/D2.0/d.swift",
                    "Sources/A/Assets.xcassets",
                    "Sources/A/E.bundle/e.json",
                    "Sources/A/B/c.jpg",
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources/A", "a.swift"], names: ["A", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources/A/B", "b.swift"], names: ["B", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources/A/D2.0", "d.swift"], names: ["D2.0", "d.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources/A/B", "c.jpg"], names: ["B", "c.jpg"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["Sources/A", "Assets.xcassets"], names: ["A", "Assets.xcassets"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["Sources/A/E.bundle", "e.json"], names: ["E.bundle", "e.json"], buildPhase: .resources)
            }

            $0.it("generates shared sources") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                    - B:
                      - b.swift
                      - c.jpg
                """
                try createDirectories(directories)

                let target1 = Target(name: "Test1", type: .framework, platform: .iOS, sources: ["Sources"])
                let target2 = Target(name: "Test2", type: .framework, platform: .tvOS, sources: ["Sources"])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target1, target2])

                _ = try project.generatePbxProj()
                // TODO: check there are build files for both targets
            }

            $0.it("generates intermediate groups") {

                let directories = """
                Sources:
                  A:
                    - b.swift
                  F:
                    - G:
                      - h.swift
                  B:
                    - b.swift
                """
                try createDirectories(directories)
                let outOfSourceFile = outOfRootPath + "C/D/e.swift"
                try outOfSourceFile.parent().mkpath()
                try outOfSourceFile.write("")

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "Sources/A/b.swift",
                    "Sources/F/G/h.swift",
                    "../OtherDirectory/C/D/e.swift",
                    TargetSource(path: "Sources/B", createIntermediateGroups: false),
                ])
                let options = SpecOptions(createIntermediateGroups: true)
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "A", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "F", "G", "h.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["..", "OtherDirectory", "C", "D", "e.swift"], names: [".", "OtherDirectory", "C", "D", "e.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources/B", "b.swift"], names: ["B", "b.swift"], buildPhase: .sources)
            }

            $0.it("generates intermediate groups up to the file system root") {
                try createDirectories("""
                Sources:
                  - a.swift
                """)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "Sources",
                    "/usr/bin/env",
                ])
                let options = SpecOptions(createIntermediateGroups: true)
                let basePath = directoryPath.absolute()
                let project = Project(basePath: basePath, name: "Test", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                let rootPath = try Path("/").relativePath(from: basePath).string
                try pbxProj.expectFile(paths: ["Sources", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: [rootPath, "usr", "bin", "env"], names: ["/", "usr", "bin", "env"])
            }

            $0.it("generates intermediate groups with different projectDirectory") {

                let directories = """
                Sources:
                  - a.swift
                  - b.swift
                Modules:
                  - m.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "../Sources",
                    "../Modules",
                ])
                let options = SpecOptions(createIntermediateGroups: true)
                // basePath is a subdirectory (simulating spec in a subdir like ProjectRoot/XcodeGen/)
                // projectDirectory is the parent (simulating --project pointing to ProjectRoot/)
                let subdir = directoryPath + "SubDir"
                try subdir.mkpath()
                let project = Project(basePath: subdir, name: "Test", targets: [target], options: options)

                let generator = PBXProjGenerator(project: project, projectDirectory: directoryPath)
                let pbxProj = try generator.generate()

                // Sources and Modules should have path = "Sources"/"Modules" (not "../Sources")
                // The intermediate group for TestDirectory should have path = "."
                // So Xcode resolves: projectDir/./Sources = correct
                // Before fix: path was "../Sources", resolving to projectDir/./../Sources = wrong
                try pbxProj.expectFile(paths: [".", "Sources", "a.swift"], names: ["TestDirectory", "Sources", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: [".", "Sources", "b.swift"], names: ["TestDirectory", "Sources", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: [".", "Modules", "m.swift"], names: ["TestDirectory", "Modules", "m.swift"], buildPhase: .sources)
            }

            $0.it("generates custom groups") {

                let directories = """
                - Sources:
                  - a.swift
                  - A:
                    - b.swift
                  - F:
                    - G:
                      - h.swift
                      - i.swift
                  - B:
                    - b.swift
                    - C:
                      - c.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/a.swift", group: "CustomGroup1"),
                    TargetSource(path: "Sources/A/b.swift", group: "CustomGroup1"),
                    TargetSource(path: "Sources/F/G/h.swift", group: "CustomGroup1"),
                    TargetSource(path: "Sources/B", group: "CustomGroup2", createIntermediateGroups: false),
                    TargetSource(path: "Sources/F/G/i.swift", group: "Sources/F/G/CustomGroup3"),
                ])

                let options = SpecOptions(createIntermediateGroups: true)
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["CustomGroup1", "Sources/a.swift"], names: ["CustomGroup1", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["CustomGroup1", "Sources/A/b.swift"], names: ["CustomGroup1", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["CustomGroup1", "Sources/F/G/h.swift"], names: ["CustomGroup1", "h.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "F", "G", "CustomGroup3", "i.swift"], names: ["Sources", "F", "G", "CustomGroup3", "i.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["CustomGroup2", "Sources/B", "b.swift"], names: ["CustomGroup2", "B", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["CustomGroup2", "Sources/B", "C", "c.swift"], names: ["CustomGroup2", "B", "C", "c.swift"], buildPhase: .sources)
            }

            $0.it("keeps source names in custom groups") {

                let directories = """
                - Sources:
                  - a.swift
                  - B:
                    - b.swift
                  - C:
                    - c.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/a.swift", name: "renamed.swift", group: "CustomGroup"),
                    TargetSource(path: "Sources/B", name: "RenamedB", group: "CustomGroup", createIntermediateGroups: false),
                    TargetSource(path: "Sources/C", name: "RenamedC", group: "Sources/CustomGroup"),
                ])

                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["CustomGroup", "Sources/a.swift"], names: ["CustomGroup", "renamed.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["CustomGroup", "Sources/B", "b.swift"], names: ["CustomGroup", "RenamedB", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "CustomGroup", "C", "c.swift"], names: ["Sources", "CustomGroup", "RenamedC", "c.swift"], buildPhase: .sources)
            }

            $0.it("generates folder references") {
                let directories = """
                Sources:
                  A:
                    - a.resource
                    - b.resource
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/A", type: .folder),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources/A"], names: ["A"], buildPhase: .resources)
                try pbxProj.expectFileMissing(paths: ["Sources", "A", "a.swift"])
            }

            $0.it("generates folder references with createIntermediateGroups") {
                let directories = """
                Sources:
                  A:
                    - a.resource
                    - b.resource
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Sources/A", type: .folder),
                ])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    options: .init(createIntermediateGroups: true)
                )

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "Sources/A"], names: ["Sources", "A"], buildPhase: .resources)
            }

            $0.it("generates nested folder references with buildPhase resources") {
                let directories = """
                Resources:
                  Packs:
                    - pack.json
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Resources/Packs", type: .folder, buildPhase: .resources),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Resources/Packs"], names: ["Packs"], buildPhase: .resources)
                let fileRef = try unwrap(pbxProj.getFileReference(paths: ["Resources/Packs"], names: ["Packs"]))
                try expect(fileRef.sourceTree) == .sourceRoot
                try expect(fileRef.lastKnownFileType) == "folder"
                try expect(fileRef.path) == "Resources/Packs"
                try expect(fileRef.name) == "Packs"
            }

            $0.it("generates folder references with custom group") {
                let directories = """
                Resources:
                  Packs:
                    - pack.json
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Resources/Packs", group: "Resources", type: .folder, buildPhase: .resources),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Resources", "Resources/Packs"], names: ["Resources", "Packs"], buildPhase: .resources)
                let fileRef = try unwrap(pbxProj.getFileReference(paths: ["Resources", "Resources/Packs"], names: ["Resources", "Packs"]))
                try expect(fileRef.sourceTree) == .sourceRoot
                try expect(fileRef.lastKnownFileType) == "folder"
                try expect(fileRef.path) == "Resources/Packs"
                try expect(fileRef.name) == "Packs"
            }

            $0.it("generates folder references with different projectDirectory") {
                let directories = """
                SubDir:
                  Resources:
                    Packs:
                      - pack.json
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Resources/Packs", type: .folder, buildPhase: .resources),
                ])
                let project = Project(basePath: directoryPath + "SubDir", name: "Test", targets: [target])

                let generator = PBXProjGenerator(project: project, projectDirectory: directoryPath)
                let pbxProj = try generator.generate()
                try pbxProj.expectFile(paths: ["SubDir/Resources/Packs"], names: ["Packs"], buildPhase: .resources)
                let fileRef = try unwrap(pbxProj.getFileReference(paths: ["SubDir/Resources/Packs"], names: ["Packs"]))
                try expect(fileRef.sourceTree) == .sourceRoot
                try expect(fileRef.lastKnownFileType) == "folder"
                try expect(fileRef.path) == "SubDir/Resources/Packs"
                try expect(fileRef.name) == "Packs"
            }

            $0.it("generates folder references when parent is also in fileGroups") {
                let directories = """
                Resources:
                  Packs:
                    - pack.json
                  Other:
                    - info.txt
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Resources/Packs", type: .folder, buildPhase: .resources),
                ])
                let project = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [target],
                    fileGroups: ["Resources"]
                )

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Resources/Packs"], names: ["Packs"], buildPhase: .resources)
                let fileRef = try unwrap(pbxProj.getFileReference(paths: ["Resources/Packs"], names: ["Packs"]))
                try expect(fileRef.sourceTree) == .sourceRoot
                try expect(fileRef.lastKnownFileType) == "folder"
                try expect(fileRef.path) == "Resources/Packs"
                try expect(fileRef.name) == "Packs"
            }

            $0.it("adds files to correct build phase") {
                let directories = """
                  A:
                    - file.swift
                    - file.xcassets
                    - file.h
                    - GoogleService-Info.plist
                    - file.xcconfig
                    - Localizable.xcstrings
                  B:
                    - file.swift
                    - file.xcassets
                    - file.h
                    - Sample.plist
                    - file.xcconfig
                  C:
                    - file.swift
                    - file.m
                    - file.mm
                    - file.cpp
                    - file.c
                    - file.S
                    - file.h
                    - file.hh
                    - file.hpp
                    - file.ipp
                    - file.tpp
                    - file.hxx
                    - file.def
                    - file.xcconfig
                    - file.entitlements
                    - file.gpx
                    - file.apns
                    - file.123
                    - file.xcassets
                    - file.metal
                    - file.mlmodel
                    - file.mlpackage
                    - file.mlmodelc
                    - Info.plist
                    - Intent.intentdefinition
                    - Configuration.storekit
                    - Settings.bundle:
                      - en.lproj:
                        - Root.strings
                      - Root.plist
                    - WithPeriod2.0:
                      - file.swift
                    - Documentation.docc
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .framework, platform: .iOS, sources: [
                    TargetSource(path: "A", buildPhase: .resources),
                    TargetSource(path: "B", buildPhase: BuildPhaseSpec.none),
                    TargetSource(path: "C", buildPhase: nil),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["A", "file.swift"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["A", "file.xcassets"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["A", "file.h"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["A", "GoogleService-Info.plist"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["A", "file.xcconfig"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["A", "Localizable.xcstrings"], buildPhase: .resources)

                try pbxProj.expectFile(paths: ["B", "file.swift"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["B", "file.xcassets"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["B", "file.h"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["B", "Sample.plist"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["B", "file.xcconfig"], buildPhase: BuildPhaseSpec.none)

                try pbxProj.expectFile(paths: ["C", "file.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.m"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.mm"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.cpp"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.c"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.S"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.h"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.hh"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.hpp"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.ipp"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.tpp"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.hxx"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.def"], buildPhase: .headers)
                try pbxProj.expectFile(paths: ["C", "file.xcconfig"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.entitlements"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.gpx"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.apns"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.xcconfig"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.xcconfig"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.xcconfig"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.xcassets"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["C", "file.123"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["C", "Info.plist"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["C", "file.metal"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.mlmodel"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.mlpackage"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "file.mlmodelc"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["C", "Intent.intentdefinition"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "Configuration.storekit"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["C", "Settings.bundle"], buildPhase: .resources)
                try pbxProj.expectFileMissing(paths: ["C", "Settings.bundle", "en.lproj"])
                try pbxProj.expectFileMissing(paths: ["C", "Settings.bundle", "en.lproj", "Root.strings"])
                try pbxProj.expectFileMissing(paths: ["C", "Settings.bundle", "Root.plist"])
                try pbxProj.expectFileMissing(paths: ["C", "WithPeriod2.0"])
                try pbxProj.expectFile(paths: ["C", "WithPeriod2.0", "file.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["C", "Documentation.docc"], buildPhase: .sources)
            }

            $0.it("only omits the defined Info.plist from resource build phases but not other plists") {
                try createDirectories("""
                  A:
                    - A-Info.plist
                  B:
                    - Info.plist
                    - GoogleServices-Info.plist
                  C:
                    - Info.plist
                    - Info-Production.plist
                  D:
                    - Info-Staging.plist
                    - Info-Production.plist
                """)

                // Explicit plist.path value is respected
                let targetA = Target(
                    name: "A",
                    type: .application,
                    platform: .iOS,
                    sources: ["A"],
                    info: Plist(path: "A/A-Info.plist")
                )

                // Automatically picks first 'Info.plist' at the top-level
                let targetB = Target(
                    name: "B",
                    type: .application,
                    platform: .iOS,
                    sources: ["B"]
                )

                // Also respects INFOPLIST_FILE, ignores other files named Info.plist
                let targetC = Target(
                    name: "C",
                    type: .application,
                    platform: .iOS,
                    settings: Settings(buildSettings: [
                        "INFOPLIST_FILE": "C/Info-Production.plist"
                    ]),
                    sources: ["C"]
                )

                // Does not support INFOPLIST_FILE value that requires expanding
                let targetD = Target(
                    name: "D",
                    type: .application,
                    platform: .iOS,
                    settings: Settings(buildSettings: [
                        "ENVIRONMENT": "Production",
                        "INFOPLIST_FILE": "D/Info-${ENVIRONMENT}.plist"
                    ]),
                    sources: ["D"]
                )

                let project = Project(basePath: directoryPath.absolute(), name: "Test", targets: [targetA, targetB, targetC, targetD])
                let pbxProj = try project.generatePbxProj()

                try pbxProj.expectFile(paths: ["A", "A-Info.plist"], buildPhase: BuildPhaseSpec.none)

                try pbxProj.expectFile(paths: ["B", "Info.plist"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["B", "GoogleServices-Info.plist"], buildPhase: .resources)

                try pbxProj.expectFile(paths: ["C", "Info.plist"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["C", "Info-Production.plist"], buildPhase: BuildPhaseSpec.none)

                try pbxProj.expectFile(paths: ["D", "Info-Staging.plist"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["D", "Info-Production.plist"], buildPhase: .resources)
            }

            $0.it("sets file type properties") {
                let directories = """
                  A:
                    - file.resource1
                    - file.source1
                    - file.abc:
                        - file.a
                    - file.exclude1
                    - file.unphased1
                    - ignored.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .framework, platform: .iOS, sources: [
                    TargetSource(path: "A"),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: .init(fileTypes: [
                    "abc": FileType(buildPhase: .sources),
                    "source1": FileType(buildPhase: .sources, attributes: ["a1", "a2"], resourceTags: ["r1", "r2"], compilerFlags: ["-c1", "-c2"]),
                    "resource1": FileType(buildPhase: .resources, attributes: ["a1", "a2"], resourceTags: ["r1", "r2"], compilerFlags: ["-c1", "-c2"]),
                    "unphased1": FileType(buildPhase: BuildPhaseSpec.none),
                    "swift": FileType(buildPhase: .resources),
                ]))

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["A", "file.abc"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["A", "file.source1"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["A", "file.resource1"], buildPhase: .resources)
                try pbxProj.expectFile(paths: ["A", "file.unphased1"], buildPhase: BuildPhaseSpec.none)
                try pbxProj.expectFile(paths: ["A", "ignored.swift"], buildPhase: .resources)

                do {
                    let fileReference = try unwrap(pbxProj.getFileReference(paths: ["A", "file.resource1"], names: ["A", "file.resource1"]))
                    let buildFile = try unwrap(pbxProj.buildFiles.first(where: { $0.file === fileReference }))
                    let settings = buildFile.settings ?? [:]
                    try expect(settings["ATTRIBUTES"]?.arrayValue) == ["a1", "a2"]
                    try expect(settings["ASSET_TAGS"]?.arrayValue) == ["r1", "r2"]
                }
                do {
                    let fileReference = try unwrap(pbxProj.getFileReference(paths: ["A", "file.source1"], names: ["A", "file.source1"]))
                    let buildFile = try unwrap(pbxProj.buildFiles.first(where: { $0.file === fileReference }))
                    let settings = buildFile.settings ?? [:]
                    try expect(settings["ATTRIBUTES"]?.arrayValue) == ["a1", "a2"]
                    try expect(settings["COMPILER_FLAGS"]?.stringValue) == "-c1 -c2"
                }
            }

            $0.it("duplicate TargetSource is included once in sources build phase") {
                let directories = """
                Sources:
                  A:
                    - a.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "Sources/A/a.swift",
                    "Sources/A/a.swift",
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources/A", "a.swift"], names: ["A", "a.swift"], buildPhase: .sources)

                let sourcesBuildPhase = pbxProj.buildPhases.first(where: { $0.buildPhase == BuildPhase.sources })!

                try expect(sourcesBuildPhase.files?.count) == 1
            }

            $0.it("add only carthage dependencies with same platform") {
                let directories = """
                    A:
                    - file.swift
                """
                try createDirectories(directories)

                let watchTarget = Target(name: "Watch", type: .watch2App, platform: .watchOS, sources: ["A"], dependencies: [Dependency(type: .carthage(findFrameworks: false, linkType: .dynamic), reference: "Alamofire_watch")])
                let watchDependency = Dependency(type: .target, reference: "Watch")
                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["A"], dependencies: [Dependency(type: .carthage(findFrameworks: false, linkType: .dynamic), reference: "Alamofire"), watchDependency])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target, watchTarget])

                let pbxProj = try project.generatePbxProj()
                let carthagePhase = pbxProj.nativeTargets.first(where: { $0.name == "Test" })?.buildPhases.first(where: { $0 is PBXShellScriptBuildPhase }) as? PBXShellScriptBuildPhase
                try expect(carthagePhase?.inputPaths) == ["$(SRCROOT)/Carthage/Build/iOS/Alamofire.framework"]
            }

            $0.it("derived directories are sorted last") {
                let directories = """
                    A:
                    - file.swift
                    P:
                    - file.swift
                    S:
                    - file.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: ["A", "P", "S"], dependencies: [Dependency(type: .carthage(findFrameworks: false, linkType: .dynamic), reference: "Alamofire")])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let groups = try pbxProj.getMainGroup().children.map { $0.nameOrPath }
                try expect(groups) == ["A", "P", "S", "Frameworks", "Products"]
            }

            $0.it("sorts files") {
                let directories = """
                    A:
                    - A.swift
                    Source:
                        - file.swift
                    Sources:
                    - file3.swift
                    - file.swift
                    - 10file.a
                    - 1file.a
                    - file2.swift
                    - group2:
                        - file.swift
                    - group:
                        - file.swift
                    Z:
                    - A:
                        - file.swift
                    B:
                    - file.swift
                """
                try createDirectories(directories)

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "Sources",
                    TargetSource(path: "Source", name: "S"),
                    "A",
                    TargetSource(path: "Z/A", name: "B"),
                    "B",
                ], dependencies: [Dependency(type: .carthage(findFrameworks: false, linkType: .dynamic), reference: "Alamofire")])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                let mainGroup = try pbxProj.getMainGroup()
                let mainGroupNames = mainGroup.children.prefix(5).map { $0.name }
                try expect(mainGroupNames) == [
                    nil,
                    nil,
                    "B",
                    "S",
                    nil,
                ]
                let mainGroupPaths = mainGroup.children.prefix(5).map { $0.path }
                try expect(mainGroupPaths) == [
                    "A",
                    "B",
                    "Z/A",
                    "Source",
                    "Sources",
                ]

                let group = mainGroup.children.compactMap { $0 as? PBXGroup }.first { $0.path == "Sources" }!
                let names = group.children.map { $0.name }
                try expect(names) == [
                    nil,
                    nil,
                    nil,
                    nil,
                    nil,
                    nil,
                    nil,
                ]
                let paths = group.children.map { $0.path }
                try expect(paths) == [
                    "1file.a",
                    "10file.a",
                    "file.swift",
                    "file2.swift",
                    "file3.swift",
                    "group",
                    "group2",
                ]
            }

            $0.it("adds missing optional files and folders") {

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "File1.swift", optional: true),
                    TargetSource(path: "File2.swift", type: .file, optional: true),
                    TargetSource(path: "Group", type: .folder, optional: true),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])
                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["File1.swift"])
                try pbxProj.expectFile(paths: ["File2.swift"])
            }

            $0.it("allows missing optional groups") {

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    TargetSource(path: "Group1", optional: true),
                    TargetSource(path: "Group2", type: .group, optional: true),
                    TargetSource(path: "Group3", type: .group, optional: true),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])
                _ = try project.generatePbxProj()
            }

            $0.it("relative path items outside base path are grouped together") {
                let directories = """
                Sources:
                  - Inside:
                    - a.swift
                    - Inside2:
                        - b.swift
                """
                try createDirectories(directories)

                let outOfSourceFile1 = outOfRootPath + "Outside/a.swift"
                try outOfSourceFile1.parent().mkpath()
                try outOfSourceFile1.write("")

                let outOfSourceFile2 = outOfRootPath + "Outside/Outside2/b.swift"
                try outOfSourceFile2.parent().mkpath()
                try outOfSourceFile2.write("")

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [
                    "Sources",
                    "../OtherDirectory",
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try pbxProj.expectFile(paths: ["Sources", "Inside", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["Sources", "Inside", "Inside2", "b.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["../OtherDirectory", "Outside", "a.swift"], names: ["OtherDirectory", "Outside", "a.swift"], buildPhase: .sources)
                try pbxProj.expectFile(paths: ["../OtherDirectory", "Outside", "Outside2", "b.swift"], names: ["OtherDirectory", "Outside", "Outside2", "b.swift"], buildPhase: .sources)
            }

            $0.it("correctly adds target source attributes") {
                let directories = """
                A:
                  - Intent.intentdefinition
                """
                try createDirectories(directories)

                let definition: String = "Intent.intentdefinition"

                let target = Target(name: "Test", type: .framework, platform: .iOS, sources: [
                    TargetSource(path: "A/\(definition)", buildPhase: .sources, attributes: ["no_codegen"]),
                ])
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()

                let fileReference = pbxProj.getFileReference(
                    paths: ["A", definition],
                    names: ["A", definition]
                )
                let buildFile = try unwrap(pbxProj.buildFiles.first(where: { $0.file == fileReference }))

                try pbxProj.expectFile(paths: ["A", definition], buildPhase: .sources)

                if buildFile.settings?["ATTRIBUTES"]?.arrayValue != ["no_codegen"] {
                    throw failure("File does not contain no_codegen attribute")
                }
            }

            $0.it("includes only the specified files when includes is present") {
                let directories = """
                Sources:
                  - file3.swift
                  - file3Tests.swift
                  - file2.swift
                  - file2Tests.swift
                  - group2:
                    - file.swift
                    - fileTests.swift
                  - group:
                    - file.swift
                  - group3:
                    - group4:
                      - group5:
                        - file.swift
                        - file5Tests.swift
                        - file6Tests.m
                        - file6Tests.h
                """
                try createDirectories(directories)

                let includes = [
                    "**/*Tests.*",
                ]

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", includes: includes)])

                let options = SpecOptions(createIntermediateGroups: true, generateEmptyDirectories: true)
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)
                let pbxProj = try project.generatePbxProj()

                try pbxProj.expectFile(paths: ["Sources", "file2Tests.swift"])
                try pbxProj.expectFile(paths: ["Sources", "file3Tests.swift"])
                try pbxProj.expectFile(paths: ["Sources", "group2", "fileTests.swift"])
                try pbxProj.expectFile(paths: ["Sources", "group3", "group4", "group5", "file5Tests.swift"])
                try pbxProj.expectFile(paths: ["Sources", "group3", "group4", "group5", "file6Tests.h"])
                try pbxProj.expectFile(paths: ["Sources", "group3", "group4", "group5", "file6Tests.m"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file2.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file3.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group2", "file.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group", "file.swift"])
            }

            $0.it("does not include files whose names only start with an included name") {
                let directories = """
                Sources:
                  - Foo.m
                  - Foo.mm
                  - Foo.h
                  - Foo.hpp
                  - Bar:
                    - a.swift
                  - BarExtra:
                    - b.swift
                """
                try createDirectories(directories)

                let includes = [
                    "Foo.mm",
                    "Foo.hpp",
                    "BarExtra",
                ]

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", includes: includes)])

                let options = SpecOptions(createIntermediateGroups: true, generateEmptyDirectories: true)
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)
                let pbxProj = try project.generatePbxProj()

                try pbxProj.expectFile(paths: ["Sources", "Foo.mm"])
                try pbxProj.expectFile(paths: ["Sources", "Foo.hpp"])
                try pbxProj.expectFile(paths: ["Sources", "BarExtra", "b.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "Foo.m"])
                try pbxProj.expectFileMissing(paths: ["Sources", "Foo.h"])
                try pbxProj.expectFileMissing(paths: ["Sources", "Bar", "a.swift"])
            }

            $0.it("handles includes with no matches correctly") {
                let directories = """
                Sources:
                  - file3.swift
                  - file3Tests.swift
                  - file2.swift
                  - file2Tests.swift
                  - group2:
                    - file.swift
                    - fileTests.swift
                  - group:
                    - file.swift
                """
                try createDirectories(directories)

                let includes = [
                    "**/*NonExistent.*",
                ]

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", includes: includes)])

                let project = Project(basePath: directoryPath, name: "Test", targets: [target])
                let pbxProj = try project.generatePbxProj()

                try pbxProj.expectFileMissing(paths: ["Sources", "file2.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file3.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file2Tests.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file3Tests.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group2", "file.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group2", "fileTests.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group", "file.swift"])
            }

            $0.it("prioritizes excludes over includes when both are present") {
                let directories = """
                Sources:
                  - file3.swift
                  - file3Tests.swift
                  - file2.swift
                  - file2Tests.swift
                  - group2:
                    - file.swift
                    - fileTests.swift
                  - group:
                    - file.swift
                """
                try createDirectories(directories)

                let includes = [
                    "**/*Tests.*",
                ]

                let excludes = [
                    "group2",
                ]

                let target = Target(name: "Test", type: .application, platform: .iOS, sources: [TargetSource(path: "Sources", excludes: excludes, includes: includes)])

                let project = Project(basePath: directoryPath, name: "Test", targets: [target])
                let pbxProj = try project.generatePbxProj()

                try pbxProj.expectFile(paths: ["Sources", "file2Tests.swift"])
                try pbxProj.expectFile(paths: ["Sources", "file3Tests.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group2", "fileTests.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file2.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "file3.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group2", "file.swift"])
                try pbxProj.expectFileMissing(paths: ["Sources", "group", "file.swift"])
            }

            $0.describe("Localized sources") {
                $0.context("With localized sources") {
                    $0.it("*.intentdefinition should be added to source phase") {
                        let directories = """
                        Sources:
                            Base.lproj:
                                - Intents.intentdefinition
                            en.lproj:
                                - Intents.strings
                            ja.lproj:
                                - Intents.strings
                        """
                        try createDirectories(directories)
                        let directoryPath = Path("TestDirectory")

                        let target = Target(name: "IntentDefinitions",
                                            type: .application,
                                            platform: .iOS,
                                            sources: [TargetSource(path: "Sources")])
                        let project = Project(basePath: directoryPath,
                                              name: "IntendDefinitions",
                                              targets: [target])
                        let pbxProj = try project.generatePbxProj()
                        let sourceBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .sources })
                        try expect(sourceBuildPhase.files?.compactMap { $0.file?.nameOrPath }) == ["Intents.intentdefinition"]
                    }
                }

                $0.context("With localized sources with buildPhase") {
                    $0.it("*.intentdefinition with buildPhase should be added to resource phase") {
                        let directories = """
                        Sources:
                            Base.lproj:
                                - Intents.intentdefinition
                            en.lproj:
                                - Intents.strings
                            ja.lproj:
                                - Intents.strings
                        """
                        try createDirectories(directories)
                        let directoryPath = Path("TestDirectory")

                        let target = Target(name: "IntentDefinitions",
                                            type: .application,
                                            platform: .iOS,
                                            sources: [TargetSource(path: "Sources", buildPhase: .resources)])
                        let project = Project(basePath: directoryPath,
                                              name: "IntendDefinitions",
                                              targets: [target])
                        let pbxProj = try project.generatePbxProj()
                        let sourceBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .sources })
                        let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                        try expect(sourceBuildPhase.files) == []
                        try expect(resourcesBuildPhase.files?.compactMap { $0.file?.nameOrPath }) == ["Intents.intentdefinition"]
                    }
                }

                $0.context("With directly referenced .lproj files") {
                    $0.it("groups a directly referenced Localizable.strings into a variant group with intermediate groups") {
                        let directories = """
                        Resources:
                            Strings:
                                Base.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let target = Target(
                            name: "Test",
                            type: .application,
                            platform: .iOS,
                            sources: ["Resources/Strings/Base.lproj/Localizable.strings"]
                        )
                        let options = SpecOptions(createIntermediateGroups: true, useBaseInternationalization: false)
                        let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)

                        let mainGroup = try pbxProj.getMainGroup()
                        let resourcesGroup = try unwrap(mainGroup.children.first { $0.nameOrPath == "Resources" } as? PBXGroup)
                        let stringsGroup = try unwrap(resourcesGroup.children.first { $0.nameOrPath == "Strings" } as? PBXGroup)
                        try expect(stringsGroup.children.contains { $0.nameOrPath == "Base.lproj" }) == false

                        let variantGroup = try unwrap(stringsGroup.children.first as? PBXVariantGroup)
                        try expect(variantGroup.name) == "Localizable.strings"
                        try expect(variantGroup.path).to.beNil()
                        try expect(variantGroup.sourceTree) == .group
                        try expect(variantGroup.children.count) == 1
                        try expect(variantGroup.children.map(\.name)) == ["Base"]
                        try expect(variantGroup.children.map(\.path)) == ["Base.lproj/Localizable.strings"]
                        try expect(variantGroup.children.map(\.sourceTree)) == [.group]

                        try expect(pbxProj.rootObject?.knownRegions) == ["Base", "en"]
                        let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                        try expect(resourcesBuildPhase.files?.count) == 1
                        try expect(resourcesBuildPhase.files?.first?.file === variantGroup) == true
                    }

                    $0.it("matches directory source output for multiple directly referenced locales") {
                        let directories = """
                        Resources:
                            Strings:
                                Base.lproj:
                                    - Localizable.strings
                                en.lproj:
                                    - Localizable.strings
                                fr.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let options = SpecOptions(createIntermediateGroups: true, useBaseInternationalization: false)
                        let directoryProject = Project(
                            basePath: directoryPath,
                            name: "Test",
                            targets: [Target(name: "Test", type: .application, platform: .iOS, sources: ["Resources/Strings"])],
                            options: options
                        )
                        let directProject = Project(
                            basePath: directoryPath,
                            name: "Test",
                            targets: [Target(
                                name: "Test",
                                type: .application,
                                platform: .iOS,
                                sources: [
                                    "Resources/Strings/Base.lproj/Localizable.strings",
                                    "Resources/Strings/en.lproj/Localizable.strings",
                                    "Resources/Strings/fr.lproj/Localizable.strings",
                                ]
                            )],
                            options: options
                        )

                        let directoryPBX = try directoryProject.generatePbxProj()
                        let directPBX = try directProject.generatePbxProj()
                        try expectSingleParents(directPBX)

                        let dirVariant = try unwrap(directoryPBX.variantGroups.first)
                        let directVariant = try unwrap(directPBX.variantGroups.first)
                        try expect(directPBX.variantGroups.count) == 1
                        try expect(directVariant.name) == dirVariant.name
                        try expect(directVariant.path) == dirVariant.path
                        try expect(directVariant.sourceTree) == dirVariant.sourceTree

                        let dirChildren = dirVariant.children.map { "\($0.name ?? ""):\($0.path ?? ""):\($0.sourceTree?.description ?? "")" }.sorted()
                        let directChildren = directVariant.children.map { "\($0.name ?? ""):\($0.path ?? ""):\($0.sourceTree?.description ?? "")" }.sorted()
                        try expect(directChildren) == dirChildren
                        try expect(directPBX.rootObject?.knownRegions) == directoryPBX.rootObject?.knownRegions
                        try expect(directPBX.rootObject?.knownRegions) == ["Base", "en", "fr"]

                        let resourcesBuildPhase = try unwrap(directPBX.buildPhases.first { $0.buildPhase == .resources })
                        try expect(resourcesBuildPhase.files?.count) == 1
                        try expect(resourcesBuildPhase.files?.first?.file === directVariant) == true
                    }

                    $0.it("groups root-level .lproj files into mainGroup variant groups") {
                        let directories = """
                        SpecDir:
                            Base.lproj:
                                - Localizable.strings
                            fr.lproj:
                                - Localizable.strings
                        """
                        try createDirectories(directories)

                        let specPath = directoryPath + "SpecDir"
                        let target = Target(
                            name: "Test",
                            type: .application,
                            platform: .iOS,
                            sources: [
                                "Base.lproj/Localizable.strings",
                                "fr.lproj/Localizable.strings",
                            ]
                        )
                        let options = SpecOptions(createIntermediateGroups: true, useBaseInternationalization: false)
                        let project = Project(basePath: specPath, name: "Test", targets: [target], options: options)

                        let pbxProj = try PBXProjGenerator(project: project, projectDirectory: directoryPath).generate()
                        try expectSingleParents(pbxProj)

                        let mainGroup = try pbxProj.getMainGroup()
                        let variantGroup = try unwrap(mainGroup.children.first as? PBXVariantGroup)
                        try expect(variantGroup.name) == "Localizable.strings"
                        try expect(variantGroup.path).to.beNil()
                        try expect(variantGroup.children.map(\.name)) == ["Base", "fr"]
                        try expect(variantGroup.children.map(\.path)) == [
                            "SpecDir/Base.lproj/Localizable.strings",
                            "SpecDir/fr.lproj/Localizable.strings",
                        ]
                        try expect(pbxProj.rootObject?.knownRegions) == ["Base", "en", "fr"]

                        let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                        try expect(resourcesBuildPhase.files?.count) == 1
                    }

                    $0.it("groups directly referenced .lproj files when createIntermediateGroups is false") {
                        let directories = """
                        Resources:
                            Strings:
                                Base.lproj:
                                    - Localizable.strings
                                ja.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let target = Target(
                            name: "Test",
                            type: .application,
                            platform: .iOS,
                            sources: [
                                "Resources/Strings/Base.lproj/Localizable.strings",
                                "Resources/Strings/ja.lproj/Localizable.strings",
                            ]
                        )
                        let options = SpecOptions(createIntermediateGroups: false, useBaseInternationalization: false)
                        let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)

                        let mainGroup = try pbxProj.getMainGroup()
                        let stringsGroup = try unwrap(mainGroup.children.first { $0.name == "Strings" } as? PBXGroup)
                        try expect(stringsGroup.path) == "Resources/Strings"
                        let variantGroup = try unwrap(stringsGroup.children.first as? PBXVariantGroup)
                        try expect(variantGroup.name) == "Localizable.strings"
                        try expect(variantGroup.path).to.beNil()
                        try expect(variantGroup.children.map(\.name)) == ["Base", "ja"]
                        try expect(variantGroup.children.map(\.path)) == [
                            "Base.lproj/Localizable.strings",
                            "ja.lproj/Localizable.strings",
                        ]
                        try expect(pbxProj.rootObject?.knownRegions) == ["Base", "en", "ja"]
                    }

                    $0.it("resolves paths and names cleanly with custom groups") {
                        let directories = """
                        Resources:
                            Strings:
                                Base.lproj:
                                    - Localizable.strings
                                en.lproj:
                                    - Localizable.strings
                                fr.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let target = Target(
                            name: "Test",
                            type: .application,
                            platform: .iOS,
                            sources: [
                                TargetSource(path: "Resources/Strings/Base.lproj/Localizable.strings", name: "CustomStrings.strings", group: "CustomStrings"),
                                TargetSource(path: "Resources/Strings/en.lproj/Localizable.strings", group: "CustomStrings"),
                                TargetSource(path: "Resources/Strings/fr.lproj/Localizable.strings", group: "Resources"),
                            ]
                        )
                        let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)

                        let mainGroup = try pbxProj.getMainGroup()
                        let customGroup = try unwrap(mainGroup.children.first { $0.name == "CustomStrings" } as? PBXGroup)
                        try expect(customGroup.path).to.beNil()
                        try expect(pbxProj.variantGroups.count) == 1

                        let variantGroup = try unwrap(customGroup.children.first as? PBXVariantGroup)
                        try expect(variantGroup.name) == "CustomStrings.strings"
                        try expect(variantGroup.path).to.beNil()
                        try expect(variantGroup.children.map(\.name)) == ["Base", "en", "fr"]
                        try expect(variantGroup.children.map(\.path)) == [
                            "Resources/Strings/Base.lproj/Localizable.strings",
                            "Resources/Strings/en.lproj/Localizable.strings",
                            "Resources/Strings/fr.lproj/Localizable.strings",
                        ]

                        let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                        try expect(resourcesBuildPhase.files?.count) == 1
                    }

                    $0.it("resolves path relative to an existing directory custom group") {
                        let directories = """
                        Resources:
                            Strings:
                                Base.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let target = Target(
                            name: "Test",
                            type: .application,
                            platform: .iOS,
                            sources: [
                                TargetSource(path: "Resources/Strings/Base.lproj/Localizable.strings", group: "Resources"),
                            ]
                        )
                        let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)

                        let mainGroup = try pbxProj.getMainGroup()
                        let resourcesGroup = try unwrap(mainGroup.children.first { $0.nameOrPath == "Resources" } as? PBXGroup)
                        try expect(resourcesGroup.path) == "Resources"
                        let variantGroup = try unwrap(resourcesGroup.children.first as? PBXVariantGroup)
                        try expect(variantGroup.name) == "Localizable.strings"
                        try expect(variantGroup.path).to.beNil()
                        try expect(variantGroup.children.map(\.name)) == ["Base"]
                        try expect(variantGroup.children.map(\.path)) == ["Strings/Base.lproj/Localizable.strings"]
                    }

                    $0.it("merges variant groups across targets mixing direct and directory sources") {
                        let directories = """
                        Resources:
                            Strings:
                                Base.lproj:
                                    - Localizable.strings
                                en.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        // Direct sources first, then directory source
                        do {
                            let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Resources/Strings/Base.lproj/Localizable.strings"])
                            let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["Resources/Strings/en.lproj/Localizable.strings"])
                            let targetC = Target(name: "C", type: .application, platform: .iOS, sources: ["Resources/Strings"])
                            let project = Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB, targetC])

                            let pbxProj = try project.generatePbxProj()
                            try expectSingleParents(pbxProj)
                            try expect(pbxProj.variantGroups.count) == 1
                            let variantGroup = try unwrap(pbxProj.variantGroups.first)
                            try expect(variantGroup.children.count) == 2
                            try expect(Set(variantGroup.children.compactMap(\.name))) == ["Base", "en"]
                            for targetName in ["A", "B", "C"] {
                                let target = try unwrap(pbxProj.targets(named: targetName).first)
                                let phase = try unwrap(target.buildPhases.first { $0.buildPhase == .resources })
                                try expect(phase.files?.count) == 1
                                try expect(phase.files?.first?.file === variantGroup) == true
                            }
                        }

                        // Directory source first, then direct source
                        do {
                            let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Resources/Strings"])
                            let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["Resources/Strings/en.lproj/Localizable.strings"])
                            let project = Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB])

                            let pbxProj = try project.generatePbxProj()
                            try expectSingleParents(pbxProj)
                            try expect(pbxProj.variantGroups.count) == 1
                            let variantGroup = try unwrap(pbxProj.variantGroups.first)
                            try expect(variantGroup.children.count) == 2
                            for targetName in ["A", "B"] {
                                let target = try unwrap(pbxProj.targets(named: targetName).first)
                                let phase = try unwrap(target.buildPhases.first { $0.buildPhase == .resources })
                                try expect(phase.files?.count) == 1
                                try expect(phase.files?.first?.file === variantGroup) == true
                            }
                        }

                        // Custom group direct source first, then directory source
                        do {
                            let targetA = Target(
                                name: "A",
                                type: .application,
                                platform: .iOS,
                                sources: [TargetSource(path: "Resources/Strings/Base.lproj/Localizable.strings", name: "CustomStrings.strings", group: "CustomStrings")]
                            )
                            let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["Resources/Strings"])
                            let project = Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB])

                            let pbxProj = try project.generatePbxProj()
                            try expectSingleParents(pbxProj)
                            try expect(pbxProj.variantGroups.count) == 1
                            let variantGroup = try unwrap(pbxProj.variantGroups.first)
                            try expect(variantGroup.name) == "CustomStrings.strings"
                            try expect(Set(variantGroup.children.map { "\($0.name ?? ""):\($0.path ?? "")" })) == [
                                "Base:Resources/Strings/Base.lproj/Localizable.strings",
                                "en:Resources/Strings/en.lproj/Localizable.strings",
                            ]
                        }
                    }

                    $0.it("preserves single parent when a directory source already added a plain localized file") {
                        let directories = """
                        Resources:
                            Strings:
                                en.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let options = SpecOptions(developmentLanguage: "de", useBaseInternationalization: false)
                        let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Resources/Strings"])
                        let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["Resources/Strings/en.lproj/Localizable.strings"])
                        let project = Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB], options: options)

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)
                        try expect(pbxProj.variantGroups.count) == 1
                        let variantGroup = try unwrap(pbxProj.variantGroups.first)
                        try expect(variantGroup.children.compactMap(\.name)) == ["en"]
                    }

                    $0.it("does not drop a directly referenced localized file when a directory target lacks Base.lproj") {
                        let directories = """
                        Resources:
                            Strings:
                                en.lproj:
                                    - Localizable.strings
                                fr.lproj:
                                    - Localizable.strings
                        """
                        try createDirectories(directories)

                        let options = SpecOptions(developmentLanguage: "de", useBaseInternationalization: false)
                        let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Resources/Strings/en.lproj/Localizable.strings"])
                        let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["Resources/Strings"])
                        let project = Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB], options: options)

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)
                        try expect(pbxProj.variantGroups.count) == 1
                        let variantGroup = try unwrap(pbxProj.variantGroups.first)
                        try expect(Set(variantGroup.children.compactMap(\.name))) == ["en", "fr"]
                        for targetName in ["A", "B"] {
                            let target = try unwrap(pbxProj.targets(named: targetName).first)
                            let phase = try unwrap(target.buildPhases.first { $0.buildPhase == .resources })
                            try expect(phase.files?.count) == 1
                            try expect(phase.files?.first?.file === variantGroup) == true
                        }
                    }

                    $0.it("handles non-.strings localized resources and buildPhase overrides without merging different extensions") {
                        let directories = """
                        Resources:
                            Base.lproj:
                                - Localizable.strings
                                - Localizable.stringsdict
                                - Main.storyboard
                                - Intents.intentdefinition
                            en.lproj:
                                - Localizable.stringsdict
                        """
                        try createDirectories(directories)

                        let target = Target(
                            name: "Test",
                            type: .application,
                            platform: .iOS,
                            sources: [
                                "Resources/Base.lproj/Localizable.strings",
                                "Resources/Base.lproj/Localizable.stringsdict",
                                "Resources/en.lproj/Localizable.stringsdict",
                                "Resources/Base.lproj/Main.storyboard",
                                TargetSource(path: "Resources/Base.lproj/Intents.intentdefinition", buildPhase: .resources),
                            ]
                        )
                        let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                        let pbxProj = try project.generatePbxProj()
                        try expectSingleParents(pbxProj)
                        try expect(Set(pbxProj.variantGroups.compactMap(\.name))) == [
                            "Localizable.strings",
                            "Localizable.stringsdict",
                            "Main.storyboard",
                            "Intents.intentdefinition",
                        ]
                        let stringsDictGroup = try unwrap(pbxProj.variantGroups.first { $0.name == "Localizable.stringsdict" })
                        try expect(stringsDictGroup.children.map(\.name)) == ["Base", "en"]

                        let sourceBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .sources })
                        let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                        try expect(sourceBuildPhase.files) == []
                        try expect(Set(resourcesBuildPhase.files?.compactMap { $0.file?.nameOrPath } ?? [])) == [
                            "Localizable.strings",
                            "Localizable.stringsdict",
                            "Main.storyboard",
                            "Intents.intentdefinition",
                        ]
                    }
                }

                $0.it("generates resource tags") {
                    let directories = """
                    A:
                        - resourceFile.mp4
                        - resourceFile2.mp4
                        - sourceFile.swift
                    """
                    try createDirectories(directories)

                    let target = Target(
                        name: "Test",
                        type: .application,
                        platform: .iOS,
                        sources: [
                            TargetSource(path: "A/resourceFile.mp4", buildPhase: .resources, resourceTags: ["tag1", "tag2"]),
                            TargetSource(path: "A/resourceFile2.mp4", buildPhase: .resources, resourceTags: ["tag2", "tag3"]),
                            TargetSource(path: "A/sourceFile.swift", buildPhase: .sources, resourceTags: ["tag1", "tag2"]),
                        ]
                    )

                    let project = Project(basePath: directoryPath,
                                          name: "Test",
                                          targets: [target])

                    let pbxProj = try project.generatePbxProj()

                    let resourceFileReference = try unwrap(pbxProj.getFileReference(
                        paths: ["A", "resourceFile.mp4"],
                        names: ["A", "resourceFile.mp4"]
                    ))

                    let resourceFileReference2 = try unwrap(pbxProj.getFileReference(
                        paths: ["A", "resourceFile2.mp4"],
                        names: ["A", "resourceFile2.mp4"]
                    ))

                    let sourceFileReference = try unwrap(pbxProj.getFileReference(
                        paths: ["A", "sourceFile.swift"],
                        names: ["A", "sourceFile.swift"]
                    ))

                    try pbxProj.expectFile(paths: ["A", "resourceFile.mp4"], buildPhase: .resources)
                    try pbxProj.expectFile(paths: ["A", "resourceFile2.mp4"], buildPhase: .resources)
                    try pbxProj.expectFile(paths: ["A", "sourceFile.swift"], buildPhase: .sources)

                    let resourceBuildFile = try unwrap(pbxProj.buildFiles.first(where: { $0.file == resourceFileReference }))
                    let resourceBuildFile2 = try unwrap(pbxProj.buildFiles.first(where: { $0.file == resourceFileReference2 }))
                    let sourceBuildFile = try unwrap(pbxProj.buildFiles.first(where: { $0.file == sourceFileReference }))

                    if resourceBuildFile.settings?["ASSET_TAGS"]?.arrayValue != ["tag1", "tag2"] {
                        throw failure("File does not contain tag1 and tag2 ASSET_TAGS")
                    }

                    if resourceBuildFile2.settings?["ASSET_TAGS"]?.arrayValue != ["tag2", "tag3"] {
                        throw failure("File does not contain tag2 and tag3 ASSET_TAGS")
                    }

                    if sourceBuildFile.settings != nil {
                        throw failure("File that buildPhase is source contain settings")
                    }

                    if !pbxProj.rootObject!.attributes.keys.contains("knownAssetTags") {
                        throw failure("PBXProject does not contain knownAssetTags")
                    }

                    try expect(pbxProj.rootObject!.attributes["knownAssetTags"]?.arrayValue) == ["tag1", "tag2", "tag3"]
                }

                $0.it("adds resource tags from file types to known asset tags") {
                    let directories = """
                    A:
                        - level.lvl
                        - video.mp4
                    """
                    try createDirectories(directories)

                    let target = Target(
                        name: "Test",
                        type: .application,
                        platform: .iOS,
                        sources: [
                            TargetSource(path: "A/level.lvl"),
                            TargetSource(path: "A/video.mp4", buildPhase: .resources, resourceTags: ["videos"]),
                        ]
                    )

                    let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: .init(fileTypes: [
                        "lvl": FileType(buildPhase: .resources, resourceTags: ["levels"]),
                        "unused": FileType(buildPhase: .resources, resourceTags: ["unused"]),
                    ]))

                    let pbxProj = try project.generatePbxProj()

                    let fileReference = try unwrap(pbxProj.getFileReference(paths: ["A", "level.lvl"], names: ["A", "level.lvl"]))
                    let buildFile = try unwrap(pbxProj.buildFiles.first(where: { $0.file === fileReference }))
                    try expect(buildFile.settings?["ASSET_TAGS"]?.arrayValue) == ["levels"]
                    try expect(pbxProj.rootObject?.attributes["knownAssetTags"]?.arrayValue) == ["levels", "videos"]
                }
                
                $0.it("Detects all locales present in a String Catalog") {
                    /// This is a catalog with gaps:
                    /// - String "foo" is translated into English (en) and Spanish (es)
                    /// - String "bar" is translated into English (en) and Italian (it)
                    ///
                    /// It is aimed at representing real world scenarios where translators have not finished translating all strings into their respective languages.
                    /// The expectation in this kind of cases is that `includedLocales` returns all locales found at least once in the catalog.
                    /// In this example, `includedLocales` is expected to be a set only containing "en", "es" and "it".
                    let stringCatalogContent = """
                    {
                      "sourceLanguage" : "en",
                      "strings" : {
                        "foo" : {
                          "comment" : "Sample string in an asset catalog",
                          "extractionState" : "manual",
                          "localizations" : {
                            "en" : {
                              "stringUnit" : {
                                "state" : "translated",
                                "value" : "Foo English"
                              }
                            },
                            "es" : {
                              "stringUnit" : {
                                "state" : "translated",
                                "value" : "Foo Spanish"
                              }
                            }
                          }
                        },
                        "bar" : {
                          "comment" : "Another sample string in an asset catalog",
                          "extractionState" : "manual",
                          "localizations" : {
                            "en" : {
                              "stringUnit" : {
                                "state" : "translated",
                                "value" : "Bar English"
                              }
                            },
                            "it" : {
                              "stringUnit" : {
                                "state" : "translated",
                                "value" : "Bar Italian"
                              }
                            }
                          }
                        }
                      },
                      "version" : "1.0"
                    }
                    """
                    
                    let testStringCatalogRelativePath = Path("Localizable.xcstrings")
                    let testStringCatalogPath = try createFile(at: testStringCatalogRelativePath, content: stringCatalogContent)

                    guard let stringCatalog = StringCatalog(from: testStringCatalogPath) else {
                        throw failure("Failed decoding string catalog from \(testStringCatalogPath)")
                    }
                    
                    try expect(stringCatalog.includedLocales.sorted(by: { $0 < $1 })) == ["en", "es", "it"]
                }
            }
        }
    }

    func testDirectLprojVariantGroupEdgeCases() throws {
        try skipIfNecessary()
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
                        return dictionary.flatMap { getFiles($1, path: path + $0) }
                    } else {
                        return []
                    }
                }

                let files = getFiles(yaml, path: directoryPath).filter { $0.extension != nil || $0.lastComponent.hasPrefix(".") }
                for file in files {
                    try file.parent().mkpath()
                    try file.write("")
                }
            }

            $0.before { try? directoryPath.delete() }
            $0.after { try? directoryPath.delete() }

            $0.it("does not turn nested files inside .lproj or .lproj folders themselves into variant groups") {
                let directories = """
                Resources:
                    Base.lproj:
                        Sub:
                            - Nested.strings
                """
                try createDirectories(directories)

                let target = Target(
                    name: "Test",
                    type: .application,
                    platform: .iOS,
                    sources: [
                        "Resources/Base.lproj/Sub/Nested.strings",
                        TargetSource(path: "Resources/Base.lproj", type: .file),
                    ]
                )
                let project = Project(basePath: directoryPath, name: "Test", targets: [target])

                let pbxProj = try project.generatePbxProj()
                try expect(pbxProj.variantGroups.isEmpty) == true
            }

            $0.it("keeps root-level mixed direct and directory sources reachable with valid paths for custom projectDirectory") {
                let directories = """
                SpecDir:
                    Base.lproj:
                        - Localizable.strings
                    en.lproj:
                        - Localizable.strings
                """
                try createDirectories(directories)

                let specPath = directoryPath + "SpecDir"
                let projectDir = directoryPath + "Nested/ProjDir"
                try projectDir.mkpath()

                let options = SpecOptions(createIntermediateGroups: true)
                let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Base.lproj/Localizable.strings"])
                let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["."])
                let project = Project(basePath: specPath, name: "Test", targets: [targetA, targetB], options: options)

                let xcodeProj = try ProjectGenerator(project: project).generateXcodeProject(in: projectDir, userName: "someUser")
                try xcodeProj.write(path: projectDir + "Test.xcodeproj")
                let reloaded = try XcodeProj(path: projectDir + "Test.xcodeproj").pbxproj
                try expectSingleParents(reloaded)

                let mainGroup = try reloaded.getMainGroup()
                let specGroup = try unwrap(mainGroup.children.first { $0.name == "SpecDir" } as? PBXGroup)
                try expect(specGroup.path) == "../../SpecDir"
                try expect(reloaded.variantGroups.count) == 1

                let variantGroup = try unwrap(reloaded.variantGroups.first)
                try expect(variantGroup.name) == "Localizable.strings"
                try expect(variantGroup.uuid.hasPrefix("TEMP_")) == false
                try expect(specGroup.children.contains { $0 === variantGroup }) == true
                try expect(Set(variantGroup.children.map { "\($0.name ?? ""):\($0.path ?? "")" })) == [
                    "Base:Base.lproj/Localizable.strings",
                    "en:en.lproj/Localizable.strings",
                ]
                try expect(variantGroup.children.allSatisfy { !$0.uuid.hasPrefix("TEMP_") }) == true
            }

            $0.it("keeps root-level mixed direct and directory sources free of TEMP UUIDs with default projectDirectory") {
                let directories = """
                Base.lproj:
                    - Localizable.strings
                en.lproj:
                    - Localizable.strings
                """
                try createDirectories(directories)

                let options = SpecOptions(createIntermediateGroups: true)
                let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Base.lproj/Localizable.strings"])
                let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["."])
                let project = Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB], options: options)

                let xcodeProj = try ProjectGenerator(project: project).generateXcodeProject(userName: "someUser")
                try xcodeProj.write(path: directoryPath + "Test.xcodeproj")
                let reloaded = try XcodeProj(path: directoryPath + "Test.xcodeproj").pbxproj
                try expectSingleParents(reloaded)

                let mainGroup = try reloaded.getMainGroup()
                let rootDirGroup = try unwrap(mainGroup.children.first { $0.path == "." } as? PBXGroup)
                let variantGroup = try unwrap(rootDirGroup.children.first { $0 is PBXVariantGroup } as? PBXVariantGroup)
                try expect(variantGroup.uuid.hasPrefix("TEMP_")) == false
                try expect(variantGroup.children.allSatisfy { !$0.uuid.hasPrefix("TEMP_") }) == true
                try expect(Set(variantGroup.children.map { "\($0.name ?? ""):\($0.path ?? "")" })) == [
                    "Base:Base.lproj/Localizable.strings",
                    "en:en.lproj/Localizable.strings",
                ]
            }

            $0.it("pairs direct Main.strings with Base.lproj/Main.storyboard commutatively regardless of target order") {
                let directories = """
                Resources:
                    Base.lproj:
                        - Main.storyboard
                    en.lproj:
                        - Main.strings
                """
                try createDirectories(directories)

                let targetA = Target(name: "A", type: .application, platform: .iOS, sources: ["Resources/en.lproj/Main.strings"])
                let targetB = Target(name: "B", type: .application, platform: .iOS, sources: ["Resources"])

                let directFirst = try Project(basePath: directoryPath, name: "Test", targets: [targetA, targetB]).generatePbxProj()
                let dirFirst = try Project(basePath: directoryPath, name: "Test", targets: [targetB, targetA]).generatePbxProj()

                for pbxProj in [directFirst, dirFirst] {
                    try expectSingleParents(pbxProj)
                    try expect(pbxProj.variantGroups.count) == 1
                    let variantGroup = try unwrap(pbxProj.variantGroups.first)
                    try expect(variantGroup.name) == "Main.storyboard"
                    try expect(variantGroup.children.map { "\($0.name ?? ""):\($0.path ?? "")" }) == [
                        "Base:Base.lproj/Main.storyboard",
                        "en:en.lproj/Main.strings",
                    ]
                    for targetName in ["A", "B"] {
                        let target = try unwrap(pbxProj.targets(named: targetName).first)
                        let phase = try unwrap(target.buildPhases.first { $0.buildPhase == .resources })
                        try expect(phase.files?.count) == 1
                        try expect(phase.files?.first?.file === variantGroup) == true
                    }
                }
            }

            $0.it("normalizes relative parent and current directory segments in direct .lproj paths") {
                let directories = """
                Resources:
                    Strings:
                        Base.lproj:
                            - Localizable.strings
                        en.lproj:
                            - Localizable.strings
                """
                try createDirectories(directories)

                let options = SpecOptions(createIntermediateGroups: true)
                let target = Target(
                    name: "Test",
                    type: .application,
                    platform: .iOS,
                    sources: [
                        "Resources/Strings/../Strings/Base.lproj/Localizable.strings",
                        "Resources/Strings/./en.lproj/Localizable.strings",
                    ]
                )
                let project = Project(basePath: directoryPath, name: "Test", targets: [target], options: options)

                let pbxProj = try project.generatePbxProj()
                try expectSingleParents(pbxProj)
                try expect(pbxProj.variantGroups.count) == 1

                let mainGroup = try pbxProj.getMainGroup()
                let resourcesGroup = try unwrap(mainGroup.children.first { $0.nameOrPath == "Resources" } as? PBXGroup)
                let stringsGroup = try unwrap(resourcesGroup.children.first { $0.nameOrPath == "Strings" } as? PBXGroup)
                let variantGroup = try unwrap(stringsGroup.children.first as? PBXVariantGroup)
                try expect(variantGroup.name) == "Localizable.strings"
                try expect(variantGroup.children.map { "\($0.name ?? ""):\($0.path ?? "")" }) == [
                    "Base:Base.lproj/Localizable.strings",
                    "en:en.lproj/Localizable.strings",
                ]
                let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                try expect(resourcesBuildPhase.files?.count) == 1
            }

            $0.it("merges direct .lproj files with differing directory or filename casing") {
                let directories = """
                Resources:
                    Strings:
                        Base.lproj:
                            - Localizable.strings
                        en.lproj:
                            - Localizable.strings
                """
                try createDirectories(directories)

                let mixedDirAndFile = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [Target(
                        name: "Test",
                        type: .application,
                        platform: .iOS,
                        sources: [
                            "resources/strings/Base.lproj/localizable.strings",
                            "Resources/Strings/en.lproj/Localizable.strings",
                        ]
                    )]
                )
                let mixedFileOnly = Project(
                    basePath: directoryPath,
                    name: "Test",
                    targets: [Target(
                        name: "Test",
                        type: .application,
                        platform: .iOS,
                        sources: [
                            "Resources/Strings/Base.lproj/localizable.strings",
                            "Resources/Strings/en.lproj/Localizable.strings",
                        ]
                    )]
                )

                for project in [mixedDirAndFile, mixedFileOnly] {
                    let pbxProj = try project.generatePbxProj()
                    try expectSingleParents(pbxProj)
                    try expect(pbxProj.variantGroups.count) == 1
                    let variantGroup = try unwrap(pbxProj.variantGroups.first)
                    try expect(variantGroup.children.count) == 2
                    try expect(Set(variantGroup.children.compactMap(\.name))) == ["Base", "en"]
                    let resourcesBuildPhase = try unwrap(pbxProj.buildPhases.first { $0.buildPhase == .resources })
                    try expect(resourcesBuildPhase.files?.count) == 1
                }
            }
        }
    }
}

extension PBXProj {

    /// expect a file within groups of the paths, using optional different names
    func expectFile(paths: [String], names: [String]? = nil, buildPhase: BuildPhaseSpec? = nil, file: String = #file, line: Int = #line) throws {
        guard let fileReference = getFileReference(paths: paths, names: names ?? paths) else {
            var error = "Could not find file at path \(paths.joined(separator: "/").quoted)"
            if let names = names, names != paths {
                error += " and name \(names.joined(separator: "/").quoted)"
            }
            error += "\n\(self.printGroups())"
            throw failure(error, file: file, line: line)
        }

        if let buildPhase = buildPhase {
            let buildFile = buildFiles
                .first(where: { $0.file === fileReference })
            let actualBuildPhase = buildFile
                .flatMap { buildFile in buildPhases.first { $0.files?.contains(buildFile) ?? false } }?.buildPhase

            var error: String?
            if let buildPhase = buildPhase.buildPhase {
                if actualBuildPhase != buildPhase {
                    if let actualBuildPhase = actualBuildPhase {
                        error = "is in the \(actualBuildPhase.rawValue) build phase instead of the expected \(buildPhase.rawValue.quoted)"
                    } else {
                        error = "isn't in a build phase when it's expected to be in \(buildPhase.rawValue.quoted)"
                    }
                }
            } else if let actualBuildPhase = actualBuildPhase {
                error = "is in the \(actualBuildPhase.rawValue.quoted) build phase when it's expected to not be in any"
            }
            if let error = error {
                throw failure("File \(paths.joined(separator: "/").quoted) \(error)", file: file, line: line)
            }
        }
    }

    /// expect a missing file within groups of the paths, using optional different names
    func expectFileMissing(paths: [String], names: [String]? = nil, file: String = #file, line: Int = #line) throws {
        let names = names ?? paths
        if getFileReference(paths: paths, names: names) != nil {
            throw failure("Found unexpected file at path \(paths.joined(separator: "/").quoted) and name \(paths.joined(separator: "/").quoted)", file: file, line: line)
        }
    }

    func getFileReference(paths: [String], names: [String], file: String = #file, line: Int = #line) -> PBXFileReference? {
        guard let mainGroup = projects.first?.mainGroup else { return nil }

        return getFileReference(group: mainGroup, paths: paths, names: names)
    }

    private func getFileReference(group: PBXGroup, paths: [String], names: [String]) -> PBXFileReference? {
        guard !paths.isEmpty else {
            return nil
        }

        let path = paths.first!
        let name = names.first!
        let restOfPath = Array(paths.dropFirst())
        let restOfName = Array(names.dropFirst())
        if restOfPath.isEmpty {
            let fileReferences: [PBXFileReference] = group.children.compactMap { $0 as? PBXFileReference }
            return fileReferences.first { ($0.path == nil || $0.path == path) && $0.nameOrPath == name }
        } else {
            let groups = group.children.compactMap { $0 as? PBXGroup }
            guard let group = groups.first(where: { ($0.path == nil || $0.path == path) && $0.nameOrPath == name }) else {
                return nil
            }
            return getFileReference(group: group, paths: restOfPath, names: restOfName)
        }
    }
}
