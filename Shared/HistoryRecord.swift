import CloudKit

/// Converts history entries to iCloud records and back. Once the iCloud schema is in production, fields
/// can be added, but not removed, renamed or changed between encrypted and not encrypted.
///
/// A deleted item leaves a record without content behind. Its date shows whether the item was copied
/// again after it was deleted, and CloudKit refuses to replace a newer record that this Mac doesn't know.
enum HistoryRecord {
    static let type = "HistoryItem"

    enum Change: Equatable {
        case copied(Date, source: ItemSource?)
        case deleted(Date)
    }

    /// What describes the content without having to download it. Versions before v0.7.0 don't store it.
    struct Details: Equatable {
        /// The uniform type identifier of the image format. All versions store it.
        var imageType: String?
        /// The size of the whole content in bytes.
        var size: Int?
        var preview: Data?
        var imageWidth: Int?
        var imageHeight: Int?
    }

    /// Each history has its own zone. Once it is deleted, a Mac that missed this can't upload to it.
    static func zoneID(of historyID: UUID) -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: "History-\(historyID.uuidString)")
    }

    /// Longer values are stored as files, because everything else in a record must fit in 1 MB.
    static let maximumInlineSize = 100_000

    private enum Field {
        // Dates are stored as seconds, because CloudKit rounds dates.
        static let copiedAt = "copiedAt"
        static let deletedAt = "deletedAt"
        static let sourceApp = "sourceApp"
        static let sourceAppName = "sourceAppName"
        static let sourceAppColor = "sourceAppColor"
        static let imageType = "imageType"
        static let size = "size"
        static let preview = "preview"
        static let imageWidth = "imageWidth"
        static let imageHeight = "imageHeight"
        static let recognizesText = "recognizesText"
        static let recognizesTextChangedAt = "recognizesTextChangedAt"
        static let text = "text"
        static let url = "url"
        static let rtf = "rtf"
        static let html = "html"
        static let image = "image"
        static let content = [text, url, rtf, html, image]
        /// Everything a deleted item must not keep, apart from its files.
        static let cleared =
            [
                copiedAt, sourceApp, sourceAppName, sourceAppColor, imageType, size, preview, imageWidth, imageHeight,
                recognizesText, recognizesTextChangedAt,
            ] + content

        static let largeContent = [image, file(image), file(rtf), file(html)]

        /// CloudKit encrypts files without being asked to.
        static func file(_ field: String) -> String { "\(field)File" }
    }

    /// The fields to ask for to leave out content that can be large: images, and formatting that is stored in
    /// files. A record doesn't show what was left out. Only its size tells that something is missing.
    static let keysWithoutLargeContent =
        ([Field.deletedAt] + Field.cleared + Field.content.map { Field.file($0) }).filter {
            !Field.largeContent.contains($0)
        }

    /// Writes long content to files in `folder`, which are needed until the record is uploaded.
    static func record(for item: ClipboardItem, id: CKRecord.ID, folder: URL) throws -> CKRecord {
        let record = record(from: item.cloudRecord, id: id)
        let values = record.encryptedValues
        values[Field.copiedAt] = item.copiedAt.timeIntervalSinceReferenceDate
        values[Field.sourceApp] = item.source?.app
        values[Field.sourceAppName] = item.source?.name
        values[Field.sourceAppColor] = item.source?.color
        let choice = item.recognitionChoice
        values[Field.recognizesText] = choice.map { $0.isOn ? 1 : 0 }
        values[Field.recognizesTextChangedAt] = choice?.changedAt.timeIntervalSinceReferenceDate
        values[Field.deletedAt] = nil as Double?
        guard !item.isContentInCloud else { return record }
        let content = item.content
        values[Field.imageType] = content.image?.type
        values[Field.size] = item.size
        values[Field.preview] = item.preview
        values[Field.imageWidth] = item.imageWidth
        values[Field.imageHeight] = item.imageHeight
        let contents = [
            Field.text: Data(content.text.utf8), Field.url: content.urlString.map { Data($0.utf8) },
            Field.rtf: content.rtf, Field.html: content.html, Field.image: content.image?.data,
        ]
        for field in Field.content {
            let data = contents[field] ?? nil
            let isFile = (data?.count ?? 0) > maximumInlineSize
            values[field] = isFile ? nil : data
            record[Field.file(field)] = try isFile ? data.map { try file(with: $0, in: folder) } : nil
        }
        return record
    }

    /// Removes the content from iCloud.
    static func record(for deletion: ItemDeletion, id: CKRecord.ID) -> CKRecord {
        let record = record(from: deletion.cloudRecord, id: id)
        let values = record.encryptedValues
        values[Field.deletedAt] = deletion.date.timeIntervalSinceReferenceDate
        for field in Field.cleared { values[field] = nil as Data? }
        for field in Field.content { record[Field.file(field)] = nil }
        return record
    }

    /// Returns nil if the record can't be read, for example because a newer version wrote it.
    static func change(in record: CKRecord) -> Change? {
        let values = record.encryptedValues
        if let seconds = values[Field.deletedAt] as? Double {
            return .deleted(Date(timeIntervalSinceReferenceDate: seconds))
        }
        guard let seconds = values[Field.copiedAt] as? Double else { return nil }
        let source = (values[Field.sourceApp] as? String).map {
            ItemSource(
                app: $0, name: values[Field.sourceAppName] as? String, color: values[Field.sourceAppColor] as? Int)
        }
        return .copied(Date(timeIntervalSinceReferenceDate: seconds), source: source)
    }

    /// Returns nil if the user never made a choice for this item.
    static func recognitionChoice(in record: CKRecord) -> RecognitionChoice? {
        let values = record.encryptedValues
        guard let isOn = values[Field.recognizesText] as? Int,
            let seconds = values[Field.recognizesTextChangedAt] as? Double
        else { return nil }
        return RecognitionChoice(isOn: isOn != 0, changedAt: Date(timeIntervalSinceReferenceDate: seconds))
    }

    static func details(of record: CKRecord) -> Details {
        let values = record.encryptedValues
        return Details(
            imageType: values[Field.imageType] as? String, size: values[Field.size] as? Int,
            preview: values[Field.preview] as? Data,
            imageWidth: values[Field.imageWidth] as? Int, imageHeight: values[Field.imageHeight] as? Int)
    }

    /// Returns nil if the record has no content or its files were not downloaded.
    static func content(of record: CKRecord) -> CapturedContent? {
        var contents: [String: Data] = [:]
        for field in Field.content {
            if let file = record[Field.file(field)] as? CKAsset {
                guard let url = file.fileURL, let data = try? Data(contentsOf: url) else { return nil }
                contents[field] = data
            } else {
                contents[field] = record.encryptedValues[field] as? Data
            }
        }
        guard let text = contents[Field.text] else { return nil }
        var image: CapturedImage?
        if let data = contents[Field.image], let type = record.encryptedValues[Field.imageType] as? String {
            image = CapturedImage(data: data, type: type)
        }
        return CapturedContent(
            text: String(decoding: text, as: UTF8.self),
            urlString: contents[Field.url].map { String(decoding: $0, as: UTF8.self) },
            rtf: contents[Field.rtf], html: contents[Field.html], image: image)
    }

    /// What CloudKit needs to change this version of the record later, without its fields.
    static func metadata(of record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        return coder.encodedData
    }

    /// The history that the record with this metadata belongs to.
    static func zoneID(in metadata: Data?) -> CKRecordZone.ID? { record(from: metadata)?.recordID.zoneID }

    private static func record(from metadata: Data?, id: CKRecord.ID) -> CKRecord {
        if let record = record(from: metadata), record.recordID == id { return record }
        return CKRecord(recordType: type, recordID: id)
    }

    private static func record(from metadata: Data?) -> CKRecord? {
        guard let metadata, let coder = try? NSKeyedUnarchiver(forReadingFrom: metadata) else { return nil }
        coder.requiresSecureCoding = true
        return CKRecord(coder: coder)
    }

    private static func file(with data: Data, in folder: URL) throws -> CKAsset {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString)
        try data.write(to: url)
        return CKAsset(fileURL: url)
    }
}
