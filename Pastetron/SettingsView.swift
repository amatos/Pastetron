import KeyboardShortcuts
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    let store: HistoryStore
    let sync: SyncController

    var body: some View {
        Form {
            Section("History") {
                Picker("Show history in", selection: $settings.interfaceMode) {
                    Text("Side panel").tag(InterfaceMode.sidePanel)
                    Text("Window").tag(InterfaceMode.window)
                }
                if settings.interfaceMode == .sidePanel {
                    Picker("Screen edge", selection: $settings.panelEdge) {
                        Text("Left").tag(PanelEdge.left)
                        Text("Right").tag(PanelEdge.right)
                    }
                }
                ClearHistoryButton(store: store, sync: sync)
            }
            HistoryLimitsSection(settings: settings, store: store, sync: sync)
            SyncSection(settings: settings, store: store, sync: sync)
            Section("General") {
                Picker("Show PasteTron in", selection: $settings.placement) {
                    Text("Menu bar").tag(AppPlacement.menuBar)
                    Text("Dock").tag(AppPlacement.dock)
                    Text("Menu bar and Dock").tag(AppPlacement.menuBarAndDock)
                }
                KeyboardShortcuts.Recorder("Show or hide history", name: .showHistory)
                LaunchAtLoginToggle()
                #if SPARKLE
                    AutomaticUpdateChecksToggle()
                #endif
                Toggle("Record copies from other devices", isOn: $settings.recordsOtherDevices)
                    .help("Universal Clipboard brings copies from your iPhone, iPad and other Mac computers.")
                Toggle(isOn: recognizesText) {
                    Text("Recognize text in images")
                    Text("Lets you find images by the text they show. Turning this off deletes the recognized text.")
                    if sync.isOn || sync.isPaused { Text("This applies to all your synced Mac computers.") }
                }
            }
            IgnoredAppsSection(settings: settings)
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .frame(minHeight: 460)
    }

    private var recognizesText: Binding<Bool> {
        Binding(get: { settings.recognizesText }, set: { sync.changeRecognizesText(to: $0) })
    }
}

private struct ClearHistoryButton: View {
    let store: HistoryStore
    let sync: SyncController

    @State private var isConfirming = false
    @State private var hasFailed = false

    var body: some View {
        Button("\(title)…", role: .destructive) { isConfirming = true }
            .disabled(sync.isMissingItems)
            .confirmationDialog("Clear your whole history?", isPresented: $isConfirming) {
                Button(title, role: .destructive, action: clear)
            } message: {
                if sync.isOn {
                    Text(
                        "This removes all items from this Mac, from iCloud and from all your other devices. Sync stays on. You can't undo this."
                    )
                } else if sync.isPaused {
                    Text(
                        "This removes all items from this Mac only. Items in iCloud and on your other devices stay there, and come back to this Mac when you open the App Store release again. To delete them from iCloud, you need the App Store release. You can't undo this."
                    )
                } else {
                    Text("This removes all items from this Mac only. You can't undo this.")
                }
            }
        if sync.isMissingItems {
            Text("You can clear the history once all items from iCloud have arrived.").foregroundStyle(.secondary)
        }
        if hasFailed {
            Text("PasteTron can't read your history, so nothing was removed.").foregroundStyle(.red)
        }
        // Stays until the next try to save works.
        HistoryErrorNotice(readError: nil, saveError: store.saveError)
    }

    private var title: String {
        if sync.isOn { return String(localized: "Clear History on All Devices") }
        // Without iCloud, there is nothing to tell apart.
        if !sync.isAvailable, !sync.isPaused { return String(localized: "Clear History") }
        return String(localized: "Clear Local History")
    }

    private func clear() {
        do {
            try store.clear()
            hasFailed = false
        } catch {
            hasFailed = true
        }
    }
}

private struct HistoryLimitsSection: View {
    let settings: AppSettings
    let store: HistoryStore
    let sync: SyncController

    @State private var errorMessage: String?
    /// Limits that would delete items, waiting for the user to confirm them.
    @State private var pending: PendingLimits?

    private struct PendingLimits {
        let limits: HistoryLimits
        let itemCount: Int
    }

    private var limits: HistoryLimits { settings.historyLimits }

