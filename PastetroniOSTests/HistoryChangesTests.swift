import CloudKit
import Foundation
import SwiftData
import Testing
import UIKit
import UniformTypeIdentifiers

@testable import PastetroniOS

/// Searching, copying and removing.
@MainActor
struct HistoryChangesTests {
    private let cloud = FakeHistoryCloud()
    private let container: ModelContainer
    private let mirror: HistoryMirror

    init() throws {
        container = try MirrorDatabase.open(
            ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        mirror = try HistoryMirror(container: container, cloud: cloud)
        try mirror.start()
    }

    private static let image = CapturedContent(image: CapturedImage(data: Data(count: 500_000), type: "public.png"))

    /// An item that a Mac recorded and this device fetched.
    private func fetched(_ content: CapturedContent, hoursAgo: Double = 1) async throws -> (
        mac: ClipboardItem, here: ClipboardItem
    ) {
        let item = ClipboardItem(content: content, sourceApp: nil, copiedAt: .now.addingTimeInterval(-hoursAgo * 3600))
        try cloud.save(item)
        await mirror.refresh()
        return (item, try #require(try mirror.item(item.syncID!)))
    }

    private func items() throws -> [ClipboardItem] { try container.mainContext.fetch(FetchDescriptor()) }
    private func deletions() throws -> [ItemDeletion] { try container.mainContext.fetch(FetchDescriptor()) }

    private func isDeleted(_ record: CKRecord?) -> Bool {
        guard let record, case .deleted = HistoryRecord.change(in: record) else { return false }
        return HistoryRecord.content(of: record) == nil
    }

    // MARK: Copying

    /// Swift stops the app if a block that belongs to the main actor runs on another queue.
    @Test func cloudKitReportsDownloadsOnItsOwnQueue() async throws {
        let operation = CKFetchRecordsOperation()
        let record = CKRecord(recordType: "Test")
        var progress: Double?
        let result = await withCheckedContinuation { continuation in
            CloudKitHistory.follow(operation, onProgress: { progress = $0 }) { continuation.resume(returning: $0) }
            DispatchQueue.global().async {
                operation.perRecordProgressBlock?(record.recordID, 0.5)
                operation.perRecordResultBlock?(record.recordID, .success(record))
                operation.fetchRecordsResultBlock?(.success(()))
            }
        }
        #expect(try result.get() === record)
        while progress == nil { await Task.yield() }
        #expect(progress == 0.5)
    }

    @Test func missingContentIsDownloadedOnceAndStays() async throws {
        let item = try await fetched(Self.image).here
        #expect(item.imageData == nil)
        var progress: Double?
        cloud.duringDownload = {
            progress = mirror.progressOfDownloads.values.first
            try? await Task.sleep(for: .milliseconds(50))
        }
        let first = Task { try await mirror.content(of: item) }
        let second = Task { try await mirror.content(of: item) }
        #expect(try await first.value == Self.image)
        #expect(try await second.value == Self.image)
        #expect(cloud.downloads == 1)
        #expect(progress == 0.5)
        #expect(mirror.progressOfDownloads.isEmpty)

        cloud.isOffline = true
        #expect(try await mirror.content(of: item) == Self.image)
    }

    @Test(arguments: [
        CapturedContent(text: "rich", rtf: Data(count: 200_000), html: Data("html".utf8)),
        CapturedContent(text: "rich", rtf: Data("rtf".utf8), html: Data(count: 200_000)),
    ])
    func missingFormattingIsDownloaded(content: CapturedContent) async throws {
        let item = try await fetched(content).here
        #expect(item.content != content)
        #expect(try await mirror.content(of: item) == content)
    }

    @Test func completeItemsNeedNoConnection() async throws {
        let content = CapturedContent(text: "rich", rtf: Data("rtf".utf8), html: Data("html".utf8))
        let item = try await fetched(content).here
        cloud.isOffline = true
        #expect(try await mirror.content(of: item) == content)
        #expect(cloud.downloads == 0)
    }

    /// Only the size tells that something is missing, and earlier versions didn't store it.
    @Test func itemsWithoutASizeAreDownloadedOnce() async throws {
        let record = CKRecord(
            recordType: HistoryRecord.type, recordID: CKRecord.ID(recordName: "old", zoneID: cloud.zone))
        record.encryptedValues["copiedAt"] = Date.now.timeIntervalSinceReferenceDate
        record.encryptedValues["text"] = Data("text".utf8)
        cloud.save(record)
        await mirror.refresh()
        let item = try #require(try mirror.item("old"))
        for _ in 0..<2 { #expect(try await mirror.content(of: item).text == "text") }
        #expect(cloud.downloads == 1)
        #expect(item.size == 4)
    }

    @Test func copyingExplainsWhyItFailed() async throws {
        let (onMac, item) = try await fetched(Self.image)
        cloud.isOffline = true
        await #expect(throws: DownloadError.noConnection) { try await mirror.content(of: item) }
        cloud.isOffline = false
        cloud.delete(onMac)
        await #expect(throws: DownloadError.removed) { try await mirror.content(of: item) }
        #expect(mirror.progressOfDownloads.isEmpty)
        #expect(mirror.downloads.isEmpty)
    }

    @Test func anItemRemovedDuringItsDownloadStaysRemoved() async throws {
        let item = try await fetched(Self.image).here
        cloud.duringDownload = { try? mirror.remove(item) }
        await #expect(throws: DownloadError.removed) { try await mirror.content(of: item) }
        #expect(try items().isEmpty)
    }

    @Test func allRepresentationsReachTheClipboard() throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let rich = CapturedContent(
            text: "https://example.com", urlString: "https://example.com", rtf: Data("rtf".utf8),
            html: Data("<b>html</b>".utf8))
        rich.write(to: pasteboard, options: mirror.copyOptions)
        #expect(pasteboard.numberOfItems == 1)
        #expect(pasteboard.string == rich.text)
        #expect(pasteboard.url == URL(string: "https://example.com"))
        #expect(pasteboard.data(forPasteboardType: UTType.rtf.identifier) == rich.rtf)
        #expect(pasteboard.data(forPasteboardType: UTType.html.identifier) == rich.html)

        Self.image.write(to: pasteboard, options: mirror.copyOptions)
        #expect(pasteboard.types == ["public.png"])
        #expect(pasteboard.data(forPasteboardType: "public.png") == Self.image.image?.data)
    }

    @Test func copiesStayOnThisDeviceUnlessTheUserSharesThem() async throws {
        #expect(mirror.copyOptions[.localOnly] as? Bool == true)
        try mirror.setSharesCopies(true)
        #expect(mirror.copyOptions[.localOnly] as? Bool == false)

        // The choice survives a restart, and the end of the history.
        let reopened = try HistoryMirror(container: container, cloud: cloud)
        #expect(reopened.sharesCopies)
        await reopened.refresh()
        cloud.accountID = nil
        await reopened.refresh()
        #expect(reopened.sharesCopies)

        try reopened.setSharesCopies(false)
        #expect(reopened.copyOptions[.localOnly] as? Bool == true)
    }

    // MARK: Text recognition

    @Test func aChoiceReachesICloudWithoutTheContent() async throws {
        let (onMac, item) = try await fetched(Self.image)
        try mirror.setRecognizesText(false, of: item)
        await mirror.refresh()
        let record = try #require(cloud.sent.first)
        #expect(HistoryRecord.recognitionChoice(in: record) == item.recognitionChoice)
        #expect(HistoryRecord.change(in: record) == .copied(onMac.copiedAt, source: nil))
        // Otherwise the image, which is not on this device, would disappear from iCloud.
        #expect(!record.encryptedValues.changedKeys().contains { ["image", "imageType", "size"].contains($0) })
        #expect(!record.changedKeys().contains("imageFile"))
        #expect(!item.recognizesText && !item.needsUpload)

        await mirror.refresh()
        #expect(cloud.sent.count == 1)
    }

    @Test func aChoiceWithoutAConnectionSurvivesARestartAndIsNoLostEntry() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let onMac = ClipboardItem(content: Self.image, sourceApp: nil, copiedAt: .now)
        try cloud.save(onMac)
        var mirror = try HistoryMirror(container: MirrorDatabase.open(in: folder), cloud: cloud)
        try mirror.start()
        await mirror.refresh()
        cloud.isOffline = true
        try mirror.setRecognizesText(false, of: try #require(try mirror.item(onMac.syncID!)))
        await mirror.refresh()

        mirror = try HistoryMirror(container: MirrorDatabase.open(in: folder), cloud: cloud)
        #expect(try mirror.item(onMac.syncID!)?.recognizesText == false)
        cloud.isOffline = false
        await mirror.refresh()
        #expect(cloud.sent.count == 1)

        cloud.isOffline = true
        try mirror.setRecognizesText(true, of: try #require(try mirror.item(onMac.syncID!)))
        await mirror.refresh()
        cloud.isOffline = false
        cloud.state?.limits = nil
        await mirror.refresh()
        #expect(try mirror.context.fetchCount(FetchDescriptor<ClipboardItem>()) == 0)
        #expect(mirror.lostEntryCount == 0)
    }

    /// A Mac copies the image again and makes its own choice, before or after the one on this device.
    @Test(arguments: [true, false])
    func theLatestChoiceWins(isMacLater: Bool) async throws {
        let (onMac, item) = try await fetched(Self.image)
        try mirror.setRecognizesText(isMacLater, of: item)
        onMac.copiedAt = .now
        onMac.adopt(
            RecognitionChoice(isOn: !isMacLater, changedAt: .now.addingTimeInterval(isMacLater ? 60 : -60)))
        cloud.beforeSend = { try? cloud.save(onMac) }
        await mirror.refresh()
        #expect(!item.recognizesText && !item.needsUpload)
        #expect(item.copiedAt == onMac.copiedAt)
        #expect(cloud.sent.count == (isMacLater ? 0 : 1))
        #expect(mirror.status == .upToDate)
    }

    @Test func aChoiceDuringAnUploadIsSentAfterwards() async throws {
        let item = try await fetched(Self.image).here
        try mirror.setRecognizesText(false, of: item)
        cloud.beforeSend = { try? mirror.setRecognizesText(true, of: item) }
        await mirror.refresh()
        #expect(item.needsUpload)
        await mirror.refresh()
        #expect(!item.needsUpload)
        #expect(cloud.sent.map { HistoryRecord.recognitionChoice(in: $0)?.isOn } == [false, true])
    }

    @Test func aChoiceForAnItemThatIsGoneDoesNotKeepIt() async throws {
        let (onMac, item) = try await fetched(Self.image)
        try mirror.setRecognizesText(false, of: item)
        // The device fetches everything again, which doesn't tell what was removed.
        cloud.forget(onMac)
        cloud.changesError = CKError(.changeTokenExpired)
        cloud.refused = [onMac.syncID!: CKError(.unknownItem)]
        await mirror.refresh()
        #expect(try items().isEmpty)
        #expect(mirror.status == .upToDate)
    }

    @Test func anImageCanBeAddedWithoutTextRecognition() async throws {
        await mirror.refresh()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 10, height: 10)).image { _ in }
        let data = try #require(picture.pngData())
        try await mirror.add(
            CapturedContent(image: CapturedImage(data: data, type: "public.png")), recognizesText: false)
        await mirror.refresh()
        // Part of the first upload, so that no Mac can recognize it before.
        #expect(cloud.sent.map { HistoryRecord.recognitionChoice(in: $0)?.isOn } == [false])
    }

    // MARK: Removing

    @Test func aRemovedItemLeavesICloudWithoutItsContent() async throws {
        let item = try await fetched(CapturedContent(text: "secret")).here
        try mirror.remove(item)
        #expect(try items().isEmpty)
        await mirror.refresh()
        #expect(isDeleted(cloud.sent.first))
        #expect(try deletions().map(\.needsUpload) == [false])

        await mirror.refresh()
        #expect(cloud.sent.count == 1)
    }

    @Test func aRefusedEntryDoesNotBlockRemovals() async throws {
        let item = try await fetched(CapturedContent(text: "old")).here
        cloud.isOffline = true
        try await mirror.add(CapturedContent(text: "new"))
        try mirror.remove(item)
        await mirror.refresh()
        let entry = try #require(try items().first { $0.text == "new" })
        cloud.refused = [entry.syncID!: CKError(.quotaExceeded)]
        cloud.isOffline = false
        await mirror.refresh()
        #expect(mirror.status.problem != nil)
        #expect(isDeleted(cloud.sent.first))
        #expect(try deletions().map(\.needsUpload) == [false])
    }

    @Test func aRefusedRemovalDoesNotBlockEntries() async throws {
        let item = try await fetched(CapturedContent(text: "old")).here
        cloud.isOffline = true
        try await mirror.add(CapturedContent(text: "new"))
        try mirror.remove(item)
        await mirror.refresh()
        cloud.refused = [item.syncID!: CKError(.quotaExceeded)]
        cloud.isOffline = false
        await mirror.refresh()
        #expect(mirror.status.problem != nil)
        #expect(try items().map(\.needsUpload) == [false])
        #expect(try deletions().map(\.needsUpload) == [true])
    }

    @Test func removingWithoutAConnectionSurvivesARestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let onMac = ClipboardItem(content: CapturedContent(text: "text"), sourceApp: nil, copiedAt: .now)
        try cloud.save(onMac)
        var mirror = try HistoryMirror(container: MirrorDatabase.open(in: folder), cloud: cloud)
        try mirror.start()
        await mirror.refresh()
        cloud.isOffline = true
        try mirror.remove(try #require(try mirror.item(onMac.syncID!)))
        await mirror.refresh()
        #expect(mirror.status == .noConnection)

        mirror = try HistoryMirror(container: MirrorDatabase.open(in: folder), cloud: cloud)
        #expect(try mirror.item(onMac.syncID!) == nil)
        cloud.isOffline = false
        await mirror.refresh()
        #expect(isDeleted(cloud.sent.first))
    }

    /// The item is copied again on a Mac, either after or before it was removed here.
    @Test(arguments: [true, false])
    func theLatestChangeWins(copiedAfterRemoval: Bool) async throws {
        let (onMac, item) = try await fetched(CapturedContent(text: "text"))
        try mirror.remove(item)
        cloud.beforeSend = {
            onMac.copiedAt = .now.addingTimeInterval(copiedAfterRemoval ? 60 : -60)
            try? cloud.save(onMac)
        }
        await mirror.refresh()
        #expect(try items().count == (copiedAfterRemoval ? 1 : 0))
        #expect(try deletions().count == (copiedAfterRemoval ? 0 : 1))
        #expect(cloud.sent.count == (copiedAfterRemoval ? 0 : 1))
        #expect(mirror.status == .upToDate)
    }

    @Test func anItemRemovedOnAMacDisappears() async throws {
        let (onMac, _) = try await fetched(CapturedContent(text: "text"))
        cloud.delete(onMac)
        await mirror.refresh()
        #expect(try items().isEmpty)
        #expect(try deletions().isEmpty)
        #expect(cloud.sent.isEmpty)
    }

    @Test func aLostAnswerIsNoticedAtTheNextFetch() async throws {
        let item = try await fetched(CapturedContent(text: "text")).here
        try mirror.remove(item)
        cloud.losesAnswers = true
        await mirror.refresh()
        #expect(try deletions().map(\.needsUpload) == [true])
        cloud.losesAnswers = false
        await mirror.refresh()
        #expect(try deletions().map(\.needsUpload) == [false])
        #expect(cloud.sent.count == 1)
    }

    @Test func waitingRemovalsSurviveAnExpiredToken() async throws {
        let item = try await fetched(CapturedContent(text: "text")).here
        try mirror.remove(item)
        cloud.changesError = CKError(.changeTokenExpired)
        await mirror.refresh()
        #expect(try items().isEmpty)
        #expect(isDeleted(cloud.sent.first))
    }

    @Test func waitingRemovalsAreErasedWithTheHistory() async throws {
        let item = try await fetched(CapturedContent(text: "text")).here
        try mirror.remove(item)
        cloud.state?.limits = nil
        await mirror.refresh()
        #expect(try deletions().isEmpty)
        #expect(cloud.sent.isEmpty)
    }

    @Test func theDeviceCleansUpItsOldDeletionRecords() async throws {
        let item = try await fetched(CapturedContent(text: "text")).here
        try mirror.remove(item)
        // The second time, the device also fetches its own change.
        await mirror.refresh()
        await mirror.refresh()
        let deletion = try #require(try deletions().first)
        deletion.date = .now.addingTimeInterval(-31 * 24 * 3600)
        try mirror.save()
        await mirror.refresh()
        #expect(try deletions().isEmpty)
    }

    @Test func removalsAreSentWhenTheUserLeaves() async throws {
        let item = try await fetched(CapturedContent(text: "text")).here
        await mirror.sendBeforeSuspension()
        let calls = cloud.callCount
        try mirror.remove(item)
        await mirror.sendBeforeSuspension()
        #expect(cloud.callCount > calls)
        #expect(cloud.sent.count == 1)
    }
}
