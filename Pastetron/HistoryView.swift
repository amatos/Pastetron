import SwiftData
import SwiftUI

/// The history list with its search field, shared by the side panel and the window.
struct HistoryView: View {
    let monitor: ClipboardMonitor
    let store: HistoryStore
    let onChoose: () -> Void

    @Query(sort: \ClipboardItem.copiedAt, order: .reverse) private var items: [ClipboardItem]
    @State private var state = HistoryListState()
    @State private var searchResults = SearchResults(installedAppName: { SourceApp.find($0)?.name })

    /// The items that match the search, or all of them if there is none.
    private var matches: [ClipboardItem] {
        searchResults.matches(for: state.searchText, in: items, changeCount: store.changeCount)
    }

    var body: some View {
        // Searching a long history takes a moment. The list is a separate view so that this runs only
        // when the search or the history changes, and not whenever the selection does.
        HistoryList(
            monitor: monitor, store: store, onChoose: onChoose, items: matches, currentItems: { matches },
            state: state)
    }
}

/// Searching a long history takes longer than a frame, too long to repeat for every arrow key. The result
/// is kept until the search text, the items or anything in history changes.
final class SearchResults {
    private let installedAppName: (String) -> String?
    private var latest: (searchText: String, items: [ClipboardItem], changeCount: Int, matches: [ClipboardItem])?

    init(installedAppName: @escaping (String) -> String?) {
        self.installedAppName = installedAppName
    }

    /// `changeCount` is the store's. An item can change without moving, such as when it is copied again from
    /// another app.
    func matches(for searchText: String, in items: [ClipboardItem], changeCount: Int) -> [ClipboardItem] {
        // Comparing the same array is instant, and comparing items does not read their content.
        if let latest, latest.searchText == searchText, latest.changeCount == changeCount, latest.items == items {
            return latest.matches
        }
        let matches = HistorySearch(searchText, installedAppName: installedAppName).matches(in: items)
        latest = (searchText, items, changeCount, matches)
        return matches
    }
}

/// Keys can arrive faster than views update. This is an object, unlike other view state, so that each
/// key sees what the previous one changed.
@Observable
private final class HistoryListState {
    var searchText = "" {
        // The selection belongs to the previous results.
        didSet { if searchText != oldValue { selection = nil } }
    }
    var selection: ClipboardItem.ID?

    /// The first item is selected unless the user chose another one that is still listed.
    func selectedItem(in items: [ClipboardItem]) -> ClipboardItem? {
        items.first { $0.id == selection } ?? items.first
    }
}

private struct HistoryList: View {
    let monitor: ClipboardMonitor
    let store: HistoryStore
    let onChoose: () -> Void
    /// The items on screen.
    let items: [ClipboardItem]
    /// What `items` will be after the next update. Actions use this, so that they never act on items
    /// from before the latest key.
    let currentItems: () -> [ClipboardItem]
    @Bindable var state: HistoryListState

    @State private var isCommandHeld = false
    @State private var searchFocus = SearchFieldFocus()
    @FocusState private var isListFocused: Bool

    /// How many items have a Command-number shortcut: 1 to 9, then 0.
    private static let shortcutCount = 10

