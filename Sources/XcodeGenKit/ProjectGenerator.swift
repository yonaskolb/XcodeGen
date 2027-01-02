import Foundation
import JSONUtilities
import PathKit
import ProjectSpec
import XcodeProj
import Yams

public class ProjectGenerator {

    let project: Project

    public init(project: Project) {
        self.project = project
    }

    public func generateXcodeProject(in projectDirectory: Path? = nil, userName: String) throws -> XcodeProj {

        // generate PBXProj
        let pbxProjGenerator = PBXProjGenerator(project: project,
                                                projectDirectory: projectDirectory)
        let pbxProj = try pbxProjGenerator.generate()

        // generate Workspace
        let workspace = try generateWorkspace()

        // generate Schemes
        let schemeGenerator = SchemeGenerator(project: project, pbxProj: pbxProj, projectDirectory: projectDirectory)
        let (sharedSchemes, userSchemes, schemeManagement) = try schemeGenerator.generateSchemes()

        // generate Breakpoints
        let breakpointGenerator = BreakpointGenerator(project: project)
        let xcbreakpointlist = try breakpointGenerator.generateBreakpointList()

        // generate shared data
        let sharedData = XCSharedData(schemes: sharedSchemes, breakpoints: xcbreakpointlist)

        // generate user data
        let userData = userSchemes.isEmpty && schemeManagement == nil ? [] : [
            XCUserData(userName: userName, schemes: userSchemes, schemeManagement: schemeManagement)
        ]

        return XcodeProj(
            workspace: workspace,
            pbxproj: pbxProj,
            sharedData: sharedData,
            userData: userData,
            projectFormat: project.projectFileFormat == .xcproj ? .xcproj : .pbxproj
        )
    }

    func generateWorkspace() throws -> XCWorkspace {
        let selfReference = XCWorkspaceDataFileRef(location: .current(""))
        let dataElement = XCWorkspaceDataElement.file(selfReference)
        let workspaceData = XCWorkspaceData(children: [dataElement])
        return XCWorkspace(data: workspaceData)
    }
}

extension Project {
    /// Resolves a spec-relative path (relative to `basePath`) so that it is relative to
    /// `projectDirectory` (the directory containing the generated `.xcodeproj`).
    func resolvePath(_ path: String, relativeTo projectDirectory: Path?) -> String {
        guard let projectDirectory else {
            return path
        }
        let resolvedBase = basePath.absolute()
        let resolvedProjectDirectory = projectDirectory.absolute()
        guard resolvedProjectDirectory != resolvedBase else {
            return path
        }
        let absolutePath = resolvedBase + Path(path).normalize()
        guard let relativePath = try? absolutePath.relativePath(from: resolvedProjectDirectory).string else {
            return path
        }
        return relativePath.isEmpty ? "." : relativePath
    }
}
