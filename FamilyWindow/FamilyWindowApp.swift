import SwiftUI

@main
struct FamilyWindowApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        LaunchPhaseLog.mark("app-init", LaunchPhaseLog.firstLaunchAfterInstall ? "first-launch-after-install" : "relaunch")
        // Brief: "the app POSTs its launch-phase ring buffer ... on every cold launch, ~20s after
        // launch" — the real-device timings the Simulator never reproduces.
        LaunchDiagnosticsUploader.scheduleColdLaunchUpload()
        // Off the main thread: nothing Keychain-shaped may delay the first frame on a first
        // launch. Removes the stale remembered passkey id earlier builds left behind (it survives
        // deleting the app) — see NativePasskeyAuth.run for the bug it caused.
        Task.detached(priority: .utility) {
            let hadStaleId = KeychainStore.loadRememberedPasskeyCredentialId() != nil
            if hadStaleId { KeychainStore.clearRememberedPasskeyCredentialId() }
            await MainActor.run { LaunchPhaseLog.mark("remembered-passkey-id", hadStaleId ? "stale-id-cleared" : "none") }
        }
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
