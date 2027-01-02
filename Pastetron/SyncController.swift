import CloudKit
import Foundation
import Observation
import os

/// Turns iCloud sync on and off, and keeps this Mac in agreement with the user's other Macs.
@Observable
final class SyncController {
    /// Why sync is not working, or why it was turned off.
    var message: SyncMessage? {
        problems.min { $0.key.rawValue < $1.key.rawValue }.map { SyncMessage(text: $0.value) } ?? notice
    }
    /// True while a change that the user asked for is under way.
    private(set) var isBusy = false

    var isAvailable: Bool { cloud != nil }
    var isOn: Bool { isAvailable && settings.isSyncOn }
    /// Sync was on in the App Store release, which shares its history and settings with the free version.
    /// It continues when that release is opened again.
    var isPaused: Bool { !isAvailable && settings.isSyncOn }
    /// Items from iCloud are still on their way to this Mac, so clearing its history would miss them.
    var isMissingItems: Bool { isOn && (settings.isFullFetchPending || isFetchingAll) }
    /// Kept here, because views don't notice when the sync progress in the database changes.
    private var isFetchingAll = false
    /// Items that were removed on this Mac are still in iCloud, and stay there while sync is off.
    var hasUnsentRemovals: Bool { history?.hasUnsentRemovals ?? false }

    /// While the user looks at history, iCloud is asked for changes more often.
    @ObservationIgnored var isHistoryOpen: () -> Bool = { false }

