import CloudKit
import Foundation
import SwiftData
import Testing

@testable import Pastetron

/// Stands in for iCloud. Several Macs can sync with it, and like CloudKit it refuses changes to records
/// that a Mac doesn't know the latest version of.
@MainActor
final class FakeCloud: SyncingCloudStore {
    enum Failure: Error { case offline }

    struct Zone {
        var records: [String: (record: CKRecord, version: Int)] = [:]
        var removals: [String: Int] = [:]
    }

    var state: CloudState?
    var isNetworkDown = false
    var isOffline = false
    /// When false, the user is signed out of iCloud, or turned it off for Pastetron.
    var hasAccount = true
    /// When false, deleting history fails.
    var canDelete = true
    var uploadError: CKError?
    var zones: [CKRecordZone.ID: Zone] = [:]
    /// Why a zone is gone, if not because Pastetron deleted it.
    var deletionReason = SyncEvent.Deletion.byPastetron
    /// What the engine reports about the account at the next fetch.
    var accountEvent: SyncEvent?
    /// What was changed, in order.
    private(set) var log: [String] = []
    private(set) var fetchCount = 0
    /// Runs while an answer is on its way.
    var duringLoad: () async -> Void = {}
    var duringRecognitionSave: () async throws -> Void = {}
    private var version = 0
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    init(state: CloudState? = nil) {
        self.state = state
        if let state { zones[HistoryRecord.zoneID(of: state.historyID)] = Zone() }
    }

    isolated deinit { try? FileManager.default.removeItem(at: folder) }

    var records: [CKRecord] { zones.values.flatMap { $0.records.values.map(\.record) } }

    func checkAccount() async throws {
        try connect()
        guard hasAccount else { throw CloudError.noAccount }
    }

    func loadState() async throws -> CloudState? {
        try connect()
        let answer = state
        await duringLoad()
        return answer
    }

    func saveState(_ state: CloudState) async throws {
        try connect()
        let recognizesText = self.state?.recognizesText ?? true
        self.state = state
        self.state?.recognizesText = recognizesText
        log.append("save")
    }

    func saveRecognizesText(_ isOn: Bool) async throws {
        try connect()
        try await duringRecognitionSave()
        state?.recognizesText = isOn
    }

    func createHistory(_ id: UUID) async throws {
        try connect()
        let zone = HistoryRecord.zoneID(of: id)
        if zones[zone] == nil { zones[zone] = Zone() }
    }

    func deleteUnusedHistories() async throws {
        try connect()
        guard canDelete else { throw Failure.offline }
        let used = state?.limits == nil ? nil : state.map { HistoryRecord.zoneID(of: $0.historyID) }
        zones = zones.filter { $0.key == used }
        log.append("delete")
    }

    func startSync(of history: SyncedHistory, onEvent: @escaping (SyncEvent) -> Void) -> any SyncEngine {
        FakeEngine(cloud: self, history: history, onEvent: onEvent)
    }

    func connect() throws {
        if isNetworkDown { throw CKError(.networkFailure) }
        if isOffline { throw Failure.offline }
    }

    fileprivate func countFetch() { fetchCount += 1 }

    /// Changes only the fields that are part of the upload, like CloudKit.
    fileprivate func save(_ upload: CKRecord) throws {
        version += 1
        let id = upload.recordID
        let stored =
            zones[id.zoneID]?.records[id.recordName]?.record ?? CKRecord(recordType: upload.recordType, recordID: id)
        let encrypted = Set(upload.encryptedValues.changedKeys())
        for key in encrypted { stored.encryptedValues[key] = upload.encryptedValues[key] }
        for key in upload.changedKeys() where !encrypted.contains(key) {
            guard let file = upload[key] as? CKAsset, let url = file.fileURL else {
                stored[key] = upload[key]
                continue
            }
            // Pastetron deletes its file after the upload.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appending(path: UUID().uuidString)
            try FileManager.default.copyItem(at: url, to: copy)
            stored[key] = CKAsset(fileURL: copy)
        }
        zones[id.zoneID]?.records[id.recordName] = (stored, version)
    }

    fileprivate func remove(_ id: CKRecord.ID) {
        version += 1
        zones[id.zoneID]?.records[id.recordName] = nil
        zones[id.zoneID]?.removals[id.recordName] = version
    }

    fileprivate var currentVersion: Int { version }
}

/// Syncs right away instead of when macOS finds it convenient.
@MainActor
private final class FakeEngine: SyncEngine {
    /// Stored like the state of the real engine, so that it survives a restart.
    private struct State: Codable {
        var fetched = 0
        var known: [String: Int] = [:]
    }

    private let cloud: FakeCloud
    private let history: SyncedHistory
    private let onEvent: (SyncEvent) -> Void
    private var isStopped = false
    private var isSending = false
    /// Each image is prepared once, even if it can't be read.
    private var prepared: Set<CKRecord.ID> = []
    private var state: State {
        didSet { if !isStopped { history.engineState = try? JSONEncoder().encode(state) } }
    }

