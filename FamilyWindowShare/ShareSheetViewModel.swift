import Foundation

@MainActor
final class ShareSheetViewModel: ObservableObject {
    enum Stage: Equatable {
        case checkingToken
        case notSignedIn
        case ready
        case sending(progress: Double, index: Int, total: Int)
        case sent
        case failed(String)
    }

    @Published var stage: Stage = .checkingToken
    @Published var knownPeople: [Person] = []
    @Published var searchText: String = ""
    @Published var selectedPeople: [Person] = []
    @Published var caption: String = ""

    let attachments: [PendingAttachment]
    private var token: KeychainStore.DeviceToken?

    init(attachments: [PendingAttachment]) {
        self.attachments = attachments
    }

    /// "the recent-9 people grid plus search" (brief) — the API already orders
    /// `known-people` most-recently-used first, so the first 9 IS the recent grid.
    var recentPeople: [Person] { Array(knownPeople.prefix(9)) }

    var filteredPeople: [Person] {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return recentPeople }
        return knownPeople.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    func start() async {
        guard let token = KeychainStore.load() else {
            stage = .notSignedIn
            return
        }
        self.token = token
        stage = .ready
        if let people = try? await APIClient.fetchKnownPeople(token: token.token) {
            knownPeople = people
        }
    }

    func toggle(_ person: Person) {
        if let index = selectedPeople.firstIndex(where: { $0.id == person.id }) {
            selectedPeople.remove(at: index)
        } else {
            selectedPeople.append(person)
        }
    }

    func isSelected(_ person: Person) -> Bool {
        selectedPeople.contains { $0.id == person.id }
    }

    /// Uploads every attachment in turn (brief's "upload progress" is per-batch, not
    /// per-file — a multi-photo share reports progress as one running total across all of
    /// them). A failure on any item stops the batch and surfaces the error rather than
    /// silently skipping it; nothing here retries automatically.
    func send() async {
        guard let token else { return }
        let total = attachments.count
        for (index, attachment) in attachments.enumerated() {
            stage = .sending(progress: 0, index: index, total: total)
            let meta = UploadMeta(
                people: selectedPeople,
                caption: caption,
                eventDate: attachment.suggestedEventDate,
                place: attachment.suggestedPlace
            )
            do {
                _ = try await APIClient.uploadContent(
                    token: token.token,
                    fileURL: attachment.fileURL,
                    filename: attachment.filename,
                    mimeType: attachment.mimeType,
                    meta: meta,
                    progress: { [weak self] progress in
                        Task { @MainActor in
                            self?.stage = .sending(progress: progress, index: index, total: total)
                        }
                    }
                )
            } catch {
                stage = .failed(Self.describe(error))
                return
            }
        }
        stage = .sent
    }

    private static func describe(_ error: Error) -> String {
        if case let APIError.http(status, _) = error {
            if status == 401 { return "Please open Family Window and sign in again." }
            if status == 413 { return "That file is too large for the frame." }
            return "The frame couldn't accept that (error \(status))."
        }
        return "Couldn't reach the frame. Check your connection and try again."
    }
}
