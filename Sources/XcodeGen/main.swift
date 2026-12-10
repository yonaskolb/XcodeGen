import Foundation
import ProjectSpec
import XcodeGenCLI
import Version

let version = Version("2.49.1")
let cli = XcodeGenCLI(version: version)
cli.execute()
