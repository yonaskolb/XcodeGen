import Foundation
import PathKit
import ProjectSpec

public class InfoPlistGenerator {

    /**
     Default info plist attributes taken from:
     /Applications/Xcode.app/Contents/Developer/Library/Xcode/Templates/Project Templates/Base/Base_DefinitionsInfoPlist.xctemplate/TemplateInfo.plist
     */
    private func generateDefaultInfoPlist(for target: Target) -> [String: Any] {
        var dictionary: [String: Any] = [:]
        dictionary["CFBundleIdentifier"] = "$(PRODUCT_BUNDLE_IDENTIFIER)"
        dictionary["CFBundleInfoDictionaryVersion"] = "6.0"

        dictionary["CFBundleName"] = "$(PRODUCT_NAME)"
        dictionary["CFBundleDevelopmentRegion"] = "$(DEVELOPMENT_LANGUAGE)"
        dictionary["CFBundleShortVersionString"] = "1.0"
        dictionary["CFBundleVersion"] = "1"

        // Bundles should not contain any CFBundleExecutable otherwise they will be rejected when uploading.
        if target.type != .bundle {
            dictionary["CFBundleExecutable"] = "$(EXECUTABLE_NAME)"
        }

        return dictionary
    }

    public func generateProperties(for target: Target) -> [String: Any] {
        var targetInfoPlist = generateDefaultInfoPlist(for: target)
        // Matches the PRODUCT_BUNDLE_PACKAGE_TYPE build setting that Xcode uses for each product type
        switch target.type.fileExtension {
        case "app":
            targetInfoPlist["CFBundlePackageType"] = "APPL"
        case "framework":
            targetInfoPlist["CFBundlePackageType"] = "FMWK"
        case "bundle", "xctest":
            targetInfoPlist["CFBundlePackageType"] = "BNDL"
        case "appex", "xpc":
            targetInfoPlist["CFBundlePackageType"] = "XPC!"
        case "systemextension":
            targetInfoPlist["CFBundlePackageType"] = "SYSX"
        case "dext":
            targetInfoPlist["CFBundlePackageType"] = "DEXT"
        default: break
        }
        return targetInfoPlist
    }
}
