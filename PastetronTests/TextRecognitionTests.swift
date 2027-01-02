import AppKit
import SwiftData
import Testing

@testable import Pastetron

@MainActor
struct TextRecognitionTests {
    private let environment: TestEnvironment
    private var store: HistoryStore { environment.store }

    init() throws { environment = try TestEnvironment() }

    private func add(_ name: String, at date: Date = .now) {
        store.add(content(name), at: date)
    }

    private func content(_ name: String) -> CapturedContent {
        CapturedContent(image: CapturedImage(data: Data(name.utf8), type: "public.png"))
    }

    private func item(_ name: String) throws -> ClipboardItem {
        try #require(try environment.items().first { $0.imageData == Data(name.utf8) })
    }

    /// Small text in a large image, as in a screenshot.
    private func screenshot() throws -> Data {
        let size = NSSize(width: 1600, height: 1000)
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black,
        ]
        ("A configuração não está" as NSString).draw(at: NSPoint(x: 40, y: 900), withAttributes: attributes)
        ("disponível hoje" as NSString).draw(at: NSPoint(x: 40, y: 860), withAttributes: attributes)
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    @Test func findsAScreenshotByItsText() async throws {
        store.add(CapturedContent(image: CapturedImage(data: try screenshot(), type: "public.png")))
        await store.recognizeText()
        let items = try environment.items()
        #expect(HistorySearch("configuracao nao esta disponivel").matches(in: items) == items)
        #expect(HistorySearch("something else").matches(in: items).isEmpty)
    }

    @Test func anImageWithoutTextIsNotRecognizedAgain() async throws {
        store.add(CapturedContent(image: CapturedImage(data: try image(.png), type: "public.png")))
        await store.recognizeText()
        #expect(try environment.items().map(\.recognizedText) == [""])
        await store.recognizeText { _ in
            Issue.record("Recognized again")
            return ""
        }
    }

    @Test func recognizesEachImageOnceStartingWithTheNewest() async throws {
        add("old", at: .now - 60)
        add("new")
        store.add(CapturedContent(text: "text"))
        var order: [String] = []
        let changes = store.changeCount
        for _ in 1...2 {
            await store.recognizeText { data in
                order.append(String(decoding: data, as: UTF8.self))
                return "found"
            }
        }
        #expect(order == ["new", "old"])
        #expect(try environment.items().map(\.recognizedText) == [nil, "found", "found"])
        // Otherwise an open search would keep its old results.
        #expect(store.changeCount > changes)
    }

    @Test func anUnreadableImageDoesNotBlockOthersAndIsTriedAgain() async throws {
        add("good", at: .now - 60)
        add("bad")
        await store.recognizeText { data in
            if data == Data("bad".utf8) { throw CocoaError(.fileReadCorruptFile) }
            return "found"
        }
        #expect(try item("bad").recognizedText == nil)
        #expect(try item("good").recognizedText == "found")
        await store.recognizeText { _ in "later" }
        #expect(try item("bad").recognizedText == "later")
    }

    @Test func turningOneImageOffDeletesItsText() async throws {
        add("a")
        add("b")
        await store.recognizeText { _ in "found" }
        store.setRecognizesText(false, of: try item("a"))
        await store.recognizeText { _ in "again" }
        #expect(try item("a").recognizedText == nil)
        #expect(try item("b").recognizedText == "found")

        store.setRecognizesText(true, of: try item("a"))
        await store.recognizeText { _ in "again" }
        #expect(try item("a").recognizedText == "again")
    }

    @Test func theSettingDeletesAllTextButKeepsTheChoices() async throws {
        add("a")
        add("b")
        store.setRecognizesText(false, of: try item("a"))
        await store.recognizeText { _ in "found" }

        store.setRecognizesText(false)
        #expect(try environment.items().allSatisfy { $0.recognizedText == nil })
        await store.recognizeText { _ in
            Issue.record("Recognized while turned off")
            return ""
        }
        #expect(try !item("a").recognizesText && item("b").recognizesText)

        let changes = store.changeCount
        store.setRecognizesText(true)
        #expect(store.changeCount > changes)
        await store.recognizeText { _ in "again" }
        #expect(try item("a").recognizedText == nil)
        #expect(try item("b").recognizedText == "again")
    }

