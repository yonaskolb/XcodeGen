import Foundation
import PathKit
import ProjectSpec
import XcodeProj
import XcodeGenCore

struct SourceFile {
    let path: Path
    let fileReference: PBXFileElement
    let buildFile: PBXBuildFile
    let buildPhase: BuildPhaseSpec?
}

class SourceGenerator {

    var rootGroups: Set<PBXFileElement> = []
    private let projectDirectory: Path?
    private var fileReferencesByPath: [String: PBXFileElement] = [:]
    private var groupsByPath: [Path: PBXGroup] = [:]
    private var variantGroupsByPath: [String: PBXVariantGroup] = [:]
    private var variantGroupsWithoutBaseLocalisation: Set<ObjectIdentifier> = []
    private var directVariantGroups: Set<ObjectIdentifier> = []
    private var baseLocalisedFilePaths: Set<String> = []
    private var localizedChildPaths: [ObjectIdentifier: (path: Path, name: String)] = [:]
    private var syncedGroupsByPath: [String: PBXFileSystemSynchronizedRootGroup] = [:]
    // File groups are generated before the target sources populate syncedGroupsByPath.
    private lazy var syncedFolderSources: [Path: TargetSource] = {
        var sources: [Path: TargetSource] = [:]
        for target in project.targets {
            for source in target.sources {
                let path = (project.basePath + source.path).normalize()
                if sources[path] == nil, resolvedTargetSourceType(for: source, at: path) == .syncedFolder {
                    sources[path] = source
                }
            }
        }
        return sources
    }()
    // Each file element has a single navigator parent, independent of target membership.
    private var parentGroupByElement: [ObjectIdentifier: PBXGroup] = [:]

    private let project: Project
    let pbxProj: PBXProj

    private(set) var knownRegions: Set<String> = []
    private(set) var knownAssetTags: Set<String> = []

    /// The effective base path for resolving group and file paths in the generated project.
    /// Uses `projectDirectory` when the xcodeproj is generated in a different location than the spec.
    private var basePath: Path {
        projectDirectory ?? project.basePath
    }

    init(project: Project, pbxProj: PBXProj, projectDirectory: Path?) {
        self.project = project
        self.pbxProj = pbxProj
        self.projectDirectory = projectDirectory
    }

    private func resolveGroupPath(_ path: Path, isTopLevelGroup: Bool) -> String {
        if isTopLevelGroup, let relativePath = try? path.relativePath(from: basePath).string {
            return relativePath
        } else {
            return path.lastComponent
        }
    }

    @discardableResult
    func addObject<T: PBXObject>(_ object: T, context: String? = nil) -> T {
        pbxProj.add(object: object)
        object.context = context
        return object
    }

    func createLocalPackage(path: Path, group: Path?) throws {
        var parentGroup: String = project.options.localPackagesGroup ?? "Packages"
        if let group {
          parentGroup = group.string
        }

        let absolutePath = project.basePath + path.normalize()

        // Get the local package's relative path from the project root
        let fileReferencePath = try? absolutePath.relativePath(from: basePath).string

        let fileReference = addObject(
            PBXFileReference(
                sourceTree: .sourceRoot,
                name: absolutePath.lastComponent,
                lastKnownFileType: "folder",
                path: fileReferencePath
            )
        )

        if parentGroup == "" {
            rootGroups.insert(fileReference)
        } else {
            let parentGroups = parentGroup.components(separatedBy: "/")
            createParentGroups(parentGroups, for: fileReference)
        }
    }

    /// Collects an array complete of all `SourceFile` objects that make up the target based on the provided `TargetSource` definitions.
    ///
    /// - Parameters:
    ///   - targetType: The type of target that the source files should belong to.
    ///   - sources: The array of sources defined as part of the targets spec.
    ///   - buildPhases: A dictionary containing any build phases that should be applied to source files at specific paths in the event that the associated `TargetSource` didn't already define a `buildPhase`. Values from this dictionary are used in cases where the project generator knows more about a file than the spec/filesystem does (i.e if the file should be treated as the targets Info.plist and so on).
    func getAllSourceFiles(targetType: PBXProductType, sources: [TargetSource], buildPhases: [Path : BuildPhaseSpec]) throws -> [SourceFile] {
        try sources.flatMap { try getSourceFiles(targetType: targetType, targetSource: $0, buildPhases: buildPhases) }
    }

    // get groups without build files. Use for Project.fileGroups
    func getFileGroups(path: String) throws {
        let groupPath = (project.basePath + path).normalize()
        guard syncedFolderSources[groupPath] == nil, !isInsideSyncedFolder(path: groupPath) else { return }

        // Walk the parent as a group even when the default directory type is syncedFolder.
        let containsSyncedFolder = syncedFolderSources.keys.contains { $0.string.hasPrefix(groupPath.string + "/") }
        let source = TargetSource(path: path, type: containsSyncedFolder ? .group : nil)
        _ = try getSourceFiles(targetType: .none, targetSource: source, buildPhases: [:])
    }

    func getFileType(path: Path) -> FileType? {
        if let fileExtension = path.extension {
            return project.options.fileTypes[fileExtension] ?? FileType.defaultFileTypes[fileExtension]
        } else {
            return nil
        }
    }
    
    private func makeDestinationFilters(for path: Path, with filters: [SupportedDestination]?, or inferDestinationFiltersByPath: Bool?) -> [String]? {
        if let filters = filters, !filters.isEmpty {
            return filters.map { $0.string }
        } else if inferDestinationFiltersByPath == true {
            for supportedDestination in SupportedDestination.allCases {
                let regex1 = try? NSRegularExpression(pattern: "\\/\(supportedDestination)\\/", options: .caseInsensitive)
                let regex2 = try? NSRegularExpression(pattern: "\\_\(supportedDestination)\\.swift$", options: .caseInsensitive)
                
                if regex1?.isMatch(to: path.string) == true || regex2?.isMatch(to: path.string) == true {
                    return [supportedDestination.string]
                }
            }
        }
        return nil
    }
    
