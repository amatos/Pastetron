import SwiftUI
import UniformTypeIdentifiers

/// Adds an entry by writing or pasting it.
struct AddEntryView: View {
    let mirror: HistoryMirror
    @Bindable var draft: EntryDraft

    @State private var image: UIImage?
    @State private var isWorking = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let pasted = draft.pasted {
                        preview(of: pasted)
                        Button("Clear", role: .destructive) { draft.pasted = nil }
                    } else {
                        EntryTextEditor(text: $draft.text, onPaste: paste)
                            .frame(minHeight: 120)
                            .overlay(alignment: .topLeading) {
                                if draft.text.isEmpty {
                                    Text("Write or paste something")
                                        .foregroundStyle(.tertiary)
                                        .padding(.vertical, 8)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                    }
                }
                if draft.pasted?.image != nil {
                    Section {
                        Toggle("Searchable text", isOn: $draft.recognizesText)
                    } footer: {
                        Text("Your Mac computers then recognize the text in this image, so that search there finds it.")
                    }
                }
                Section {
                    VStack(spacing: 12) {
                        Text("Type or paste above. To keep the formatting, use this button:")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        // iOS draws this button itself, so it doesn't ask for permission each time.
                        PasteButton(supportedContentTypes: CapturedContent.pastedTypes) { paste($0) }
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                        if isWorking { ProgressView() }
                        if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                        Text("The entry appears on all your devices.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                    .frame(maxWidth: .infinity)
                    // Without the white row, the button doesn't look like a part of the form.
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .disabled(isWorking)
            .navigationTitle("Add Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { draft.isOpen = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add", action: add).disabled(draft.content == nil || isWorking || !mirror.hasHistory)
                }
            }
            .task { await loadImage() }
        }
    }

    @ViewBuilder private func preview(of content: CapturedContent) -> some View {
        if content.image != nil {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().background(Checkerboard())
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 240)
            .accessibilityElement()
            .accessibilityLabel("Image")
        } else {
            Text(content.text.prefix(1000)).lineLimit(12)
            if let url = content.urlString, url != content.text {
                Text(url).font(.footnote).foregroundStyle(.secondary)
            } else if content.rtf != nil || content.html != nil {
                Text("The formatting is kept.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func paste(_ providers: [NSItemProvider]) {
        run {
            draft.paste(try await CapturedContent(pasting: providers))
            image = nil
            await loadImage()
        }
    }

    private func loadImage() async {
        guard let data = draft.pasted?.image?.data else { return }
        image = await Thumbnail.make(from: data).map { UIImage(cgImage: $0.image) }
    }

    private func add() {
        guard let content = draft.content else { return }
        run {
            try await mirror.add(content, recognizesText: draft.recognizesText)
            // This view can be gone, if the app was locked in the meantime.
            draft.isOpen = false
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        errorMessage = nil
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
