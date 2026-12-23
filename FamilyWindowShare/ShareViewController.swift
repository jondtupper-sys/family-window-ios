import SwiftUI
import UIKit

/// The Share Extension's actual entry point — `NSExtensionPrincipalClass` in project.yml's
/// `NSExtension` block points here. Does nothing but load the shared items into
/// `PendingAttachment`s and host the real UI (`ShareSheetView`) as a SwiftUI child; all of the
/// brief's "compact SwiftUI sheet in Golden Hour styling" lives there, not in this UIKit shell.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(GoldenHour.bg)
        Task { await loadAttachments() }
    }

    private func loadAttachments() async {
        let extensionItems = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = extensionItems.flatMap { $0.attachments ?? [] }
        var attachments: [PendingAttachment] = []
        for provider in providers {
            if let attachment = await PendingAttachment.load(from: provider) {
                attachments.append(attachment)
            }
        }
        if providers.isEmpty {
            ShareDiagnostics.log.error("extensionContext had no NSItemProvider attachments at all")
        } else if attachments.isEmpty {
            // Every provider failed to load (see PendingAttachment's own os_log for exactly
            // why) — Send would otherwise just sit disabled with zero explanation, which reads
            // identically to "nothing happens" from the person using it.
            ShareDiagnostics.log.error("all \(providers.count) attachment(s) failed to load — see earlier PendingAttachment errors")
        }
        // Too-long videos stop here, before anything uploads (the frame's 3-minute limit,
        // ShareVideoLimit); everything else shared alongside them still goes.
        let (accepted, tooLong) = ShareVideoLimit.partition(attachments, isVideo: { $0.isVideo }, duration: { $0.durationSeconds })
        if !tooLong.isEmpty {
            ShareDiagnostics.log.info("left out \(tooLong.count) video(s) over the length limit")
        }
        presentShareSheet(with: accepted, tooLongMessages: tooLong)
    }

    private func presentShareSheet(with attachments: [PendingAttachment], tooLongMessages: [String]) {
        let shareView = ShareSheetView(
            attachments: attachments,
            tooLongMessages: tooLongMessages,
            onDone: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil)
            },
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(withError: NSError(domain: "uk.co.tuppernet.familywindow.share", code: -1))
            },
            onOpenHostApp: { [weak self] in
                // UIApplication.shared is unavailable in app extensions — NSExtensionContext's
                // own open(_:completionHandler:) is the sanctioned way for a Share Extension to
                // ask the host app to open a URL (here, the container app's custom scheme).
                guard let url = URL(string: "familywindow://open") else { return }
                self?.extensionContext?.open(url, completionHandler: nil)
            }
        )
        let hosting = UIHostingController(rootView: shareView)
        hosting.view.backgroundColor = .clear
        addChild(hosting)
        view.addSubview(hosting.view)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        hosting.didMove(toParent: self)
    }
}
