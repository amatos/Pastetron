import Foundation
import SwiftData

/// The app a copy came from.
struct ItemSource: Equatable {
    /// The bundle ID.
    var app: String
    /// As shown on the device that recorded the copy. Versions before v0.7.0 don't store these.
    var name: String?
    var color: Int?
}

/// Whether an image may be searched by the text it shows, and when the user decided that.
struct RecognitionChoice: Equatable {
    var isOn: Bool
    var changedAt: Date
}

/// One history entry. New properties need a default value, so that existing history can still be opened.
/// `HistoryRecord` decides what is stored in iCloud.
@Model
final class ClipboardItem {
    #Index<ClipboardItem>([\.syncID])
    /// The same on all synced devices, and the name of the record in iCloud.
    var syncID: String?
    var text: String = ""
    var urlString: String?
    @Attribute(.externalStorage) var rtf: Data?
    @Attribute(.externalStorage) var html: Data?
    @Attribute(.externalStorage) var imageData: Data?
    var imageType: String?
    /// The size of the content in bytes.
    var size: Int = 0
    /// The bundle ID of the app that was in front when the copy was noticed.
    var sourceApp: String?
    /// The app's name and header color on the device that recorded the copy. The color is `0xRRGGBB`.
    var sourceAppName: String?
    var sourceAppColor: Int?
    /// A small HEIC version of the image, and the size of the full one in pixels, as displayed.
    @Attribute(.externalStorage) var preview: Data?
    var imageWidth: Int?
    var imageHeight: Int?
    /// Whether the image may be searched by the text it shows.
    var recognizesText: Bool = true
    /// Nil if the user never changed it.
    var recognizesTextChangedAt: Date?
    /// The text that the image shows, empty if there is none, and nil if it was not recognized.
    var recognizedText: String?
    var copiedAt: Date = Date.distantPast
    /// Whether iCloud does not have the latest change yet. It is saved together with the change, so that
    /// nothing is forgotten if Pastetron quits before the upload.
    var needsUpload: Bool = true
    /// Whether the record in iCloud has the content, which never changes and can be large.
    var isContentInCloud: Bool = false
    /// What CloudKit needs to know about the record to change it.
    var cloudRecord: Data?

    init(content: CapturedContent, sourceApp: String?, copiedAt: Date) {
        syncID = UUID().uuidString
        text = content.text
        urlString = content.urlString
        rtf = content.rtf
        html = content.html
        imageData = content.image?.data
        imageType = content.image?.type
        size = content.size
        self.sourceApp = sourceApp
        self.copiedAt = copiedAt
    }

    var content: CapturedContent {
        var image: CapturedImage?
        if let imageData, let imageType { image = CapturedImage(data: imageData, type: imageType) }
        return CapturedContent(text: text, urlString: urlString, rtf: rtf, html: html, image: image)
    }

    /// The parts always change together.
    var source: ItemSource? {
        get { sourceApp.map { ItemSource(app: $0, name: sourceAppName, color: sourceAppColor) } }
        set {
            sourceApp = newValue?.app
            sourceAppName = newValue?.name
            sourceAppColor = newValue?.color
        }
    }

    /// Nil if the user never made one. The text is then recognized.
    var recognitionChoice: RecognitionChoice? {
        recognizesTextChangedAt.map { RecognitionChoice(isOn: recognizesText, changedAt: $0) }
    }

    /// Stores what the user chose on this device.
    func chooseTextRecognition(_ isOn: Bool) {
        // Later than the previous choice, even if that came from a device whose clock is ahead.
        let previous = recognizesTextChangedAt ?? .distantPast
        adopt(RecognitionChoice(isOn: isOn, changedAt: max(.now, previous.addingTimeInterval(0.001))))
        needsUpload = true
    }

    /// Takes over a choice that was made elsewhere if it is newer, or if it is as new and turns recognition off.
    func adopt(_ choice: RecognitionChoice?) {
        guard let choice else { return }
        if let own = recognitionChoice {
            guard choice.changedAt > own.changedAt || choice.changedAt == own.changedAt && !choice.isOn else { return }
        }
        recognizesText = choice.isOn
        recognizesTextChangedAt = choice.changedAt
        if !choice.isOn { recognizedText = nil }
    }

    /// The color, if the whole text is a color code. It is worked out from the text on each device, not synced.
    var colorCode: ColorCode? { imageType == nil && urlString == nil ? ColorCode(text) : nil }

    var itemType: ItemType {
        if imageType != nil { return .image }
        if urlString != nil { return .link }
        if colorCode != nil { return .color }
        // An iPhone may not have downloaded the formatting yet.
        let isFormatted = rtf != nil || html != nil || size > text.utf8.count
        return isFormatted ? .richText : .text
    }

    var typeName: String { itemType.name }
}

/// What kind of content an item has, as shown to the user and found by search.
nonisolated enum ItemType: CaseIterable {
    case image, link, color, richText, text

    var name: String {
        switch self {
        case .image: String(localized: "Image")
        case .link: String(localized: "Link")
        case .color: String(localized: "Color")
        case .richText: String(localized: "Rich Text")
        case .text: String(localized: "Text")
        }
    }
}
