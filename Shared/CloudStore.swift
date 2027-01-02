import CloudKit

/// What all synced Macs agree on. It is stored apart from history, so that it survives when history is
/// deleted from iCloud.
struct CloudState: Equatable {
    /// Changes whenever history is deleted from iCloud. A Mac that remembers another value must not sync,
    /// because it would upload its history again.
    var historyID: UUID
    /// Nil if history was deleted from iCloud and no Mac has turned sync on since.
    var limits: HistoryLimits?
    /// Whether the Macs recognize text in images. `saveState` leaves this as it is in iCloud.
    var recognizesText = true
}

/// Pastetron's data in iCloud.
protocol CloudStore {
    /// Throws if this device can't use iCloud.
    func checkAccount() async throws
    /// Returns nil only if iCloud answered that there is nothing. Not being able to ask is an error.
    func loadState() async throws -> CloudState?
    func saveState(_ state: CloudState) async throws
    /// Separate from `saveState`, so that it can't undo what another Mac changed in the meantime.
    func saveRecognizesText(_ isOn: Bool) async throws
    /// Creates the place for a history, if there is none yet.
    func createHistory(_ id: UUID) async throws
    /// Deletes every history, except for one that is still in use according to the state.
    func deleteUnusedHistories() async throws
}

enum CloudError: LocalizedError {
    case noAccount
    case noConnection

    var errorDescription: String? {
        switch self {
        case .noAccount:
            String(
                localized:
                    "iCloud is not available. Check in System Settings that you are signed in, and that iCloud is turned on for PasteTron."
            )
        case .noConnection:
            String(localized: "Can't reach iCloud. Check your internet connection.")
        }
    }

    /// CloudKit describes network problems only by an error number.
    static func readable(_ error: any Error) -> any Error {
        switch (error as? CKError)?.code {
        case .networkFailure, .networkUnavailable: noConnection
        default: error
        }
    }
}

struct CloudKitStore: CloudStore {
    private static let stateZone = CKRecordZone.ID(zoneName: "Settings")
    private static let stateID = CKRecord.ID(recordName: "syncState", zoneID: stateZone)

    private enum Field {
        static let historyID = "historyID"
        static let days = "days"
        static let size = "size"
        static let recognizesText = "recognizesText"
    }

    private let container: CKContainer
    var database: CKDatabase { container.privateCloudDatabase }

    init(containerIdentifier: String) {
        container = CKContainer(identifier: containerIdentifier)
    }

    func checkAccount() async throws {
        guard try await container.accountStatus() == .available else { throw CloudError.noAccount }
    }

    func loadState() async throws -> CloudState? {
        guard let record = try await stateRecord() else { return nil }
        guard let id = (record[Field.historyID] as? String).flatMap(UUID.init) else { return nil }
        var limits: HistoryLimits?
        if let days = record[Field.days] as? Int, let size = record[Field.size] as? Int {
            limits = HistoryLimits(days: days, size: size)
        }
        // Missing if no Mac has changed it yet.
        let recognizesText = record[Field.recognizesText] as? Int != 0
        return CloudState(historyID: id, limits: limits, recognizesText: recognizesText)
    }

    func saveState(_ state: CloudState) async throws {
        let record: CKRecord
        if let existing = try await stateRecord() {
            record = existing
        } else {
            _ = try await database.save(CKRecordZone(zoneID: Self.stateZone))
            record = CKRecord(recordType: "SyncState", recordID: Self.stateID)
        }
        record[Field.historyID] = state.historyID.uuidString
        record[Field.days] = state.limits?.days
        record[Field.size] = state.limits?.size
        // Fails if another Mac saved in the meantime, so that no change is lost without notice.
        _ = try await database.save(record)
    }

    func saveRecognizesText(_ isOn: Bool) async throws {
        // The caller has just loaded the state, so without one, history was deleted in the meantime.
        guard let record = try await stateRecord() else { return }
        record[Field.recognizesText] = isOn ? 1 : 0
        _ = try await database.save(record)
    }

    func createHistory(_ id: UUID) async throws {
        _ = try await database.save(CKRecordZone(zoneID: HistoryRecord.zoneID(of: id)))
    }

    func deleteUnusedHistories() async throws {
        // The state must be read last. Another Mac that turns sync on saves the state before it creates
        // its zone, so a zone in this list that is in use is also in the state.
        let zones = try await database.allRecordZones().map(\.zoneID)
        let state = try await loadState()
        let used = state?.limits == nil ? nil : state.map { HistoryRecord.zoneID(of: $0.historyID) }
        let kept = [CKRecordZone.default().zoneID, Self.stateZone, used].compactMap { $0?.zoneName }
        for zone in zones where !kept.contains(zone.zoneName) {
            do {
                _ = try await database.deleteRecordZone(withID: zone)
            } catch let error as CKError where Self.isMissing(error) {
                // Already deleted.
            }
        }
    }

    private func stateRecord() async throws -> CKRecord? {
        do {
            return try await database.record(for: Self.stateID)
        } catch let error as CKError where Self.isMissing(error) {
            return nil
        }
    }

    private static func isMissing(_ error: CKError) -> Bool {
        [.unknownItem, .zoneNotFound, .userDeletedZone].contains(error.code)
    }
}
