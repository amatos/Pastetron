import CloudKit
import SwiftData
import UIKit

/// Why an item can't be copied.
enum DownloadError: LocalizedError {
    case noConnection
    case removed

    var errorDescription: String? {
        switch self {
        case .noConnection:
            String(localized: "This item is not completely stored on this device, and PasteTron can't reach iCloud.")
        case .removed:
            String(localized: "This item was removed on another device.")
        }
    }
}

/// What the user does with items.
extension HistoryMirror {
    // MARK: Downloading

    /// The complete content. What is missing on this device is downloaded first, and stays here until the
    /// item expires or is removed.
    func content(of item: ClipboardItem) async throws -> CapturedContent {
        let content = item.content
        guard content.size != item.size, let id = item.syncID else { return content }
        // Copying an item while its preview loads must not download it twice.
        let download = downloads[id] ?? Task { try await downloadContent(of: id) }
        downloads[id] = download
        try await download.value
        guard let item = try self.item(id) else { throw DownloadError.removed }
        return item.content
    }

    private func downloadContent(of id: String) async throws {
        progressOfDownloads[id] = 0
        defer {
            progressOfDownloads[id] = nil
            downloads[id] = nil
        }
        guard let cloud, let historyID = try progress().historyID else { throw DownloadError.noConnection }
        let record: CKRecord
        do {
            let recordID = CKRecord.ID(recordName: id, zoneID: HistoryRecord.zoneID(of: historyID))
            record = try await cloud.record(recordID) { [weak self] progress in
                if self?.progressOfDownloads[id] != nil { self?.progressOfDownloads[id] = progress }
            }
        } catch let error as CKError where [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code) {
            throw DownloadError.removed
        } catch {
            if case CloudError.noConnection = CloudError.readable(error) { throw DownloadError.noConnection }
            throw error
        }
        guard let content = HistoryRecord.content(of: record), let item = try item(id) else {
            throw DownloadError.removed
        }
        item.text = content.text
        item.urlString = content.urlString
        item.rtf = content.rtf
        item.html = content.html
        item.imageData = content.image?.data
        // Items from earlier versions come without their size.
        item.size = content.size
        try save()
    }

    // MARK: Text recognition

    /// Whether the Macs may recognize the text in this image. Without a connection, they hear about it later.
    func setRecognizesText(_ isOn: Bool, of item: ClipboardItem) throws {
        item.chooseTextRecognition(isOn)
        do {
            try save()
        } catch {
            context.rollback()
            throw error
        }
        sendSoon()
    }

    // MARK: Removing

    /// Removes the item from all devices. Without a connection, the others hear about it later.
    func remove(_ item: ClipboardItem) throws {
        guard let id = item.syncID else { return }
        context.insert(ItemDeletion(syncID: id, date: max(.now, item.copiedAt), cloudRecord: item.cloudRecord))
        context.delete(item)
        do {
            try save()
        } catch {
            context.rollback()
            throw error
        }
        sendSoon()
    }

    /// Asks iOS for a little more time to send what is waiting when the user leaves the app.
    func sendBeforeSuspension() async {
        let deletions = FetchDescriptor<ItemDeletion>(predicate: #Predicate { $0.needsUpload })
        guard hasStarted, let itemCount = try? context.fetchCount(Self.unsentItems),
            let deletionCount = try? context.fetchCount(deletions), itemCount + deletionCount > 0
        else { return }
        let sending = refreshTask()
        let time = UIApplication.shared.beginBackgroundTask { sending.cancel() }
        await sending.value
        UIApplication.shared.endBackgroundTask(time)
    }

    /// How long the record of a removed item stays in iCloud, as on the Mac. Each device cleans up its own.
    private static let deletionLifetime: TimeInterval = 30 * 24 * 60 * 60

    /// Returns false if iCloud has something newer, which has to be fetched before trying again.
    func sendDeletions(in zone: CKRecordZone.ID, to cloud: any HistoryCloud) async throws -> Bool {
        let cutoff = Date.now.addingTimeInterval(-Self.deletionLifetime)
        var descriptor = FetchDescriptor<ItemDeletion>(predicate: #Predicate { $0.needsUpload || $0.date < cutoff })
        // CloudKit accepts up to 400 changes at a time. The rest is sent in the next round.
        let limit = 200
        descriptor.fetchLimit = limit
        let deletions = try context.fetch(descriptor)
        guard !deletions.isEmpty else { return true }

        func recordID(_ deletion: ItemDeletion) -> CKRecord.ID {
            CKRecord.ID(recordName: deletion.syncID, zoneID: zone)
        }
        let results = try await cloud.send(
            deletions.filter(\.needsUpload).map { HistoryRecord.record(for: $0, id: recordID($0)) },
            removing: deletions.filter { !$0.needsUpload }.map(recordID))
        try Task.checkCancellation()

        var isDone = deletions.count < limit
        var failure: (any Error)?
        for (id, result) in results.saved {
            // It can have been replaced by a newer copy or removed in the meantime.
            guard let deletion = try deletion(id.recordName) else { continue }
            switch result {
            case .success(let record):
                deletion.cloudRecord = HistoryRecord.metadata(of: record)
                deletion.needsUpload = false
            case .failure(let error as CKError) where error.code == .serverRecordChanged:
                isDone = false
            case .failure(let error as CKError) where error.code == .unknownItem:
                // The record is gone, so it has to be created again.
                deletion.cloudRecord = nil
                isDone = false
            case .failure(let error):
                failure = error
            }
        }
        for (id, result) in results.removed {
            switch result {
            case .success: try deletion(id.recordName).map(context.delete)
            case .failure(let error as CKError) where error.code == .unknownItem:
                try deletion(id.recordName).map(context.delete)
            case .failure(let error): failure = error
            }
        }
        try save()
        if let failure { throw failure }
        return isDone
    }
}
