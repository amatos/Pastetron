import CloudKit
import Observation
import SwiftData
import UIKit
import os

/// Keeps a copy of the history in iCloud on this device. The Macs own the history and its limits, so this
/// changes something in iCloud only when the user asks for it.
@Observable
final class HistoryMirror {
    enum Status: Equatable {
        /// iCloud has not answered yet.
        case loading
        case upToDate
        /// The user is not signed in to iCloud, or turned it off for PasteTron.
        case noAccount
        /// No Mac syncs its history.
        case syncOff
        case noConnection
        case failed(String)
    }

    var status = Status.loading
    /// Whether the user agreed to store a copy on this device.
    private(set) var hasStarted: Bool
    /// Whether a Mac syncs its history, as last seen. Otherwise there is nothing to add entries to.
    private(set) var hasHistory = false
    /// Whether the user deleted the history from iCloud, but part of it is still there.
    private(set) var isDeletionPending = false
    /// How many entries were erased before they were sent.
    private(set) var lostEntryCount = 0
    /// Whether the user turned the app lock on.
    private(set) var isLockOn = false
    /// Whether copies made in this app can reach other devices through Universal Clipboard.
    private(set) var sharesCopies = false
    /// Set while the user deletes the history from iCloud.
    @ObservationIgnored var deletionTask: Task<Void, any Error>?

    /// How much of each item that is being downloaded has arrived, from 0 to 1.
    var progressOfDownloads: [String: Double] = [:]
    @ObservationIgnored var downloads: [String: Task<Void, any Error>] = [:]

    let container: ModelContainer
    @ObservationIgnored let cloud: (any HistoryCloud)?
    @ObservationIgnored var refreshing: Task<Void, Never>?
    @ObservationIgnored let logger = Logger(subsystem: "Pastetron", category: "mirror")
    var context: ModelContext { container.mainContext }

    init(container: ModelContainer, cloud: (any HistoryCloud)?) throws {
        self.container = container
        self.cloud = cloud
        // Every change is saved together with the progress that belongs to it.
        container.mainContext.autosaveEnabled = false
        hasStarted = try container.mainContext.fetchCount(FetchDescriptor<MirrorProgress>()) > 0
        // Before the list appears, because time has passed since the app was last open.
        try enforceLimits()
        publishProgress()
        // What an upload that was interrupted left behind.
        try? FileManager.default.removeItem(at: Self.uploadFolder)
    }

    /// The user agreed to store a copy on this device.
    func start(withLock isLockOn: Bool = false) throws {
        guard !hasStarted else { return }
        let progress = MirrorProgress()
        progress.isLockOn = isLockOn
        context.insert(progress)
        try save()
        hasStarted = true
    }

