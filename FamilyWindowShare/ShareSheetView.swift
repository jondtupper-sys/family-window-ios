import SwiftUI
import UIKit

/// The compact SwiftUI sheet the brief asks for: "the chosen photos as thumbnails", a
/// "Who's in it?" people grid + search, an optional caption, then a big "Send to the frame"
/// button -> upload progress -> "Sent ✓" -> closes. Golden Hour styling throughout
/// (GoldenHourPalette.swift, ported 1:1 from apps/web's styles.css — same hex values, light and
/// dark), full height, edge-to-edge, content anchored to the top under a compact nav bar.
struct ShareSheetView: View {
    @StateObject private var model: ShareSheetViewModel
    let onDone: () -> Void
    let onCancel: () -> Void
    let onOpenHostApp: () -> Void
    /// QA-only hooks, all used solely by the ShareSheetPreview target (see its README section)
    /// to exercise states that would otherwise need real tapping/typing to reach — nil/empty in
    /// the real extension, zero behaviour change there.
    var debugAutoSendAfter: TimeInterval? = nil
    var debugPresetSearchText: String? = nil
    var debugPresetSelectedNames: [String] = []

    init(
        attachments: [PendingAttachment],
        tooLongMessages: [String] = [],
        onDone: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onOpenHostApp: @escaping () -> Void,
        debugAutoSendAfter: TimeInterval? = nil,
        debugPresetSearchText: String? = nil,
        debugPresetSelectedNames: [String] = []
    ) {
        _model = StateObject(wrappedValue: ShareSheetViewModel(attachments: attachments, tooLongMessages: tooLongMessages))
        self.onDone = onDone
        self.onCancel = onCancel
        self.onOpenHostApp = onOpenHostApp
        self.debugAutoSendAfter = debugAutoSendAfter
        self.debugPresetSearchText = debugPresetSearchText
        self.debugPresetSelectedNames = debugPresetSelectedNames
    }

    var body: some View {
        content
            // A ZStack whose background ignores the safe area but whose foreground content
            // doesn't centres that foreground content in the full-screen bounding box by
            // default — the bug behind the empty band above the nav bar in the first cut of
            // this screen. Anchoring the frame to .top, on the content itself, is what actually
            // pins it under the status bar instead.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(GoldenHour.bg.ignoresSafeArea())
            .task {
                await model.start()
                if model.stage == .ready {
                    if !debugPresetSelectedNames.isEmpty {
                        model.selectedPeople = model.knownPeople.filter { debugPresetSelectedNames.contains($0.name) }
                    }
                    if let text = debugPresetSearchText {
                        model.searchText = text
                    }
                }
                if let delay = debugAutoSendAfter, model.stage == .ready {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    await model.send()
                }
            }
            .onChange(of: model.stage) { _, newValue in
                if newValue == .sent {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { onDone() }
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.stage {
        case .checkingToken:
            ProgressView().tint(GoldenHour.accent)
        case .notSignedIn:
            NotSignedInView(onOpenHostApp: onOpenHostApp, onCancel: onCancel)
        case .ready:
            ReadySheet(model: model, onCancel: onCancel)
        case let .sending(progress, index, total):
            SendingView(progress: progress, index: index, total: total)
        case .sent:
            SentView()
        case let .failed(message):
            FailedView(message: message, onRetry: { Task { await model.send() } }, onCancel: onCancel)
        }
    }
}

/// Compact nav bar (Cancel · title), fixed height, a hairline below — not the default spacing a
/// plain `HStack().padding()` gives, which read as too tall/loose next to a real nav bar.
private struct ComposeNavBar: View {
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: onCancel)
                    .foregroundStyle(GoldenHour.accent)
                Spacer()
                Text("Share to the frame")
                    .font(.headline)
                    .foregroundStyle(GoldenHour.ink)
                Spacer()
                Color.clear.frame(width: 50) // balances "Cancel" so the title stays centred
            }
            .padding(.horizontal)
            .frame(height: 44)
            Divider()
        }
        .background(GoldenHour.card)
    }
}

private struct NotSignedInView: View {
    let onOpenHostApp: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 48))
                .foregroundStyle(GoldenHour.accent)
            Text("Open Family Window and sign in first")
                .font(.title2.bold())
                .foregroundStyle(GoldenHour.ink)
                .multilineTextAlignment(.center)
            Button(action: onOpenHostApp) {
                Text("Open Family Window")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(GoldenHour.accent)
                    .foregroundStyle(GoldenHour.onAccent)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
            }
            .padding(.horizontal, 32)
            Button("Cancel", action: onCancel)
                .foregroundStyle(GoldenHour.accentDark)
            Spacer()
        }
        .padding()
    }
}

private struct ReadySheet: View {
    @ObservedObject var model: ShareSheetViewModel
    let onCancel: () -> Void
    @FocusState private var captionFocused: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ComposeNavBar(onCancel: onCancel)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !model.tooLongMessages.isEmpty {
                        TooLongNotice(messages: model.tooLongMessages)
                    }

                    ThumbnailStrip(attachments: model.attachments, onRemove: model.removeAttachment)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Who's in it?")
                            .font(.title3.bold())
                            .foregroundStyle(GoldenHour.ink)