    var body: some View {
        Section {
            Toggle("Keep history longer than 24 hours", isOn: keepsLongerHistory)
            if limits.days != AppSettings.defaultHistoryDays {
                Picker("Keep history for", selection: binding(\.days)) {
                    ForEach(AppSettings.longerHistoryDays, id: \.self) { Text("\($0) days").tag($0) }
                }
            }
            Picker("Maximum total size", selection: binding(\.size)) {
                ForEach(AppSettings.historySizes, id: \.self) {
                    Text(Int64($0), format: .byteCount(style: .file)).tag($0)
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        } header: {
            Text("Limits")
        } footer: {
            Text(
                sync.isOn
                    ? "The oldest items are removed first. Copies over 50 MB are not recorded. These limits apply to all your synced devices."
                    : "The oldest items are removed first. Copies over 50 MB are not recorded."
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        }
        .confirmationDialog(
            "Delete older items?",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            presenting: pending
        ) { pending in
            Button("Delete", role: .destructive) { apply(pending.limits) }
        } message: { pending in
            if sync.isOn {
                Text(
                    "Items outside the new limit: \(pending.itemCount). They will be deleted from history on all your synced devices."
                )
            } else {
                Text("Items outside the new limit: \(pending.itemCount). They will be deleted from history.")
            }
        }
    }

    private var keepsLongerHistory: Binding<Bool> {
        let days = binding(\.days)
        return Binding(
            get: { days.wrappedValue != AppSettings.defaultHistoryDays },
            set: { days.wrappedValue = $0 ? 30 : AppSettings.defaultHistoryDays }
        )
    }

    private func binding(_ limit: WritableKeyPath<HistoryLimits, Int>) -> Binding<Int> {
        Binding(
            get: { limits[keyPath: limit] },
            set: { value in
                var newLimits = limits
                newLimits[keyPath: limit] = value
                request(newLimits)
            }
        )
    }

    private func request(_ newLimits: HistoryLimits) {
        errorMessage = nil
        // Clears out what the current limits already remove, so that it isn't counted.
        store.enforceLimits()
        do {
            let itemCount = try store.items(outside: newLimits).count
            if itemCount == 0 {
                apply(newLimits)
            } else {
                pending = PendingLimits(limits: newLimits, itemCount: itemCount)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func apply(_ newLimits: HistoryLimits) {
        errorMessage = nil
        Task {
            do {
                try await sync.changeLimits(to: newLimits)
                store.enforceLimits()
            } catch {
                errorMessage = CloudError.readable(error).localizedDescription
            }
        }
    }
}

/// macOS owns this setting, and the user can also change it in System Settings.
private struct LaunchAtLoginToggle: View {
    @State private var status = SMAppService.mainApp.status
    @State private var errorMessage: String?

    var body: some View {
        Toggle("Launch at login", isOn: Binding(get: { status == .enabled }, set: setEnabled))
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                status = SMAppService.mainApp.status
            }
        if status == .requiresApproval {
            Button("Approve in System Settings…") { SMAppService.openSystemSettingsLoginItems() }
        }
        if let errorMessage {
            Text(errorMessage).foregroundStyle(.red)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
        status = SMAppService.mainApp.status
    }
}

private struct IgnoredAppsSection: View {
    let settings: AppSettings

    @State private var isChoosingApp = false
    @State private var errorMessage: String?

    var body: some View {
        Section {
            ForEach(settings.ignoredApps, id: \.self) { bundleID in
                HStack {
                    Text(Self.name(of: bundleID))
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { settings.stopIgnoringApp(bundleID) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            Button("Add App…") { isChoosingApp = true }
                .fileImporter(isPresented: $isChoosingApp, allowedContentTypes: [.application], onCompletion: add)
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        } header: {
            Text("Ignored Apps")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Copies made while one of these apps is in front are not recorded.")
                Text(
                    "Copies that an app marks as concealed or transient are never recorded, even if the app is not in this list. Many password managers, such as 1Password, mark their copies this way."
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        }
    }

    private func add(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
                errorMessage = "\(url.lastPathComponent) has no bundle ID, so it can't be ignored."
                return
            }
            settings.ignoreApp(bundleID)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func name(of bundleID: String) -> String {
        if bundleID == "com.apple.Passwords.MenuBarExtra" { return "Passwords (menu bar)" }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return url.deletingPathExtension().lastPathComponent
    }
}
