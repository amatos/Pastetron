import CloudKit
import Foundation
import SwiftData
import Testing

@testable import Pastetron

@MainActor
struct SyncControllerTests {
    private let month = HistoryLimits(days: 30, size: 500_000_000)
    private let week = HistoryLimits(days: 7, size: 250_000_000)

    @Test func theFirstMacSharesItsLimits() async throws {
        let mac = try FakeMac()
        #expect(try await mac.sync.cloudLimits() == nil)
        try await mac.sync.turnOn(limits: month)
        #expect(mac.cloud.state?.limits == month)
        #expect(mac.cloud.state?.historyID == mac.settings.syncedHistoryID)
        #expect(mac.settings.historyLimits == month)
        #expect(mac.sync.isOn)
        #expect(mac.sync.message == nil)
    }

    @Test func joiningKeepsTheHistoryIDOfTheOtherMacs() async throws {
        let id = UUID()
        let mac = try FakeMac(cloud: FakeCloud(state: CloudState(historyID: id, limits: month)))
        #expect(try await mac.sync.cloudLimits() == month)
        try await mac.sync.turnOn(limits: month)
        #expect(mac.settings.syncedHistoryID == id)
        #expect(mac.cloud.state?.historyID == id)
    }

    @Test func nothingChangesWhenICloudCannotBeReached() async throws {
        let mac = try FakeMac()
        mac.copy("text")
        mac.cloud.isOffline = true
        await #expect(throws: FakeCloud.Failure.self) { try await mac.sync.cloudLimits() }
        await #expect(throws: FakeCloud.Failure.self) { try await mac.sync.turnOn(limits: month) }
        #expect(!mac.sync.isOn)
        #expect(mac.settings.historyLimits != month)
        #expect(try mac.texts() == ["text"])
    }

