import CloudKit
import SwiftData
import os

/// How far this Mac has synced. It is stored next to history, so that both always match, and exists only
/// while history syncs.
@Model
final class SyncProgress {
    var engineState: Data?
    /// Nothing is uploaded until everything from iCloud has arrived once, to avoid uploading duplicates.
    var hasFetched: Bool = false

    init() {}
}

/// Keeps history on this Mac and the records in iCloud in agreement. For each item, the latest change
/// wins, whether it was copied or deleted.
final class SyncedHistory {
    let zoneID: CKRecordZone.ID
    private let store: HistoryStore
    private var context: ModelContext { store.context }
    /// Changes from iCloud could not be applied, because history could not be read.
    private var hasMissedChanges = false
    private let logger = Logger(subsystem: "Pastetron", category: "sync")

    /// How long the record of a deleted item stays in iCloud. A Mac that was offline for longer can bring
    /// the item back, but only if it copied the item again in the meantime.
    private static let deletionLifetime: TimeInterval = 30 * 24 * 60 * 60

    init(historyID: UUID, store: HistoryStore) {
        zoneID = HistoryRecord.zoneID(of: historyID)
        self.store = store
    }

    // MARK: Starting and stopping

    var hasProgress: Bool {
        get throws { try !store.read(FetchDescriptor<SyncProgress>()).isEmpty }
    }

    /// Prepares history on this Mac to be merged with the one in iCloud. All items get new IDs. Otherwise
    /// items that other Macs deleted while sync was off would disappear from this one too. Deletions that
    /// belong to another history, or to items that never were in iCloud, are forgotten.
    func start() throws {
        try clearProgress()
        for deletion in try context.fetch(FetchDescriptor<ItemDeletion>())
        where HistoryRecord.zoneID(in: deletion.cloudRecord) != zoneID {
            context.delete(deletion)
        }
        for item in try context.fetch(FetchDescriptor<ClipboardItem>()) {
            item.syncID = UUID().uuidString
            item.needsUpload = true
            item.isContentInCloud = false
            item.cloudRecord = nil
        }
        context.insert(SyncProgress())
        try context.save()
    }

    /// Keeps the deletions, because those that iCloud doesn't know yet are sent when sync is turned on again.
    /// The others are needed to clean up their records.
    func stop() throws {
        try clearProgress()
        try context.save()
    }

    private func clearProgress() throws {
        try context.fetch(FetchDescriptor<SyncProgress>()).forEach(context.delete)
    }