                        if model.isAddingNewPerson {
                            AddNewPersonCard(model: model)
                        } else {
                            // Shows exactly who will be tagged, unambiguously, before Send —
                            // the safety net against a stray/extra selection (confirmed live:
                            // an upload tagged an extra person neither tile feedback nor the
                            // person sending it had caught beforehand).
                            if !model.selectedPeople.isEmpty {
                                SelectedPeopleChipRow(people: model.selectedPeople, onRemove: model.toggle)
                            }

                            PeopleSearchField(text: $model.searchText)
                                .focused($searchFocused)

                            if !model.tilesToShow.isEmpty {
                                PeopleGrid(people: model.tilesToShow, isSelected: model.isSelected, onToggle: model.toggle)
                            } else if !model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                                Text("No one matches yet.")
                                    .foregroundStyle(GoldenHour.muted)
                            }

                            if model.showAddOption {
                                Button {
                                    searchFocused = false
                                    model.beginAddingNewPerson(prefillName: model.searchText.trimmingCharacters(in: .whitespaces))
                                } label: {
                                    Text("+ Add \u{201C}\(model.searchText.trimmingCharacters(in: .whitespaces))\u{201D}")
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(GoldenHour.accent)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Caption")
                            .font(.title3.bold())
                            .foregroundStyle(GoldenHour.ink)
                        TextField("Optional", text: $model.caption, axis: .vertical)
                            .focused($captionFocused)
                            .font(.title3)
                            .foregroundStyle(GoldenHour.ink)
                            .padding(14)
                            .background(GoldenHour.card)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.horizontal)
                }
                .padding(.vertical, 16)
            }

            Button {
                captionFocused = false
                Task { await model.send() }
            } label: {
                Text("Send to the frame")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(model.attachments.isEmpty ? GoldenHour.muted : GoldenHour.accent)
                    .foregroundStyle(GoldenHour.onAccent)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .contentShape(Rectangle())
            }
            .disabled(model.attachments.isEmpty)
            .padding()
        }
    }
}

private struct ThumbnailStrip: View {
    let attachments: [PendingAttachment]
    let onRemove: (PendingAttachment) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { attachment in
                    AttachmentThumbnail(attachment: attachment, onRemove: { onRemove(attachment) })
                }
            }
            .padding(.horizontal)
        }
    }
}

private struct AttachmentThumbnail: View {
    let attachment: PendingAttachment
    let onRemove: () -> Void
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(GoldenHour.card)
                    .frame(width: 88, height: 88)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 88, height: 88)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                } else {
                    Image(systemName: attachment.isVideo ? "video.fill" : "photo.fill")
                        .foregroundStyle(GoldenHour.accent)
                }
                if attachment.isVideo {
                    Image(systemName: "play.circle.fill")
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                }
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.white, Color.black.opacity(0.55))
            }
            .offset(x: 6, y: -6)
        }
        .frame(width: 94, height: 94) // room for the ✕ badge to sit outside the 88pt thumbnail without clipping
        .task {
            if !attachment.isVideo, let data = try? Data(contentsOf: attachment.fileURL) {
                image = UIImage(data: data)
            }
        }
    }
}

/// "Show the selected people as a chip row above the grid, with ✕ to remove, exactly like the
/// web app" (brief) — apps/web's PeoplePicker.tsx renders exactly this, directly above its own
/// search input. `onRemove` is literally `model.toggle` — a selected person is, by definition,
/// already selected, so toggling them again is the removal.
private struct SelectedPeopleChipRow: View {
    let people: [Person]
    let onRemove: (Person) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(people) { person in
                    Button {
                        onRemove(person)
                    } label: {
                        HStack(spacing: 6) {
                            Text(person.relationship.isEmpty ? person.name : "\(person.name) · \(person.relationship)")
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 12)
                        .background(GoldenHour.accent)
                        .foregroundStyle(GoldenHour.onAccent)
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct PeopleSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(GoldenHour.accentDark)
            TextField("Find someone…", text: $text)
                .font(.body)
                .foregroundStyle(GoldenHour.ink)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(GoldenHour.muted)
                }
            }
        }
        .padding(12)
        .background(GoldenHour.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct PeopleGrid: View {
    let people: [Person]
    let isSelected: (Person) -> Bool
    let onToggle: (Person) -> Void

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(people) { person in
                PersonTile(person: person, selected: isSelected(person)) { onToggle(person) }
            }
        }
    }
}

/// Mirrors apps/web's PersonTile (PeoplePicker.tsx) and its `.person-tile`/`.person-tile-
/// selected` CSS exactly: a coloured initial avatar, name, relationship underneath, the whole
/// tile filled accent-colour when selected (not just the avatar).
private struct PersonTile: View {
    let person: Person
    let selected: Bool
    let action: () -> Void

    private var initial: String {
        String(person.name.trimmingCharacters(in: .whitespaces).first ?? "?").uppercased()
    }

