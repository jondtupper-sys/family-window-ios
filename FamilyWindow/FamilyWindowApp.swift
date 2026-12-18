import SwiftUI

@main
struct FamilyWindowApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        LaunchPhaseLog.mark("app-init")
        // Debug/simulator convenience only:
        //   SIMCTL_CHILD_FW_API_BASE_URL=http://127.0.0.1:8580 xcrun simctl launch booted <bundle id>
        // `simctl` forwards any SIMCTL_CHILD_*-prefixed env var to the launched process with that
        // prefix stripped, which is how this reaches ProcessInfo here. Persists the override into
        // the shared App Group container (AppConfig.swift) so the Share Extension picks up the
        // same local API — never touches the committed production default otherwise.
        if let override = ProcessInfo.processInfo.environment["FW_API_BASE_URL"], let url = URL(string: override) {
            AppConfig.setBaseURLOverride(url)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