    func generateSourceFile(targetType: PBXProductType, targetSource: TargetSource, path: Path, fileReference: PBXFileElement? = nil, buildPhases: [Path: BuildPhaseSpec]) -> SourceFile {
        let fileReference = fileReference ?? fileReferencesByPath[path.string.lowercased()]!
        var settings: [String: BuildFileSetting] = [:]
        let fileType = getFileType(path: path)
        var attributes: [String] = targetSource.attributes + (fileType?.attributes ?? [])
        var chosenBuildPhase: BuildPhaseSpec?
        var compilerFlags: String = ""
        let assetTags: [String] = targetSource.resourceTags + (fileType?.resourceTags ?? [])

        let headerVisibility = targetSource.headerVisibility ?? .public

        if let buildPhase = targetSource.buildPhase {
            chosenBuildPhase = buildPhase
        } else if resolvedTargetSourceType(for: targetSource, at: path) == .folder {
            chosenBuildPhase = .resources
        } else if let buildPhase = buildPhases[path] {
            chosenBuildPhase = buildPhase
        } else {
            chosenBuildPhase = getDefaultBuildPhase(for: path, targetType: targetType)
        }

        if chosenBuildPhase == .headers && targetType == .staticLibrary {
            // Static libraries don't support the header build phase
            // For public headers they need to be copied
            if headerVisibility == .public {
                chosenBuildPhase = .copyFiles(BuildPhaseSpec.CopyFilesSettings(
                    destination: .productsDirectory,
                    subpath: "include/$(PRODUCT_NAME)",
                    phaseOrder: .preCompile
                ))
            } else {
                chosenBuildPhase = nil
            }
        }

        if chosenBuildPhase == .headers {
            if headerVisibility != .project {
                // Xcode doesn't write the default of project
                attributes.append(headerVisibility.settingName)
            }
        }

        if let flags = fileType?.compilerFlags {
            compilerFlags += flags.joined(separator: " ")
        }

        if !targetSource.compilerFlags.isEmpty {
            if !compilerFlags.isEmpty {
                compilerFlags += " "
            }
            compilerFlags += targetSource.compilerFlags.joined(separator: " ")
        }

        if chosenBuildPhase == .sources && !compilerFlags.isEmpty {
            settings["COMPILER_FLAGS"] = .string(compilerFlags)
        }

        if !attributes.isEmpty {
            settings["ATTRIBUTES"] = .array(attributes)
        }

        if chosenBuildPhase == .resources && !assetTags.isEmpty {
            settings["ASSET_TAGS"] = .array(assetTags)
            knownAssetTags.formUnion(assetTags)
        }
        
        let platforms = makeDestinationFilters(for: path, with: targetSource.destinationFilters, or: targetSource.inferDestinationFiltersByPath)
        
        let buildFile = PBXBuildFile(file: fileReference, settings: settings.isEmpty ? nil : settings, platformFilters: platforms)
        return SourceFile(
            path: path,
            fileReference: fileReference,
            buildFile: buildFile,
            buildPhase: chosenBuildPhase
        )
    }

    /// Returns the innermost generated synced folder containing the path, along with the path relative to that folder
    func syncedFolderAnchor(for path: Path) -> (group: PBXFileSystemSynchronizedRootGroup, relativePath: String)? {
        let relativePath = ((try? path.relativePath(from: basePath)) ?? path).string
        guard let (syncedPath, group) = syncedGroupsByPath
            .filter({ relativePath.hasPrefix($0.key + "/") })
            .max(by: { $0.key.count < $1.key.count }) else { return nil }
        return (group, String(relativePath.dropFirst(syncedPath.count + 1)))
    }

    func getContainedFileReference(path: Path) -> PBXFileElement {
        let createIntermediateGroups = project.options.createIntermediateGroups

        let parentPath = path.parent()

        guard !isInsideSyncedFolder(path: path) else {
            return getFileReference(path: path, inPath: basePath, sourceTree: .sourceRoot)
        }

        if createIntermediateGroups && parentPath == project.basePath {
            let fileReference = getFileReference(path: path, inPath: basePath)
            if parentGroupByElement[ObjectIdentifier(fileReference)] == nil {
                rootGroups.insert(fileReference)
            }
            return fileReference
        }

        let fileReference = getFileReference(path: path, inPath: parentPath)

        let parentGroup = getGroup(
            path: parentPath,
            mergingChildren: [fileReference],
            createIntermediateGroups: createIntermediateGroups,
            hasCustomParent: false,
            isBaseGroup: true
        )

        if createIntermediateGroups {
            createIntermediaGroups(for: parentGroup, at: parentPath)
        }
        return fileReference
    }

    func getFileReference(path: Path, inPath: Path, name: String? = nil, sourceTree: PBXSourceTree = .group, lastKnownFileType: String? = nil) -> PBXFileElement {
        let fileReferenceKey = path.string.lowercased()
        if let fileReference = fileReferencesByPath[fileReferenceKey] {
            return fileReference
        } else {
            let fileReferencePath = (try? path.relativePath(from: inPath)) ?? path
            var fileReferenceName: String? = name ?? fileReferencePath.lastComponent
            if fileReferencePath.string == fileReferenceName {
                fileReferenceName = nil
            }
            let lastKnownFileType = lastKnownFileType ?? Xcode.fileType(path: path)

            if path.extension == "xcdatamodeld" {
                let versionedModels = (try? path.children()) ?? []

                // Sort the versions alphabetically
                let sortedPaths = versionedModels
                    .filter { $0.extension == "xcdatamodel" }
                    .sorted { $0.string.localizedStandardCompare($1.string) == .orderedAscending }

                let modelFileReferences =
                    sortedPaths.map { path in
                        addObject(
                            PBXFileReference(
                                sourceTree: .group,
                                lastKnownFileType: "wrapper.xcdatamodel",
                                path: path.lastComponent
                            )
                        )
                    }
                // If no current version path is found we fall back to alphabetical
                // order by taking the last item in the sortedPaths array
                let currentVersionPath = findCurrentCoreDataModelVersionPath(using: versionedModels) ?? sortedPaths.last
                let currentVersion: PBXFileReference? = {
                    guard let indexOf = sortedPaths.firstIndex(where: { $0 == currentVersionPath }) else { return nil }
                    return modelFileReferences[indexOf]
                }()
                let versionGroup = addObject(XCVersionGroup(
                    currentVersion: currentVersion,
                    path: fileReferencePath.string,
                    sourceTree: sourceTree,
                    versionGroupType: "wrapper.xcdatamodel",
                    children: modelFileReferences
                ))
                fileReferencesByPath[fileReferenceKey] = versionGroup
                return versionGroup
            } else {
                // For all extensions other than `xcdatamodeld`
                let fileReference = addObject(
                    PBXFileReference(
                        sourceTree: sourceTree,
                        name: fileReferenceName,
                        lastKnownFileType: lastKnownFileType,
                        path: fileReferencePath.string
                    )
                )
                fileReferencesByPath[fileReferenceKey] = fileReference
                return fileReference
            }
        }
    }

