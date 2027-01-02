import Foundation
import Observation
import SwiftData
import os

/// Adds and removes history entries, and keeps history within its limits.
@Observable
final class HistoryStore {
    /// Why history could not be read, empty if the system gives no reason that helps the user. Stays until the
    /// same kind of data can be read again.
    var readError: String? { readErrors.values.min() }
    private var readErrors: [ObjectIdentifier: String] = [:]
    /// Why the latest changes are not saved, empty if the system gives no reason that helps the user. They are
    /// kept in memory, and saved as soon as that works again.
    private(set) var saveError: String?

    let container: ModelContainer
    var context: ModelContext { container.mainContext }
    /// Runs after history was changed on this Mac.
    @ObservationIgnored var onChange: () -> Void = {}
    /// Goes up when items may have changed in a way that search finds, also when they all stay in the same
    /// order. Sync saves much more often than that. Observed, because a view that shows a kept search result
    /// reads nothing else that changes.
    var changeCount = 0
    /// Set while history syncs. Checks that the limits are the ones all Macs share.
    @ObservationIgnored var confirmLimits: (() async -> Bool)?
    @ObservationIgnored private var isConfirmingLimits = false
    /// The last item that the user removed, only in memory because it can be sensitive.
    @ObservationIgnored private var removed:
        (content: CapturedContent, source: ItemSource?, copiedAt: Date, choice: RecognitionChoice?)?
    @ObservationIgnored private(set) var forgetTask: Task<Void, Never>?
    @ObservationIgnored private let undoLifetime: Duration
    @ObservationIgnored let settings: AppSettings
    @ObservationIgnored private let logger = Logger(subsystem: "Pastetron", category: "history")

    init(container: ModelContainer, settings: AppSettings, undoLifetime: Duration = .seconds(60)) {
        self.container = container
        self.settings = settings
        self.undoLifetime = undoLifetime
        // All changes are saved right away, and `saveQuietly` has to handle every failure.
        container.mainContext.autosaveEnabled = false
    }

    /// Adds an entry. If history already has identical content, that entry moves to the top instead.
    func add(_ content: CapturedContent, from sourceApp: String? = nil, at date: Date = .now) {
        let source = sourceApp.map(SourceApp.source)
        // If history can't be read, a duplicate is better than losing the copy.
        if let item = merge((try? duplicates(of: content)) ?? []) {
            item.copiedAt = date
            item.source = source
            item.needsUpload = true
        } else {
            let item = ClipboardItem(content: content, sourceApp: sourceApp, copiedAt: date)
            item.source = source
            context.insert(item)
        }
        save()
        enforceLimits()
    }

    /// Removes an item for the user, who can undo this for a short time.
    func remove(_ item: ClipboardItem) {
        forgetRemoved()
        removed = (item.content, item.source, item.copiedAt, item.recognitionChoice)
        forgetTask = Task { [weak self, undoLifetime] in
            try? await Task.sleep(for: undoLifetime)
            if !Task.isCancelled { self?.forgetRemoved() }
        }
        delete(item, at: max(.now, item.copiedAt))
        save()
    }

    /// Brings back the last item that the user removed. It gets a new sync ID, so that the deletion of the
    /// old one, which other devices may already know, stays valid.
    func undoRemove() {
        guard let removed else { return }
        forgetRemoved()
        // If history can't be read, a duplicate is better than losing the item.
        if let item = merge((try? duplicates(of: removed.content)) ?? []) {
            if item.copiedAt < removed.copiedAt {
                item.copiedAt = removed.copiedAt
                item.source = removed.source
                item.needsUpload = true
            }
            adopt(removed.choice, for: item)
        } else {
            let item = ClipboardItem(
                content: removed.content, sourceApp: removed.source?.app, copiedAt: removed.copiedAt)
            item.source = removed.source
            item.adopt(removed.choice)
            context.insert(item)
        }
        save()
        enforceLimits()
    }

    private func forgetRemoved() {
        removed = nil
        forgetTask?.cancel()
        forgetTask = nil
    }

    /// Removes every item for the user, who can't undo this. While history syncs, other devices remove the
    /// same items too, but keep what they added in the meantime. While sync is paused, this only affects this Mac.
    func clear() throws {
        let items = try read(FetchDescriptor<ClipboardItem>())
        forgetRemoved()
        if isSyncPaused {
            deleteFromThisMac(items)
        } else {
            for item in items { delete(item, at: max(.now, item.copiedAt)) }
        }
        save()
    }

    /// Deletes everything from this Mac only.
    func removeAll() throws {
        forgetRemoved()
        defer { save() }
        try read(FetchDescriptor<ClipboardItem>()).forEach(context.delete)
        try read(FetchDescriptor<ItemDeletion>()).forEach(context.delete)
    }

    /// Removes everything outside the limits the user chose. While history syncs, this happens once
    /// iCloud has confirmed the limits, and not at all without a connection. While sync is paused, it only
    /// affects this Mac.
    func enforceLimits(now: Date = .now) {
        if saveError != nil { save() }
        if readError != nil {
            // Otherwise these are only read while history syncs, so an error could stay for too long.
            _ = try? read(FetchDescriptor<ItemDeletion>())
            _ = try? read(FetchDescriptor<SyncProgress>())
        }
        guard let outside = try? items(outside: settings.historyLimits, now: now) else { return }
        guard !outside.isEmpty else { return }
        guard let confirmLimits else {
            // The free version can't confirm the limits while sync is paused, so other Macs must keep these items.
            deleteFromThisMac(outside)
            save()
            return
        }
        guard !isConfirmingLimits else { return }
        isConfirmingLimits = true
        let ids = Set(outside.map(\.persistentModelID))
        Task {
            defer { isConfirmingLimits = false }
            guard await confirmLimits() else { return }
            // Duplicates count twice toward the total size.
            mergeDuplicates()
            // Items that arrived in the meantime may come with newer limits, so they wait for next time.
            guard let stillOutside = try? items(outside: settings.historyLimits, now: now) else { return }
            delete(stillOutside.filter { ids.contains($0.persistentModelID) })
        }
    }

