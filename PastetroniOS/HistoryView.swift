import SwiftData
import SwiftUI

struct HistoryView: View {
    let mirror: HistoryMirror
    let lock: AppLock
    let draft: EntryDraft

    @State private var isShowingSettings = false

    var body: some View {
        NavigationStack {
            HistoryList(mirror: mirror)
                .navigationTitle("PasteTron")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Add entry to history", systemImage: "plus") { draft.isOpen = true }
                            .disabled(!mirror.hasHistory)
                    }
                }
        }
        .modelContainer(mirror.container)
        .sheet(
            // Locking the app closes the pane too, but the draft must stay.
            isPresented: Binding(get: { draft.isOpen }, set: { if !lock.isLocked { draft.isOpen = $0 } })
        ) { AddEntryView(mirror: mirror, draft: draft) }
        .sheet(isPresented: $isShowingSettings) { SettingsView(mirror: mirror, lock: lock) }
        .alert(
            "Entries Were Lost",
            isPresented: Binding(get: { mirror.lostEntryCount > 0 }, set: { if !$0 { mirror.forgetLostEntries() } })
        ) {
        } message: {
            Text(
                "The history was deleted from iCloud, or PasteTron can't use it any more. Entries that were still waiting to be sent: \(mirror.lostEntryCount)"
            )
        }
    }
}

private struct HistoryList: View {
    let mirror: HistoryMirror

    @Query(sort: \ClipboardItem.copiedAt, order: .reverse) private var items: [ClipboardItem]
    @State private var searchText = ""
    /// Counts the copies, so that each one shows the message again.
    @State private var copyCount = 0
    @State private var isShowingCopied = false
    @State private var errorMessage: String?

    var body: some View {
        let matches = HistorySearch(searchText).matches(in: items)
        List {
            if !items.isEmpty, let problem = mirror.status.problem {
                Label(problem, systemImage: "exclamationmark.icloud")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowSeparator(.hidden)
            }
            ForEach(matches) { item in
                HistoryRow(
                    item: item, download: item.syncID.flatMap { mirror.progressOfDownloads[$0] },
                    onCopy: { copy(item) }, onRecognizesTextChange: { setRecognizesText($0, of: item) }
                )
                .listRowSeparator(.hidden)
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { copy(item) }
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(item) }
                } preview: {
                    LargePreview(item: item, mirror: mirror)
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button("Remove", systemImage: "trash", role: .destructive) { remove(item) }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $searchText, prompt: "Text, link, app or type")
        .overlay {
            if items.isEmpty {
                EmptyHistoryView(status: mirror.status)
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .overlay(alignment: .bottom) { if isShowingCopied { CopiedMessage() } }
        .animation(.default, value: isShowingCopied)
        .sensoryFeedback(.success, trigger: copyCount)
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            isShowingCopied = true
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isShowingCopied = false }
        }
        .alert(
            "Something Went Wrong",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
        } message: {
            Text(errorMessage ?? "")
        }
        .refreshable { await mirror.refresh() }
    }

    private func copy(_ item: ClipboardItem) {
        Task {
            do {
                try await mirror.content(of: item).write(to: .general, options: mirror.copyOptions)
                copyCount += 1
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func setRecognizesText(_ isOn: Bool, of item: ClipboardItem) {
        do {
            try mirror.setRecognizesText(isOn, of: item)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ item: ClipboardItem) {
        do {
            try mirror.remove(item)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CopiedMessage: View {
    var body: some View {
        Label("Copied", systemImage: "checkmark")
            .font(.headline)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: .capsule)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityHidden(true)
    }
}

extension HistoryMirror.Status {
    /// Why the items on this device may be out of date.
    var problem: String? {
        switch self {
        case .noConnection: String(localized: "Can't reach iCloud. This is the history stored on this device.")
        case .failed(let reason): reason
        case .loading, .upToDate, .noAccount, .syncOff: nil
        }
    }
}

/// Explains why there is nothing to show.
struct EmptyHistoryView: View {
    let status: HistoryMirror.Status

    var body: some View {
        switch status {
        case .loading:
            ProgressView("Loading history…")
        case .upToDate:
            ContentUnavailableView(
                "No Clipboard Items", systemImage: "clipboard",
                description: Text("What you copy on your Mac computers appears here."))
        case .noAccount:
            ContentUnavailableView(
                "No Access to iCloud", systemImage: "icloud.slash",
                description: Text(
                    "In the Settings app, check that you are signed in to iCloud, and that iCloud is turned on for PasteTron."
                ))
        case .syncOff:
            ContentUnavailableView(
                "Sync Is Off", systemImage: "arrow.triangle.2.circlepath",
                description: Text(
                    "None of your Mac computers syncs its history. Turn on iCloud sync in the settings of PasteTron on a Mac that uses the same iCloud account."
                ))
        case .noConnection:
            ContentUnavailableView(
                "No Connection", systemImage: "wifi.slash",
                description: Text("Your history appears here as soon as PasteTron can reach iCloud."))
        case .failed(let reason):
            ContentUnavailableView(
                "Can't Load History", systemImage: "exclamationmark.icloud", description: Text(reason))
        }
    }
}
