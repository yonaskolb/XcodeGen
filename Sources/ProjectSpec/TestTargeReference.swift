import Foundation
import JSONUtilities

public struct TestableTargetReference: Hashable {
    public var name: String
    public var location: Location
    
    public var targetReference: TargetReference {
        switch location {
        case .local:
            return TargetReference(name: name, location: .local)
        case .project(let projectName):
            return TargetReference(name: name, location: .project(projectName))
        case .package:
            fatalError("Package target is only available for testable")
        }
    }

    public enum Location: Hashable {
        case local
        case project(String)
        case package(String)
    }

    public init(name: String, location: Location) {
        self.name = name
        self.location = location
    }
}

extension TestableTargetReference {
    public init(_ string: String) throws {
        let paths = string.split(separator: "/", omittingEmptySubsequences: false)
        switch paths.count {
        case 2 where !paths[0].isEmpty && !paths[1].isEmpty:
            location = .project(String(paths[0]))
            name = String(paths[1])
        case 1 where !paths[0].isEmpty:
            location = .local
            name = String(paths[0])
        default:
            throw SpecParsingError.invalidTargetReference(string)
        }
    }

    public init(project: String) throws {
        let paths = project.split(separator: "/", omittingEmptySubsequences: false)
        guard paths.count == 2, !paths[0].isEmpty, !paths[1].isEmpty else {
            throw SpecParsingError.invalidTargetReference(project)
        }
        location = .project(String(paths[0]))
        name = String(paths[1])
    }

    public init(package: String) throws {
        let paths = package.split(separator: "/", omittingEmptySubsequences: false)
        switch paths.count {
        case 1 where !paths[0].isEmpty:
            location = .package(String(paths[0]))
            name = String(paths[0])
        case 2 where !paths[0].isEmpty && !paths[1].isEmpty:
            location = .package(String(paths[0]))
            name = String(paths[1])
        default:
            throw SpecParsingError.invalidTargetReference(package)
        }
    }

    public static func local(_ name: String) -> TestableTargetReference {
        TestableTargetReference(name: name, location: .local)
    }

    public static func project(_ name: String) -> TestableTargetReference {
        try! TestableTargetReference(project: name)
    }

    public static func package(_ name: String) -> TestableTargetReference {
        try! TestableTargetReference(package: name)
    }
}

extension TestableTargetReference: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) {
        try! self.init(value)
    }
}

extension TestableTargetReference: CustomStringConvertible {
    public var reference: String {
        switch location {
        case .local: return name
        case .project(let root), .package(let root):
            return "\(root)/\(name)"
        }
    }

    public var description: String {
        reference
    }
}

extension TestableTargetReference: JSONObjectConvertible {

    public init(jsonDictionary: JSONDictionary) throws {
        if let project: String = jsonDictionary.json(atKeyPath: "project") {
            try self.init(project: project)
        } else if let package: String = jsonDictionary.json(atKeyPath: "package") {
            try self.init(package: package)
        } else {
            let local: String = try jsonDictionary.json(atKeyPath: "local")
            guard !local.isEmpty else {
                throw SpecParsingError.invalidTargetReference(local)
            }
            self.init(name: local, location: .local)
        }
    }
}

extension TestableTargetReference: JSONEncodable {
    public func toJSONValue() -> Any {
        var dictionary: JSONDictionary = [:]
        switch self.location {
        case .package(let packageName):
            dictionary["package"] = "\(packageName)/\(name)"
        case .project(let projectName):
            dictionary["project"] = "\(projectName)/\(name)"
        case .local:
            dictionary["local"] = name
        }
        return dictionary
    }
}