    /// Items that were removed on this Mac, but are still in iCloud because it could not be reached.
    var hasUnsentRemovals: Bool {
        let unsent = try? store.read(FetchDescriptor<ItemDeletion>(predicate: #Predicate { $0.needsUpload }))
        return unsent?.contains { $0.cloudRecord != nil } ?? false
    }

    private var progress: SyncProgress? { try? store.read(FetchDescriptor<SyncProgress>()).first }

    var engineState: Data? {
        get { progress?.engineState }
        set {
            // Without a state, everything is fetched again.
            // shortcut: that happens at the next launch, restart the engine if missed changes turn out to be common
            progress?.engineState = hasMissedChanges ? nil : newValue
            store.saveQuietly()
        }
    }

    var hasFetched: Bool { progress?.hasFetched == true }

    /// Without the engine's state, everything in iCloud arrives again.
    func fetchAgain() {
        progress?.hasFetched = false
        engineState = nil
    }

    /// Everything that was in iCloud has arrived.
    func finishFetching() {
        guard let progress, !progress.hasFetched else { return }
        progress.hasFetched = true
        store.saveQuietly()
        store.mergeDuplicates()
    }

    // MARK: Sending

    func pendingChanges(now: Date = .now) -> [CKSyncEngine.PendingRecordZoneChange] {
        guard hasFetched else { return [] }
        var items = FetchDescriptor<ClipboardItem>(predicate: #Predicate { $0.needsUpload })
        items.propertiesToFetch = [\.syncID]
        let cutoff = now.addingTimeInterval(-Self.deletionLifetime)
        let deletions = FetchDescriptor<ItemDeletion>(predicate: #Predicate { $0.needsUpload || $0.date < cutoff })
        // What can't be read now is still marked for upload, so it is sent later.
        guard let items = try? store.read(items), let deletions = try? store.read(deletions) else { return [] }
        return items.compactMap(\.syncID).map { .saveRecord(recordID($0)) }
            + deletions.map { $0.needsUpload ? .saveRecord(recordID($0.syncID)) : .deleteRecord(recordID($0.syncID)) }
    }

    /// Adds the preview and the dimensions of an image. Must be called before `record(for:folder:)`. It is
    /// separate because reading a large image takes a while, which must not block the main thread.
    func prepareUpload(of id: CKRecord.ID) async {
        guard let data = imageToPrepare(for: id), let thumbnail = await Thumbnail.make(from: data) else { return }
        let preview = await thumbnail.preview()
        // The item can have been removed in the meantime.
        guard let item = try? item(id.recordName) else { return }
        item.preview = preview
        item.imageWidth = thumbnail.width
        item.imageHeight = thumbnail.height
        store.saveQuietly()
    }

    /// Returns nil if the item has no image, or if nothing has to be added to it.
    func imageToPrepare(for id: CKRecord.ID) -> Data? {
        guard id.zoneID == zoneID else { return nil }
        // A separate context gives the memory for images back.
        let item = try? item(id.recordName, in: ModelContext(store.container))
        guard let item, item.needsUpload, !item.isContentInCloud, item.imageWidth == nil else { return nil }
        return item.imageData
    }

    /// Returns nil if there is nothing left to upload.
    func record(for id: CKRecord.ID, folder: URL) -> CKRecord? {
        guard id.zoneID == zoneID else { return nil }
        // A separate context gives the memory for images back.
        let context = ModelContext(store.container)
        if let item = try? item(id.recordName, in: context) {
            guard item.needsUpload else { return nil }
            do {
                return try HistoryRecord.record(for: item, id: id, folder: folder)
            } catch {
                logger.error("Could not prepare an item for iCloud: \(error)")
                return nil
            }
        }
        guard let deletion = try? deletion(id.recordName, in: context), deletion.needsUpload else { return nil }
        return HistoryRecord.record(for: deletion, id: id)
    }

    /// iCloud accepted this record. The item can have changed again while it was on its way.
    func didUpload(_ record: CKRecord) {
        let id = record.recordID.recordName
        let change = HistoryRecord.change(in: record)
        let metadata = HistoryRecord.metadata(of: record)
        if let item = try? item(id) {
            item.cloudRecord = metadata
            if case .copied(let date, _) = change {
                item.isContentInCloud = true
                if item.copiedAt == date, item.recognitionChoice == HistoryRecord.recognitionChoice(in: record) {
                    item.needsUpload = false
                }
            }
        } else if let deletion = try? deletion(id) {
            deletion.cloudRecord = metadata
            if change == .deleted(deletion.date) { deletion.needsUpload = false }
        }
        store.saveQuietly()
    }

    /// The record is not in iCloud any more, so it has to be created again.
    func forgetRecord(_ id: CKRecord.ID) {
        if let item = try? item(id.recordName) {
            item.cloudRecord = nil
            item.isContentInCloud = false
        }
        (try? deletion(id.recordName))?.cloudRecord = nil
        store.saveQuietly()
    }

    // MARK: Receiving

    /// Applies changes from other Macs.
    func apply(_ records: [CKRecord], removed: [CKRecord.ID] = []) {
        for record in records where record.recordID.zoneID == zoneID {
            // Images can add up to gigabytes.
            autoreleasepool { applyIfReadable { try apply(record) } }
        }
        for id in removed where id.zoneID == zoneID {
            applyIfReadable { try applyRemoval(of: id.recordName) }
        }
        if !records.isEmpty { store.changeCount += 1 }
        store.saveQuietly()
        // While history first arrives, this would read every item after each batch. `finishFetching` merges once.
        if hasFetched { store.mergeDuplicates() }
        store.enforceLimits()
    }

    /// An item that can't be read is not a missing one. Adding it again would give two items the same ID.
    private func applyIfReadable(_ change: () throws -> Void) {
        do { try change() } catch { hasMissedChanges = true }
    }

    private func apply(_ record: CKRecord) throws {
        let id = record.recordID.recordName
        guard let change = HistoryRecord.change(in: record) else {
            logger.error("Could not read an item from iCloud")
            return
        }
        let metadata = HistoryRecord.metadata(of: record)
        let item = try item(id)
        let deletion = try deletion(id)
        switch change {
        case .copied(let date, let source):
            if let item {
                item.cloudRecord = metadata
                item.isContentInCloud = true
                let isNewer = item.copiedAt > date
                if !isNewer {
                    item.copiedAt = date
                    item.source = source
                }
                // Independent of the copy, so that neither change undoes the other.
                let choice = HistoryRecord.recognitionChoice(in: record)
                item.adopt(choice)
                item.needsUpload = isNewer || item.recognitionChoice != choice
            } else if let deletion, deletion.date >= date {
                deletion.cloudRecord = metadata
                deletion.needsUpload = true
            } else {
                if let deletion { context.delete(deletion) }
                guard let content = HistoryRecord.content(of: record) else {
                    // The answer to a failed upload has no files. The next fetch brings the whole record.
                    logger.notice("Received an item from iCloud without its content")
                    return
                }
                let item = ClipboardItem(content: content, sourceApp: source?.app, copiedAt: date)
                item.source = source
                item.adopt(HistoryRecord.recognitionChoice(in: record))
                let details = HistoryRecord.details(of: record)
                item.preview = details.preview
                item.imageWidth = details.imageWidth
                item.imageHeight = details.imageHeight
                item.syncID = id
                item.cloudRecord = metadata
                item.isContentInCloud = true
                item.needsUpload = false
                context.insert(item)
            }
        case .deleted(let date):
            if let item {
                if item.copiedAt > date {
                    item.cloudRecord = metadata
                    item.isContentInCloud = false
                    item.needsUpload = true
                } else {
                    context.delete(item)
                }
            } else if let deletion {
                deletion.cloudRecord = metadata
                deletion.date = max(deletion.date, date)
                deletion.needsUpload = false
            }
        }
    }

    /// Another Mac cleaned up the record of an item that was deleted long ago.
    private func applyRemoval(of id: String) throws {
        if let deletion = try deletion(id) { context.delete(deletion) }
        guard let item = try item(id) else { return }
        if item.needsUpload {
            item.cloudRecord = nil
            item.isContentInCloud = false
        } else {
            context.delete(item)
        }
    }

    // MARK: Database

    private func recordID(_ syncID: String) -> CKRecord.ID { CKRecord.ID(recordName: syncID, zoneID: zoneID) }

    private func item(_ id: String, in other: ModelContext? = nil) throws -> ClipboardItem? {
        try store.read(FetchDescriptor(predicate: #Predicate { $0.syncID == id }), in: other).first
    }

    private func deletion(_ id: String, in other: ModelContext? = nil) throws -> ItemDeletion? {
        try store.read(FetchDescriptor(predicate: #Predicate { $0.syncID == id }), in: other).first
    }
}
