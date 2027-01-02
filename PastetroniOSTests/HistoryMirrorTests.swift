import CloudKit
import Foundation
import SwiftData
import Testing

@testable import PastetroniOS

@MainActor
struct HistoryMirrorTests {
    private let cloud = FakeHistoryCloud()
    private let container: ModelContainer
    private let mirror: HistoryMirror

    init() throws {
        container = try MirrorDatabase.open(
            ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        mirror = try HistoryMirror(container: container, cloud: cloud)
        try mirror.start()
    }

    /// An item as a Mac records it.
    private func item(_ text: String, hoursAgo: Double = 0) -> ClipboardItem {
        ClipboardItem(
            content: CapturedContent(text: text), sourceApp: nil, copiedAt: .now.addingTimeInterval(-hoursAgo * 3600))
    }

    private func items() throws -> [ClipboardItem] {
        try container.mainContext.fetch(FetchDescriptor(sortBy: [SortDescriptor(\.copiedAt, order: .reverse)]))
    }

    private func texts() throws -> [String] { try items().map(\.text) }

    // MARK: Fetching

    @Test func downloadsNothingBeforeTheUserAgrees() async throws {
        let container = try MirrorDatabase.open(
            ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let mirror = try HistoryMirror(container: container, cloud: cloud)
        await mirror.refresh()
        #expect(!mirror.hasStarted)
        #expect(cloud.callCount == 0)

        try mirror.start()
        await mirror.refresh()
        #expect(mirror.status == .upToDate)
        #expect(try HistoryMirror(container: container, cloud: cloud).hasStarted)
    }

    @Test func itemsArriveWithTheirDetailsButWithoutTheirImage() async throws {
        let image = ClipboardItem(
            content: CapturedContent(image: CapturedImage(data: Data(count: 500_000), type: "public.png")),
            sourceApp: nil, copiedAt: .now)
        image.source = ItemSource(app: "com.example.app", name: "Example", color: 0x123456)
        image.preview = Data("preview".utf8)
        image.imageWidth = 40
        image.imageHeight = 20
        try cloud.save(image)
        await mirror.refresh()

        let item = try #require(try items().first)
        #expect(mirror.status == .upToDate)
        #expect(item.syncID == image.syncID)
        #expect(item.copiedAt == image.copiedAt)
        #expect(item.source == image.source)
        #expect(item.typeName == "Image")
        #expect(item.preview == image.preview)
        #expect(item.imageWidth == 40)
        #expect(item.imageHeight == 20)
        #expect(item.imageData == nil)
        #expect(item.size == 500_000)
        #expect(!item.needsUpload)
    }

    @Test func largeFormattingIsLeftOutButTheItemStaysRichText() async throws {
        try cloud.save(
            ClipboardItem(
                content: CapturedContent(text: "rich", rtf: Data(count: 200_000)), sourceApp: nil, copiedAt: .now))
        await mirror.refresh()
        let item = try #require(try items().first)
        #expect(item.rtf == nil)
        #expect(item.typeName == "Rich Text")
        #expect(item.size == 200_004)
    }

    @Test func itemsFromEarlierVersionsArriveWithoutDetails() async throws {
        let record = CKRecord(
            recordType: HistoryRecord.type, recordID: CKRecord.ID(recordName: "old", zoneID: cloud.zone))
        record.encryptedValues["copiedAt"] = Date.now.timeIntervalSinceReferenceDate
        record.encryptedValues["text"] = Data()
        record.encryptedValues["imageType"] = "public.png"
        cloud.save(record)
        await mirror.refresh()
        let item = try #require(try items().first)
        #expect(item.typeName == "Image")
        #expect(item.sourceAppName == nil)
        #expect(item.preview == nil)
        #expect(item.size == 0)
    }

    @Test func laterChangesAreFetchedFromWhereTheLastFetchEnded() async throws {
        let (first, second, third) = (
            item("first", hoursAgo: 3), item("second", hoursAgo: 2), item("third", hoursAgo: 1)
        )
        for item in [first, second, third] { try cloud.save(item) }
        cloud.pageSize = 2
        await mirror.refresh()
        #expect(try texts() == ["third", "second", "first"])

        first.copiedAt = .now
        first.source = ItemSource(app: "com.example.other", name: "Other")
        try cloud.save(first)
        cloud.delete(second)
        cloud.removeRecord(of: third)
        await mirror.refresh()
        #expect(try texts() == ["first"])
        #expect(try items().first?.sourceAppName == "Other")
        #expect(cloud.requests == [nil, Data("2".utf8), Data("3".utf8), Data("5".utf8)])
    }

    @Test func textRecognitionChoicesArrive() async throws {
        let (off, later) = (item("off", hoursAgo: 1), item("later", hoursAgo: 2))
        off.adopt(RecognitionChoice(isOn: false, changedAt: .now))
        for item in [off, later] { try cloud.save(item) }
        await mirror.refresh()
        #expect(try items().map(\.recognizesText) == [false, true])

        later.adopt(RecognitionChoice(isOn: false, changedAt: .now))
        try cloud.save(later)
        await mirror.refresh()
        #expect(try items().map(\.recognizesText) == [false, false])
    }

    @Test func anItemThatCantBeReadIsFetchedAgain() async throws {
        let (good, bad) = (item("good"), item("bad", hoursAgo: 1))
        try cloud.save(good)
        try cloud.save(bad)
        cloud.unreadable = [bad.syncID!]
        await mirror.refresh()
        #expect(try texts() == ["good"])
        #expect(mirror.status.problem != nil)

        cloud.unreadable = []
        await mirror.refresh()
        #expect(try texts() == ["good", "bad"])
        #expect(mirror.status == .upToDate)
    }

    @Test func anExpiredTokenDownloadsEverythingAgain() async throws {
        let (kept, gone) = (item("kept"), item("gone"))
        try cloud.save(gone)
        try cloud.save(kept)
        await mirror.refresh()
        cloud.forget(gone)
        cloud.changesError = CKError(.changeTokenExpired)
        await mirror.refresh()
        #expect(try texts() == ["kept"])
        #expect(cloud.requests == [nil, Data("2".utf8), nil])
        #expect(mirror.status == .upToDate)
    }

    @Test func nothingIsStoredAfterTheUserLeft() async throws {
        try cloud.save(item("late"))
        let loop = Task { await mirror.refreshRegularly() }
        cloud.duringChanges = {
            loop.cancel()
            // Lets the loop notice before the answer arrives.
            try? await Task.sleep(for: .milliseconds(100))
        }
        await loop.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(try items().isEmpty)
        #expect(mirror.status == .loading)

        cloud.duringChanges = {}
        await mirror.refresh()
        #expect(try texts() == ["late"])
    }

    // MARK: Deleted history and lost access

    @Test func deletedHistoryIsErased() async throws {
        try cloud.save(item("text"))
        await mirror.refresh()
        cloud.state = CloudState(historyID: UUID(), limits: nil)
        await mirror.refresh()
        #expect(try items().isEmpty)
        #expect(mirror.status == .syncOff)
        #expect(mirror.hasStarted)
    }

    @Test func aNewHistoryReplacesTheOldOne() async throws {
        try cloud.save(item("old"))
        await mirror.refresh()
        cloud.state?.historyID = UUID()
        try cloud.save(item("new"))
        await mirror.refresh()
        #expect(try texts() == ["new"])
        #expect(cloud.requests == [nil, nil])
    }

    /// The same as when the user deletes PasteTron's data in the Settings app, until the state is gone too.
    @Test(arguments: [CKError.Code.zoneNotFound, .userDeletedZone])
    func aMissingHistoryIsErased(code: CKError.Code) async throws {
        try cloud.save(item("text"))
        await mirror.refresh()
        cloud.changesError = CKError(code)
        await mirror.refresh()
        #expect(try items().isEmpty)
        cloud.state = nil
        await mirror.refresh()
        #expect(mirror.status == .syncOff)
    }

    @Test func lostAccessErasesTheCopy() async throws {
        try cloud.save(item("text"))
        await mirror.refresh()
        cloud.accountID = nil
        await mirror.refresh()
        #expect(try items().isEmpty)
        #expect(mirror.status == .noAccount)

        cloud.accountID = "account"
        await mirror.refresh()
        #expect(try texts() == ["text"])
    }

    @Test func anotherAccountErasesTheCopy() async throws {
        try cloud.save(item("mine"))
        await mirror.refresh()
        cloud.accountID = "other"
        cloud.state = nil
        await mirror.refresh()
        #expect(try items().isEmpty)
        #expect(mirror.status == .syncOff)
    }

    @Test func theCopyStaysWhileICloudIsUnavailable() async throws {
        try cloud.save(item("text"))
        await mirror.refresh()
        cloud.accountError = CKError(.accountTemporarilyUnavailable)
        await mirror.refresh()
        #expect(try texts() == ["text"])
        #expect(mirror.status.problem?.contains("temporarily") == true)

        cloud.isOffline = true
        await mirror.refresh()
        #expect(try texts() == ["text"])
        #expect(mirror.status == .noConnection)
    }

    @Test func aBuildWithoutICloudSaysSo() async throws {
        let mirror = try HistoryMirror(container: container, cloud: nil)
        await mirror.refresh()
        #expect(mirror.status.problem?.contains("can't use iCloud") == true)
    }

    // MARK: Limits

    @Test func itemsOutsideTheLimitsAreDeletedFromThisDevice() async throws {
        cloud.state?.limits = HistoryLimits(days: 1, size: 9)
        for item in [item("four", hoursAgo: 1), item("five5", hoursAgo: 2), item("6", hoursAgo: 3)] {
            try cloud.save(item)
        }
        try cloud.save(item("", hoursAgo: 25))
        await mirror.refresh()
        #expect(try texts() == ["four", "five5"])
    }

    @Test func theLastKnownLimitsApplyWithoutAConnection() async throws {
        try cloud.save(item("new"))
        try cloud.save(item("old", hoursAgo: 23))
        await mirror.refresh()
        #expect(try items().count == 2)
        cloud.isOffline = true
        let old = try #require(try items().last)
        old.copiedAt = old.copiedAt.addingTimeInterval(-2 * 3600)
        try container.mainContext.save()

        // Right away when the app opens, before iCloud is asked.
        _ = try HistoryMirror(container: container, cloud: cloud)
        #expect(try texts() == ["new"])
    }

    @Test func raisedLimitsBringItemsBack() async throws {
        try cloud.save(item("old", hoursAgo: 48))
        await mirror.refresh()
        #expect(try items().isEmpty)
        cloud.state?.limits = HistoryLimits(days: 7, size: 250_000_000)
        await mirror.refresh()
        #expect(try texts() == ["old"])
    }

    // MARK: Storage

    @Test func theCopySurvivesARestartAndIsNotBackedUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try cloud.save(item("text"))
        let mirror = try HistoryMirror(container: MirrorDatabase.open(in: folder), cloud: cloud)
        try mirror.start()
        await mirror.refresh()

        let container = try MirrorDatabase.open(in: folder)
        let reopened = try HistoryMirror(container: container, cloud: cloud)
        #expect(try container.mainContext.fetch(FetchDescriptor<ClipboardItem>()).map(\.text) == ["text"])
        await reopened.refresh()
        #expect(cloud.requests == [nil, Data("1".utf8)])
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