    /// What can fail, the most important first. Each problem stays until the same step succeeds.
    private enum Step: Int { case state, fetch, upload }
    private var problems: [Step: String] = [:]
    /// Why sync was turned off.
    private var notice: SyncMessage?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let store: HistoryStore
    @ObservationIgnored private let cloud: (any SyncingCloudStore)?
    /// Both are nil while sync is off.
    @ObservationIgnored private var history: SyncedHistory?
    @ObservationIgnored private var engine: (any SyncEngine)?
    /// Counts the changes made on this Mac, to notice when an answer from iCloud is out of date.
    @ObservationIgnored private var changeCount = 0
    @ObservationIgnored private var lastCheck: ContinuousClock.Instant?
    @ObservationIgnored private let deletionRetryInterval: Duration
    @ObservationIgnored private var deletionTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "Pastetron", category: "sync")

    init(
        settings: AppSettings, store: HistoryStore, cloud: (any SyncingCloudStore)?,
        deletionRetryInterval: Duration = .seconds(15)
    ) {
        self.settings = settings
        self.store = store
        self.cloud = cloud
        self.deletionRetryInterval = deletionRetryInterval
        store.onChange = { [weak self] in self?.engine?.send() }
        if isOn, let id = settings.syncedHistoryID {
            let history = SyncedHistory(historyID: id, store: store)
            // A history file that was moved aside or deleted has no sync progress, so nothing would ever be
            // uploaded. Sync has to be turned on again then.
            // If that can't be read right now, sync stays on.
            if (try? history.hasProgress) ?? true { startEngine(for: history) } else { forgetSync() }
        }
        updateStore()
        if settings.isCloudDeletionPending { finishDeletion() }
    }

    /// The limits that the user's other Macs share, or nil if there are none.
    func cloudLimits() async throws -> HistoryLimits? {
        guard let cloud else { throw CloudError.noAccount }
        try await cloud.checkAccount()
        return try await cloud.loadState()?.limits
    }

    /// Merges this Mac's history with the one in iCloud. The limits then apply to all synced Macs.
    func turnOn(limits: HistoryLimits) async throws {
        guard let cloud, !settings.isSyncOn else { return }
        try await change {
            try await cloud.checkAccount()
            let state = CloudState(historyID: try await cloud.loadState()?.historyID ?? UUID(), limits: limits)
            // The limits come first. Otherwise other Macs could delete what this one uploads.
            try await cloud.saveState(state)
            try await cloud.createHistory(state.historyID)
            let history = SyncedHistory(historyID: state.historyID, store: store)
            try history.start()
            settings.historyLimits = limits
            settings.syncedHistoryID = state.historyID
            settings.isCloudDeletionPending = false
            // If this Mac and iCloud disagree, off wins.
            settings.isRecognizesTextPending = !settings.recognizesText
            settings.isSyncOn = true
            updateStore()
            startEngine(for: history)
        }
        lastCheck = nil
        await checkIfDue()
    }

    /// This Mac keeps its history. What is in iCloud stays there for the other Macs.
    func turnOff() {
        stop()
    }

    /// Deletes history from iCloud and turns sync off on all Macs, which keep their local history.
    func deleteFromCloud() async throws {
        guard let cloud else { return }
        try await change {
            try await cloud.checkAccount()
            // Other Macs stop syncing when they see the new ID, so it must be there first.
            try await cloud.saveState(CloudState(historyID: UUID(), limits: nil))
            stop()
            settings.isCloudDeletionPending = true
            do {
                try await cloud.deleteUnusedHistories()
                settings.isCloudDeletionPending = false
            } catch {
                finishDeletion()
                throw error
            }
        }
    }

    /// Tries again until history is deleted from iCloud. If a Mac turns sync on in the meantime, its
    /// history stays.
    private func finishDeletion() {
        guard let cloud else { return }
        deletionTask?.cancel()
        deletionTask = Task { [settings, deletionRetryInterval, logger] in
            while !Task.isCancelled, settings.isCloudDeletionPending {
                do {
                    try await cloud.deleteUnusedHistories()
                    settings.isCloudDeletionPending = false
                } catch {
                    logger.error("Could not finish deleting history from iCloud: \(error)")
                    try? await Task.sleep(for: deletionRetryInterval)
                }
            }
        }
    }

    /// Changes the limits on all synced Macs.
    func changeLimits(to limits: HistoryLimits) async throws {
        if isOn, let cloud, let id = settings.syncedHistoryID {
            try await change {
                guard try await cloud.loadState()?.historyID == id else {
                    // Sync was turned off by another Mac, so this only concerns the local history.
                    stop()
                    return
                }
                try await cloud.saveState(CloudState(historyID: id, limits: limits))
            }
        }
        settings.historyLimits = limits
    }

    /// Turns text recognition on or off on all synced Macs. This Mac doesn't wait for iCloud, and tells it once
    /// there is a connection. In the free version, that is after the App Store release is opened again.
    func changeRecognizesText(to isOn: Bool) {
        store.setRecognizesText(isOn)
        guard settings.isSyncOn else { return }
        settings.isRecognizesTextPending = true
        // An answer that is on its way must not undo this.
        changeCount += 1
        Task { await refresh() }
    }

    /// Meant to be called every few seconds, and when history opens. Asks iCloud for changes from other
    /// Macs every five minutes, every 15 seconds while history is open, or right away if iCloud could not
    /// be reached the last time. Announcements from macOS are not used, because not all of them arrive.
    func checkIfDue(now: ContinuousClock.Instant = .now) async {
        guard isOn else { return }
        let interval: Duration = isHistoryOpen() ? .seconds(15) : .seconds(300)
        let isRetry = problems[.state] != nil || problems[.fetch] != nil || settings.isRecognizesTextPending
        if !isRetry, let lastCheck, now - lastCheck < interval { return }
        lastCheck = now
        guard await refresh(), var engine, let history else { return }
        do {
            try await engine.fetch()
            // Sync can have been turned off in the meantime.
            guard engine === self.engine else { return }
            if settings.isFullFetchPending {
                // Only now, because without its state the engine can't tell what was deleted from iCloud.
                engine.stop()
                history.fetchAgain()
                settings.isFullFetchPending = false
                startEngine(for: history)
                guard let restarted = self.engine else { return }
                engine = restarted
                try await engine.fetch()
                guard engine === self.engine else { return }
            }
            problems[.fetch] = nil
            history.finishFetching()
            isFetchingAll = !history.hasFetched
            engine.send()
        } catch {
            if engine === self.engine { report(error, in: .fetch) }
        }
    }

    /// Adopts the limits and the text recognition setting that other Macs changed. Returns whether the limits on
    /// this Mac are up to date.
    @discardableResult
    func refresh() async -> Bool {
        guard isOn, let cloud, !isBusy else { return false }
        let changeCount = changeCount
        do {
            let state = try await cloud.loadState()
            let isCurrent = state?.historyID == settings.syncedHistoryID && state?.limits != nil
            // The engine knows why the history is gone, and turns sync off accordingly.
            if !isCurrent { try await engine?.fetch() }
            guard isOn, !isBusy, changeCount == self.changeCount else { return false }
            guard isCurrent, let state, let limits = state.limits else {
                stop(because: Self.deletedNotice)
                return false
            }
            if settings.historyLimits != limits { settings.historyLimits = limits }
            if settings.isRecognizesTextPending {
                try await cloud.saveRecognizesText(settings.recognizesText)
                guard isOn, !isBusy, changeCount == self.changeCount else { return false }
                settings.isRecognizesTextPending = false
            } else if settings.recognizesText != state.recognizesText {
                store.setRecognizesText(state.recognizesText)
            }
            problems[.state] = nil
            return true
        } catch let error as CKError where error.code == .serverRecordChanged {
            // Something else saved the state at the same time. The next check tries again.
            return false
        } catch {
            if isOn { report(error, in: .state) }
            return false
        }
    }

    private static let deletedNotice = SyncMessage(
        text: String(
            localized: "Sync was turned off because history was deleted from iCloud. This Mac kept its history."))

    private func startEngine(for history: SyncedHistory) {
        guard let cloud else { return }
        self.history = history
        isFetchingAll = !history.hasFetched
        engine = cloud.startSync(of: history) { [weak self] in self?.handle($0) }
    }

    private func handle(_ event: SyncEvent) {
        guard isOn else { return }
        switch event {
        case .uploaded:
            problems[.upload] = nil
        case .uploadFailed(let error):
            report(error, in: .upload)
            // One reason to fail is that another Mac deleted history from iCloud.
            Task { await refresh() }
        case .disconnected:
            // The next check tries again, and explains the problem if it is still there.
            lastCheck = nil
        case .historyDeleted(.byPastetron):
            stop(because: Self.deletedNotice)
        case .historyDeleted(.byUser):
            stop(
                because: SyncMessage(
                    text: String(
                        localized:
                            "PasteTron's data was deleted from iCloud in System Settings, or your encrypted data was reset. Sync was turned off, and this Mac deleted its history too."
                    )))
            do {
                try store.removeAll()
            } catch {
                notice = SyncMessage(
                    text: String(
                        localized:
                            "PasteTron's data was deleted from iCloud in System Settings, or your encrypted data was reset. Sync was turned off, but this Mac could not read its history to delete it, so items may still be here."
                    ))
            }
        case .accessLost:
            stop(because: .accessLost)
        case .accountChanged:
            stop(
                because: SyncMessage(
                    text: String(
                        localized: "Sync was turned off because the iCloud account changed. This Mac kept its history.")
                ))
        }
    }

    private func change(_ work: () async throws -> Void) async throws {
        guard !isBusy else { throw CancellationError() }
        isBusy = true
        changeCount += 1
        defer { isBusy = false }
        problems = [:]
        notice = nil
        try await work()
    }

    private func stop(because notice: SyncMessage? = nil) {
        changeCount += 1
        engine?.stop()
        engine = nil
        forgetSync()
        problems = [:]
        self.notice = notice
        updateStore()
    }

    private func forgetSync() {
        settings.isSyncOn = false
        settings.syncedHistoryID = nil
        settings.isFullFetchPending = false
        settings.isRecognizesTextPending = false
        do {
            try history?.stop()
        } catch {
            logger.error("Could not delete the sync state: \(error)")
        }
        history = nil
    }

    /// With sync on, deleting items deletes them on all Macs. This Mac may have old limits, so it must
    /// ask iCloud for the current ones first.
    private func updateStore() {
        store.confirmLimits = isOn ? { [weak self] in await self?.refresh() ?? false } : nil
    }

    private func report(_ error: any Error, in step: Step) {
        logger.error("Sync failed: \(error)")
        problems[step] =
            if case CloudError.noConnection = CloudError.readable(error) {
                String(localized: "Can't reach iCloud. PasteTron will try again automatically.")
            } else {
                error.localizedDescription
            }
    }
}
