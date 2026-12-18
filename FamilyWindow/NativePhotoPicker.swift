import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Brief: "A native photo picker (skips the iOS 'Photo Library / Take Photo / Choose Files'
/// menu)". `PHPickerViewController` needs no Photo Library privacy permission at all (it runs
/// out-of-process) — unlike the old `UIImagePickerController`/direct `PHAsset` APIs, so there's
/// no new Info.plist usage description for this.
@MainActor
final class NativePhotoPicker: NSObject {
    struct PickedItem {
        var id: String
        var fileURL: URL
        var name: String
        var mime: String
        var isVideo: Bool
        var size: Int
        var eventDate: EventDate
        var lat: Double?
        var lon: Double?
    }

    enum Outcome {
        /// `failedCount`: chosen items that couldn't be copied out (e.g. an iCloud-only original
        /// that failed to download) — reported to the page so it can say so, never silently lost.
        case picked([PickedItem], failedCount: Int)
        case cancelled
    }

    /// The page asks for `max`; PHPicker needs >= 1 (0 means "unlimited"), and the web's share
    /// flow takes at most 20 at once (the Share Extension's own activation limit).
    static func clampedLimit(_ requested: Int) -> Int {
        min(max(requested, 1), 20)
    }

    private var continuation: CheckedContinuation<Outcome, Never>?

    func present(max: Int, from presenter: UIViewController) async -> Outcome {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = Self.clampedLimit(max)
        config.filter = .any(of: [.images, .videos])
        // Numbered badges in tap order, and results returned in that same order — not the
        // default (`.default` shows plain checkmarks); the share flow keeps this order.
        config.selection = .ordered

        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self

        var top = presenter
        while let presented = top.presentedViewController {
            top = presented
        }

        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            top.present(picker, animated: true)
        }
    }

    private static func load(result: PHPickerResult) async -> PickedItem? {
        let provider = result.itemProvider
        guard let (typeId, isVideo) = ItemProviderFileCopy.imageOrMovieType(for: provider) else { return nil }
        guard let fileURL = await ItemProviderFileCopy.copy(from: provider, typeId: typeId, isVideo: isVideo) else { return nil }
        let mime = UTType(filenameExtension: fileURL.pathExtension)?.preferredMIMEType ?? (isVideo ? "video/quicktime" : "image/jpeg")

        var eventDate = EventDate.none
        var lat: Double?
        var lon: Double?
        if !isVideo {
            let exif = PhotoExif.read(at: fileURL)
            eventDate = exif.eventDate
            lat = exif.lat
            lon = exif.lon
        }

        let size = ((try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.intValue ?? 0
        return PickedItem(
            id: UUID().uuidString,
            fileURL: fileURL,
            name: fileURL.lastPathComponent,
            mime: mime,
            isVideo: isVideo,
            size: size,
            eventDate: eventDate,
            lat: lat,
            lon: lon
        )
    }
}

extension NativePhotoPicker: PHPickerViewControllerDelegate {
    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in
            picker.dismiss(animated: true)
            guard !results.isEmpty else {
                self.continuation?.resume(returning: .cancelled)
                self.continuation = nil
                return
            }
            var items: [PickedItem] = []
            var failed = 0
            for result in results {
                if let item = await Self.load(result: result) {
                    items.append(item)
                } else {
                    failed += 1
                }
            }
            self.continuation?.resume(returning: .picked(items, failedCount: failed))
            self.continuation = nil
        }
    }
}