    /// Whether the given path falls inside a target source configured as a synced folder.
    func isInsideSyncedFolder(path: Path) -> Bool {
        let normalizedPath = path.normalize().string
        return syncedFolderSources.keys.contains { normalizedPath.hasPrefix($0.string + "/") }
    }

    /// returns a default build phase for a given path. This is based off the filename
    private func getDefaultBuildPhase(for path: Path, targetType: PBXProductType) -> BuildPhaseSpec? {
        if let buildPhase = getFileType(path: path)?.buildPhase {
            return buildPhase
        }
        if let fileExtension = path.extension {
            switch fileExtension {
            case "modulemap":
                guard targetType == .staticLibrary else { return nil }
                return .copyFiles(BuildPhaseSpec.CopyFilesSettings(
                    destination: .productsDirectory,
                    subpath: "include/$(PRODUCT_NAME)",
                    phaseOrder: .preCompile
                ))
            case "swiftcrossimport":
                guard targetType == .framework else { return nil }
                return .copyFiles(BuildPhaseSpec.CopyFilesSettings(
                    destination: .productsDirectory,
                    subpath: "$(PRODUCT_NAME).framework/Modules",
                    phaseOrder: .preCompile
                ))
            default:
                return .resources
            }
        }
        return nil
    }

    /// Create a group or return an existing one at the path.
    /// Any merged children are added to a new group or merged into an existing one.
    private func getGroup(path: Path, name: String? = nil, mergingChildren children: [PBXFileElement], createIntermediateGroups: Bool, hasCustomParent: Bool, isBaseGroup: Bool) -> PBXGroup {
        let groupReference: PBXGroup

        // A child may already have been registered as top level before being attached to its parent.
        removeRootGroupMembership(from: children)

        if let cachedGroup = groupsByPath[path] {
            var cachedGroupChildren = cachedGroup.children
            for child in children {
                let childID = ObjectIdentifier(child)
                // Keep its first navigator parent if another target references this element.
                guard parentGroupByElement[childID] == nil else { continue }

                // only add the children that aren't already in the cachedGroup
                // Check equality by path and sourceTree because XcodeProj.PBXObject.== is very slow.
                // Variant groups have no path, so ones with the same name can still have different localisations.
                if child is PBXVariantGroup || !cachedGroupChildren.contains(where: { $0.name == child.name && $0.path == child.path && $0.sourceTree == child.sourceTree }) {
                    cachedGroupChildren.append(child)
                    child.parent = cachedGroup
                    parentGroupByElement[childID] = cachedGroup
                }
            }
            cachedGroup.children = cachedGroupChildren
            groupReference = cachedGroup
        } else {

            // lives outside the project base path
            let isOutOfBasePath = !path.absolute().string.contains(project.basePath.absolute().string)

            // whether the given path is a strict parent of the project base path
            // e.g. foo/bar is a parent of foo/bar/baz, but not foo/baz
            let isParentOfBasePath = isOutOfBasePath && ((try? path.isParent(of: project.basePath)) == true)

            // has no valid parent paths
            let isRootPath = (isBaseGroup && isOutOfBasePath && isParentOfBasePath)
                || path.simplifyingParentDirectoryReferences() == project.basePath.simplifyingParentDirectoryReferences()
                || path.parent() == project.basePath

            // is a top level group in the project
            let isTopLevelGroup = !hasCustomParent && ((isBaseGroup && !createIntermediateGroups) || isRootPath || isParentOfBasePath)

            let groupName = name ?? path.lastComponent

            let groupPath = resolveGroupPath(path, isTopLevelGroup: hasCustomParent || isTopLevelGroup)

            let unparentedChildren = children.filter { parentGroupByElement[ObjectIdentifier($0)] == nil }
            let group = PBXGroup(
                children: unparentedChildren,
                sourceTree: .group,
                name: groupName != groupPath ? groupName : nil,
                path: groupPath
            )
            groupReference = addObject(group)
            groupsByPath[path] = groupReference
            for child in unparentedChildren {
                child.parent = groupReference
                parentGroupByElement[ObjectIdentifier(child)] = groupReference
            }

            if isTopLevelGroup && !isInsideSyncedFolder(path: path) {
                rootGroups.insert(groupReference)
            }
        }
        return groupReference
    }

    private func removeRootGroupMembership(from elements: [PBXFileElement]) {
        for element in elements where rootGroups.contains(element) {
            rootGroups.remove(element)
            // Top-level group paths are relative to the project; nested group paths are relative to their parent.
            guard element is PBXGroup || element is PBXFileSystemSynchronizedRootGroup,
                  element.sourceTree == .group, let elementPath = element.path else { continue }
            let relativePath = Path(elementPath).lastComponent
            element.path = relativePath
            if element.name == relativePath {
                element.name = nil
            }
        }
    }

    private func matchingBaseLocalizedPath(for filePath: Path, in grandParentPath: Path) -> Path? {
        guard filePath.extension == "strings" else { return nil }
        let developmentLanguage = NSLocale.canonicalLanguageIdentifier(from: project.options.developmentLanguage ?? "en")
        let candidateBaseDirs = [grandParentPath + "Base.lproj", grandParentPath + "\(developmentLanguage).lproj"]
        guard let baseDir = candidateBaseDirs.first(where: { $0.isDirectory }) else { return nil }

        let exactMatch = baseDir + filePath.lastComponent
        if exactMatch.exists {
            return exactMatch
        }

        let targetStem = filePath.lastComponentWithoutExtension
        return (try? baseDir.children())?
            .filter {
                $0.lastComponentWithoutExtension == targetStem
                    && $0.extension != "strings"
                    && $0.extension != "stringsdict"
            }
            .sorted()
            .first
    }

    private func variantGroupKey(path: Path, inPath: Path) -> String {
        let basePath = matchingBaseLocalizedPath(for: path, in: inPath) ?? path
        return (inPath + basePath.lastComponent).simplifyingParentDirectoryReferences().string.lowercased()
    }