    var body: some View {
        let selection = state.selectedItem(in: items)?.id
        VStack(spacing: 0) {
            ClipboardAccessNotice(access: monitor.access)
            HistoryErrorNotice(readError: store.readError, saveError: store.saveError)
            SearchField(
                text: $state.searchText, focus: searchFocus, onMove: moveSelection,
                onSubmit: { if let item = state.selectedItem(in: currentItems()) { choose(item) } }
            )
            .padding([.horizontal, .top], 10)
            // Keeps scrolled items from touching the field.
            .padding(.bottom, 6)

            ScrollViewReader { scroller in
                List(items, selection: Binding(get: { selection }, set: { state.selection = $0 })) { item in
                    HistoryRow(
                        item: item, store: store, isSelected: item.id == selection,
                        shortcutDigit: isCommandHeld ? shortcutDigit(of: item) : nil
                    )
                    .listRowSeparator(.hidden)
                    .background(SystemHighlightRemover())
                }
                .scrollContentBackground(.hidden)
                .focused($isListFocused)
                .onKeyPress(characters: Self.searchCharacters, action: startSearch)
                .contextMenu(forSelectionType: ClipboardItem.ID.self) { ids in
                    if let item = item(in: ids) {
                        Button("Copy") { choose(item) }
                        if item.imageType != nil { RecognizesTextToggle(item: item, store: store) }
                        Button("Remove", role: .destructive) { remove(item) }
                    }
                } primaryAction: { ids in
                    if let item = item(in: ids) ?? state.selectedItem(in: currentItems()) { choose(item) }
                }
                .onDeleteCommand {
                    if let item = state.selectedItem(in: currentItems()) { remove(item) }
                }
                .overlay {
                    if items.isEmpty {
                        if store.readError != nil {
                            // The notice explains why the list is empty.
                        } else if state.searchText.isEmpty {
                            ContentUnavailableView("No Clipboard Items", systemImage: "clipboard")
                        } else {
                            ContentUnavailableView.search(text: state.searchText)
                        }
                    }
                }
                .onChange(of: selection) {
                    // The list scrolls by itself only when it has the focus.
                    if let selection { scroller.scrollTo(selection) }
                }
            }
        }
        .background { shortcuts }
        .onModifierKeysChanged(mask: .command) { _, keys in
            isCommandHeld = keys.contains(.command)
        }
        .onAppear {
            // The standalone window may still have its state from when it was last open.
            state.searchText = ""
            searchFocus.wasRequested = false
            state.selection = currentItems().first?.id
        }
        .task { await focusList() }
    }

    private var shortcuts: some View {
        Group {
            ForEach(0..<Self.shortcutCount, id: \.self) { index in
                Button("Copy item \(index + 1)") {
                    let items = currentItems()
                    if items.indices.contains(index) { choose(items[index]) }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(Self.digit(at: index))")), modifiers: .command)
            }
            Button("Search") { searchFocus.request() }
                .keyboardShortcut("f")
            // This gets the key before the Edit menu does, so it also has to undo typing.
            Button("Undo") { if !searchFocus.undoTyping() { store.undoRemove() } }
                .keyboardShortcut("z")
        }
        .hidden()
    }

    /// What starts a search when it is typed in the list. The space bar is left to the list.
    private static let searchCharacters = CharacterSet.alphanumerics.union(.punctuationCharacters).union(.symbols)

    /// Continues in the search field with what was typed in the list.
    private func startSearch(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control]) else { return .ignored }
        searchFocus.request(typing: press.characters)
        return .handled
    }

    private func moveSelection(by offset: Int) {
        let items = currentItems()
        guard let selected = state.selectedItem(in: items), let index = items.firstIndex(of: selected) else { return }
        if items.indices.contains(index + offset) { state.selection = items[index + offset].id }
    }

    private func shortcutDigit(of item: ClipboardItem) -> Int? {
        items.prefix(Self.shortcutCount).firstIndex(of: item).map(Self.digit)
    }

    private static func digit(at index: Int) -> Int { (index + 1) % 10 }

    /// SwiftUI ignores focus requests until the list is on screen, and does not say when that is.
    /// Until then the search field may have the focus.
    private func focusList() async {
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handleEarlyKey)
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        for _ in 0..<20 where !isListFocused && !searchFocus.wasRequested && !Task.isCancelled {
            isListFocused = true
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Handles Delete and typing until the list has the focus. They would otherwise get lost, also in the
    /// list, which receives keys shortly before SwiftUI handles them.
    private func handleEarlyKey(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window, window == searchFocus.window, !searchFocus.wasRequested,
            state.searchText.isEmpty, event.modifierFlags.isDisjoint(with: [.command, .control]),
            let characters = event.characters, !characters.isEmpty
        else { return event }
        if characters == "\u{7F}" {
            if let item = state.selectedItem(in: currentItems()) { remove(item) }
            return nil
        }
        // The field then receives the key itself, and a Delete after it edits the search.
        if characters.unicodeScalars.allSatisfy(Self.searchCharacters.contains) { searchFocus.request() }
        return event
    }

    private func item(in ids: Set<ClipboardItem.ID>) -> ClipboardItem? {
        currentItems().first { ids.contains($0.id) }
    }

    private func choose(_ item: ClipboardItem) {
        monitor.copy(item)
        onChoose()
    }

    private func remove(_ item: ClipboardItem) {
        let items = currentItems()
        if state.selectedItem(in: items) == item, let index = items.firstIndex(of: item) {
            // Keep a selection, so Delete can be pressed again.
            let neighbor = index + 1 < items.count ? index + 1 : index - 1
            state.selection = items.indices.contains(neighbor) ? items[neighbor].id : nil
        }
        store.remove(item)
    }
}

