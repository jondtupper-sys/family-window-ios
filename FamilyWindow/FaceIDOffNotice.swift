import SwiftUI
import UIKit

/// "Face ID is turned off for Family Window" — shown when iOS answers -6 (biometryNotAvailable) on
/// a Face ID phone, which means the app's own Face ID switch is off (Settings › Apps › Family Window
/// › Face ID) — usually because "Don't Allow" was tapped on the one-time prompt. Real-device bug
/// (2026-12-19): that answer used to be swallowed, so every sign-in quietly skipped Face ID and
/// nobody could tell why. Now it's always said out loud, with a button straight to the switch.
///
/// Native (a banner over the web view, RootView) rather than drawn by the page: it can appear on
/// any screen, and needs no web deploy to stay in step with the app.
@MainActor
final class FaceIDOffNotice: ObservableObject {
    static let shared = FaceIDOffNotice()

    @Published private(set) var isVisible = false

    func show(context: String) {
        guard !isVisible else { return }
        isVisible = true
        LaunchPhaseLog.mark("faceid-denied-notice-shown", context)
    }

    func dismiss() {
        isVisible = false
    }

    func openSettings() {
        dismiss()
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

struct FaceIDOffBanner: View {
    @ObservedObject var notice: FaceIDOffNotice

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "faceid")
                    .font(.title2)
                    .foregroundStyle(GoldenHour.accent)
                    .accessibilityHidden(true)
                Text("Face ID is turned off for Family Window. Turn it on in Settings › Apps › Family Window › Face ID.")
                    .font(.body)
                    .foregroundStyle(GoldenHour.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    notice.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(GoldenHour.muted)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            Button {
                notice.openSettings()
            } label: {
                Text("Open Settings")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(GoldenHour.onAccent)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(GoldenHour.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(GoldenHour.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(GoldenHour.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }
}
