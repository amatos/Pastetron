import CloudKit
import Foundation
import Testing

@testable import Pastetron

@MainActor
struct HistoryRecordTests {
    private let id = CKRecord.ID(recordName: "id", zoneID: HistoryRecord.zoneID(of: UUID()))
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func record(_ content: CapturedContent, date: Date = .now) throws -> CKRecord {
        try HistoryRecord.record(
            for: ClipboardItem(content: content, sourceApp: "com.example.app", copiedAt: date), id: id, folder: folder)
    }

    @Test(arguments: [
        CapturedContent(text: "text"),
        CapturedContent(text: "https://example.com", urlString: "https://example.com"),
        CapturedContent(text: "rich", rtf: Data("rtf".utf8), html: Data("html".utf8)),
        CapturedContent(image: CapturedImage(data: Data("small".utf8), type: "public.png")),
        CapturedContent(image: CapturedImage(data: Data(repeating: 1, count: 2_000_000), type: "public.jpeg")),
        CapturedContent(
            text: String(repeating: "ä", count: 1_000_000), urlString: String(repeating: "u", count: 300_000),
            rtf: Data(repeating: 2, count: 1_500_000), html: Data(repeating: 3, count: 1_500_000)),
    ])
    func contentSurvivesTheTrip(content: CapturedContent) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000.123456)
        let record = try record(content, date: date)
        #expect(HistoryRecord.content(of: record) == content)
        #expect(HistoryRecord.change(in: record) == .copied(date, source: ItemSource(app: "com.example.app")))
    }

    private func detailedItem(_ content: CapturedContent) -> ClipboardItem {
        let item = ClipboardItem(content: content, sourceApp: nil, copiedAt: .now)
        item.source = ItemSource(app: "com.example.app", name: "Example", color: 0xFF8000)
        item.preview = Data("preview".utf8)
        item.imageWidth = 40
        item.imageHeight = 20
        item.adopt(RecognitionChoice(isOn: false, changedAt: .now))
        return item
    }

    @Test func detailsAreEncryptedAndSurviveTheTrip() throws {
        let item = detailedItem(CapturedContent(image: CapturedImage(data: Data("image".utf8), type: "public.png")))
        let record = try HistoryRecord.record(for: item, id: id, folder: folder)
        #expect(HistoryRecord.change(in: record) == .copied(item.copiedAt, source: item.source))
        #expect(
            HistoryRecord.details(of: record)
                == HistoryRecord.Details(
                    imageType: "public.png", size: 5, preview: Data("preview".utf8), imageWidth: 40, imageHeight: 20))
        #expect(HistoryRecord.recognitionChoice(in: record) == item.recognitionChoice)
        let names = [
            "recognizesText", "recognizesTextChangedAt", "sourceAppName", "sourceAppColor", "preview", "size",
            "imageWidth", "imageHeight",
        ]
        #expect(Set(record.encryptedValues.allKeys()).isSuperset(of: names))
    }

    @Test func recordsFromEarlierVersionsHaveNoDetails() {
        let record = CKRecord(recordType: HistoryRecord.type, recordID: id)
        record.encryptedValues["copiedAt"] = 1.0
        record.encryptedValues["sourceApp"] = "com.example.app"
        record.encryptedValues["text"] = Data("text".utf8)
        #expect(
            HistoryRecord.change(in: record)
                == .copied(Date(timeIntervalSinceReferenceDate: 1), source: ItemSource(app: "com.example.app")))
        #expect(HistoryRecord.details(of: record) == HistoryRecord.Details())
        #expect(HistoryRecord.recognitionChoice(in: record) == nil)
        #expect(HistoryRecord.content(of: record) == CapturedContent(text: "text"))
    }

    /// The iOS app downloads these only when they are needed.
    @Test func largeContentCanBeLeftOut() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let large = Data(repeating: 65, count: 1_000_000)
        let small = Data("small".utf8)
        let text = String(repeating: "a", count: 1_000_000)
        let contents = [
            CapturedContent(text: text, urlString: text, rtf: large, html: large),
            CapturedContent(text: "text", urlString: "url", rtf: small, html: small),
            CapturedContent(image: CapturedImage(data: large, type: "public.png")),
            CapturedContent(image: CapturedImage(data: small, type: "public.png")),
        ]
        var written: Set<String> = ["deletedAt"]
        for content in contents {
            let record = try HistoryRecord.record(for: detailedItem(content), id: id, folder: folder)
            written.formUnion(record.allKeys() + record.encryptedValues.allKeys())
        }
        let wanted = HistoryRecord.keysWithoutLargeContent
        #expect(written.subtracting(wanted) == ["image", "imageFile", "rtfFile", "htmlFile"])
        #expect(Set(wanted).isSubset(of: written))
        #expect(wanted.count == Set(wanted).count)
    }

    @Test func formattingThatIsMissingStillShowsInTheType() {
        let item = ClipboardItem(content: CapturedContent(text: "text"), sourceApp: nil, copiedAt: .now)
        #expect(item.typeName == "Text")
        item.size = 5
        #expect(item.typeName == "Rich Text")
    }

    /// Everything but the files must fit in 1 MB, and CloudKit encrypts only files by itself.
    @Test func largeContentIsStoredInFilesAndTheRestIsEncrypted() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let large = Data(repeating: 65, count: 1_000_000)
        let small = Data(repeating: 65, count: HistoryRecord.maximumInlineSize)
        for (data, isFile) in [(large, true), (small, false)] {
            let text = String(decoding: data, as: UTF8.self)
            let record = try record(
                CapturedContent(
                    text: text, urlString: text, rtf: data, html: data,
                    image: CapturedImage(data: data, type: "public.png")))
            let encrypted = Set(record.encryptedValues.allKeys())
            let files = Set(record.allKeys()).subtracting(encrypted)
            #expect(files == (isFile ? ["textFile", "urlFile", "rtfFile", "htmlFile", "imageFile"] : []))
            #expect(files.allSatisfy { record[$0] is CKAsset })
            let inlineSize = encrypted.reduce(0) { $0 + ((record.encryptedValues[$1] as? Data)?.count ?? 0) }
            #expect(inlineSize < 1_000_000)
        }
    }

    @Test func copyingAgainDoesNotUploadTheContentAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let item = ClipboardItem(content: CapturedContent(text: "text"), sourceApp: nil, copiedAt: .now)
        let first = try HistoryRecord.record(for: item, id: id, folder: folder)
        item.cloudRecord = HistoryRecord.metadata(of: first)
        item.isContentInCloud = true
        let second = try HistoryRecord.record(for: item, id: id, folder: folder)
        #expect(
            Set(second.changedKeys()) == [
                "copiedAt", "sourceApp", "sourceAppName", "sourceAppColor", "deletedAt", "recognizesText",
                "recognizesTextChangedAt",
            ])
    }

    @Test func aDeletionClearsTheContentInICloud() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = CapturedImage(data: Data(repeating: 1, count: 1_000_000), type: "public.png")
        let item = detailedItem(
            CapturedContent(text: "a", urlString: "b", rtf: Data("c".utf8), html: Data("d".utf8), image: image))
        let uploaded = try HistoryRecord.record(for: item, id: id, folder: folder)
        let date = Date.now
        let record = HistoryRecord.record(
            for: ItemDeletion(syncID: "id", date: date, cloudRecord: HistoryRecord.metadata(of: uploaded)), id: id)
        #expect(record.allKeys() == ["deletedAt"])
        #expect(Set(record.changedKeys()).isSuperset(of: uploaded.allKeys()))
        #expect(HistoryRecord.change(in: record) == .deleted(date))
        #expect(HistoryRecord.content(of: record) == nil)
        #expect(HistoryRecord.details(of: record) == HistoryRecord.Details())
        #expect(HistoryRecord.recognitionChoice(in: record) == nil)
    }

    @Test func unknownRecordsAndMissingFilesAreNotRead() throws {
        #expect(HistoryRecord.change(in: CKRecord(recordType: HistoryRecord.type, recordID: id)) == nil)
        let record = try record(CapturedContent(text: String(repeating: "a", count: 200_000)))
        try FileManager.default.removeItem(at: folder)
        #expect(HistoryRecord.content(of: record) == nil)
    }
}