private struct HistoryRow: View {
    let item: ClipboardItem
    let store: HistoryStore
    let isSelected: Bool
    /// The digit that copies this item, while the Command key is held.
    let shortcutDigit: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if item.imageType != nil {
                ImagePreview(item: item, store: store)
            } else {
                TextPreview(item: item)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.opacity(0.5))
        .clipShape(.rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(borderColor, lineWidth: isSelected ? 3 : 1)
        }
    }

    private var header: some View {
        let app = item.sourceApp.flatMap(SourceApp.find)
        let background = app?.color ?? item.sourceAppColor.map(RGBColor.init(hex:)) ?? .neutral
        return HStack(spacing: 6) {
            Text(item.typeName).fontWeight(.semibold)
            Text(item.copiedAt, format: .relative(presentation: .named))
            Spacer(minLength: 0)
            if let shortcutDigit {
                Text(verbatim: "⌘\(shortcutDigit)")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            if let app {
                Image(nsImage: app.icon)
                    .resizable()
                    .frame(width: 18, height: 18)
                    .accessibilityLabel("From \(app.name)")
            } else if let name = item.sourceAppName {
                // The app is not installed on this Mac. A long name must not push the other parts out.
                Text(name)
                    .layoutPriority(-1)
                    .accessibilityLabel("From \(name)")
            }
        }
        .font(.caption)
        .lineLimit(1)
        .foregroundStyle(background.textColor)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(background.color)
    }

    private var borderColor: Color {
        isSelected ? .accentColor : Color(nsColor: .separatorColor)
    }
}

/// Turns off the list's own highlight, which would fill the row behind its border. SwiftUI has no
/// setting for this, so it is changed on the AppKit table behind the list.
private struct SystemHighlightRemover: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { FinderView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class FinderView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var ancestor = superview
            while let view = ancestor, !(view is NSTableView) { ancestor = view.superview }
            (ancestor as? NSTableView)?.selectionHighlightStyle = .none
        }
    }
}

private struct TextPreview: View {
    let item: ClipboardItem
    @State private var formattedText: AttributedString?

    var body: some View {
        HStack(spacing: 6) {
            if let code = item.colorCode { ColorSwatch(code: code) }
            Text(formattedText ?? AttributedString(plainText))
                .lineLimit(3)
        }
        // Reading HTML can run other work on the main thread, which is unsafe while a view is drawn.
        .task { formattedText = FormattedPreview.make(rtf: item.rtf, html: item.html) }
    }

    /// A copy can be megabytes long, so only the visible start is laid out.
    private var plainText: String {
        item.text.prefix(FormattedPreview.maximumLength).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Whether search finds an image by the text it shows.
private struct RecognizesTextToggle: View {
    let item: ClipboardItem
    let store: HistoryStore

    var body: some View {
        Toggle(
            "Searchable text",
            isOn: Binding(get: { item.recognizesText }, set: { store.setRecognizesText($0, of: item) })
        )
        // The choice stays, but has no effect while text recognition is off in the settings.
        .disabled(!store.settings.recognizesText)
    }
}

private struct ImagePreview: View {
    let item: ClipboardItem
    let store: HistoryStore
    @State private var thumbnail: Thumbnail?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let thumbnail {
                    Image(decorative: thumbnail.image, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .clipShape(.rect(cornerRadius: 4))
                        .frame(maxWidth: min(CGFloat(thumbnail.width), 240))
                        .accessibilityElement()
                        .accessibilityLabel("Image, \(thumbnail.width) by \(thumbnail.height) pixels")
                } else {
                    Color.clear
                }
            }
            // The heights are fixed so that rows don't jump when their thumbnail appears.
            .frame(height: 80)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Checkerboard())
            HStack {
                Text(verbatim: thumbnail.map { "\($0.width) × \($0.height)" } ?? "")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Spacer()
                RecognizesTextToggle(item: item, store: store)
                    .toggleStyle(.checkbox)
                    .controlSize(.mini)
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .frame(height: 18)
            // The border of a selected item covers this part.
            .padding(.bottom, 3)
        }
        .task {
            if let data = item.imageData { thumbnail = await Thumbnail.make(from: data) }
        }
    }
}