    private func recomputeVariantGroupChildrenPaths(in element: PBXFileElement) {
        guard let variantGroup = element as? PBXVariantGroup else { return }
        for child in variantGroup.children {
            if let info = localizedChildPaths[ObjectIdentifier(child)] {
                try? makePathRelative(for: child, at: info.path, name: info.name)
            }
        }
    }

    /// Creates a variant group or returns an existing one at the path
    private func getVariantGroup(path: Path, inPath: Path, name: String? = nil) -> PBXVariantGroup {
        let canonicalFile = matchingBaseLocalizedPath(for: path, in: inPath) ?? path
        let key = (inPath + canonicalFile.lastComponent).simplifyingParentDirectoryReferences().string.lowercased()
        let variantGroup: PBXVariantGroup
        if let cachedGroup = variantGroupsByPath[key] {
            variantGroup = cachedGroup
        } else {
            let group = PBXVariantGroup(
                sourceTree: .group,
                name: name ?? canonicalFile.lastComponent
            )
            variantGroup = addObject(group)
            variantGroupsByPath[key] = variantGroup
        }
        return variantGroup
    }

    /// Returns a variant group with exactly these localisations of a file that isn't in the base localisation.
    /// Returns nil if any of them is already in another group, for example because another target uses different
    /// localisations. Sharing that group would add localisations this target doesn't have.
    private func getVariantGroup(localisedFiles: [Path], inPath: Path) -> PBXVariantGroup? {
        let fileReferences = localisedFiles.map { getLocalisedFileReference(path: $0, inPath: inPath) }

        if let cachedGroup = parentGroupByElement[ObjectIdentifier(fileReferences[0])] as? PBXVariantGroup,
           cachedGroup.children.elementsEqual(fileReferences, by: { $0 === $1 }) {
            return cachedGroup
        }
        guard fileReferences.allSatisfy({ parentGroupByElement[ObjectIdentifier($0)] == nil }) else { return nil }

        removeRootGroupMembership(from: fileReferences)
        let variantGroup = addObject(
            PBXVariantGroup(
                children: fileReferences,
                sourceTree: .group,
                name: localisedFiles[0].lastComponent
            )
        )
        fileReferences.forEach { setParentIfNeeded(variantGroup, of: $0) }
        variantGroupsWithoutBaseLocalisation.insert(ObjectIdentifier(variantGroup))
        return variantGroup
    }

    /// Whether the variant group was created for files that aren't in the base localisation.
    func isWithoutBaseLocalisation(_ variantGroup: PBXVariantGroup) -> Bool {
        variantGroupsWithoutBaseLocalisation.contains(ObjectIdentifier(variantGroup))
    }

    private func setParentIfNeeded(_ group: PBXGroup, of child: PBXFileElement) {
        guard parentGroupByElement[ObjectIdentifier(child)] == nil else { return }
        child.parent = group
        parentGroupByElement[ObjectIdentifier(child)] = group
    }

    private func getLocalisedFileReference(path: Path, inPath: Path) -> PBXFileElement {
        getFileReference(path: path, inPath: inPath, name: path.parent().lastComponentWithoutExtension)
    }

    /// Returns the expanded set of excluded paths for a target source by resolving its exclude glob patterns.
    func expandedExcludes(for targetSource: TargetSource) -> Set<Path> {
        getSourceMatches(targetSource: targetSource, patterns: targetSource.excludes)
    }

    /// Returns the expanded set of exception paths for a synced folder, including excludes and non-included files.
    func syncedFolderExceptions(for targetSource: TargetSource, at syncedPath: Path, targetType: PBXProductType) -> Set<Path> {
        let excludePaths = expandedExcludes(for: targetSource)
        let includePaths = targetSource.includes.isEmpty ? nil : SortedArray(getSourceMatches(targetSource: targetSource, patterns: targetSource.includes))
        var exceptions: Set<Path> = []

        func findExceptions(in path: Path) {
            guard let children = try? path.children() else { return }

            for child in children where !FileType.isDefaultExcludedFile(child) {
                if isIncludedPath(child, excludePaths: excludePaths, includePaths: includePaths) {
                    if child.isDirectory && !Xcode.isDirectoryFileWrapper(path: child) {
                        findExceptions(in: child)
                    } else {
                        let buildPhase = getDefaultBuildPhase(for: child, targetType: targetType)
                        if buildPhase == nil || buildPhase == BuildPhaseSpec.none {
                            exceptions.insert(child)
                        }
                    }
                } else if child.isDirectory && !Xcode.isDirectoryFileWrapper(path: child) {
                    findExceptions(in: child)
                } else {
                    exceptions.insert(child)
                }
            }
        }

        findExceptions(in: syncedPath)
        return exceptions
    }

    /// Returns the key Xcode uses for a path in a synced folder's exception set.
    /// Localized files are keyed by their variant group, e.g. `/Localized: Resources/Localizable.strings`,
    /// since Xcode ignores per-language paths like `Resources/en.lproj/Localizable.strings`.
    func syncedFolderExceptionKey(for path: Path, in syncedPath: Path) -> String? {
        guard let relativePath = try? path.relativePath(from: syncedPath).string else { return nil }

        var components = relativePath.split(separator: "/")
        guard let localizedIndex = components.firstIndex(where: { $0.hasSuffix(".lproj") }) else { return relativePath }
        components.remove(at: localizedIndex)
        return "/Localized: \(components.joined(separator: "/"))"
    }

    /// Returns the platform filters for each item in a synced folder, keyed by `syncedFolderExceptionKey`.
    /// Xcode ignores filters on plain folders, so they are expanded into their files. Explicit folders are
    /// a single item to Xcode, so they get one key and their contents are ignored.
    func syncedFolderPlatformFilters(for targetSource: TargetSource, at syncedPath: Path) -> [String: [String]] {
        guard targetSource.destinationFilters?.isEmpty == false || targetSource.inferDestinationFiltersByPath == true else {
            return [:]
        }

        let explicitFolders = Set(resolveExplicitFolders(targetSource: targetSource))
        var platformFilters: [String: [String]] = [:]

        func findFiles(in path: Path) {
            guard let children = try? path.children() else { return }

            for child in children where !child.lastComponent.hasPrefix(".") {
                let isExplicitFolder = (try? child.relativePath(from: syncedPath).string).map(explicitFolders.contains) ?? false

                if child.isDirectory && !Xcode.isDirectoryFileWrapper(path: child) && !isExplicitFolder {
                    findFiles(in: child)
                } else if let filters = makeDestinationFilters(for: child, with: targetSource.destinationFilters, or: targetSource.inferDestinationFiltersByPath),
                          let key = syncedFolderExceptionKey(for: child, in: syncedPath) {
                    platformFilters[key] = filters
                }
            }
        }

        findFiles(in: syncedPath)
        return platformFilters
    }

