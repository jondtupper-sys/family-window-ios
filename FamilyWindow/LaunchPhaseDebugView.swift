import SwiftUI

/// Hidden debug screen (brief: "a long-press the splash or add a ?fwdebug route") — reachable by
/// long-pressing anywhere in RootView, including on the error screen, so it's still there after a
/// slow/stuck launch rather than only during the few seconds the splash itself is up. Plain text,
/// selectable, so Jon can copy/paste the timings straight into a message.
struct LaunchPhaseDebugView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                Text(LaunchPhaseLog.summaryText())
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Launch timings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
