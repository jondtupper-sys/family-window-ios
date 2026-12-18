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
        var eventDate: EventDate
        var lat: Double?
        var lon: Double?
    }

    enum Outcome {
        case picked([PickedItem])
        case cancelled
    }

    private var continuation: CheckedContinuation<Outcome, Never>?

    func present(max: Int, from presenter: UIViewController) async -> Outcome {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.selectionLimit = max
        config.filter = .any(of: [.images, .videos])
        // Ordered-selection numbering is PHPickerViewController's own default behaviour for any
        // selectionLimit != 1 — no extra configuration needed to get it.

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

        return PickedItem(
            id: UUID().uuidString,
            fileURL: fileURL,
            name: fileURL.lastPathComponent,
            mime: mime,
            isVideo: isVideo,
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
            for result in results {
                if let item = await Self.load(result: result) {
                    items.append(item)
                }
            }
            self.continuation?.resume(returning: .picked(items))
            self.continuation = nil
        }
    }
}