    /// For example if history could not be read when the setting was turned off.
    @Test func leftoverTextIsDeletedWhileTurnedOff() async throws {
        add("a")
        await store.recognizeText { _ in "found" }
        environment.settings.recognizesText = false
        await store.recognizeText()
        #expect(try item("a").recognizedText == nil)
    }

    enum Interruption: CaseIterable { case image, setting, removal }

    @Test(arguments: Interruption.allCases)
    func discardsTheTextIfTheUserChangesTheirMindMeanwhile(interruption: Interruption) async throws {
        add("a")
        let item = try item("a")
        await store.recognizeText { _ in
            switch interruption {
            case .image: store.setRecognizesText(false, of: item)
            case .setting: store.setRecognizesText(false)
            case .removal: store.remove(item)
            }
            return "found"
        }
        #expect(try environment.items().allSatisfy { $0.recognizedText == nil })
        #expect(try environment.items().count == (interruption == .removal ? 0 : 1))
    }

    @Test func copyingAgainAndUndoKeepTheChoice() throws {
        add("a", at: .now - 60)
        store.setRecognizesText(false, of: try item("a"))
        add("a", at: .now - 30)
        #expect(try !item("a").recognizesText)

        store.remove(try item("a"))
        store.undoRemove()
        #expect(try !item("a").recognizesText)

        // The same image was copied again before undoing.
        store.remove(try item("a"))
        add("a")
        #expect(try item("a").recognizesText)
        store.undoRemove()
        #expect(try !item("a").recognizesText)
    }

    @Test(arguments: [0, 1])
    func mergingDuplicatesKeepsTextRecognitionOff(off: Int) throws {
        for (index, id) in ["a", "b"].enumerated() {
            let item = ClipboardItem(content: content("same"), sourceApp: nil, copiedAt: .now)
            item.syncID = id
            item.recognizesText = index != off
            item.recognizedText = index != off ? "found" : nil
            store.context.insert(item)
        }
        store.mergeDuplicates()
        let items = try environment.items()
        #expect(items.count == 1)
        #expect(items.first?.recognizesText == false)
        #expect(items.first?.recognizedText == nil)
    }
}

// Uses the focus like the other window tests, so it runs in their serialized suite.
extension HistoryPanelTests {
    @MainActor
    struct TextRecognitionCheckboxTests {
        @Test func theCheckboxTurnsAnImageOffWithoutCopyingIt() async throws {
            let environment = try TestEnvironment()
            let store = environment.store
            store.add(CapturedContent(image: CapturedImage(data: try image(.png), type: "public.png")))
            let item = try #require(try environment.items().first)
            let controller = SidePanelController()
            controller.show(
                HistoryView(monitor: environment.monitor, store: store, onChoose: controller.close)
                    .modelContainer(environment.container),
                edge: .right, onShowAbout: {}, onShowSettings: {})
            defer { controller.close() }
            try await waitUntil { controller.panel.firstResponder is NSTableView }
            let table = try #require(controller.panel.contentView?.first(NSTableView.self))
            let row = table.convert(table.rect(ofRow: 0), to: nil)
            // The checkbox is at the lower right of the row.
            let point = CGPoint(x: row.maxX - 50, y: row.minY + 15)
            click(point, in: controller.panel)
            try await waitUntil { !item.recognizesText }
            click(point, in: controller.panel)
            try await waitUntil { item.recognizesText }
            #expect(controller.panel.isVisible)
            #expect(environment.pasteboard.data(forType: .png) == nil)
        }
    }
}