    var body: some View {
        Button {
            // Instant, unmistakable confirmation a tap landed — confirmed live that a plain
            // colour-fill change alone wasn't reliably perceived as "it worked" on a real
            // device ("it didn't confirm me when I tapped"). A haptic can't be missed or
            // misread the way a subtle colour change can.
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(GoldenHour.avatarColor(forNameSeed: person.name))
                            .frame(width: 40, height: 40)
                        Text(initial)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    Text(person.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(selected ? GoldenHour.onAccent : GoldenHour.ink)
                    if !person.relationship.isEmpty {
                        Text(person.relationship)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .foregroundStyle(selected ? GoldenHour.onAccent : GoldenHour.muted)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .padding(.horizontal, 6)
                .background(selected ? GoldenHour.accent : GoldenHour.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 16))

                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(GoldenHour.onAccent, GoldenHour.accentDark)
                        .background(Circle().fill(.white))
                        .offset(x: 6, y: -6)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        // Without an explicit .contentShape, a Button whose label ends in .background()+
        // .clipShape() can fail to register taps across its full visual area on some SwiftUI/iOS
        // combinations — a well-known gotcha, and the prime suspect for "tapping the tiles does
        // nothing" (the one other custom button on this screen with no background/clipShape at
        // all, "+ Add '<name>'", worked fine). .plain buttonStyle alongside it so the grid
        // context can't apply any other implicit style either.
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// "+ Add 'Name'" inline flow, same shape as apps/web's addingNew card: a name field, the common-
/// relationship quick buttons, "Other…" for a custom relationship, then Add/Cancel.
private struct AddNewPersonCard: View {
    @ObservedObject var model: ShareSheetViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Their name").font(.subheadline.weight(.semibold)).foregroundStyle(GoldenHour.ink)
                TextField("e.g. Harper", text: $model.newPersonName)
                    .padding(12)
                    .background(GoldenHour.bg)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Text("How are they related to Mum and Dad?").font(.subheadline.weight(.semibold)).foregroundStyle(GoldenHour.ink)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(commonRelationships, id: \.self) { rel in
                    RelationshipButton(
                        title: rel.prefix(1).uppercased() + rel.dropFirst(),
                        selected: !model.showCustomRelationshipField && model.newPersonRelationship == rel
                    ) {
                        model.newPersonRelationship = rel
                        model.showCustomRelationshipField = false
                    }
                }
                RelationshipButton(title: "Other…", selected: model.showCustomRelationshipField) {
                    model.showCustomRelationshipField = true
                }
            }

            if model.showCustomRelationshipField {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Their relationship to Mum and Dad").font(.subheadline.weight(.semibold)).foregroundStyle(GoldenHour.ink)
                    TextField("e.g. neighbour", text: $model.newPersonCustomRelationship)
                        .padding(12)
                        .background(GoldenHour.bg)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            HStack(spacing: 10) {
                Button("Add") { model.confirmNewPerson() }
                    .font(.headline)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(model.newPersonName.trimmingCharacters(in: .whitespaces).isEmpty ? GoldenHour.muted : GoldenHour.accent)
                    .foregroundStyle(GoldenHour.onAccent)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
                    .disabled(model.newPersonName.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { model.cancelAddingNewPerson() }
                    .font(.headline)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(GoldenHour.bg)
                    .foregroundStyle(GoldenHour.ink)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .contentShape(Rectangle())
            }
        }
        .padding(16)
        .background(GoldenHour.card)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

private struct RelationshipButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(selected ? GoldenHour.accent : GoldenHour.bg)
                .foregroundStyle(selected ? GoldenHour.onAccent : GoldenHour.ink)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
    }
}

private struct SendingView: View {
    let progress: Double
    let index: Int
    let total: Int

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            ProgressView(value: Double(index) + progress, total: Double(total))
                .tint(GoldenHour.accent)
                .frame(width: 220)
            Text(total > 1 ? "Sending \(index + 1) of \(total)…" : "Sending…")
                .font(.title3.bold())
                .foregroundStyle(GoldenHour.ink)
            Spacer()
        }
        .padding()
    }
}

private struct SentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(GoldenHour.accent)
            Text("Sent ✓")
                .font(.largeTitle.bold())
                .foregroundStyle(GoldenHour.ink)
            Spacer()
        }
        .padding()
    }
}

private struct FailedView: View {
    let message: String
    let onRetry: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(GoldenHour.accent)
            Text(message)
                .font(.title3.bold())
                .foregroundStyle(GoldenHour.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Try again", action: onRetry)
                .font(.headline)
                .padding()
                .frame(maxWidth: .infinity)
                .background(GoldenHour.accent)
                .foregroundStyle(GoldenHour.onAccent)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .contentShape(Rectangle())
                .padding(.horizontal, 32)
            Button("Cancel", action: onCancel)
                .foregroundStyle(GoldenHour.accentDark)
            Spacer()
        }
        .padding()
    }
}

/// Videos left out for being over the frame's length limit — the web share wizard's exact words.
private struct TooLongNotice: View {
    let messages: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                Text(message)
                    .font(.callout)
                    .foregroundStyle(GoldenHour.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GoldenHour.card)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(GoldenHour.danger, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
    }
}
