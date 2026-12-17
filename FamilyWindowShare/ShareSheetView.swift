import SwiftUI
import UIKit

/// The compact SwiftUI sheet the brief asks for: "the chosen photos as thumbnails", a
/// "Who's in it?" people grid + search, an optional caption, then a big "Send to the frame"
/// button -> upload progress -> "Sent ✓" -> closes. Golden Hour styling throughout
/// (GoldenHourPalette.swift): terracotta/cream, large legible type.
struct ShareSheetView: View {
    @StateObject private var model: ShareSheetViewModel
    let onDone: () -> Void
    let onCancel: () -> Void
    let onOpenHostApp: () -> Void
    /// QA-only: used solely by the ShareSheetPreview target (see its README section) to drive a
    /// full send automatically, since that target exists specifically to exercise this screen
    /// without the real Photos-app share-sheet interaction a Share Extension normally needs.
    /// `nil` in the real extension — zero behaviour change there.
    var debugAutoSendAfter: TimeInterval? = nil

    init(
        attachments: [PendingAttachment],
        onDone: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onOpenHostApp: @escaping () -> Void,
        debugAutoSendAfter: TimeInterval? = nil
    ) {
        _model = StateObject(wrappedValue: ShareSheetViewModel(attachments: attachments))
        self.onDone = onDone
        self.onCancel = onCancel
        self.onOpenHostApp = onOpenHostApp
        self.debugAutoSendAfter = debugAutoSendAfter
    }

    var body: some View {
        ZStack {
            GoldenHour.cream.ignoresSafeArea()
            content
        }
        .task {
            await model.start()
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
            ProgressView().tint(GoldenHour.terracotta)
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

private struct NotSignedInView: View {
    let onOpenHostApp: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 48))
                .foregroundStyle(GoldenHour.terracotta)
            Text("Open Family Window and sign in first")
                .font(.title2.bold())
                .foregroundStyle(GoldenHour.ink)
                .multilineTextAlignment(.center)
            Button(action: onOpenHostApp) {
                Text("Open Family Window")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(GoldenHour.terracotta)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 32)
            Button("Cancel", action: onCancel)
                .foregroundStyle(GoldenHour.terracottaDark)
        }
        .padding()
    }
}

private struct ReadySheet: View {
    @ObservedObject var model: ShareSheetViewModel
    let onCancel: () -> Void
    @FocusState private var captionFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", action: onCancel)
                    .foregroundStyle(GoldenHour.terracottaDark)
                Spacer()
                Text("Share to the frame")
                    .font(.headline)
                    .foregroundStyle(GoldenHour.ink)
                Spacer()
                Color.clear.frame(width: 50) // balances "Cancel" so the title stays centred
            }
            .padding()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ThumbnailStrip(attachments: model.attachments)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Who's in it?")
                            .font(.title3.bold())
                            .foregroundStyle(GoldenHour.ink)
                        PeopleSearchField(text: $model.searchText)
                        PeopleGrid(
                            people: model.filteredPeople,
                            isSelected: model.isSelected,
                            onToggle: model.toggle
                        )
                    }
                    .padding(.horizontal)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Caption")
                            .font(.title3.bold())
                            .foregroundStyle(GoldenHour.ink)
                        TextField("Optional", text: $model.caption, axis: .vertical)
                            .focused($captionFocused)
                            .font(.title3)
                            .padding(14)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.horizontal)
                }
                .padding(.bottom, 24)
            }

            Button {
                captionFocused = false
                Task { await model.send() }
            } label: {
                Text("Send to the frame")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(GoldenHour.terracotta)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            .padding()
        }
    }
}

private struct ThumbnailStrip: View {
    let attachments: [PendingAttachment]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(attachments) { attachment in
                    AttachmentThumbnail(attachment: attachment)
                }
            }
            .padding(.horizontal)
        }
    }
}

private struct AttachmentThumbnail: View {
    let attachment: PendingAttachment
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white)
                .frame(width: 88, height: 88)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Image(systemName: attachment.isVideo ? "video.fill" : "photo.fill")
                    .foregroundStyle(GoldenHour.terracotta)
            }
            if attachment.isVideo {
                Image(systemName: "play.circle.fill")
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
            }
        }
        .task {
            if !attachment.isVideo, let data = try? Data(contentsOf: attachment.fileURL) {
                image = UIImage(data: data)
            }
        }
    }
}

private struct PeopleSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(GoldenHour.terracottaDark)
            TextField("Search people", text: $text)
                .font(.body)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.gray)
                }
            }
        }
        .padding(12)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

private struct PeopleGrid: View {
    let people: [Person]
    let isSelected: (Person) -> Bool
    let onToggle: (Person) -> Void

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 10)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(people) { person in
                PersonChip(person: person, selected: isSelected(person)) { onToggle(person) }
            }
        }
    }
}

private struct PersonChip: View {
    let person: Person
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(person.name)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .background(selected ? GoldenHour.terracotta : Color.white)
                .foregroundStyle(selected ? .white : GoldenHour.ink)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(GoldenHour.terracotta.opacity(selected ? 0 : 0.4), lineWidth: 1.5))
        }
    }
}

private struct SendingView: View {
    let progress: Double
    let index: Int
    let total: Int

    var body: some View {
        VStack(spacing: 20) {
            ProgressView(value: Double(index) + progress, total: Double(total))
                .tint(GoldenHour.terracotta)
                .frame(width: 220)
            Text(total > 1 ? "Sending \(index + 1) of \(total)…" : "Sending…")
                .font(.title3.bold())
                .foregroundStyle(GoldenHour.ink)
        }
        .padding()
    }
}

private struct SentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(GoldenHour.terracotta)
            Text("Sent ✓")
                .font(.largeTitle.bold())
                .foregroundStyle(GoldenHour.ink)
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
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 44))
                .foregroundStyle(GoldenHour.terracotta)
            Text(message)
                .font(.title3.bold())
                .foregroundStyle(GoldenHour.ink)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Button("Try again", action: onRetry)
                .font(.headline)
                .padding()
                .frame(maxWidth: .infinity)
                .background(GoldenHour.terracotta)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 32)
            Button("Cancel", action: onCancel)
                .foregroundStyle(GoldenHour.terracottaDark)
        }
        .padding()
    }
}
