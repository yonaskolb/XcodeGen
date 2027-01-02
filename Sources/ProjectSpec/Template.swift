import Foundation
import JSONUtilities

struct TemplateStructure {
    let baseKey: String
    let templatesKey: String
    let nameToReplace: String
}

extension Target {
    static func resolveTargetTemplates(jsonDictionary: JSONDictionary) -> JSONDictionary {
        resolveTemplates(jsonDictionary: jsonDictionary,
                         templateStructure: TemplateStructure(baseKey: "targets",
                                                              templatesKey: "targetTemplates",
                                                              nameToReplace: "target_name"))
    }
}

extension Scheme {
    static func resolveSchemeTemplates(jsonDictionary: JSONDictionary) -> JSONDictionary {
        resolveTemplates(jsonDictionary: jsonDictionary,
                         templateStructure: TemplateStructure(baseKey: "schemes",
                                                              templatesKey: "schemeTemplates",
                                                              nameToReplace: "scheme_name"))
    }
}

private func resolveTemplates(jsonDictionary: JSONDictionary, templateStructure: TemplateStructure) -> JSONDictionary {
    guard var baseDictionary: [String: JSONDictionary] = jsonDictionary[templateStructure.baseKey] as? [String: JSONDictionary] else {
        return jsonDictionary
    }

    let templatesDictionary: [String: JSONDictionary] = jsonDictionary[templateStructure.templatesKey] as? [String: JSONDictionary] ?? [:]

    // Recursively collects all nested template names of a given dictionary.
    func collectTemplates(of jsonDictionary: JSONDictionary,
                          into allTemplates: inout [String],
                          insertAt insertionIndex: inout Int) {
        guard let templates = jsonDictionary["templates"] as? [String] else {
            return
        }
        for template in templates where !allTemplates.contains(template) {
            guard let templateDictionary = templatesDictionary[template] else {
                continue
            }
            allTemplates.insert(template, at: insertionIndex)
            collectTemplates(of: templateDictionary, into: &allTemplates, insertAt: &insertionIndex)
            insertionIndex += 1
        }
    }

    for (referenceName, var reference) in baseDictionary {
        var templates: [String] = []
        var index: Int = 0
        collectTemplates(of: reference, into: &templates, insertAt: &index)
        if !templates.isEmpty {
            var mergedDictionary: JSONDictionary = [:]
            for template in templates {
                if let templateDictionary = templatesDictionary[template] {
                    mergedDictionary = removeEmptyTemplateAttributes(from: templateDictionary).merged(onto: mergedDictionary)
                }
            }
            reference = removeEmptyTemplateAttributes(from: reference).merged(onto: mergedDictionary)
            reference = reference.expand(variables: [templateStructure.nameToReplace: referenceName])

            if let templateAttributes = reference["templateAttributes"] as? JSONDictionary {
                reference = reference.expand(variables: templateAttributes.compactMapValues(parseTemplateAttribute))
            }
        }
        baseDictionary[referenceName] = reference
    }

    var jsonDictionary = jsonDictionary
    jsonDictionary[templateStructure.baseKey] = baseDictionary
    return jsonDictionary
}

/// An empty `templateAttributes:` is parsed as an empty string. Merging it would replace the attributes of the templates.
private func removeEmptyTemplateAttributes(from jsonDictionary: JSONDictionary) -> JSONDictionary {
    guard let templateAttributes = jsonDictionary["templateAttributes"], !(templateAttributes is JSONDictionary) else {
        return jsonDictionary
    }
    var jsonDictionary = jsonDictionary
    jsonDictionary["templateAttributes"] = nil
    return jsonDictionary
}

/// Unquoted numbers and booleans are converted to strings in the same way as build settings.
private func parseTemplateAttribute(_ value: Any) -> String? {
    if let string = value as? String {
        return string
    } else if let bool = parseBool(value) {
        return bool ? "YES" : "NO"
    } else if value is [Any] || value is JSONDictionary {
        return nil
    } else {
        return String(describing: value)
    }
}