    init(cloud: FakeCloud, history: SyncedHistory, onEvent: @escaping (SyncEvent) -> Void) {
        self.cloud = cloud
        self.history = history
        self.onEvent = onEvent
        state = history.engineState.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    func fetch() async throws {
        try cloud.connect()
        cloud.countFetch()
        guard !isStopped else { return }
        if let event = cloud.accountEvent {
            onEvent(event)
            return
        }
        guard let zone = cloud.zones[history.zoneID] else {
            // iCloud only tells what was deleted since the last fetch.
            if state.fetched > 0 { onEvent(.historyDeleted(cloud.deletionReason)) }
            return
        }
        let changed = zone.records.filter { $0.value.version > state.fetched }
        let removed = zone.removals.filter { $0.value > state.fetched && zone.records[$0.key] == nil }.map(\.key)
        for (id, entry) in changed { state.known[id] = entry.version }
        state.fetched = cloud.currentVersion
        history.apply(
            changed.values.map(\.record),
            removed: removed.map { CKRecord.ID(recordName: $0, zoneID: history.zoneID) })
        send()
    }

    func send() {
        guard !isStopped, !isSending else { return }
        guard (try? cloud.connect()) != nil else {
            onEvent(.disconnected)
            return
        }
        let images = history.pendingChanges().compactMap { change -> CKRecord.ID? in
            guard case .saveRecord(let id) = change, !prepared.contains(id) else { return nil }
            return history.imageToPrepare(for: id) == nil ? nil : id
        }
        guard images.isEmpty else {
            prepared.formUnion(images)
            Task {
                for id in images { await history.prepareUpload(of: id) }
                send()
            }
            return
        }
        isSending = true
        defer { isSending = false }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        for _ in 0..<10 {
            let changes = history.pendingChanges()
            guard !changes.isEmpty, !isStopped else { return }
            for change in changes { if !send(change, folder: folder) { return } }
        }
        Issue.record("Uploading never ends")
    }

    private func send(_ change: CKSyncEngine.PendingRecordZoneChange, folder: URL) -> Bool {
        if let error = cloud.uploadError {
            onEvent(.uploadFailed(error))
            return false
        }
        guard let zone = cloud.zones[history.zoneID] else {
            onEvent(.uploadFailed(CKError(.zoneNotFound)))
            return false
        }
        switch change {
        case .deleteRecord(let id):
            cloud.remove(id)
            history.apply([], removed: [id])
        case .saveRecord(let id):
            guard let record = history.record(for: id, folder: folder) else { return true }
            let current = zone.records[id.recordName]
            if let current, current.version != state.known[id.recordName] {
                state.known[id.recordName] = current.version
                history.apply([current.record])
                return true
            }
            do { try cloud.save(record) } catch { Issue.record(error) }
            state.known[id.recordName] = cloud.currentVersion
            history.didUpload(record)
            onEvent(.uploaded)
        @unknown default: break
        }
        return true
    }

    func stop() { isStopped = true }
}

/// One Mac with its own history and settings.
@MainActor
final class FakeMac {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let cloud: FakeCloud
    private(set) var settings: AppSettings
    private(set) var store: HistoryStore
    private(set) var sync: SyncController
    private let suiteName = UUID().uuidString
    private var now = ContinuousClock.now

    init(cloud: FakeCloud = FakeCloud()) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.cloud = cloud
        settings = AppSettings(defaults: UserDefaults(suiteName: suiteName)!)
        store = HistoryStore(container: try HistoryDatabase.open(folder: folder), settings: settings)
        sync = SyncController(settings: settings, store: store, cloud: cloud, deletionRetryInterval: .milliseconds(10))
    }

    isolated deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    /// Quits and opens Pastetron again. The free version has no iCloud access.
    func restart(asFreeVersion isFree: Bool = false) throws {
        settings = AppSettings(defaults: UserDefaults(suiteName: suiteName)!)
        store = HistoryStore(container: try HistoryDatabase.open(folder: folder), settings: settings)
        sync = SyncController(
            settings: settings, store: store, cloud: isFree ? nil : cloud, deletionRetryInterval: .milliseconds(10))
    }

    /// Lets five minutes pass.
    func check() async {
        now += .seconds(301)
        await sync.checkIfDue(now: now)
    }

    func copy(_ text: String, at date: Date = .now) {
        store.add(CapturedContent(text: text), at: date)
    }

    func items() throws -> [ClipboardItem] {
        try store.context.fetch(FetchDescriptor(sortBy: [SortDescriptor(\.copiedAt, order: .reverse)]))
    }

    func texts() throws -> [String] { try items().map(\.text) }

    func remove(_ text: String) throws {
        store.remove(try #require(try items().first { $0.text == text }))
    }

    /// Images are uploaded only after their preview was made.
    func waitForUploads() async throws {
        for _ in 0..<300 where try items().contains(where: \.needsUpload) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try items().allSatisfy { !$0.needsUpload })
    }

    func waitForDeletion() async throws {
        for _ in 0..<300 where settings.isCloudDeletionPending { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!settings.isCloudDeletionPending)
    }
}
