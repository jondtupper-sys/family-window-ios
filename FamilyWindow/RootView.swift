import SwiftUI

struct RootView: View {
    @StateObject private var signInBridge = SignInBridge()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var hasFailed = false
    @State private var showSplash = true
    @State private var reloadTrigger = 0

    /// Brief: "fades out (~300ms) as soon as the web view's first navigation finishes and the
    /// page has painted (didFinish plus a tiny delay), or after an 8s maximum."
    private let pageReadyFadeDelay: TimeInterval = 0.25
    private let splashMaxDuration: TimeInterval = 8

    var body: some View {
        ZStack {
            WebContainerView(
                signInBridge: signInBridge,
                reloadTrigger: reloadTrigger,
                onPageReady: {
                    hasFailed = false
                    dismissSplash(after: pageReadyFadeDelay)
                },
                onLoadFailure: {
                    hasFailed = true
                    // A failure must reveal the error screen promptly, not sit behind the splash
                    // for the rest of its up-to-8s maximum — found live while verifying this
                    // exact path (screenshotted 2s into a deliberately unreachable load: the
                    // error screen was already mounted underneath, just hidden by the splash).
                    dismissSplash(after: 0)
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)

            if hasFailed {
                LoadErrorView(onRetry: retry)
            }

            if showSplash {
                SplashOverlayView()
                    .transition(.opacity)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + splashMaxDuration) {
                dismissSplash(after: 0)
            }
        }
    }

    private func dismissSplash(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard showSplash else { return }
            if reduceMotion {
                showSplash = false
            } else {
                withAnimation(.easeOut(duration: 0.3)) { showSplash = false }
            }
        }
    }

    private func retry() {
        hasFailed = false
        reloadTrigger += 1
    }
}
