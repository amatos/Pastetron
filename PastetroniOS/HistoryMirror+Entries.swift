import CloudKit
import SwiftData
import UIKit

/// Why an entry can't be added.
enum EntryError: LocalizedError {
    case tooLarge
    case unreadable
    case file
    case syncOff

    var errorDescription: String? {
        switch self {
        case .tooLarge:
            String(localized: "This is too large. An entry can have up to 50 MB.")
        case .unreadable:
            String(localized: "PasteTron can't read this. It accepts text, links and images.")
        case .file:
            String(localized: "PasteTron doesn't store files, except for images.")
        case .syncOff:
            String(localized: "The entry was not added, because none of your Mac computers syncs its history any more.")
        }
    }
}

/// Entries that the user adds on this device.
extension HistoryMirror {
    /// Entries that iCloud doesn't have yet.
    static var waitingEntries: FetchDescriptor<ClipboardItem> {
        FetchDescriptor(predicate: #Predicate { $0.needsUpload && !$0.isContentInCloud })
    }

    /// Those entries, and items from iCloud that the user changed on this device.
    static var unsentItems: FetchDescriptor<ClipboardItem> {
        FetchDescriptor(predicate: #Predicate { $0.needsUpload }, sortBy: [SortDescriptor(\.copiedAt)])
    }

    /// PasteTron itself. The color is the one that the Mac app finds in its own icon.
    private static let source = ItemSource(
        app: Bundle.main.bundleIdentifier ?? "cc.matos.Pastetron", name: "PasteTron", color: 0x951F2D)

    /// Adds an entry on all devices. Without a connection, the others get it later.
    func add(_ content: CapturedContent, recognizesText: Bool = true) async throws {
        guard content.size <= CapturedContent.maximumSize else { throw EntryError.tooLarge }
        let item = ClipboardItem(content: content, sourceApp: nil, copiedAt: .now)
        item.source = Self.source
        if !recognizesText { item.chooseTextRecognition(false) }
        if let image = content.image {
            guard let thumbnail = await Thumbnail.make(from: image.data) else { throw EntryError.unreadable }
            item.preview = await thumbnail.preview()
            item.imageWidth = thumbnail.width
            item.imageHeight = thumbnail.height
        }
        // The history can have been deleted in the meantime.
        guard hasHistory else { throw EntryError.syncOff }
        context.insert(item)
        do {
            try save()
        } catch {
            context.rollback()
            throw error
        }
        sendSoon()
    }

    /// Files for the entry that is being uploaded.
    static let uploadFolder = FileManager.default.temporaryDirectory.appending(path: "Uploads")

    /// Returns false if iCloud has something newer, which has to be fetched before trying again.
    func sendItems(in zone: CKRecordZone.ID, to cloud: any HistoryCloud) async throws -> Bool {
        var isDone = true
        var failure: (any Error)?
        // One at a time, because each can be large.
        for name in try context.fetch(Self.unsentItems).compactMap(\.syncID) {
            // It can have been removed while the previous one was sent.
            guard let entry = try item(name), entry.needsUpload else { continue }
            let folder = Self.uploadFolder.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]
            )
            defer { try? FileManager.default.removeItem(at: folder) }
            let id = CKRecord.ID(recordName: name, zoneID: zone)
            let results = try await cloud.send(
                [try HistoryRecord.record(for: entry, id: id, folder: folder)], removing: [])
            try Task.checkCancellation()

            switch results.saved[id] {
            case .success(let record):
                // If it was removed in the meantime, its deletion is sent next.
                guard let entry = try item(name) else { continue }
                entry.cloudRecord = HistoryRecord.metadata(of: record)
                entry.isContentInCloud = true
                // The user can have changed this while it was on its way.
                entry.needsUpload = entry.recognitionChoice != HistoryRecord.recognitionChoice(in: record)
                try save()
            case .failure(let error as CKError) where error.code == .serverRecordChanged:
                // An entry arrived earlier, but the answer got lost, or a Mac changed the item in the meantime.
                isDone = false
            case .failure(let error as CKError) where error.code == .unknownItem:
                // The item was removed so long ago that no trace of it is left.
                try item(name).map(context.delete)
                try save()
            case .failure(let error):
                // Another entry may still succeed.
                failure = error
            case nil: break
            }
        }
        if let failure { throw failure }
        return isDone
    }
}
