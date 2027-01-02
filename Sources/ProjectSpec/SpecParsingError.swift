import Foundation

public enum SpecParsingError: Error, CustomStringConvertible {
    case unknownTargetType(String)
    case missingTargetType(String)
    case missingTargetPlistPath(target: String, key: String)
    case unknownTargetPlatform(String)
    case invalidDependency([String: Any])
    case unknownPackageRequirement([String: Any])
    case invalidSourceBuildPhase(String)
    case invalidTargetReference(String)
    case invalidTargetPlatformAsArray
    case invalidVersion(String)
    case unknownBreakpointType(String)
    case unknownBreakpointScope(String)
    case unknownBreakpointStopOnStyle(String)
    case unknownBreakpointActionType(String)
    case unknownBreakpointActionConveyanceType(String)
    case unknownBreakpointActionSoundName(String)
    case invalidConfigsMappingFormat(keys: Set<String>)

    public var description: String {
        switch self {
        case let .unknownTargetType(type):
            return "Unknown Target type: \(type)"
        case let .missingTargetType(target):
            return "Missing Target type: \(target) needs a type, or a legacy toolPath to be a legacy target"
        case let .missingTargetPlistPath(target, key):
            return "Missing Target \(key) path: \(target) has \"\(key)\" without a \"path\""
        case let .unknownTargetPlatform(platform):
            return "Unknown Target platform: \(platform)"
        case let .invalidDependency(dependency):
            return "Unknown Target dependency: \(dependency)"
        case let .invalidSourceBuildPhase(error):
            return "Invalid Source Build Phase: \(error)"
        case let .invalidTargetReference(targetReference):
            return "Invalid Target Reference Syntax: \(targetReference)"
        case .invalidTargetPlatformAsArray:
            return "Invalid Target platform: Array not allowed with supported destinations"
        case let .invalidVersion(version):
            return "Invalid version: \(version)"
        case let .unknownPackageRequirement(package):
            return "Unknown package requirement: \(package)"
        case let .unknownBreakpointType(type):
            return "Unknown Breakpoint type: \(type)"
        case let .unknownBreakpointScope(scope):
            return "Unknown Breakpoint scope: \(scope)"
        case let .unknownBreakpointStopOnStyle(stopOnStyle):
            return "Unknown Breakpoint stopOnStyle: \(stopOnStyle)"
        case let .unknownBreakpointActionType(type):
            return "Unknown Breakpoint Action type: \(type)"
        case let .unknownBreakpointActionConveyanceType(type):
            return "Unknown Breakpoint Action conveyance type: \(type)"
        case let .unknownBreakpointActionSoundName(name):
            return "Unknown Breakpoint Action sound name: \(name)"
        case let .invalidConfigsMappingFormat(keys):
            return "Invalid format: The value for \"\(keys.sorted().joined(separator: ", "))\" in `configs` must be mapping format"
        }
    }
}
