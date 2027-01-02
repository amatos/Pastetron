import SwiftUI

/// The iCloud settings.
struct SyncSection: View {
    let settings: AppSettings
    let store: HistoryStore
    let sync: SyncController

    @State private var offer: SyncOffer?
    @State private var isTurningOff = false
    @State private var hasUnsentRemovals = false
    @State private var isDeleting = false
    @State private var isLoading = false
    @State private var errorMessage: SyncMessage?

    var body: some View {
        Section {
            if sync.isAvailable {
                Toggle("Sync history with iCloud", isOn: Binding(get: { sync.isOn }, set: setSync))
                    .disabled(isWorking)
                if isWorking {
                    ProgressView().controlSize(.small)
                }
                if let message = errorMessage ?? sync.message {
                    SyncMessageView(message: message)
                }
                Button("Delete Data from iCloud…", role: .destructive) { isDeleting = true }
                    .disabled(isWorking)
            } else {
                Text("iCloud sync requires the App Store release of PasteTron.")
                    .foregroundStyle(.secondary)
                if sync.isPaused {
                    Label(
                        "Sync is paused, because it was on in the App Store release. When you open that release again, items that you removed one by one here are also removed from your other devices. Clearing the history here only affects this Mac, so those items come back. The shared limits also apply again, which can delete items from this Mac.",
                        systemImage: "exclamationmark.triangle"
                    )
                }
            }
        } header: {
            Text("iCloud")
        } footer: {
            if sync.isAvailable {
                Text(
                    "Keeps the same history on all your devices. Removing an item also removes it from your other devices."
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
        }
        .sheet(isPresented: Binding(get: { offer != nil }, set: { if !$0 { offer = nil } })) {
            if let offer {
                SyncOfferView(offer: offer, settings: settings, store: store, onConfirm: turnOn)
            }
        }
        .confirmationDialog("Turn off iCloud sync?", isPresented: $isTurningOff) {
            Button("Turn off iCloud sync, and keep iCloud data") { turnOff() }
            Button("Turn off iCloud sync, and remove iCloud data", role: .destructive, action: delete)
        } message: {
            if hasUnsentRemovals {
                Text(
                    "Some items that you removed are still in iCloud, because this Mac could not reach it. If you keep the iCloud data, they stay there and on your other devices until you turn sync on again on this Mac.\n\nThis Mac keeps its history either way. Removing iCloud data also turns sync off on your other devices. Mac computers keep their own copies, while iPhone and iPad devices erase theirs."
                )
            } else {
                Text(
                    "This Mac keeps its history either way. Removing iCloud data also turns sync off on your other devices. Mac computers keep their own copies, while iPhone and iPad devices erase theirs."
                )
            }
        }
        .confirmationDialog("Delete your history from iCloud?", isPresented: $isDeleting) {
            Button("Delete from iCloud", role: .destructive, action: delete)
        } message: {
            Text(
                "This turns sync off on all your devices. Mac computers keep their own copies of the history, while iPhone and iPad devices erase theirs. You can't undo this."
            )
        }
    }

    private var isWorking: Bool { isLoading || sync.isBusy }

    private func setSync(_ isOn: Bool) {
        errorMessage = nil
        guard isOn else {
            hasUnsentRemovals = sync.hasUnsentRemovals
            isTurningOff = true
            return
        }
        run(.turnOn) { offer = SyncOffer(local: settings.historyLimits, cloud: try await sync.cloudLimits()) }
    }

    private func turnOn(_ limits: HistoryLimits, recordsOtherDevices: Bool) {
        run(.turnOn) {
            // This applies before anything can sync.
            let previous = settings.recordsOtherDevices
            settings.recordsOtherDevices = recordsOtherDevices
            do {
                try await sync.turnOn(limits: limits)
            } catch {
                if !sync.isOn { settings.recordsOtherDevices = previous }
                throw error
            }
        }
    }

    private func turnOff() {
        sync.turnOff()
    }

    private func delete() {
        run(.delete) { try await sync.deleteFromCloud() }
    }

    private func run(_ action: SyncMessage.Action, _ work: @escaping () async throws -> Void) {
        errorMessage = nil
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                try await work()
            } catch {
                errorMessage = SyncMessage(error, during: action)
            }
        }
    }
}

/// Explains what turning sync on changes, on this Mac and on the user's other devices.
private struct SyncOfferView: View {
    @State var offer: SyncOffer
    let settings: AppSettings
    let store: HistoryStore
    let onConfirm: (HistoryLimits, _ recordsOtherDevices: Bool) -> Void

    @State private var recordsOtherDevices = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Sync history with iCloud?") {
                    Text(
                        "Everything in your history is stored in your iCloud account and appears on all your devices that sync. It counts toward your iCloud storage."
                    )
                }
                Section {
                    if let cloud = offer.cloud, cloud.days != offer.local.days {
                        Picker("Keep history for", selection: $offer.chosen.days) {
                            Text("\(Self.days(offer.local.days)) (this Mac)").tag(offer.local.days)
                            Text("\(Self.days(cloud.days)) (iCloud)").tag(cloud.days)
                        }
                    } else {
                        LabeledContent("Keep history for", value: Self.days(offer.chosen.days))
                    }
                    if let cloud = offer.cloud, cloud.size != offer.local.size {
                        Picker("Maximum total size", selection: $offer.chosen.size) {
                            Text("\(Self.size(offer.local.size)) (this Mac)").tag(offer.local.size)
                            Text("\(Self.size(cloud.size)) (iCloud)").tag(cloud.size)
                        }
                    } else {
                        LabeledContent("Maximum total size", value: Self.size(offer.chosen.size))
                    }
                } header: {
                    Text("Limits on all your devices")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if deletedItemCount == nil {
                            Text("PasteTron can't read your history to check what will be deleted from this Mac.")
                                .foregroundStyle(.red)
                        } else if let deletedItemCount, deletedItemCount > 0 {
                            Text("Items that will be deleted from this Mac: \(deletedItemCount).")
                        }
                        if offer.lowersCloudLimits {
                            Text("Your other devices will also delete items outside these limits.")
                        }
                        if offer.raisesCloudLimits {
                            Text("Your other devices will also keep more history than they do now.")
                        }
                        Text("If the combined history is too large, the oldest items are deleted everywhere.")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                }
                Section {
                    Toggle("Record copies from other devices", isOn: $recordsOtherDevices)
                } header: {
                    Text("Universal Clipboard")
                } footer: {
                    Text(
                        "A copy from an app that you ignore on another Mac can reach this one through Universal Clipboard, and would then sync to all your devices. Leaving this off prevents that, but also skips what you copy on an iPhone or iPad."
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Turn On Sync") {
                    dismiss()
                    onConfirm(offer.chosen, recordsOtherDevices)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var deletedItemCount: Int? { try? store.items(outside: offer.chosen).count }

    private static func days(_ days: Int) -> String {
        days == AppSettings.defaultHistoryDays ? String(localized: "24 hours") : String(localized: "\(days) days")
    }

    private static func size(_ size: Int) -> String {
        Int64(size).formatted(.byteCount(style: .file))
    }
}
