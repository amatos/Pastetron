import AppKit
import CloudKit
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
        let screenshot = try screenshot()
        // Shows why Vision fails, which the app ignores.
        _ = try await TextRecognition.text(in: screenshot)
        store.add(CapturedContent(image: CapturedImage(data: screenshot, type: "public.png")))
        await store.recognizeText()
        let items = try environment.items()
        // Without the first word, which the fast level misreads.
        #expect(HistorySearch("nao esta disponivel").matches(in: items) == items)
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
            item.recognizedText = "found"
            if index == off { item.adopt(RecognitionChoice(isOn: false, changedAt: .now)) }
            store.context.insert(item)
        }
        store.mergeDuplicates()
        let items = try environment.items()
        #expect(items.count == 1)
        #expect(items.first?.recognizesText == false)
        #expect(items.first?.recognizedText == nil)
    }
}

/// The choice for each image and the setting for all of them, on two Macs that sync.
@MainActor
struct TextRecognitionSyncTests {
    private let cloud = FakeCloud()
    private let one: FakeMac
    private let two: FakeMac
    private let limits = HistoryLimits(days: 30, size: 250_000_000)
    private let start = Date.now.addingTimeInterval(-3600)

    init() throws {
        one = try FakeMac(cloud: cloud)
        two = try FakeMac(cloud: cloud)
    }

    private func turnOn() async throws {
        try await one.sync.turnOn(limits: limits)
        try await two.sync.turnOn(limits: limits)
    }

    private func syncBoth() async {
        for _ in 0..<3 {
            await one.check()
            await two.check()
        }
    }

