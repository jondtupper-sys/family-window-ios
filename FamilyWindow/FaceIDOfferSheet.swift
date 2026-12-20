import SwiftUI
import UIKit

/// "Sign in with Face ID next time?" — offered right after a sign-in on a phone with no device
/// sign-in key (Jon, 2026-12-20: "I don't want them to go through the menu and Security. As easy as
/// possible."). DeviceSignIn decides when (FaceIDOfferPolicy) and runs the actual enrol; this is
/// only the card and the person's answer.
///
/// An overlay card rather than a SwiftUI `.sheet`: a presented sheet would sit on the root view
/// controller, which the photo picker and the passkey ceremony present from.
@MainActor
final class FaceIDOffer: ObservableObject {
    static let shared = FaceIDOffer()

    enum Phase: Equatable {
        case hidden
        case asking
        /// "Turn on Face ID" tapped: Apple's permission prompt / Face ID / the key being stored.
        case working
        /// "Face ID is on ✓", briefly, then hidden.
        case confirmed
    }

    @Published private(set) var phase: Phase = .hidden
    private var continuation: CheckedContinuation<Bool, Never>?

    /// Shows the card and waits. True = "Turn on Face ID" (the card stays up, busy, until
    /// `confirmThenDismiss` or `dismiss`); false = "Not now" (the card is already gone).
    func ask() async -> Bool {
        continuation?.resume(returning: false)
        phase = .asking
        return await withCheckedContinuation { continuation = $0 }
    }

    func choose(turnOn: Bool) {
        guard phase == .asking else { return }
        phase = turnOn ? .working : .hidden
        continuation?.resume(returning: turnOn)
        continuation = nil
    }

    func confirmThenDismiss() {
        phase = .confirmed
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if self?.phase == .confirmed { self?.phase = .hidden }
        }
    }

    func dismiss() {
        continuation?.resume(returning: false)
        continuation = nil
        phase = .hidden
    }
}

struct FaceIDOfferSheet: View {
    @ObservedObject var offer: FaceIDOffer

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.3)
                .ignoresSafeArea()
                .accessibilityHidden(true)

            VStack(spacing: 14) {
                Image(systemName: offer.phase == .confirmed ? "checkmark.circle.fill" : "faceid")
                    .font(.system(size: 52, weight: .regular))
                    .foregroundStyle(GoldenHour.accent)
                    .padding(.top, 6)
                    .accessibilityHidden(true)

                if offer.phase == .confirmed {
                    Text("Face ID is on ✓")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(GoldenHour.ink)
                        .padding(.bottom, 10)
                } else {
                    Text("Sign in with Face ID next time?")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(GoldenHour.ink)
                        .multilineTextAlignment(.center)
                    Text("Just look at your phone to open Family Window — no passwords.")
                        .font(.body)
                        .foregroundStyle(GoldenHour.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        offer.choose(turnOn: true)
                    } label: {
                        HStack(spacing: 8) {
                            if offer.phase == .working { ProgressView().tint(GoldenHour.onAccent) }
                            Text(offer.phase == .working ? "Turning on…" : "Turn on Face ID")
                        }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(GoldenHour.onAccent)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(GoldenHour.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(offer.phase == .working)
                    .padding(.top, 4)

                    Button {
                        offer.choose(turnOn: false)
                    } label: {
                        Text("Not now")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(GoldenHour.accentDark)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(offer.phase == .working)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: 520)
            .background(GoldenHour.card)
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).stroke(GoldenHour.border, lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }
}