    /// Sync was on in the App Store release, and this is the free version, which can't confirm the limits.
    private var isSyncPaused: Bool { confirmLimits == nil && settings.isSyncOn }

    /// Other Macs keep the items. Once sync continues, those that the shared limits still allow come back.
    private func deleteFromThisMac(_ items: [ClipboardItem]) {
        items.forEach(context.delete)
        if isSyncPaused { settings.isFullFetchPending = true }
    }

    /// Two Macs can record the same content before they hear from each other.
    func mergeDuplicates() {
        var descriptor = FetchDescriptor<ClipboardItem>()
        // Images are only read if another item has the same size.
        descriptor.propertiesToFetch = [\.size, \.text]
        guard let items = try? read(descriptor) else { return }
        let sameSizeAndText = Dictionary(grouping: items) { "\($0.size) \($0.text)" }
        var hasMerged = false
        for var candidates in sameSizeAndText.values {
            while candidates.count > 1 {
                let content = candidates[0].content
                let duplicates = candidates.filter { $0.content == content }
                candidates.removeAll(where: duplicates.contains)
                if duplicates.count > 1 {
                    merge(duplicates)
                    hasMerged = true
                }
            }
        }
        if hasMerged { save() }
    }

    /// Keeps one of several identical items, with the latest date. All Macs must choose the same one,
    /// even if one of them has just copied it again. Otherwise each could delete the other's choice.
    @discardableResult
    private func merge(_ duplicates: [ClipboardItem]) -> ClipboardItem? {
        guard let kept = duplicates.min(by: { ($0.syncID ?? "") < ($1.syncID ?? "") }),
            let latest = duplicates.max(by: { $0.copiedAt < $1.copiedAt })
        else { return nil }
        if latest != kept {
            kept.copiedAt = latest.copiedAt
            kept.source = latest.source
            kept.needsUpload = true
        }
        for duplicate in duplicates { adopt(duplicate.recognitionChoice, for: kept) }
        for duplicate in duplicates where duplicate != kept { delete(duplicate, at: duplicate.copiedAt) }
        return kept
    }

    private func adopt(_ choice: RecognitionChoice?, for item: ClipboardItem) {
        let old = item.recognitionChoice
        item.adopt(choice)
        if item.recognitionChoice != old { item.needsUpload = true }
    }

    private func delete(_ items: [ClipboardItem]) {
        guard !items.isEmpty else { return }
        for item in items { delete(item, at: item.copiedAt) }
        save()
    }

    /// Other Macs delete the item too, unless it was copied again after `date`. When Pastetron cleans up
    /// by itself, that is the date of the copy it knows, so that any newer copy survives.
    private func delete(_ item: ClipboardItem, at date: Date) {
        if settings.isSyncOn, let id = item.syncID {
            context.insert(ItemDeletion(syncID: id, date: date, cloudRecord: item.cloudRecord))
        }
        context.delete(item)
    }

    /// The items that are too old, and the oldest ones that don't fit in the total size.
    func items(outside limits: HistoryLimits, now: Date = .now) throws -> [ClipboardItem] {
        var newestFirst = FetchDescriptor<ClipboardItem>(sortBy: [SortDescriptor(\.copiedAt, order: .reverse)])
        // Without this, every check would read all the images in history.
        newestFirst.propertiesToFetch = [\.copiedAt, \.size]
        return limits.itemsOutside(try read(newestFirst), now: now)
    }

    private func duplicates(of content: CapturedContent) throws -> [ClipboardItem] {
        let text = content.text
        let size = content.size
        // Images have no text to compare, so the size avoids reading every image in history.
        let candidates = FetchDescriptor<ClipboardItem>(
            predicate: #Predicate { $0.size == size && $0.text == text }
        )
        return try read(candidates).filter { $0.content == content }
    }

    /// Reads history, by default from the main context. A failure is also shown to the user.
    func read<Model>(_ descriptor: FetchDescriptor<Model>, in other: ModelContext? = nil) throws -> [Model] {
        let kind = ObjectIdentifier(Model.self)
        do {
            let models = try (other ?? context).fetch(descriptor)
            if readErrors[kind] != nil { readErrors[kind] = nil }
            return models
        } catch {
            logger.error("Could not read history: \(error)")
            let message = HistoryDatabase.reason(for: error) ?? ""
            if readErrors[kind] != message { readErrors[kind] = message }
            throw error
        }
    }

    /// Saves history without announcing a change on this Mac. A failure is shown to the user.
    func saveQuietly() {
        do {
            // SwiftData would add new items again with each retry, unless something was read since the failure.
            if saveError != nil { _ = try context.fetchCount(FetchDescriptor<SyncProgress>()) }
            try context.save()
            if saveError != nil { saveError = nil }
        } catch {
            logger.error("Could not save history: \(error)")
            let message = HistoryDatabase.reason(for: error) ?? ""
            if saveError != message { saveError = message }
        }
    }

    func save() {
        changeCount += 1
        saveQuietly()
        onChange()
    }
}