    /// Collects all the excluded paths within the targetSource
    private func getSourceMatches(targetSource: TargetSource, patterns: [String]) -> Set<Path> {
        let rootSourcePath = project.basePath + targetSource.path

        return Set(
            patterns.parallelMap { pattern in
                guard !pattern.isEmpty else { return [] }
                return Glob(pattern: "\(rootSourcePath)/\(pattern)")
                    .map { Path($0) }
                    .map {
                        guard $0.isDirectory else {
                            return [$0]
                        }

                        return (try? $0.recursiveChildren()) ?? []
                    }
                    .reduce([], +)
            }
            .reduce([], +)
        )
    }

    /// Expands glob patterns in `explicitFolders` relative to the synced root path.
    private func resolveExplicitFolders(targetSource: TargetSource) -> [String] {
        let rootSourcePath = project.basePath + targetSource.path

        return targetSource.explicitFolders.flatMap { pattern in
            let matches = Glob(pattern: "\(rootSourcePath)/\(pattern)")
                .map { Path($0) }
                .filter { $0.isDirectory }
                .compactMap { try? $0.relativePath(from: rootSourcePath).string }
                .sorted()
            return matches.isEmpty ? [pattern] : matches
        }
    }

    /// Checks whether the path is not in any default or TargetSource excludes
    func isIncludedPath(_ path: Path, excludePaths: Set<Path>, includePaths: SortedArray<Path>?) -> Bool {
        return !FileType.isDefaultExcluded(path)
            && !excludePaths.contains(path)
            // If includes is empty, it's included. If it's not empty, the path either needs to match exactly, or it needs to be a direct parent of an included path.
            && (includePaths.flatMap { _isIncludedPathSorted(path, sortedPaths: $0) } ?? true)
    }
    
    private func _isIncludedPathSorted(_ path: Path, sortedPaths: SortedArray<Path>) -> Bool {
        // Match the path itself, or a path inside it. A plain string prefix is not enough:
        // `Foo.m` is a prefix of `Foo.mm`, and `Foo` is a prefix of `FooBar/a.swift`.
        let pathString = path.string
        if let idx = sortedPaths.firstIndex(where: { $0.string >= pathString }),
            sortedPaths.value[idx].string == pathString
        {
            return true
        }
        let directoryPrefix = pathString + "/"
        guard let idx = sortedPaths.firstIndex(where: { $0.string >= directoryPrefix }) else { return false }
        return sortedPaths.value[idx].string.hasPrefix(directoryPrefix)
    }


    /// Gets all the children paths that aren't excluded
    private func getSourceChildren(isFileGroup: Bool, dirPath: Path, excludePaths: Set<Path>, includePaths: SortedArray<Path>?) throws -> [Path] {
        try dirPath.children()
            .filter {
                if $0.isDirectory {
                    if isFileGroup, let source = syncedFolderSources[$0.normalize()] {
                        // Keep empty synced folders, but let the target place those with a custom parent.
                        return (source.group ?? "").isEmpty
                    }
                    let children = try $0.children()

                    if children.isEmpty {
                        return project.options.generateEmptyDirectories
                    }

                    return !children
                        .filter { self.isIncludedPath($0, excludePaths: excludePaths, includePaths: includePaths) }
                        .isEmpty
                } else if $0.isFile {
                    return self.isIncludedPath($0, excludePaths: excludePaths, includePaths: includePaths)
                } else {
                    return false
                }
            }
    }

