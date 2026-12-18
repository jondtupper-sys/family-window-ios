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
        if let seconds = ProcessInfo.processInfo.environment["FW_PREVIEW_SLOW_SEND"], let value = TimeInterval(seconds) {
            ShareSheetViewModel.debugPerItemDelay = value
        }
    }

    var body: some Scene {
        WindowGroup {
            PreviewRoot()
        }
    }
}

private struct PreviewRoot: View {
    @State private var attachments: [PendingAttachment]?
    @State private var errorText: String?

    var body: some View {
        Group {
            if let attachments {
                ShareSheetView(
                    attachments: attachments,
                    onDone: { print("[preview] onDone") },
                    onCancel: { print("[preview] onCancel") },
                    onOpenHostApp: { print("[preview] onOpenHostApp") },
                    debugAutoSendAfter: ProcessInfo.processInfo.environment["FW_PREVIEW_AUTOSEND"] == "1" ? 2 : nil,
                    debugPresetSearchText: ProcessInfo.processInfo.environment["FW_PREVIEW_SEARCH_TEXT"],
                    debugPresetSelectedNames: (ProcessInfo.processInfo.environment["FW_PREVIEW_PRESELECT"] ?? "")
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                )
            } else if let errorText {
                Text(errorText).foregroundStyle(.red).padding()
            } else {
                ProgressView("Signing in…")
            }
        }
        .task { await signInAndBuildAttachments() }
    }

    private func signInAndBuildAttachments() async {
        let env = ProcessInfo.processInfo.environment
        guard let username = env["FW_PREVIEW_USERNAME"], let password = env["FW_PREVIEW_PASSWORD"] else {
            errorText = "Set FW_PREVIEW_USERNAME / FW_PREVIEW_PASSWORD"
            return
        }
        do {
            let (cookie, csrfToken) = try await APIClient.login(username: username, password: password)
            let minted = try await APIClient.mintAppToken(sessionCookie: cookie, csrfToken: csrfToken, deviceName: "ShareSheetPreview")
            KeychainStore.save(minted)
            if env["FW_PREVIEW_REAL_ITEMPROVIDER"] == "1" {
                // Exercises PendingAttachment.load(from:) itself — the real NSItemProvider /
                // loadFileRepresentation path a Photos share actually uses — unlike the synthetic
                // memberwise-constructed attachment below, which every earlier verification pass
                // used and which never once touched this code at all. Confirms the
                // synchronous-copy-inside-the-completion-handler fix actually produces a valid,
                // durable file.
                guard let attachment = try await loadRealAttachment() else {
                    errorText = "PendingAttachment.load(from:) returned nil — see os_log"
                    return
                }
                attachments = [attachment]
                return
            }
            // Two, not one — so the thumbnail strip's remove (✕) affordance is actually visible
            // in a screenshot, not just present in code.
            attachments = try [makeTestAttachment(label: "Test Photo 1"), makeTestAttachment(label: "Test Photo 2")]
        } catch {
            errorText = "\(error)"
        }
    }

    /// Builds a real file-backed NSItemProvider — the same `loadFileRepresentation` temp-file
    /// contract a Photos-sourced provider uses (the mechanism the synchronous-copy fix is about,
    /// regardless of which app supplied the provider) — then runs it through the real
    /// `PendingAttachment.load(from:)`, not a shortcut around it. A real photo was also added to
    /// this Simulator's library via `xcrun simctl addmedia` for this verification pass; a full
    /// PHAsset -> NSItemProvider conversion needs Photos-library authorization plumbing this
    /// QA-only harness doesn't carry, so this generates an equivalent file directly instead —
    /// the temp-file race being tested lives entirely inside NSItemProvider/
    /// loadFileRepresentation's own contract, identical either way.
    private func loadRealAttachment() async throws -> PendingAttachment? {
        let sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent("real-item-provider-source.jpg")
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            try FileManager.default.removeItem(at: sourceURL)
        }
        let size = CGSize(width: 800, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor(GoldenHour.accent).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
        try image.jpegData(compressionQuality: 0.9)?.write(to: sourceURL)
        guard let provider = NSItemProvider(contentsOf: sourceURL) else { return nil }
        return await PendingAttachment.load(from: provider)
    }

    /// A small generated JPEG standing in for a real Photos-app selection — no bundled asset
    /// needed, and no EXIF (this target's job is the compose UI, not EXIF parsing, which
    /// PendingAttachment.load already covers for the real extension).
    private func makeTestAttachment(label: String) throws -> PendingAttachment {
        let size = CGSize(width: 600, height: 400)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            UIColor(GoldenHour.accent).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 36),
                .foregroundColor: UIColor.white,
            ]
            let textSize = label.size(withAttributes: attrs)
            label.draw(
                at: CGPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2),
                withAttributes: attrs
            )
        }
        guard let data = image.jpegData(compressionQuality: 0.9) else {
            throw APIError.invalidResponse
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(label.replacingOccurrences(of: " ", with: "-")).jpg")
        try data.write(to: url)
        return PendingAttachment(
            fileURL: url,
            filename: url.lastPathComponent,
            mimeType: "image/jpeg",
            isVideo: false,
            suggestedEventDate: .day(year: 2026, month: 12, day: 17),
            suggestedPlace: "Harpenden"
        )
    }
}
