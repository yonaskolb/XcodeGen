import Foundation
import PathKit
import ProjectSpec
import SwiftCLI
import XcodeGenKit
import XcodeProj
import Version

class GenerateCommand: ProjectCommand {

    @Flag("-c", "--use-cache", description: "Use a cache for the xcodegen spec. This will prevent unnecessarily generating the project if nothing has changed")
    var useCache: Bool

    @Key("--cache-path", description: "Where the cache file will be loaded from and save to. Defaults to ~/.xcodegen/cache/{SPEC_PATH_HASH}")
    var cacheFilePath: Path?

    @Key("-p", "--project", description: "The path to the directory where the project should be generated. Defaults to the directory the spec is in. The filename is defined in the project spec")
    var projectDirectory: Path?

    @Flag("--only-plists", description: "Generate only plist files")
    var onlyPlists: Bool
    
    @Flag("--render-markdowns", description: "Render markdown files with `.md` extension")
    var renderMarkdowns: Bool

    init(version: Version) {
        super.init(version: version,
                   name: "generate",
                   shortDescription: "Generate an Xcode project from a spec")
    }

    override func execute(specLoader: SpecLoader, projectSpecPath: Path, project: Project) throws {

        let projectDirectory = self.projectDirectory?.absolute() ?? projectSpecPath.parent()

        // validate project dictionary
        do {
            try specLoader.validateProjectDictionaryWarnings()
        } catch let error as SpecValidationError {
            for validationError in error.errors {
                warning("Warning: \(validationError)")
            }
        } catch {
            warning("\(error)")
        }

        let projectPath = projectDirectory + "\(project.name).xcodeproj"

        // run pre gen command before we use the cache as the scripts may change it
        if let command = project.options.preGenCommand {
            try Task.run(bash: command, directory: projectDirectory.absolute().string)
        }

        let cacheFilePath = self.cacheFilePath ??
            Path("~/.xcodegen/cache/\(projectSpecPath.absolute().string.md5)").absolute()
        var cacheFile: CacheFile?

        // generate cache
        if useCache || self.cacheFilePath != nil {
            do {
                cacheFile = try specLoader.generateCacheFile()
            } catch {
                throw GenerationError.projectSpecParsingError(error)
            }
        }

        let fileWriter = FileWriter(project: project)

        // check cache
        if let cacheFile = cacheFile,
            cacheFilePath.exists {
            do {
                let existingCacheFile: String = try cacheFilePath.read()
                if cacheFile.string == existingCacheFile {
                    let missingOutputs = fileWriter.missingOutputs(projectPath: projectPath)
                    if missingOutputs.isEmpty {
                        info("Project \(project.name) has not changed since cache was written")
                        return
                    }
                    let missingPaths = missingOutputs.map { $0.string }.joined(separator: ", ")
                    info("Project \(project.name) has not changed since cache was written, but generated files are missing: \(missingPaths)")
                }
            } catch {
                info("Couldn't load cache at \(cacheFile)")
            }
        }

        // validate project
        do {
            try project.validateMinimumXcodeGenVersion(version)
            try project.validate()
        } catch let error as SpecValidationError {
            throw GenerationError.validationError(error)
        }

        // generate plists
        info("⚙️  Generating plists...")
        do {
            try fileWriter.writePlists()
            if onlyPlists {
                return
            }
        } catch {
            throw GenerationError.writingError(error)
        }

        // generate project
        info("⚙️  Generating project...")
        let xcodeProject: XcodeProj
        do {
            let projectGenerator = ProjectGenerator(project: project)

            guard let userName = ProcessInfo.processInfo.environment["USER"] else {
                throw GenerationError.missingUsername
            }

            xcodeProject = try projectGenerator.generateXcodeProject(in: projectDirectory, userName: userName)
            
        } catch {
            throw GenerationError.generationError(error)
        }

        // write project
        if project.projectFileFormat == .xcproj {
            warning("⚠️  projectFileFormat \"xcproj\" is experimental, so the generated project.xcproj may change or be missing details in future versions")
        }
        info("⚙️  Writing project...")
        do {
            try fileWriter.writeXcodeProject(xcodeProject, to: projectPath)

            success("Created project at \(projectPath)")
        } catch {
            throw GenerationError.writingError(error)
        }
        
        switch project.options.renderMarkdowns {
        case .some(true):
            do {
                try fileWriter.writeMarkdownRendererPlist()
                success("Xcode markdown rendering enabled")
            } catch {
                throw GenerationError.writingError(error)
            }
        case .some(false):
            do {
                try fileWriter.deleteMarkdownRendererPlist()
                success("Xcode markdown rendering disabled")
            } catch {
                info("Failed to disable Xcode markdown rendering: \(error.localizedDescription)")
            }
        case .none: break
            // No need for change
        }
        
        // add markdown renderer if needed
        /// - Note: this flag will override the spec option
        if renderMarkdowns && project.options.renderMarkdowns != true {
            do {
                if project.options.renderMarkdowns == false {
                    info("Overriding markdown rendering option because of the given --render-markdowns flag")
                }
                try fileWriter.writeMarkdownRendererPlist()
                success("Xcode markdown rendering enabled")
            } catch {
                throw GenerationError.writingError(error)
            }
        }

        // write cache
        if let cacheFile = cacheFile {
            do {
                try cacheFilePath.parent().mkpath()
                try cacheFilePath.write(cacheFile.string)
            } catch {
                info("Failed to write cache: \(error.localizedDescription)")
            }
        }

        // run post gen command
        if let command = project.options.postGenCommand {
            try Task.run(bash: command, directory: projectDirectory.absolute().string)
        }
    }
}