    /// Asks iCloud for changes right away and every 15 seconds, until the task is cancelled. That also stops
    /// a fetch, because the files can't be used any more soon after the device is locked.
    func refreshRegularly() async {
        while !Task.isCancelled {
            if hasStarted {
                let task = refreshTask()
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
            }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// Returns when the copy on this device is up to date, or the reason why it isn't is known.
    func refresh() async {
        if hasStarted { await refreshTask().value }
    }

    /// Tells iCloud about a change on this device. A refresh that is already under way can have missed it.
    func sendSoon() {
        Task {
            await refreshing?.value
            await refresh()
        }
    }

    /// The refresh under way, or a new one. It is not part of the caller's task, because SwiftUI cancels
    /// that one when the list changes while the user pulls it down.
    func refreshTask() -> Task<Void, Never> {
        if let refreshing, !refreshing.isCancelled { return refreshing }
        let task = Task {
            let status = await update()
            guard !Task.isCancelled else { return }
            self.status = status
            refreshing = nil
        }
        refreshing = task
        return task
    }

    private func update() async -> Status {
        // The answers would mix with those of the deletion.
        if let deletionTask { _ = await deletionTask.result }
        do {
            try Task.checkCancellation()
            try enforceLimits()
            guard let cloud else { return .failed(String(localized: "This build of PasteTron can't use iCloud.")) }
            return try await follow(cloud)
        } catch {
            // Whatever was not saved would otherwise be saved with the next change.
            context.rollback()
            // The device was locked, so the files can't be used. The next refresh continues.
            guard !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable else { return status }
            logger.error("Could not update history: \(error)")
            if case CloudError.noConnection = CloudError.readable(error) { return .noConnection }
            if (error as? CKError)?.code == .accountTemporarilyUnavailable {
                return .failed(
                    String(localized: "iCloud is temporarily unavailable. PasteTron will try again automatically."))
            }
            return .failed(error.localizedDescription)
        }
    }

    private func follow(_ cloud: any HistoryCloud) async throws -> Status {
        let account = try await cloud.account()
        try Task.checkCancellation()
        let progress = try progress()
        if account != progress.account {
            try erase(progress)
            progress.account = account
            try save()
        }
        guard account != nil else { return .noAccount }

        let state = try await cloud.loadState()
        try Task.checkCancellation()
        if let id = progress.deletionID {
            if state?.historyID == id {
                try await finishDeletion(cloud)
                try Task.checkCancellation()
            } else {
                progress.deletionID = nil
                try save()
            }
        }
        guard let state, let limits = state.limits else {
            // History was deleted from iCloud, or never was there.
            try erase(progress)
            try save()
            return .syncOff
        }
        if state.historyID != progress.historyID {
            try erase(progress)
            progress.historyID = state.historyID
        } else if let old = progress.limits, limits.days > old.days || limits.size > old.size {
            // Items that were deleted from this device may be within the limits again.
            try startOver(progress)
        }
        progress.limits = limits
        try save()

        let zone = HistoryRecord.zoneID(of: state.historyID)
        do {
            // If iCloud has something newer than what this device wanted to change, that has to be fetched
            // first. Whatever is left after a few rounds waits for the next refresh.
            for _ in 0..<3 {
                do {
                    try await fetchChanges(in: zone, from: cloud, progress: progress)
                } catch let error as CKError where error.code == .changeTokenExpired {
                    try startOver(progress)
                    try save()
                    try await fetchChanges(in: zone, from: cloud, progress: progress)
                }
                // A failure in one must not stop the other, so it is thrown after both ran.
                let areDeletionsSent: Result<Bool, any Error>
                do { areDeletionsSent = .success(try await sendDeletions(in: zone, to: cloud)) } catch {
                    areDeletionsSent = .failure(error)
                }
                let areItemsSent = try await sendItems(in: zone, to: cloud)
                if try areDeletionsSent.get(), areItemsSent { break }
            }
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            // Deleted a moment ago, or a Mac that turns sync on has not created it yet. The next
            // refresh tells which.
            try Task.checkCancellation()
            try erase(progress)
            try save()
        }
        try enforceLimits()
        return .upToDate
    }

    private func fetchChanges(
        in zone: CKRecordZone.ID, from cloud: any HistoryCloud, progress: MirrorProgress
    ) async throws {
        while true {
            let changes = try await cloud.changes(in: zone, since: progress.changeToken)
            try Task.checkCancellation()
            for record in changes.records { try apply(record) }
            for id in changes.removed {
                try item(id.recordName).map(context.delete)
                try deletion(id.recordName).map(context.delete)
            }
            // Without the new token, the next refresh asks for the same items again.
            if changes.failure == nil { progress.changeToken = changes.token }
            try save()
            if let failure = changes.failure { throw failure }
            if changes.isLast { return }
        }
    }

    private func apply(_ record: CKRecord) throws {
        let id = record.recordID.recordName
        let existing = try item(id)
        let deletion = try deletion(id)
        switch HistoryRecord.change(in: record) {
        case .copied(let date, let source):
            if let existing {
                // The content of an item never changes.
                existing.copiedAt = date
                existing.source = source
                let choice = HistoryRecord.recognitionChoice(in: record)
                existing.adopt(choice)
                existing.cloudRecord = HistoryRecord.metadata(of: record)
                // If it is an entry from this device, iCloud has it.
                existing.isContentInCloud = true
                // A later choice on this device still has to be sent.
                existing.needsUpload = existing.recognitionChoice != choice
                return
            }
            if let deletion {
                if deletion.date >= date {
                    // iCloud has the item, so the deletion has to be sent again.
                    deletion.cloudRecord = HistoryRecord.metadata(of: record)
                    deletion.needsUpload = true
                    return
                }
                // It was copied again on a Mac after it was removed here.
                context.delete(deletion)
            }
            guard let content = HistoryRecord.content(of: record) else {
                logger.error("Received an item from iCloud without its content")
                return
            }
            let details = HistoryRecord.details(of: record)
            let item = ClipboardItem(content: content, sourceApp: nil, copiedAt: date)
            item.syncID = id
            item.source = source
            item.adopt(HistoryRecord.recognitionChoice(in: record))
            // The size in iCloud includes what was left out. Zero means that it is unknown.
            item.size = details.size ?? 0
            item.imageType = details.imageType
            item.preview = details.preview
            item.imageWidth = details.imageWidth
            item.imageHeight = details.imageHeight
            item.cloudRecord = HistoryRecord.metadata(of: record)
            item.isContentInCloud = true
            item.needsUpload = false
            context.insert(item)
        case .deleted(let date):
            if let existing { context.delete(existing) }
            if let deletion {
                deletion.cloudRecord = HistoryRecord.metadata(of: record)
                deletion.date = max(deletion.date, date)
                deletion.needsUpload = false
            }
        case nil:
            logger.error("Could not read an item from iCloud")
        }
    }

    /// Deletes items outside the limits from this device only. The Macs do the same in iCloud.
    private func enforceLimits() throws {
        guard let limits = try context.fetch(FetchDescriptor<MirrorProgress>()).first?.limits else { return }
        var newestFirst = FetchDescriptor<ClipboardItem>(sortBy: [SortDescriptor(\.copiedAt, order: .reverse)])
        newestFirst.propertiesToFetch = [\.copiedAt, \.size]
        let outside = limits.itemsOutside(try context.fetch(newestFirst), now: .now)
        guard !outside.isEmpty else { return }
        outside.forEach(context.delete)
        try save()
    }

    /// Deletes everything from this device, because the history is gone or can't be used any more.
    func erase(_ progress: MirrorProgress) throws {
        progress.lostEntryCount += try context.fetchCount(Self.waitingEntries)
        try startOver(progress)
        try context.fetch(Self.unsentItems).forEach(context.delete)
        try context.fetch(FetchDescriptor<ItemDeletion>()).forEach(context.delete)
        progress.historyID = nil
        progress.limits = nil
    }

    /// Makes the next fetch download everything again. Changes that still have to be sent are kept.
    private func startOver(_ progress: MirrorProgress) throws {
        try context.fetch(FetchDescriptor<ClipboardItem>(predicate: #Predicate { !$0.needsUpload }))
            .forEach(context.delete)
        progress.changeToken = nil
        status = .loading
    }

    func progress() throws -> MirrorProgress {
        if let progress = try context.fetch(FetchDescriptor<MirrorProgress>()).first { return progress }
        let progress = MirrorProgress()
        context.insert(progress)
        return progress
    }

    func item(_ id: String) throws -> ClipboardItem? {
        try context.fetch(FetchDescriptor<ClipboardItem>(predicate: #Predicate { $0.syncID == id })).first
    }

    func deletion(_ id: String) throws -> ItemDeletion? {
        try context.fetch(FetchDescriptor<ItemDeletion>(predicate: #Predicate { $0.syncID == id })).first
    }

    func save() throws {
        try context.save()
        publishProgress()
    }

    /// Views follow these copies, because they change only together with what was saved.
    private func publishProgress() {
        let progress = try? context.fetch(FetchDescriptor<MirrorProgress>()).first
        let (hasHistory, isPending) = (progress?.historyID != nil, progress?.deletionID != nil)
        let lost = progress?.lostEntryCount ?? 0
        // Setting the same value again would also update the views.
        if self.hasHistory != hasHistory { self.hasHistory = hasHistory }
        if isDeletionPending != isPending { isDeletionPending = isPending }
        if lostEntryCount != lost { lostEntryCount = lost }
        if isLockOn != (progress?.isLockOn ?? false) { isLockOn.toggle() }
        if sharesCopies != (progress?.sharesCopies ?? false) { sharesCopies.toggle() }
    }

    func setLock(_ isOn: Bool) throws { try set(\.isLockOn, to: isOn) }

    func setSharesCopies(_ isOn: Bool) throws { try set(\.sharesCopies, to: isOn) }

    private func set(_ setting: ReferenceWritableKeyPath<MirrorProgress, Bool>, to isOn: Bool) throws {
        do {
            try progress()[keyPath: setting] = isOn
            try save()
        } catch {
            context.rollback()
            throw error
        }
    }

    /// The user has seen how many entries were lost.
    func forgetLostEntries() {
        do {
            try progress().lostEntryCount = 0
            try save()
        } catch {
            context.rollback()
            logger.error("Could not store that the user saw a message: \(error)")
        }
    }
}
