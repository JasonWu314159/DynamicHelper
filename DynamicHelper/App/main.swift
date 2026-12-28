import SwiftUI

if let status = AgentActivityCLI.run(Array(CommandLine.arguments.dropFirst())) {
    exit(status)
}
DynamicHelperApp.main()