    /// creates all the source files and groups they belong to for a given targetSource
    private func getGroupSources(
        targetType: PBXProductType,
        targetSource: TargetSource,
        path: Path,
        isBaseGroup: Bool,
        hasCustomParent: Bool,
        isInsideCustomParent: Bool = false,
        excludePaths: Set<Path>,
        includePaths: SortedArray<Path>?,
        buildPhases: [Path: BuildPhaseSpec]
    ) throws -> (sourceFiles: [SourceFile], groups: [PBXGroup]) {

        let children = try getSourceChildren(isFileGroup: targetType == .none, dirPath: path, excludePaths: excludePaths, includePaths: includePaths)

        let createIntermediateGroups = targetSource.createIntermediateGroups ?? project.options.createIntermediateGroups
        let nonLocalizedChildren = children.filter { $0.extension != "lproj" }
        let stringCatalogChildren = children.filter { $0.extension == "xcstrings" }

        let directories = nonLocalizedChildren
            .filter {
                if let fileType = getFileType(path: $0) {
                    return !fileType.file
                } else {
                    return $0.isDirectory && !Xcode.isDirectoryFileWrapper(path: $0)
                }
            }

        let filePaths = nonLocalizedChildren
            .filter {
                if let fileType = getFileType(path: $0) {
                    return fileType.file
                } else {
                    return $0.isFile || $0.isDirectory && Xcode.isDirectoryFileWrapper(path: $0)
                }
            }

        let localisedDirectories = children
            .filter { $0.extension == "lproj" }

        var groupChildren: [PBXFileElement] = filePaths.map { getFileReference(path: $0, inPath: path) }
        var allSourceFiles: [SourceFile] = filePaths.map {
            generateSourceFile(targetType: targetType, targetSource: targetSource, path: $0, buildPhases: buildPhases)
        }
        var groups: [PBXGroup] = []

        for path in directories {
            if targetType == .none, let source = syncedFolderSources[path.normalize()] {
                // Reuse the target's synced folder instead of enumerating its files into a PBXGroup.
                let folder = TargetSource(path: source.path, name: source.name, type: .syncedFolder, createIntermediateGroups: false)
                let files = try getSourceFiles(targetType: targetType, targetSource: folder, buildPhases: buildPhases)
                groupChildren += files.map(\.fileReference)
                allSourceFiles += files
                continue
            }

            let subGroups = try getGroupSources(
                targetType: targetType,
                targetSource: targetSource,
                path: path,
                isBaseGroup: false,
                hasCustomParent: false,
                isInsideCustomParent: hasCustomParent || isInsideCustomParent,
                excludePaths: excludePaths,
                includePaths: includePaths,
                buildPhases: buildPhases
            )

            guard !subGroups.sourceFiles.isEmpty || project.options.generateEmptyDirectories else {
                continue
            }

            allSourceFiles += subGroups.sourceFiles

            if let firstGroup = subGroups.groups.first {
                groupChildren.append(firstGroup)
                groups += subGroups.groups
            } else if project.options.generateEmptyDirectories {
                groups += subGroups.groups
            }
        }

        // find the base localised directory
        let baseLocalisedDirectory: Path? = {
            func findLocalisedDirectory(by languageId: String) -> Path? {
                localisedDirectories.first { $0.lastComponent == "\(languageId).lproj" }
            }
            return findLocalisedDirectory(by: "Base") ??
                findLocalisedDirectory(by: NSLocale.canonicalLanguageIdentifier(from: project.options.developmentLanguage ?? "en"))
        }()

        knownRegions.formUnion(localisedDirectories.map { $0.lastComponentWithoutExtension })
        
        // XCode 15 - Detect known regions from locales present in string catalogs
        
        let stringCatalogsLocales = stringCatalogChildren
            .compactMap { StringCatalog(from: $0) }
            .reduce(Set<String>(), { partialResult, stringCatalog in
                partialResult.union(stringCatalog.includedLocales)
            })
        knownRegions.formUnion(stringCatalogsLocales)

        // create variant groups of the base localisation first
        var baseLocalisationVariantGroups: [PBXVariantGroup] = []

        if let baseLocalisedDirectory = baseLocalisedDirectory {
            let filePaths = try baseLocalisedDirectory.children()
                .filter { self.isIncludedPath($0, excludePaths: excludePaths, includePaths: includePaths) }
                .sorted()
            for filePath in filePaths {
                // another target with a different base localisation may already have grouped this file
                let fileReference = getLocalisedFileReference(path: filePath, inPath: path)
                let normalizedFilePath = filePath.simplifyingParentDirectoryReferences().string.lowercased()
                let cachedGroup = variantGroupsByPath[variantGroupKey(path: filePath, inPath: path)]
                let isOwnBaseOrDirect = cachedGroup.map {
                    directVariantGroups.contains(ObjectIdentifier($0))
                        || baseLocalisedFilePaths.contains(normalizedFilePath)
                } ?? false
                if !isOwnBaseOrDirect, parentGroupByElement[ObjectIdentifier(fileReference)] is PBXVariantGroup {
                    continue
                }

                let variantGroup = getVariantGroup(path: filePath, inPath: path)
                baseLocalisedFilePaths.insert(normalizedFilePath)
                groupChildren.append(variantGroup)
                baseLocalisationVariantGroups.append(variantGroup)

                let sourceFile = generateSourceFile(targetType: targetType,
                                                    targetSource: targetSource,
                                                    path: filePath,
                                                    fileReference: variantGroup,
                                                    buildPhases: buildPhases)
                allSourceFiles.append(sourceFile)
            }
        }

        // add references to localised resources into base localisation variant groups
        var filesWithoutBaseLocalisation: [String: [Path]] = [:]
        for localisedDirectory in localisedDirectories {
            let filePaths = try localisedDirectory.children()
                .filter { self.isIncludedPath($0, excludePaths: excludePaths, includePaths: includePaths) }
                .sorted { $0.lastComponent < $1.lastComponent }
            for filePath in filePaths {
                // find base localisation variant group
                // ex: Foo.strings will be added to Foo.strings or Foo.storyboard variant group
                let variantGroup = baseLocalisationVariantGroups.first {
                    Path($0.name!).lastComponent == filePath.lastComponent
                } ?? baseLocalisationVariantGroups.first {
                    Path($0.name!).lastComponentWithoutExtension == filePath.lastComponentWithoutExtension
                } ?? variantGroupsByPath[variantGroupKey(path: filePath, inPath: path)].flatMap {
                    directVariantGroups.contains(ObjectIdentifier($0)) ? $0 : nil
                }

                if let variantGroup = variantGroup {
                    let fileReference = getLocalisedFileReference(path: filePath, inPath: path)
                    let localisationName = filePath.parent().lastComponentWithoutExtension
                    localizedChildPaths[ObjectIdentifier(fileReference)] = (filePath, localisationName)
                    if !variantGroup.children.contains(fileReference) {
                        if localisedDirectory == baseLocalisedDirectory {
                            variantGroup.children.insert(fileReference, at: 0)
                        } else {
                            variantGroup.children.append(fileReference)
                        }
                        setParentIfNeeded(variantGroup, of: fileReference)
                    }
                    if variantGroup.parent != nil || rootGroups.contains(variantGroup) {
                        try makePathRelative(for: fileReference, at: filePath, name: localisationName)
                    }
                    if !allSourceFiles.contains(where: { $0.fileReference === variantGroup }) {
                        allSourceFiles.append(generateSourceFile(
                            targetType: targetType,
                            targetSource: targetSource,
                            path: filePath,
                            fileReference: variantGroup,
                            buildPhases: buildPhases
                        ))
                    }
                } else {
                    filesWithoutBaseLocalisation[filePath.lastComponent, default: []].append(filePath)
                }
            }
        }

        // files that aren't in the base localisation get a variant group of their own
        for (_, filePaths) in filesWithoutBaseLocalisation.sorted(by: { $0.key < $1.key }) {
            // files with their own build phase, like an Info.plist, can't share a build file with other localisations
            let hasBuildPhase = filePaths.contains { buildPhases[$0] != nil }
            if !hasBuildPhase, let variantGroup = getVariantGroup(localisedFiles: filePaths, inPath: path) {
                groupChildren.append(variantGroup)
                allSourceFiles.append(generateSourceFile(targetType: targetType,
                                                         targetSource: targetSource,
                                                         path: filePaths[0],
                                                         fileReference: variantGroup,
                                                         buildPhases: buildPhases))
            } else {
                for filePath in filePaths {
                    let fileReference = getLocalisedFileReference(path: filePath, inPath: path)
                    if parentGroupByElement[ObjectIdentifier(fileReference)] == nil {
                        fileReference.name = filePath.lastComponent
                    }
                    groupChildren.append(fileReference)
                    allSourceFiles.append(generateSourceFile(targetType: targetType,
                                                             targetSource: targetSource,
                                                             path: filePath,
                                                             fileReference: fileReference,
                                                             buildPhases: buildPhases))
                }
            }
        }

        // A custom group may have moved all the children out of this file group.
        if targetType == .none, !isBaseGroup, groupChildren.isEmpty, !project.options.generateEmptyDirectories {
            return ([], [])
        }

        let group = getGroup(
            path: path,
            mergingChildren: groupChildren,
            createIntermediateGroups: createIntermediateGroups,
            hasCustomParent: hasCustomParent,
            isBaseGroup: isBaseGroup
        )
        // A custom `group:` replaces the intermediate groups. Creating them would claim the group's first parent.
        if createIntermediateGroups && !hasCustomParent && !isInsideCustomParent {
            createIntermediaGroups(for: group, at: path)
        }
        for child in group.children where child is PBXVariantGroup {
            recomputeVariantGroupChildrenPaths(in: child)
        }

        groups.insert(group, at: 0)
        return (allSourceFiles, groups)
    }

