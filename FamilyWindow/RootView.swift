import SwiftUI

struct RootView: View {
    @StateObject private var signInBridge = SignInBridge()
    @ObservedObject private var faceIDOffNotice = FaceIDOffNotice.shared
    @ObservedObject private var faceIDOffer = FaceIDOffer.shared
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
    /// then the existing "fades on first paint + tiny delay, or splashMaxDuration max" behaviour.
    private let minimumSplashDuration: TimeInterval = 1.2
    private let pageReadyFadeDelay: TimeInterval = 0.25
    /// Real bug found while investigating a "sits on the brown background for ages" report:
    /// this used to be 8s — exactly WebContainerView.Coordinator's own first watchdog timeout.
    /// At that same mark, the watchdog kicks off its "one silent reload" (brief's own wording:
    /// meant to be invisible), but this timer was simultaneously forcing the splash away,
    /// uncovering that reload-in-progress WKWebView for however much longer the reload itself
    /// took — up to another 8s before the Coordinator's own second watchdog gives up and the
    /// real error screen appears. On a first-ever cold launch (slow WebContent
    /// process spin-up, cold network, no service worker cache yet — see README), 8s is exactly
    /// the kind of mark a slow-but-not-stuck load blows through routinely, so this was a
    /// reliably reproducible gap, not a rare race. Set safely above the Coordinator's own total
    /// worst case (8s initial watchdog + 8s post-reload watchdog = 16s) so this timer is a true
    /// last-resort deadlock backstop that should essentially never fire in normal operation —
    /// every real outcome (ready or failed) is already covered by onPageReady/onLoadFailure.
    ///
    /// Now 25s: WebContainerView.Coordinator's recovery ladder (reloadFromOrigin at ~6s, a
    /// brand-new WKWebView at ~12s, the error screen at ~20s) must always finish under the splash.
    private let splashMaxDuration: TimeInterval = 25
    private let fadeDuration: TimeInterval = 0.3

    @State private var showDebugSheet = false

    var body: some View {
        ZStack {
            WebContainerView(
                signInBridge: signInBridge,
                reloadTrigger: reloadTrigger,
                onPageReady: {
                    hasFailed = false
                    dismissSplash(after: pageReadyFadeDelay, reason: "app-rendered")
                },
                onLoadFailure: {
                    hasFailed = true
                    // A failure must reveal the error screen promptly (after the splash's own
                    // minimum display, not its full up-to-splashMaxDuration maximum) — found live
                    // while verifying this exact path: the error screen was already mounted
                    // underneath, just hidden by the splash.
                    dismissSplash(after: 0, reason: "load-failure")
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)

            // Brief: "keep [phase timings] in a ring buffer viewable in a hidden debug screen:
            // long-press the splash." Only on the splash and the error screen now — on the whole
            // ZStack it also swallowed long-presses meant for the page (photos, links). The same
            // timings now reach the server on their own (LaunchDiagnosticsUploader).
            if hasFailed {
                LoadErrorView(onRetry: retry)
                    .onLongPressGesture(minimumDuration: 1.5) { showDebugSheet = true }
            }

            // "Face ID is turned off for Family Window" (FaceIDOffNotice.swift) — over the page,
            // under the splash; never a silent fall-back to the passkey sheet.
            if faceIDOffNotice.isVisible {
                FaceIDOffBanner(notice: faceIDOffNotice)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(reduceMotion ? .identity : .move(edge: .top).combined(with: .opacity))
            }

            // "Sign in with Face ID next time?" (FaceIDOfferSheet.swift), right after a sign-in.
            if faceIDOffer.phase != .hidden {
                FaceIDOfferSheet(offer: faceIDOffer)
                    .transition(reduceMotion ? .identity : .opacity)
            }

            if showSplash {
                // A plain full-screen colour + centred glyph (SplashOverlayView ignores every
                // safe area) — checked against Jon's "terracotta band at the bottom" screenshot:
                // that band was the WKWebView's own background in its bottom content inset (see
                // WebContainerView.installFreshWebView), not this overlay sitting offset.
                SplashOverlayView()
                    .transition(reduceMotion ? .identity : .opacity)
                    .onLongPressGesture(minimumDuration: 1.5) { showDebugSheet = true }
            }
        }
        .sheet(isPresented: $showDebugSheet) {
            LaunchPhaseDebugView()
        }
        .onAppear {
            LaunchPhaseLog.mark("rootview-appeared")
            LaunchPhaseLog.mark("splash-shown")
            DispatchQueue.main.asyncAfter(deadline: .now() + splashMaxDuration) {
                if showSplash { LaunchPhaseLog.mark("splash-max-duration-elapsed") }
                dismissSplash(after: 0, reason: "max-duration")
            }
        }
    }

    /// `after` is how long the *caller* wants to wait (e.g. a tiny delay once the page has
    /// genuinely painted) — the actual wait is never less than what's left of
    /// `minimumSplashDuration` from `launchTime`, so the splash is never dismissed before it's
    /// had a real minimum chance to be seen, however fast the page loads.
    private func dismissSplash(after delay: TimeInterval, reason: String) {
        let elapsed = Date().timeIntervalSince(launchTime)
        let remainingMinimum = max(0, minimumSplashDuration - elapsed)
        let actualDelay = max(delay, remainingMinimum)
        DispatchQueue.main.asyncAfter(deadline: .now() + actualDelay) {
            guard showSplash else { return }
            LaunchPhaseLog.mark("splash-hidden", reason)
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
