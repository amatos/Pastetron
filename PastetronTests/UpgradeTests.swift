import Foundation
import SwiftData
import Testing

@testable import Pastetron

/// The history format of v0.6.1 to v0.6.5.
private enum Version062 {
    @Model
    final class ClipboardItem {
        var syncID: String?
        var text: String = ""
        var urlString: String?
        @Attribute(.externalStorage) var rtf: Data?
        @Attribute(.externalStorage) var html: Data?
        @Attribute(.externalStorage) var imageData: Data?
        var imageType: String?
        var size: Int = 0
        var sourceApp: String?
        var copiedAt: Date = Date.distantPast
        var needsUpload: Bool = true
        var isContentInCloud: Bool = false
        var cloudRecord: Data?

        init(image: Data) {
            syncID = "id"
            imageData = image
            imageType = "public.png"
            size = image.count
            sourceApp = "com.example.app"
            copiedAt = .now
            needsUpload = false
            isContentInCloud = true
            cloudRecord = Data("record".utf8)
        }
    }

    @Model
    final class ItemDeletion {
        var syncID: String = ""
        var date: Date = Date.distantPast
        var needsUpload: Bool = true
        var cloudRecord: Data?

        init(syncID: String) { self.syncID = syncID }
    }

    @Model
    final class SyncProgress {
        var engineState: Data?
        var hasFetched: Bool = false

        init() { hasFetched = true }
    }
}

@MainActor
struct UpgradeTests {
    @Test func opensHistoryFromVersion062() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let configuration = ModelConfiguration(url: folder.appending(path: "history.store"), cloudKitDatabase: .none)
        let image = Data(repeating: 1, count: 2_000_000)
        do {
            let old = try ModelContainer(
                for: Version062.ClipboardItem.self, Version062.ItemDeletion.self, Version062.SyncProgress.self,
                configurations: configuration)
            old.mainContext.insert(Version062.ClipboardItem(image: image))
            old.mainContext.insert(Version062.ItemDeletion(syncID: "deleted"))
            old.mainContext.insert(Version062.SyncProgress())
            try old.mainContext.save()
        }

        let container = try HistoryDatabase.open(configuration)
        let context = container.mainContext
        let items = try context.fetch(FetchDescriptor<ClipboardItem>())
        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.syncID == "id")
        #expect(item.imageData == image)
        #expect(item.source == ItemSource(app: "com.example.app"))
        #expect(!item.needsUpload && item.isContentInCloud)
        #expect(item.cloudRecord == Data("record".utf8))
        #expect(item.preview == nil && item.imageWidth == nil && item.imageHeight == nil)
        #expect(item.recognizesText && item.recognizedText == nil)
        #expect(try context.fetch(FetchDescriptor<ItemDeletion>()).map(\.syncID) == ["deleted"])
        #expect(try context.fetch(FetchDescriptor<SyncProgress>()).map(\.hasFetched) == [true])
    }
}