    /// creates source files
    private func getSourceFiles(targetType: PBXProductType, targetSource: TargetSource, buildPhases: [Path: BuildPhaseSpec]) throws -> [SourceFile] {

        // generate excluded paths
        let path = project.basePath + targetSource.path
        let excludePaths = getSourceMatches(targetSource: targetSource, patterns: targetSource.excludes)
        // generate included paths. Excluded paths will override this.
        let includePaths = targetSource.includes.isEmpty ? nil : getSourceMatches(targetSource: targetSource, patterns: targetSource.includes)

        let type = resolvedTargetSourceType(for: targetSource, at: path)

        let customParentGroups = (targetSource.group ?? "").split(separator: "/").map { String($0) }
        let hasCustomParent = !customParentGroups.isEmpty

        let createIntermediateGroups = targetSource.createIntermediateGroups ?? project.options.createIntermediateGroups

        var sourceFiles: [SourceFile] = []
        let sourceReference: PBXFileElement
        var sourcePath = path
        switch type {
        case .folder:
            let fileReference = getFileReference(
                path: path,
                inPath: basePath,
                name: targetSource.name ?? path.lastComponent,
                sourceTree: .sourceRoot,
                lastKnownFileType: "folder"
            )

            if !(createIntermediateGroups || hasCustomParent) || path.parent() == project.basePath {
                rootGroups.insert(fileReference)
            }

            let sourceFile = generateSourceFile(targetType: targetType, targetSource: targetSource, path: path, buildPhases: buildPhases)

            sourceFiles.append(sourceFile)
            sourceReference = fileReference
        case .file:
            let normalizedPath = path.simplifyingParentDirectoryReferences()
            let parentPath = normalizedPath.parent()
            let existingFileReference = fileReferencesByPath[normalizedPath.string.lowercased()]
            let isAlreadyPlainGroupChild = existingFileReference.map {
                !($0.parent is PBXVariantGroup) && parentGroupByElement[ObjectIdentifier($0)] != nil
            } ?? false

            if parentPath.extension == "lproj" && !isAlreadyPlainGroupChild {
                let locale = parentPath.lastComponentWithoutExtension
                let grandParentPath = parentPath.parent()
                knownRegions.insert(locale)

                let variantGroup: PBXVariantGroup
                if let existingVariantGroup = existingFileReference?.parent as? PBXVariantGroup {
                    variantGroup = existingVariantGroup
                } else {
                    let isNew = variantGroupsByPath[variantGroupKey(path: normalizedPath, inPath: grandParentPath)] == nil
                    variantGroup = getVariantGroup(path: normalizedPath, inPath: grandParentPath, name: targetSource.name)
                    if isNew {
                        directVariantGroups.insert(ObjectIdentifier(variantGroup))
                    }
                }
                let fileReference = getFileReference(path: normalizedPath, inPath: grandParentPath, name: locale)
                localizedChildPaths[ObjectIdentifier(fileReference)] = (normalizedPath, locale)

                if !variantGroup.children.contains(fileReference) {
                    variantGroup.children.append(fileReference)
                    setParentIfNeeded(variantGroup, of: fileReference)
                }

                let sourceFile = generateSourceFile(
                    targetType: targetType,
                    targetSource: targetSource,
                    path: normalizedPath,
                    fileReference: variantGroup,
                    buildPhases: buildPhases
                )
                sourceFiles.append(sourceFile)

                if parentGroupByElement[ObjectIdentifier(variantGroup)] == nil {
                    if hasCustomParent {
                        createParentGroups(customParentGroups, for: variantGroup)
                    } else if grandParentPath == project.basePath.simplifyingParentDirectoryReferences() {
                        rootGroups.insert(variantGroup)
                    } else {
                        let parentGroup = getGroup(
                            path: grandParentPath,
                            mergingChildren: [variantGroup],
                            createIntermediateGroups: createIntermediateGroups,
                            hasCustomParent: hasCustomParent,
                            isBaseGroup: true
                        )
                        if createIntermediateGroups {
                            createIntermediaGroups(for: parentGroup, at: grandParentPath)
                            try makePathRelative(for: parentGroup, at: grandParentPath)
                        }
                    }
                }
                try makePathRelative(for: fileReference, at: normalizedPath, name: locale)
                return sourceFiles
            }

            let fileReference = getFileReference(path: path, inPath: parentPath, name: targetSource.name)

            let sourceFile = generateSourceFile(targetType: targetType, targetSource: targetSource, path: path, buildPhases: buildPhases)

            if hasCustomParent {
                sourcePath = path
                sourceReference = fileReference
            } else if parentPath == project.basePath {
                sourcePath = path
                sourceReference = fileReference
                rootGroups.insert(fileReference)
            } else {
                let parentGroup = getGroup(
                    path: parentPath,
                    mergingChildren: [fileReference],
                    createIntermediateGroups: createIntermediateGroups,
                    hasCustomParent: hasCustomParent,
                    isBaseGroup: true
                )
                sourcePath = parentPath
                sourceReference = parentGroup
            }
            sourceFiles.append(sourceFile)

        case .group:
            if targetSource.optional && !path.exists {
                // This group is missing, so if's optional just return an empty array
                return []
            }

            let (groupSourceFiles, groups) = try getGroupSources(
                targetType: targetType,
                targetSource: targetSource,
                path: path,
                isBaseGroup: true,
                hasCustomParent: hasCustomParent,
                excludePaths: excludePaths,
                includePaths: includePaths.flatMap(SortedArray.init(_:)),
                buildPhases: buildPhases
            )

            let group = groups.first!
            if let name = targetSource.name {
                group.name = name
            }

            sourceFiles += groupSourceFiles
            sourceReference = group
        case .syncedFolder:

            let relativePath = (try? path.relativePath(from: basePath)) ?? path
            let resolvedExplicitFolders = resolveExplicitFolders(targetSource: targetSource)

            let syncedRootGroup: PBXFileSystemSynchronizedRootGroup
            if let existingGroup = syncedGroupsByPath[relativePath.string] {
                syncedRootGroup = existingGroup
                let newExplicitFolders = Set(syncedRootGroup.explicitFolders ?? [])
                    .union(resolvedExplicitFolders)
                    .sorted()
                syncedRootGroup.explicitFolders = newExplicitFolders
            } else {
                let name = targetSource.name ?? (relativePath.string != path.lastComponent ? path.lastComponent : nil)
                syncedRootGroup = PBXFileSystemSynchronizedRootGroup(
                    sourceTree: .group,
                    path: relativePath.string,
                    name: name,
                    explicitFileTypes: [:],
                    exceptions: [],
                    explicitFolders: resolvedExplicitFolders
                )
                addObject(syncedRootGroup)
                syncedGroupsByPath[relativePath.string] = syncedRootGroup
            }
            sourceReference = syncedRootGroup

            if syncedRootGroup.parent == nil, (!createIntermediateGroups && !hasCustomParent) || path.parent() == project.basePath {
                rootGroups.insert(syncedRootGroup)
            }

            let sourceFile = generateSourceFile(
                targetType: targetType,
                targetSource: targetSource,
                path: path,
                fileReference: syncedRootGroup,
                buildPhases: buildPhases
            )
            sourceFiles.append(sourceFile)
        }

        if hasCustomParent {
            createParentGroups(customParentGroups, for: sourceReference)
            if type != .folder {
                try makePathRelative(for: sourceReference, at: path, name: targetSource.name)
            }
        } else if createIntermediateGroups {
            createIntermediaGroups(for: sourceReference, at: sourcePath)
            if type != .folder {
                try makePathRelative(for: sourceReference, at: sourcePath, name: type == .syncedFolder ? targetSource.name : nil)
            }
        }

        return sourceFiles
    }

