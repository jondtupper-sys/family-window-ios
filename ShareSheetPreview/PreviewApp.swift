import SwiftUI
import UIKit

/// QA-only harness, never shipped (not referenced by the FamilyWindow app's own scheme/archive —
/// see the README's "ShareSheetPreview" section). Exists because a real Share Extension can only
/// be reached by tapping through the Photos app's own share sheet, which needs real touch input;
/// this target exercises the *exact same* ShareSheetView/ShareSheetViewModel/PendingAttachment
/// code (plain source sharing, not a copy) against a real API, headlessly, by logging in directly
/// instead of through a WKWebView.
///
/// Controlled entirely by environment variables so one `simctl launch` can drive it:
///   FW_API_BASE_URL         e.g. http://127.0.0.1:8580 (required)
///   FW_PREVIEW_USERNAME     e.g. kathryn (required)
///   FW_PREVIEW_PASSWORD     e.g. kathryn-frame-2026 (required)
///   FW_PREVIEW_AUTOSEND     "1" to automatically send 2s after the compose screen appears
@main
struct PreviewApp: App {
    init() {
        if let override = ProcessInfo.processInfo.environment["FW_API_BASE_URL"], let url = URL(string: override) {
            AppConfig.setBaseURLOverride(url)
        }
    }

    var body: some Scene {
        WindowGroup {
            PreviewRoot()
        }
    }
}

private struct PreviewRoot: View {
    @State private var attachment: PendingAttachment?
    @State private var errorText: String?

    var body: some View {
        Group {
            if let attachment {
                ShareSheetView(
                    attachments: [attachment],
                    onDone: { print("[preview] onDone") },
                    onCancel: { print("[preview] onCancel") },
                    onOpenHostApp: { print("[preview] onOpenHostApp") },
                    debugAutoSendAfter: ProcessInfo.processInfo.environment["FW_PREVIEW_AUTOSEND"] == "1" ? 2 : nil
                )
            } else if let errorText {
                Text(errorText).foregroundStyle(.red).padding()
            } else {
                ProgressView("Signing in…")
            }
        }
        .task { await signInAndBuildAttachment() }
    }

    private func signInAndBuildAttachment() async {
        let env = ProcessInfo.processInfo.environment
        guard let username = env["FW_PREVIEW_USERNAME"], let password = env["FW_PREVIEW_PASSWORD"] else {
            errorText = "Set FW_PREVIEW_USERNAME / FW_PREVIEW_PASSWORD"
            return
        }
        do {
            let (cookie, csrfToken) = try await APIClient.login(username: username, password: password)
            let minted = try await APIClient.mintAppToken(sessionCookie: cookie, csrfToken: csrfToken, deviceName: "ShareSheetPreview")
            KeychainStore.save(minted)
            attachment = try makeTestAttachment()
        } catch {
            errorText = "\(error)"
        }
    }

    /// A small generated JPEG standing in for a real Photos-app selection — no bundled asset
    /// needed, and no EXIF (this target's job is the compose UI, not EXIF parsing, which
    /// PendingAttachment.load already covers for the real extension).
    private func makeTestAttachment() throws -> PendingAttachment {
        let size = CGSize(width: 600, height: 400)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor(GoldenHour.terracotta).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let text = "Test Photo"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 36),
                .foregroundColor: UIColor.white,
            ]
            let textSize = text.size(withAttributes: attrs)
            text.draw(
                at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                withAttributes: attrs
            )
        }
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            throw APIError.invalidResponse
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("preview-test-photo.jpg")
        try data.write(to: url)
        return PendingAttachment(
            fileURL: url,
            filename: "preview-test-photo.jpg",
            mimeType: "image/jpeg",
            isVideo: false,
            suggestedEventDate: .day(year: 2026, month: 12, day: 17),
            suggestedPlace: "Harpenden"
        )
    }
}
