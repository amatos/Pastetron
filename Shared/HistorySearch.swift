import Foundation

/// Finds history items by their text, the text in images, link, source app or content type, ignoring case and accents.
struct HistorySearch {
    private let query: String
    /// Reading an item's type can load its formatting from disk, so it is only read for a type name.
    private let isTypeQuery: Bool

    /// The name of an app that is installed on this device, for a bundle ID.
    private let installedAppName: (String) -> String?

    init(_ text: String, installedAppName: @escaping (String) -> String? = { _ in nil }) {
        self.installedAppName = installedAppName
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = query
        isTypeQuery = ItemType.allCases.contains { Self.isSameName($0.name, query) }
    }

    /// All items match an empty search.
    func matches(in items: [ClipboardItem]) -> [ClipboardItem] {
        guard !query.isEmpty else { return items }
        // Looking up an app is slow if it is not installed, so each one is looked up only once.
        let installedApps = Set(items.compactMap(\.sourceApp)).reduce(into: [:]) { $0[$1] = installedAppName($1) }
        return items.filter { item in
            (item.sourceApp.flatMap { installedApps[$0] } ?? item.sourceAppName).map(contains) ?? false
                || isTypeQuery && Self.isSameName(item.typeName, query)
                || contains(item.text)
                || item.recognizedText.map(contains) ?? false
                || item.urlString.map(contains) ?? false
        }
    }

    private func contains(_ text: String) -> Bool {
        text.localizedStandardContains(query)
    }

    /// Only the full name counts. Otherwise the first letters of any word starting with "te" would
    /// match every text item.
    private static func isSameName(_ name: String, _ query: String) -> Bool {
        name.compare(query, options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == .orderedSame
    }
}
