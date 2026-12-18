import SwiftUI

struct RootView: View {
    @StateObject private var signInBridge = SignInBridge()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var hasFailed = false
    @State private var showSplash = true
    @State private var reloadTrigger = 0
    /// Captured once, as this State's storage is created — tied to this View's identity, which
    /// for the single root view of a single-scene app matches the process's cold-launch moment,
    /// not any later scenePhase change. `showSplash` only ever goes true -> false and nothing
    /// here ever sets it back to true, so a warm resume (backgrounding/foregrounding) can never
    /// show the splash again — it was never re-armed, not specially suppressed.
    @State private var launchTime = Date()

    /// Brief (after the first cut faded too fast on a real device to ever be seen): a minimum
    /// ~1.2s on screen, every cold launch, regardless of how fast the page actually loads —
    /// then the existing "fades on first paint + tiny delay, or 8s max" behaviour.
    private let minimumSplashDuration: TimeInterval = 1.2
    private let pageReadyFadeDelay: TimeInterval = 0.25
    private let splashMaxDuration: TimeInterval = 8
    private let fadeDuration: TimeInterval = 0.3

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
                    // A failure must reveal the error screen promptly (after the splash's own
                    // minimum display, not its full up-to-8s maximum) — found live while
                    // verifying this exact path: the error screen was already mounted
                    // underneath, just hidden by the splash.
                    dismissSplash(after: 0)
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)

            if hasFailed {
                LoadErrorView(onRetry: retry)
            }

            if showSplash {
                SplashOverlayView()
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + splashMaxDuration) {
                dismissSplash(after: 0)
            }
        }
    }

    /// `after` is how long the *caller* wants to wait (e.g. a tiny delay once the page has
    /// genuinely painted) — the actual wait is never less than what's left of
    /// `minimumSplashDuration` from `launchTime`, so the splash is never dismissed before it's
    /// had a real minimum chance to be seen, however fast the page loads.
    private func dismissSplash(after delay: TimeInterval) {
        let elapsed = Date().timeIntervalSince(launchTime)
        let remainingMinimum = max(0, minimumSplashDuration - elapsed)
        let actualDelay = max(delay, remainingMinimum)
        DispatchQueue.main.asyncAfter(deadline: .now() + actualDelay) {
            guard showSplash else { return }
            if reduceMotion {
                showSplash = false
            } else {
                withAnimation(.easeOut(duration: fadeDuration)) { showSplash = false }
            }
        }
    }

    private func retry() {
        hasFailed = false
        reloadTrigger += 1
    }
}
