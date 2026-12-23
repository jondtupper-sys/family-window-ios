import Foundation

/// Big buttons for the most common relationships — ported from apps/web's PeoplePicker.tsx
/// (`COMMON_RELATIONSHIPS`), same order, same list. Anything else goes through "Other…".
let commonRelationships = ["granddaughter", "grandson", "daughter", "son", "wife", "son-in-law", "daughter-in-law", "friend"]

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
    @Published private(set) var attachments: [PendingAttachment]
    /// One line per video left out for being over the frame's 3-minute limit (ShareVideoLimit).
    let tooLongMessages: [String]
    @Published var knownPeople: [Person] = []
    @Published var searchText: String = ""
    @Published var selectedPeople: [Person] = []
    @Published var caption: String = ""

    // "+ Add 'Name'" inline flow — mirrors apps/web's addingNew/newName/newRelationship/
    // customRelationship/showCustomRelationship state exactly.
    @Published var isAddingNewPerson = false
    @Published var newPersonName = ""
    @Published var newPersonRelationship: String?
    @Published var newPersonCustomRelationship = ""
    @Published var showCustomRelationshipField = false

    private var token: KeychainStore.DeviceToken?

    init(attachments: [PendingAttachment], tooLongMessages: [String] = []) {
        self.attachments = attachments
        self.tooLongMessages = tooLongMessages
    }

    func removeAttachment(_ attachment: PendingAttachment) {
        attachments.removeAll { $0.id == attachment.id }
    }

    /// "the recent-9 people grid" (brief) when there's no search text; word-start search results
    /// otherwise — never both at once, same as apps/web's PeoplePicker (`tilesToShow`).
    var tilesToShow: [Person] {
        if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            return Array(knownPeople.prefix(9))
        }
        return PeopleSearch.search(knownPeople, query: searchText)
    }

    var showAddOption: Bool {
        !searchText.trimmingCharacters(in: .whitespaces).isEmpty && !PeopleSearch.hasExactNameMatch(knownPeople, query: searchText)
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

    func beginAddingNewPerson(prefillName: String) {
        newPersonName = prefillName
        newPersonRelationship = nil
        newPersonCustomRelationship = ""
        showCustomRelationshipField = false
        isAddingNewPerson = true
    }

    func cancelAddingNewPerson() {
        isAddingNewPerson = false
    }

    /// Adds the new person to the selection and to the locally-held known-people list (so they
    /// show up immediately as a tile), same as apps/web's `confirmNewPerson` — they aren't
    /// remembered server-side until this item is actually published, same as every other path
    /// into the `people` table (see apps/api/src/content/people.ts).
    func confirmNewPerson() {
        let name = newPersonName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let relationship = showCustomRelationshipField ? newPersonCustomRelationship.trimmingCharacters(in: .whitespacesAndNewlines) : (newPersonRelationship ?? "")
        let person = Person(name: name, relationship: relationship)
        if !knownPeople.contains(where: { $0.id == person.id }) {
            knownPeople.insert(person, at: 0)
        }
        if !isSelected(person) {
            selectedPeople.append(person)
        }
        searchText = ""
        isAddingNewPerson = false
    }

    /// QA-only: against a real device/API, an upload takes long enough to screenshot the
    /// "Sending…" state without help; against a local sim on loopback it can complete in under
    /// a millisecond, too fast to reliably catch. Set once from ShareSheetPreview via
    /// FW_PREVIEW_SLOW_SEND; 0 (the real extension's permanent value) adds no delay at all.
    static var debugPerItemDelay: TimeInterval = 0

    /// Uploads every attachment in turn (brief's "upload progress" is per-batch, not
    /// per-file — a multi-photo share reports progress as one running total across all of
    /// them). A failure on any item stops the batch and surfaces the error rather than
    /// silently skipping it; nothing here retries automatically.
    func send() async {
        guard let token else {
            // Shouldn't happen — `start()` always sets `token` before `stage` can reach `.ready`,
            // which is the only stage Send is reachable from — but silently no-op-ing here would
            // look exactly like "nothing happens when I tap Send" with zero diagnostics, the
            // precise class of bug this whole pass was about removing. Fail loudly instead.
            ShareDiagnostics.log.error("send() called with no token in the Keychain")
            stage = .failed("Not signed in — please reopen Family Window and sign in again.")
            return
        }
        guard !attachments.isEmpty else {
            ShareDiagnostics.log.error("send() called with zero attachments")
            stage = .failed("Nothing to send.")
            return
        }
        let total = attachments.count
        for (index, attachment) in attachments.enumerated() {
            stage = .sending(progress: 0, index: index, total: total)
            if Self.debugPerItemDelay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(Self.debugPerItemDelay * 1_000_000_000))
            }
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
                ShareDiagnostics.log.error("upload failed for \(attachment.filename, privacy: .public): \(String(describing: error), privacy: .public)")
                stage = .failed("Couldn't send — check your signal")
                return
            }
        }
        stage = .sent
    }
}