    /// Returns the resolved `SourceType` for a given `TargetSource`.
    ///
    /// While `TargetSource` declares `type`, its optional and in the event that the value is not defined then we must resolve a sensible default based on the path of the source.
    private func resolvedTargetSourceType(for targetSource: TargetSource, at path: Path) -> SourceType {
        if let chosenType = targetSource.type {
            return chosenType
        } else {
            if path.isFile || path.extension != nil {
                return .file
            } else if let sourceType = project.options.defaultSourceDirectoryType {
                return sourceType
            } else {
                return .group
            }
        }
    }

    private func createParentGroups(_ parentGroups: [String], for fileElement: PBXFileElement) {
        guard let parentName = parentGroups.last else {
            return
        }

        let parentPath = project.basePath + Path(parentGroups.joined(separator: "/"))
        let parentPathExists = parentPath.exists
        let parentGroupAlreadyExists = groupsByPath[parentPath] != nil

        let parentGroup = getGroup(
            path: parentPath,
            mergingChildren: [fileElement],
            createIntermediateGroups: false,
            hasCustomParent: false,
            isBaseGroup: parentGroups.count == 1
        )

        // As this path is a custom group, remove the path reference
        if !parentPathExists {
            parentGroup.name = String(parentName)
            parentGroup.path = nil
        }

        if !parentGroupAlreadyExists {
            createParentGroups(parentGroups.dropLast(), for: parentGroup)
        }
    }

    // Add groups for all parents recursively
    private func createIntermediaGroups(for fileElement: PBXFileElement, at path: Path) {

        let parentPath = path.parent()
        guard parentPath != project.basePath, parentPath != path else {
            // we've reached the top, or the root of the file system
            return
        }

        let hasParentGroup = groupsByPath[parentPath] != nil
        if !hasParentGroup {
            do {
                // if the path is a parent of the project base path (or if calculating that fails)
                // do not create a parent group
                // e.g. for project path foo/bar/baz
                //  - create foo/baz
                //  - create baz/
                //  - do not create foo
                let pathIsParentOfProject = try path.isParent(of: project.basePath)
                if pathIsParentOfProject { return }
            } catch {
                return
            }
        }
        let parentGroup = getGroup(
            path: parentPath,
            mergingChildren: [fileElement],
            createIntermediateGroups: true,
            hasCustomParent: false,
            isBaseGroup: false
        )

        if !hasParentGroup {
            createIntermediaGroups(for: parentGroup, at: parentPath)
        }
    }

    // Make the fileElement path and name relative to its parents aggregated paths, keeping a custom name if there is one
    private func makePathRelative(for fileElement: PBXFileElement, at path: Path, name: String? = nil) throws {
        // Elements anchored to SOURCE_ROOT must keep their path relative to SOURCE_ROOT, not parent groups.
        guard fileElement.sourceTree != .sourceRoot else { return }

        // This makes the fileElement path relative to its parent and not to the project. Xcode then rebuilds the actual
        // path for the file based on the hierarchy this fileElement lives in.
        var paths: [String] = []
        var element: PBXFileElement = fileElement
        while true {
            guard let parent = element.parent else { break }

            if let path = parent.path {
                paths.insert(path, at: 0)
            }

            element = parent
        }

        let completePath = (basePath) + Path(paths.joined(separator: "/"))
        let relativePath = try path.relativePath(from: completePath)
        let relativePathString = relativePath.string

        if relativePathString != fileElement.path {
            fileElement.path = relativePathString
            fileElement.name = name ?? relativePath.lastComponent
        }
    }

    private func findCurrentCoreDataModelVersionPath(using versionedModels: [Path]) -> Path? {
        // Find and parse the current version model stored in the .xccurrentversion file
        guard
            let versionPath = versionedModels.first(where: { $0.lastComponent == ".xccurrentversion" }),
            let data = try? versionPath.read(),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
            let versionString = plist["_XCCurrentVersionName"] as? String else {
            return nil
        }
        return versionedModels.first(where: { $0.lastComponent == versionString })
    }
}
