import AppKit
import Observation

enum InterfaceMode: String {
    case sidePanel, window
}

/// Where the app's icon is shown.
enum AppPlacement: String {
    case menuBar, dock, menuBarAndDock

    var showsMenuBarIcon: Bool { self != .dock }
    var activationPolicy: NSApplication.ActivationPolicy { self == .menuBar ? .accessory : .regular }
}

enum PanelEdge: String {
    case left, right
}

@Observable
final class AppSettings {
    /// The built-in macOS password tools.
    static let defaultIgnoredApps = [
        "com.apple.Passwords",
        "com.apple.Passwords.MenuBarExtra",
        "com.apple.keychainaccess",
    ]

    /// How many days history is kept, unless the user opts in to keeping it longer.
    static let defaultHistoryDays = 1
    static let longerHistoryDays = [7, 14, 30, 90, 180, 365]
    /// Total sizes in bytes.
    static let historySizes = [250_000_000, 500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000]
    static let defaultHistorySize = 250_000_000

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Key.hasCompletedOnboarding) }
    }
    var placement: AppPlacement {
        didSet { defaults.set(placement.rawValue, forKey: Key.placement) }
    }
    var interfaceMode: InterfaceMode {
        didSet { defaults.set(interfaceMode.rawValue, forKey: Key.interfaceMode) }
    }
    var panelEdge: PanelEdge {
        didSet { defaults.set(panelEdge.rawValue, forKey: Key.panelEdge) }
    }
    var historyLimits: HistoryLimits {
        didSet {
            defaults.set(historyLimits.days, forKey: Key.historyDays)
            defaults.set(historyLimits.size, forKey: Key.historySize)
        }
    }
    /// Whether to record what Universal Clipboard brings from the user's other devices.
    var recordsOtherDevices: Bool {
        didSet { defaults.set(recordsOtherDevices, forKey: Key.recordsOtherDevices) }
    }
    /// Whether images can be found by the text they show. Each image has its own choice too.
    var recognizesText: Bool {
        didSet { defaults.set(recognizesText, forKey: Key.recognizesText) }
    }
    /// Whether iCloud doesn't know about the latest change to `recognizesText` yet.
    var isRecognizesTextPending: Bool {
        didSet { defaults.set(isRecognizesTextPending, forKey: Key.isRecognizesTextPending) }
    }
    var isSyncOn: Bool {
        didSet { defaults.set(isSyncOn, forKey: Key.isSyncOn) }
    }
    /// Identifies the history in iCloud that this Mac syncs with.
    var syncedHistoryID: UUID? {
        didSet { defaults.set(syncedHistoryID?.uuidString, forKey: Key.syncedHistoryID) }
    }
    /// Whether history is being deleted from iCloud. This is stored to finish the job after a restart.
    var isCloudDeletionPending: Bool {
        didSet { defaults.set(isCloudDeletionPending, forKey: Key.isCloudDeletionPending) }
    }
    /// Whether the free version removed items only from this Mac, which iCloud may still have. They are fetched once
    /// sync continues.
    var isFullFetchPending: Bool {
        didSet { defaults.set(isFullFetchPending, forKey: Key.isFullFetchPending) }
    }
    /// Bundle IDs of apps whose copies are never recorded.
    private(set) var ignoredApps: [String] {
        didSet { defaults.set(ignoredApps, forKey: Key.ignoredApps) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let placement = "placement"
        static let interfaceMode = "interfaceMode"
        static let panelEdge = "panelEdge"
        static let historyDays = "historyDays"
        static let historySize = "historySize"
        static let ignoredApps = "ignoredApps"
        static let recordsOtherDevices = "recordsOtherDevices"
        static let recognizesText = "recognizesText"
        static let isRecognizesTextPending = "isRecognizesTextPending"
        static let isSyncOn = "isSyncOn"
        static let syncedHistoryID = "syncedHistoryID"
        static let isCloudDeletionPending = "isCloudDeletionPending"
        static let isFullFetchPending = "isFullFetchPending"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasCompletedOnboarding = defaults.bool(forKey: Key.hasCompletedOnboarding)
        placement = defaults.string(forKey: Key.placement).flatMap(AppPlacement.init) ?? .menuBar
        interfaceMode = defaults.string(forKey: Key.interfaceMode).flatMap(InterfaceMode.init) ?? .sidePanel
        panelEdge = defaults.string(forKey: Key.panelEdge).flatMap(PanelEdge.init) ?? .right
        let days = defaults.integer(forKey: Key.historyDays)
        let size = defaults.integer(forKey: Key.historySize)
        historyLimits = HistoryLimits(
            days: Self.longerHistoryDays.contains(days) ? days : Self.defaultHistoryDays,
            size: Self.historySizes.contains(size) ? size : Self.defaultHistorySize
        )
        recordsOtherDevices = defaults.object(forKey: Key.recordsOtherDevices) as? Bool ?? true
        recognizesText = defaults.object(forKey: Key.recognizesText) as? Bool ?? true
        isRecognizesTextPending = defaults.bool(forKey: Key.isRecognizesTextPending)
        isSyncOn = defaults.bool(forKey: Key.isSyncOn)
        syncedHistoryID = defaults.string(forKey: Key.syncedHistoryID).flatMap(UUID.init)
        isCloudDeletionPending = defaults.bool(forKey: Key.isCloudDeletionPending)
        isFullFetchPending = defaults.bool(forKey: Key.isFullFetchPending)
        ignoredApps = defaults.stringArray(forKey: Key.ignoredApps) ?? Self.defaultIgnoredApps
    }

    func ignoreApp(_ bundleID: String) {
        guard !ignoredApps.contains(bundleID) else { return }
        ignoredApps.append(bundleID)
    }

    func stopIgnoringApp(_ bundleID: String) {
        ignoredApps.removeAll { $0 == bundleID }
    }
}