    private func item(on mac: FakeMac) throws -> ClipboardItem { try #require(try mac.items().first) }

    private func choose(_ isOn: Bool, on mac: FakeMac) throws {
        mac.store.setRecognizesText(isOn, of: try item(on: mac))
    }

    /// Both Macs agree, and nothing is waiting.
    private func expectBoth(_ isOn: Bool, sourceLocation: SourceLocation = #_sourceLocation) throws {
        for mac in [one, two] {
            let items = try mac.items()
            #expect(items.map(\.recognizesText) == [isOn], sourceLocation: sourceLocation)
            #expect(items.allSatisfy { !$0.needsUpload }, sourceLocation: sourceLocation)
        }
    }

    /// An item that both Macs have, with recognized text. What kind of item it is makes no difference to sync.
    private func shareItem() async throws {
        try await turnOn()
        one.copy("a", at: start)
        await syncBoth()
        for mac in [one, two] { try item(on: mac).recognizedText = "found" }
    }

    @Test func turningAnItemOffDeletesItsTextEverywhere() async throws {
        try await shareItem()
        try choose(false, on: one)
        await syncBoth()
        try expectBoth(false)
        #expect(try item(on: two).recognizedText == nil)

        try choose(true, on: two)
        await syncBoth()
        try expectBoth(true)
        #expect(try item(on: one).copiedAt == start)
    }

    @Test func anImageThatIsOffArrivesOff() async throws {
        one.store.add(CapturedContent(image: CapturedImage(data: try image(.png), type: "public.png")), at: start)
        try choose(false, on: one)
        try await turnOn()
        try await one.waitForUploads()
        await syncBoth()
        try expectBoth(false)
        await two.store.recognizeText { _ in
            Issue.record("Recognized although it is off")
            return ""
        }
    }

    /// The later choice wins, whichever Mac sends first.
    @Test(arguments: [true, false], [true, false])
    func theLatestChoiceWins(isLatestOn: Bool, isLatestSentFirst: Bool) async throws {
        try await shareItem()
        cloud.isOffline = true
        try choose(!isLatestOn, on: one)
        try await Task.sleep(for: .milliseconds(5))
        try choose(isLatestOn, on: two)
        cloud.isOffline = false
        for mac in isLatestSentFirst ? [two, one] : [one, two] { await mac.check() }
        await syncBoth()
        try expectBoth(isLatestOn)
    }

    @Test(arguments: [true, false])
    func aNewCopyAndAChoiceDoNotUndoEachOther(isChoiceSentFirst: Bool) async throws {
        try await shareItem()
        cloud.isOffline = true
        try choose(false, on: one)
        two.copy("a", at: start + 60)
        cloud.isOffline = false
        for mac in isChoiceSentFirst ? [one, two] : [two, one] { await mac.check() }
        await syncBoth()
        try expectBoth(false)
        #expect(try item(on: one).copiedAt == start + 60)
        #expect(try item(on: two).copiedAt == start + 60)
    }

    @Test func aChoiceDuringAnUploadIsSentAfterwards() throws {
        let history = SyncedHistory(historyID: UUID(), store: one.store)
        one.copy("a", at: start)
        try history.start()
        history.finishFetching()
        let id = CKRecord.ID(recordName: try #require(try item(on: one).syncID), zoneID: history.zoneID)
        let upload = try #require(history.record(for: id, folder: .temporaryDirectory))
        try choose(false, on: one)
        history.didUpload(upload)
        #expect(history.pendingChanges() == [.saveRecord(id)])
        history.didUpload(try #require(history.record(for: id, folder: .temporaryDirectory)))
        #expect(history.pendingChanges().isEmpty)
    }

    @Test func offSurvivesDuplicatesFromBothMacs() async throws {
        one.copy("a", at: start)
        two.copy("a", at: start + 1)
        try choose(false, on: one)
        try await turnOn()
        await syncBoth()
        try expectBoth(false)
    }

    @Test func offWinsATieAndAClockThatIsAheadDoesNotBlockChanges() throws {
        one.copy("a", at: start)
        let item = try item(on: one)
        let future = Date.now.addingTimeInterval(3600)
        item.adopt(RecognitionChoice(isOn: true, changedAt: future))
        item.adopt(RecognitionChoice(isOn: false, changedAt: future))
        #expect(!item.recognizesText)
        item.adopt(RecognitionChoice(isOn: true, changedAt: future))
        #expect(!item.recognizesText)
        try choose(true, on: one)
        #expect(item.recognizesText)
    }

    // MARK: The setting for all images

    @Test func theSettingReachesTheOtherMacAndDeletesItsText() async throws {
        try await shareItem()
        one.sync.changeRecognizesText(to: false)
        #expect(!one.settings.recognizesText)
        try await waitUntil { !one.settings.isRecognizesTextPending }
        await two.check()
        #expect(!two.settings.recognizesText)
        #expect(try item(on: two).recognizedText == nil)
        try expectBoth(true)

        // Changing the limits must not turn it on again.
        try await two.sync.changeLimits(to: HistoryLimits(days: 90, size: 250_000_000))
        await syncBoth()
        #expect(!one.settings.recognizesText && !two.settings.recognizesText)

        two.sync.changeRecognizesText(to: true)
        try await waitUntil { !two.settings.isRecognizesTextPending }
        await one.check()
        #expect(one.settings.recognizesText)
    }

    @Test(arguments: [true, false])
    func aChangeWithoutAConnectionOrInTheFreeVersionIsSentLater(isFreeVersion: Bool) async throws {
        try await turnOn()
        if isFreeVersion { try one.restart(asFreeVersion: true) } else { cloud.isNetworkDown = true }
        one.sync.changeRecognizesText(to: false)
        #expect(!one.settings.recognizesText)
        try one.restart()
        cloud.isNetworkDown = false
        #expect(cloud.state?.recognizesText == true)
        await one.check()
        #expect(!one.settings.recognizesText)
        #expect(cloud.state?.recognizesText == false)
        await two.check()
        #expect(!two.settings.recognizesText)
    }

    @Test(arguments: [true, false])
    func anAnswerOnItsWayDoesNotUndoAChange(isSaving: Bool) async throws {
        try await turnOn()
        let change = { [one, cloud] in
            cloud.duringLoad = {}
            cloud.duringRecognitionSave = {}
            one.sync.changeRecognizesText(to: isSaving)
        }
        if isSaving {
            cloud.duringRecognitionSave = change
            one.sync.changeRecognizesText(to: false)
        } else {
            cloud.duringLoad = change
            _ = await one.sync.refresh()
        }
        try await waitUntil { !one.settings.isRecognizesTextPending }
        #expect(one.settings.recognizesText == isSaving)
        #expect(cloud.state?.recognizesText == isSaving)
    }

    /// iCloud refuses this if the limits or the setting were saved a moment ago.
    @Test func aConflictIsNotShownAndTriedAgain() async throws {
        try await turnOn()
        cloud.duringRecognitionSave = { throw CKError(.serverRecordChanged) }
        one.sync.changeRecognizesText(to: false)
        #expect(await !one.sync.refresh())
        #expect(one.sync.message == nil)
        #expect(one.settings.isRecognizesTextPending)
        cloud.duringRecognitionSave = {}
        await one.check()
        #expect(!one.settings.isRecognizesTextPending)
        #expect(cloud.state?.recognizesText == false)
    }

    @Test(arguments: [true, false])
    func offWinsWhenAMacJoins(isOffInICloud: Bool) async throws {
        (isOffInICloud ? one : two).sync.changeRecognizesText(to: false)
        try await turnOn()
        await syncBoth()
        #expect(!one.settings.recognizesText && !two.settings.recognizesText)
        #expect(cloud.state?.recognizesText == false)
    }

    @Test func withoutSyncTheSettingStaysOnThisMac() async throws {
        one.sync.changeRecognizesText(to: false)
        #expect(!one.settings.recognizesText && !one.settings.isRecognizesTextPending)
        #expect(cloud.state == nil)
    }

    @Test func theSettingSurvivesDeletingHistoryFromICloud() async throws {
        try await turnOn()
        one.sync.changeRecognizesText(to: false)
        try await waitUntil { !one.settings.isRecognizesTextPending }
        try await one.sync.deleteFromCloud()
        #expect(!one.settings.recognizesText)
        #expect(cloud.state?.recognizesText == false)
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
