import Foundation
import Testing

@testable import Pastetron

@MainActor
struct AppSettingsTests {
    private let suiteName = UUID().uuidString
    private var defaults: UserDefaults { UserDefaults(suiteName: suiteName)! }

    @Test func startsWithSafeDefaults() {
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.hasCompletedOnboarding)
        #expect(settings.placement == .menuBar)
        #expect(settings.interfaceMode == .sidePanel)
        #expect(settings.panelEdge == .right)
        #expect(settings.ignoredApps == AppSettings.defaultIgnoredApps)
        #expect(settings.historyLimits == HistoryLimits(days: 1, size: 250_000_000))
        #expect(settings.recordsOtherDevices)
        #expect(settings.recognizesText)
        #expect(!settings.isSyncOn)
        #expect(settings.syncedHistoryID == nil)
    }

    @Test func showsTheMenuBarIconIfTheStoredPlacementIsNotValid() {
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        defaults.set("nowhere", forKey: "placement")
        #expect(AppSettings(defaults: defaults).placement == .menuBar)
    }

    @Test func remembersChanges() {
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)
        settings.hasCompletedOnboarding = true
        settings.placement = .menuBarAndDock
        settings.interfaceMode = .window
        settings.panelEdge = .left
        settings.historyLimits = HistoryLimits(days: 90, size: 500_000_000)
        settings.recordsOtherDevices = false
        settings.recognizesText = false
        settings.isSyncOn = true
        let historyID = UUID()
        settings.syncedHistoryID = historyID
        settings.ignoreApp("com.example.app")
        settings.ignoreApp("com.example.app")
        AppSettings.defaultIgnoredApps.forEach(settings.stopIgnoringApp)

        // The test scheme overrides this value at launch, so check what was stored.
        let stored = UserDefaults.standard.persistentDomain(forName: suiteName)
        #expect(stored?["hasCompletedOnboarding"] as? Bool == true)

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.placement == .menuBarAndDock)
        #expect(reloaded.interfaceMode == .window)
        #expect(reloaded.panelEdge == .left)
        #expect(reloaded.historyLimits == HistoryLimits(days: 90, size: 500_000_000))
        #expect(!reloaded.recordsOtherDevices)
        #expect(!reloaded.recognizesText)
        #expect(reloaded.isSyncOn)
        #expect(reloaded.syncedHistoryID == historyID)
        #expect(reloaded.ignoredApps == ["com.example.app"])
    }
}