    @Test func adoptsLimitsThatAnotherMacChanged() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        mac.cloud.state?.limits = week
        #expect(await mac.sync.refresh())
        #expect(mac.settings.historyLimits == week)
    }

    @Test func changingLimitsSharesThem() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        try await mac.sync.changeLimits(to: week)
        #expect(mac.cloud.state?.limits == week)
        #expect(mac.settings.historyLimits == week)

        mac.cloud.isOffline = true
        await #expect(throws: FakeCloud.Failure.self) { try await mac.sync.changeLimits(to: month) }
        #expect(mac.settings.historyLimits == week)
    }

    @Test func changingLimitsWithoutSyncStaysLocal() async throws {
        let mac = try FakeMac()
        try await mac.sync.changeLimits(to: month)
        #expect(mac.settings.historyLimits == month)
        #expect(mac.cloud.log.isEmpty)
    }

    @Test func anOutdatedAnswerDoesNotUndoALocalChange() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: week)
        mac.cloud.duringLoad = { [unowned mac] in
            mac.cloud.duringLoad = {}
            try? await mac.sync.changeLimits(to: month)
        }
        #expect(await !mac.sync.refresh())
        #expect(mac.settings.historyLimits == month)
    }

    @Test func turningOffKeepsBothCopies() async throws {
        let mac = try FakeMac()
        mac.copy("text")
        try await mac.sync.turnOn(limits: month)
        mac.sync.turnOff()
        #expect(!mac.sync.isOn)
        #expect(try mac.texts() == ["text"])
        #expect(mac.cloud.records.count == 1)
        #expect(mac.cloud.state?.limits == month)

        mac.copy("later")
        #expect(mac.cloud.records.count == 1)
    }

    @Test func deletingFromICloudKeepsTheHistoryOfAllMacs() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        mac.copy("text")
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        let id = mac.settings.syncedHistoryID

        try await mac.sync.deleteFromCloud()
        #expect(mac.cloud.log.suffix(2) == ["save", "delete"])
        #expect(mac.cloud.state?.historyID != id)
        #expect(mac.cloud.state?.limits == nil)
        #expect(mac.cloud.zones.isEmpty)
        #expect(!mac.sync.isOn)
        #expect(!mac.settings.isCloudDeletionPending)

        // The other Mac has not noticed yet, and its upload must not bring history back.
        other.copy("later")
        #expect(mac.cloud.zones.isEmpty)
        await other.check()
        #expect(!other.sync.isOn)
        #expect(other.sync.message?.text.contains("kept its history") == true)
        #expect(mac.cloud.zones.isEmpty)
        #expect(try mac.texts() == ["text"])
        #expect(try other.texts() == ["later", "text"])
    }

    @Test func deletingFromICloudWorksWithSyncOff() async throws {
        let mac = try FakeMac(cloud: FakeCloud(state: CloudState(historyID: UUID(), limits: month)))
        try await mac.sync.deleteFromCloud()
        #expect(mac.cloud.log == ["save", "delete"])
        #expect(mac.cloud.zones.isEmpty)
    }

    @Test func finishesADeletionThatFailed() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        mac.cloud.canDelete = false
        await #expect(throws: FakeCloud.Failure.self) { try await mac.sync.deleteFromCloud() }
        #expect(!mac.sync.isOn)
        #expect(mac.settings.isCloudDeletionPending)
        #expect(!mac.cloud.zones.isEmpty)

        try mac.restart()
        mac.cloud.canDelete = true
        try await mac.waitForDeletion()
        #expect(mac.cloud.zones.isEmpty)
    }

    @Test func aPendingDeletionSparesHistoryThatAnotherMacStarted() async throws {
        let mac = try FakeMac(cloud: FakeCloud(state: CloudState(historyID: UUID(), limits: week)))
        mac.settings.isCloudDeletionPending = true
        try mac.restart()
        try await mac.waitForDeletion()
        #expect(mac.cloud.zones.count == 1)
    }

    @Test func aMacThatMissedADeletionDoesNotJoinTheNewHistory() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        other.copy("text")
        try await mac.sync.deleteFromCloud()
        try await mac.sync.turnOn(limits: week)
        await other.check()
        #expect(!other.sync.isOn)
        #expect(mac.cloud.records.isEmpty)
        #expect(try other.texts() == ["text"])
    }

    @Test func dataDeletedInSystemSettingsIsAlsoDeletedFromThisMac() async throws {
        let mac = try FakeMac()
        mac.copy("text")
        mac.copy("removed")
        try await mac.sync.turnOn(limits: month)
        await mac.check()
        try mac.remove("removed")
        mac.cloud.zones = [:]
        mac.cloud.state = nil
        mac.cloud.deletionReason = .byUser
        await mac.check()
        #expect(!mac.sync.isOn)
        #expect(mac.sync.message?.text.contains("System Settings") == true)
        #expect(try mac.texts().isEmpty)
        #expect(try mac.store.context.fetch(FetchDescriptor<ItemDeletion>()).isEmpty)
        #expect(mac.cloud.zones.isEmpty)

        mac.copy("new")
        #expect(try mac.texts() == ["new"])
    }

    /// Only the sync engine can tell that the user deleted the data. A missing state could also mean
    /// that this is another iCloud account.
    @Test func aMissingStateAloneDeletesNothing() async throws {
        let mac = try FakeMac()
        mac.copy("text")
        try await mac.sync.turnOn(limits: month)
        mac.cloud.state = nil
        await mac.check()
        #expect(!mac.sync.isOn)
        #expect(try mac.texts() == ["text"])
    }

    @Test func losingAccessOrChangingTheAccountKeepsHistoryAndSaysWhy() async throws {
        for (event, reason) in [(SyncEvent.accessLost, "can't use iCloud"), (.accountChanged, "account changed")] {
            let mac = try FakeMac()
            mac.copy("text")
            try await mac.sync.turnOn(limits: month)
            mac.cloud.accountEvent = event
            await mac.check()
            #expect(!mac.sync.isOn)
            #expect(mac.sync.message?.text.contains(reason) == true)
            #expect(try mac.texts() == ["text"])
        }
    }

    @Test func onlyLosingAccessShowsStepsWhenSyncStops() async throws {
        for (event, hasSteps) in [
            (SyncEvent.accessLost, true), (.accountChanged, false), (.historyDeleted(.byPastetron), false),
            (.historyDeleted(.byUser), false),
        ] {
            let mac = try FakeMac()
            try await mac.sync.turnOn(limits: month)
            mac.cloud.accountEvent = event
            await mac.check()
            let message = try #require(mac.sync.message)
            #expect(message.steps.isEmpty == !hasSteps)
        }
        #expect(SyncMessage.accessLost.text.contains("Sync was turned off"))
        #expect(SyncMessage.accessLost.text.contains("kept its history"))
        #expect(SyncMessage.accessLost.steps.last?.contains("turn on sync") == true)
    }

    @Test func withoutICloudAccessNothingChangesUntilItIsBack() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        let state = mac.cloud.state
        mac.cloud.hasAccount = false
        await #expect(throws: CloudError.noAccount) { try await mac.sync.deleteFromCloud() }
        #expect(mac.cloud.state == state)
        #expect(!mac.settings.isCloudDeletionPending)

        mac.sync.turnOff()
        await #expect(throws: CloudError.noAccount) { try await mac.sync.cloudLimits() }
        await #expect(throws: CloudError.noAccount) { try await mac.sync.turnOn(limits: month) }
        #expect(!mac.sync.isOn)

        mac.cloud.hasAccount = true
        try await mac.sync.turnOn(limits: month)
        #expect(mac.sync.isOn)
    }

    @Test func syncContinuesAfterARestart() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        mac.cloud.isNetworkDown = true
        mac.copy("copied offline")
        try mac.restart()
        #expect(mac.sync.isOn)
        await mac.check()
        #expect(mac.sync.message != nil)

        // Works while history is open.
        mac.cloud.isNetworkDown = false
        mac.sync.isHistoryOpen = { true }
        other.copy("from the other Mac")
        await mac.check()
        #expect(mac.sync.message == nil)
        #expect(try mac.texts() == ["from the other Mac", "copied offline"])
        await other.check()
        #expect(try other.texts() == ["from the other Mac", "copied offline"])
    }

    @Test func syncContinuesAfterUsingTheFreeVersion() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        mac.copy("keep")
        mac.copy("remove")
        await other.check()

        try mac.restart(asFreeVersion: true)
        #expect(!mac.sync.isAvailable)
        #expect(mac.sync.isPaused)
        #expect(try mac.texts() == ["remove", "keep"])
        #expect(mac.settings.historyLimits == month)
        try mac.remove("remove")
        mac.copy("from the free version")
        other.copy("from the other Mac")

        try mac.restart()
        #expect(mac.sync.isOn)
        #expect(!mac.sync.isPaused)
        await mac.check()
        await other.check()
        #expect(mac.sync.message == nil)
        #expect(try mac.texts() == ["from the other Mac", "from the free version", "keep"])
        #expect(try other.texts() == ["from the other Mac", "from the free version", "keep"])
    }

    @Test func theFreeVersionKeepsSyncTurnedOff() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        mac.copy("keep")
        mac.copy("remove")
        await other.check()
        mac.sync.turnOff()

        try mac.restart(asFreeVersion: true)
        #expect(!mac.sync.isPaused)
        try mac.remove("remove")
        mac.copy("from the free version")
        try mac.restart()
        #expect(!mac.sync.isOn)
        #expect(try mac.texts() == ["from the free version", "keep"])
        await other.check()
        #expect(try other.texts() == ["remove", "keep"])
    }

    @Test func limitsRaisedElsewhereApplyAfterTheFreeVersion() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: week)
        try await other.sync.turnOn(limits: week)
        mac.copy("old", at: .now.addingTimeInterval(-5 * 24 * 3600))
        mac.copy("new")
        await other.check()
        try mac.restart(asFreeVersion: true)
        // Another device raises the limit, and time passes on this one.
        try await other.sync.changeLimits(to: month)
        mac.store.enforceLimits(now: .now.addingTimeInterval(3 * 24 * 3600))
        #expect(try mac.texts() == ["new"])
        try mac.restart()
        await mac.check()
        await other.check()
        #expect(mac.settings.historyLimits == month)
        #expect(try other.texts() == ["new", "old"])
        #expect(try mac.texts() == ["new", "old"])
    }

    @Test func limitsLoweredInTheFreeVersionDoNotAffectOtherMacs() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        mac.copy("old", at: .now.addingTimeInterval(-10 * 24 * 3600))
        mac.copy("new")
        await other.check()
        try mac.restart(asFreeVersion: true)
        try await mac.sync.changeLimits(to: week)
        mac.store.enforceLimits()
        #expect(try mac.texts() == ["new"])
        try mac.restart()
        await mac.check()
        await other.check()
        #expect(mac.settings.historyLimits == month)
        #expect(try other.texts() == ["new", "old"])
        #expect(try mac.texts() == ["new", "old"])
    }

    @Test func clearingInTheFreeVersionOnlyAffectsThisMac() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        mac.copy("keep")
        mac.copy("remove")
        await other.check()
        try mac.restart(asFreeVersion: true)
        try mac.remove("remove")
        mac.copy("never synced")
        try mac.store.clear()
        #expect(try mac.texts().isEmpty)
        mac.copy("after clearing")

        try mac.restart()
        await mac.check()
        await other.check()
        #expect(try mac.texts() == ["after clearing", "keep"])
        #expect(try other.texts() == ["after clearing", "keep"])
    }

    @Test func clearingEverywhereWaitsForTheItemsThatTheFreeVersionCleared() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        #expect(!mac.sync.isMissingItems)
        mac.copy("secret")
        await other.check()
        try mac.restart(asFreeVersion: true)
        try mac.store.clear()
        #expect(!mac.sync.isMissingItems)

        mac.cloud.isNetworkDown = true
        try mac.restart()
        await mac.check()
        #expect(mac.sync.isMissingItems)
        mac.cloud.isNetworkDown = false
        await mac.check()
        #expect(!mac.sync.isMissingItems)
        #expect(try mac.texts() == ["secret"])
        try mac.store.clear()
        await mac.check()
        await other.check()
        #expect(try mac.texts().isEmpty)
        #expect(try other.texts().isEmpty)
    }

    /// The settings can stay open in the meantime.
    @Test func viewsNoticeWhenAllItemsHaveArrived() async throws {
        let mac = try FakeMac()
        var loadCount = 0
        mac.cloud.duringLoad = { [cloud = mac.cloud] in
            loadCount += 1
            // Sync is on by then, and nothing has been fetched yet.
            if loadCount == 2 { cloud.isNetworkDown = true }
        }
        try await mac.sync.turnOn(limits: month)
        #expect(mac.sync.isMissingItems)
        try await confirmation { hasChanged in
            withObservationTracking {
                _ = mac.sync.isMissingItems
            } onChange: {
                hasChanged()
            }
            try await Task.sleep(for: .milliseconds(50))
            mac.cloud.isNetworkDown = false
            await mac.check()
        }
        #expect(!mac.sync.isMissingItems)
    }

    @Test func historyFromTheFreeVersionIsUploadedOnceSyncIsOn() async throws {
        let mac = try FakeMac()
        try mac.restart(asFreeVersion: true)
        mac.settings.historyLimits = month
        mac.copy("old", at: .now.addingTimeInterval(-10 * 24 * 3600))
        mac.copy("new")
        try mac.restart()
        #expect(mac.sync.isAvailable && !mac.sync.isOn)
        #expect(mac.settings.historyLimits == month)
        #expect(try mac.texts() == ["new", "old"])

        try await mac.sync.turnOn(limits: month)
        let other = try FakeMac(cloud: mac.cloud)
        try await other.sync.turnOn(limits: month)
        #expect(try other.texts() == ["new", "old"])
    }

    @Test func noItemIsLostIfSyncWasOffInTheFreeVersion() async throws {
        let mac = try FakeMac()
        let other = try FakeMac(cloud: mac.cloud)
        try await mac.sync.turnOn(limits: month)
        try await other.sync.turnOn(limits: month)
        mac.copy("old", at: .now.addingTimeInterval(-10 * 24 * 3600))
        mac.copy("keep")
        await other.check()
        mac.sync.turnOff()
        try mac.restart(asFreeVersion: true)
        try await mac.sync.changeLimits(to: week)
        mac.store.enforceLimits()
        mac.copy("from the free version")
        other.copy("from the other Mac")
        #expect(!mac.settings.isFullFetchPending)
        try mac.restart()
        try await mac.sync.turnOn(limits: month)
        await mac.check()
        await other.check()
        #expect(Set(try mac.texts()) == ["from the other Mac", "from the free version", "keep", "old"])
        #expect(try mac.texts() == other.texts())
    }

    @Test func dataDeletedInSystemSettingsIsDeletedAfterTheFreeVersionRemovedItems() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: week)
        mac.copy("old", at: .now.addingTimeInterval(-5 * 24 * 3600))
        mac.copy("new")
        await mac.check()
        try mac.restart(asFreeVersion: true)
        mac.store.enforceLimits(now: .now.addingTimeInterval(3 * 24 * 3600))
        #expect(try mac.texts() == ["new"])

        mac.cloud.state = nil
        mac.cloud.zones = [:]
        mac.cloud.deletionReason = .byUser
        try mac.restart()
        await mac.check()
        #expect(!mac.sync.isOn)
        #expect(try mac.texts().isEmpty)
    }

    @Test func syncWithoutProgressInHistoryIsTurnedOff() throws {
        let mac = try FakeMac(cloud: FakeCloud(state: CloudState(historyID: UUID(), limits: month)))
        mac.copy("text")
        mac.settings.isSyncOn = true
        mac.settings.syncedHistoryID = mac.cloud.state?.historyID
        try mac.restart()
        #expect(!mac.sync.isOn)
        #expect(try mac.texts() == ["text"])
    }

    @Test func checksMoreOftenWhileHistoryIsOpen() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        let start = ContinuousClock.now
        await mac.sync.checkIfDue(now: start + .seconds(301))
        var count = mac.cloud.fetchCount
        await mac.sync.checkIfDue(now: start + .seconds(400))
        #expect(mac.cloud.fetchCount == count)
        mac.sync.isHistoryOpen = { true }
        await mac.sync.checkIfDue(now: start + .seconds(401))
        #expect(mac.cloud.fetchCount > count)
        count = mac.cloud.fetchCount
        await mac.sync.checkIfDue(now: start + .seconds(410))
        #expect(mac.cloud.fetchCount == count)
        await mac.sync.checkIfDue(now: start + .seconds(416))
        #expect(mac.cloud.fetchCount > count)
    }

    @Test func aChangeMadeOfflineIsSentSoonAfterwards() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        let start = ContinuousClock.now
        await mac.sync.checkIfDue(now: start + .seconds(301))
        mac.cloud.isNetworkDown = true
        mac.copy("text")
        mac.cloud.isNetworkDown = false
        await mac.sync.checkIfDue(now: start + .seconds(316))
        #expect(mac.cloud.records.count == 1)
    }

    @Test func explainsNetworkProblemsAndTriesAgainSoon() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        let start = ContinuousClock.now + .seconds(301)
        mac.cloud.isNetworkDown = true
        await mac.sync.checkIfDue(now: start)
        #expect(mac.sync.message?.text == "Can't reach iCloud. PasteTron will try again automatically.")

        mac.cloud.isNetworkDown = false
        await mac.sync.checkIfDue(now: start + .seconds(15))
        #expect(mac.sync.message == nil)
    }

    @Test func anUploadProblemIsShownUntilAnUploadSucceeds() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: month)
        mac.cloud.uploadError = CKError(.quotaExceeded)
        mac.copy("text")
        #expect(mac.sync.message != nil)
        // iCloud can still be reached, which must not hide the problem.
        #expect(await mac.sync.refresh())
        #expect(mac.sync.message != nil)

        mac.cloud.uploadError = nil
        await mac.check()
        #expect(mac.sync.message == nil)
        #expect(mac.cloud.records.count == 1)
    }

    @Test func onlyNetworkProblemsAreReworded() {
        #expect(CloudError.readable(CKError(.networkUnavailable)) is CloudError)
        #expect(CloudError.readable(CKError(.quotaExceeded)) is CKError)
        #expect(CloudError.noConnection.localizedDescription.contains("internet connection"))
    }

    @Test func oldItemsAreDeletedOnlyWithConfirmedLimits() async throws {
        let mac = try FakeMac()
        try await mac.sync.turnOn(limits: week)
        // Another Mac raised the limit, which this one does not know yet.
        mac.cloud.state?.limits = month
        mac.copy("10 days", at: .now.addingTimeInterval(-10 * 24 * 3600))
        mac.copy("40 days", at: .now.addingTimeInterval(-40 * 24 * 3600))
        for _ in 0..<200 where try mac.texts().count > 1 {
            mac.store.enforceLimits()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try mac.texts() == ["10 days"])

        mac.cloud.isOffline = true
        mac.copy("41 days", at: .now.addingTimeInterval(-41 * 24 * 3600))
        try await Task.sleep(for: .milliseconds(100))
        #expect(try mac.texts() == ["10 days", "41 days"])
    }

    @Test func isUnavailableWithoutICloudAccess() async throws {
        let mac = try FakeMac()
        mac.settings.isSyncOn = true
        let sync = SyncController(settings: mac.settings, store: mac.store, cloud: nil)
        #expect(!sync.isAvailable)
        #expect(!sync.isOn)
        #expect(await !sync.refresh())
        await #expect(throws: CloudError.self) { try await sync.cloudLimits() }
    }
}

@MainActor
struct SyncOfferTests {
    private let small = HistoryLimits(days: 1, size: 250_000_000)
    private let mixed = HistoryLimits(days: 30, size: 250_000_000)

    @Test func preselectsTheLargerLimits() {
        let offer = SyncOffer(
            local: HistoryLimits(days: 90, size: 250_000_000), cloud: HistoryLimits(days: 30, size: 1_000_000_000))
        #expect(offer.chosen == HistoryLimits(days: 90, size: 1_000_000_000))
        #expect(offer.raisesCloudLimits)
        #expect(!offer.lowersCloudLimits)
    }

    @Test func noticesWhenOtherDevicesWillDeleteItems() {
        var offer = SyncOffer(local: small, cloud: mixed)
        #expect(!offer.lowersCloudLimits)
        #expect(!offer.raisesCloudLimits)
        offer.chosen = small
        #expect(offer.lowersCloudLimits)
    }

    @Test func theFirstMacKeepsItsLimits() {
        let offer = SyncOffer(local: small, cloud: nil)
        #expect(offer.chosen == small)
        #expect(!offer.lowersCloudLimits)
        #expect(!offer.raisesCloudLimits)
    }
}
