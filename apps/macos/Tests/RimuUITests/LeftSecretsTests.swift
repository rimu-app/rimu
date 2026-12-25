import Foundation
import RimuCore
import XCTest

@testable import RimuUI

/// The secrets of a removed account when the Keychain does not delete all of them.
@MainActor
final class LeftSecretsTests: XCTestCase {
    /// A Keychain in memory whose items can refuse to be deleted.
    private final class Items: @unchecked Sendable {
        /// The secrets by "service|account".
        let stored: LockedBox<[String: String]> = LockedBox([:])
        /// The services whose items are not deleted.
        let refused: LockedBox<Set<String>> = LockedBox([])
        /// Every deletion asked for, as "service|account".
        let deletions: LockedBox<[String]> = LockedBox([])
        /// Whether nothing can be stored.
        let refusesWrites: LockedBox<Bool> = LockedBox(false)
        /// Whether nothing can be read.
        let refusesReads: LockedBox<Bool> = LockedBox(false)
        /// Waited for by each deletion while set.
        let gate: LockedBox<DispatchSemaphore?> = LockedBox(nil)

        /// A store over the items.
        var secrets: SecretStore {
            SecretStore(
                dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("rimu-none-\(UUID().uuidString)"),
                writer: { service, account, secret in
                    if self.refusesWrites.value {
                        throw SystemKeychain.WriteError(status: errSecInteractionNotAllowed)
                    }
                    self.stored.update { $0["\(service)|\(account)"] = secret }
                },
                remover: { service, account in
                    self.deletions.update { $0.append("\(service)|\(account)") }
                    self.gate.value?.wait()
                    if self.refused.value.contains(service) {
                        throw SystemKeychain.WriteError(status: errSecInteractionNotAllowed)
                    }
                    self.stored.update { $0["\(service)|\(account)"] = nil }
                },
                keychain: { service, account in
                    if self.refusesReads.value {
                        throw SystemKeychain.ReadError(status: errSecInteractionNotAllowed)
                    }
                    return self.stored.value["\(service)|\(account)"]
                })
        }

        /// Put a secret under every service name.
        ///
        /// - Parameter account: The address.
        func fill(_ account: String) {
            for service in LeftSecretsTests.services {
                stored.update { $0["\(service)|\(account)"] = "s3cret" }
            }
        }
    }

    /// The service names a secret may be under.
    private nonisolated static let services: [String] = [SecretStore.keychainService] + SecretStore.legacyKeychainServices

    /// A model over a fake core with the accounts "one" and "two".
    ///
    /// - Parameters:
    ///   - items: The Keychain.
    ///   - preferences: The preferences, kept between launches.
    /// - Returns: The fake and the model.
    private func launch(_ items: Items, _ preferences: MemoryPreferences) async -> (FakeMailService, AppModel) {
        let service: FakeMailService = FakeMailService()
        service.addAccount(id: 1, email: "one@example.com", displayName: "One")
        service.addMailbox(id: 10, accountID: 1, name: "INBOX", kind: .inbox)
        service.addAccount(id: 2, email: "two@example.com", displayName: "Two")
        service.addMailbox(id: 20, accountID: 2, name: "INBOX", kind: .inbox)
        let model: AppModel = AppModel(
            service: service, secrets: items.secrets, searchDebounce: .zero,
            environment: AppEnvironment(
                preferences: preferences, dock: NoDockBadge(), notifications: NoNotifications(), isAppActive: { false },
                activateApp: {}))
        await model.loadInitialState()
        return (service, model)
    }

    /// Each service name is tried whichever of them fails, and the error names what is left, without the secret.
    func testEveryServiceIsTried() {
        for refused in Self.services {
            let items: Items = Items()
            items.fill("me@example.com")
            items.refused.update { $0 = [refused] }
            XCTAssertThrowsError(try items.secrets.remove(for: "me@example.com")) { error in
                XCTAssertEqual((error as? SecretStore.RemovalError)?.failures.map(\.service), [refused])
                XCTAssertTrue(error.localizedDescription.contains(refused))
                XCTAssertFalse(error.localizedDescription.contains("s3cret"))
                XCTAssertFalse(error.localizedDescription.contains("save"), "it was not saving")
            }
            XCTAssertEqual(items.deletions.value, Self.services.map { "\($0)|me@example.com" })
            XCTAssertEqual(Array(items.stored.value.keys), ["\(refused)|me@example.com"])
        }
    }

    /// The account is removed all the same, the Activity log says what is
    /// left, and the next launch deletes it.
    func testAFailureIsLoggedAndTriedAgain() async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        items.fill("one@example.com")
        items.refused.update { $0 = [SecretStore.keychainService] }
        let (service, model) = await launch(items, preferences)
        try await model.removeAccount(1)
        XCTAssertEqual(service.removedAccounts, [1])
        let entry: ActivityEntry = try XCTUnwrap(model.activity.entries.first { $0.status == .error })
        XCTAssertEqual(entry.accountName, "One")
        XCTAssertTrue(try XCTUnwrap(entry.detail).message.contains(SecretStore.keychainService))
        XCTAssertEqual(model.leftSecrets.addresses, ["one@example.com"])

        let (next, later) = await launch(items, preferences)
        _ = try next.removeAccount(accountId: 1, keptDrafts: [], deletedDrafts: [])
        await later.leftSecrets.retry(service: next)
        XCTAssertEqual(later.leftSecrets.addresses, ["one@example.com"], "still refused")
        items.refused.update { $0 = [] }
        await later.leftSecrets.retry(service: next)
        XCTAssertEqual(items.stored.value, [:])
        XCTAssertNil(preferences.object(forKey: LeftSecrets.addressesKey))
    }

    /// A removal that worked leaves no entry and nothing to try again.
    func testARemovalThatWorks() async throws {
        let items: Items = Items()
        items.fill("one@example.com")
        let (_, model) = await launch(items, MemoryPreferences())
        try await model.removeAccount(1)
        XCTAssertEqual(items.stored.value, [:])
        XCTAssertFalse(model.activity.entries.contains { $0.status == .error })
        XCTAssertEqual(model.leftSecrets.addresses, [])
    }

    /// An address an account uses is never cleaned, nor any when the accounts are not known.
    func testAnAccountKeepsItsSecret() async {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(["one@example.com"], forKey: LeftSecrets.addressesKey)
        items.fill("one@example.com")
        let (service, model) = await launch(items, preferences)
        await model.leftSecrets.retry(service: service)
        XCTAssertEqual(items.deletions.value, [])
        XCTAssertEqual(model.leftSecrets.addresses, [])
    }

    /// What could not be deleted under one spelling stays noted when the
    /// address is connected in another one. The account's own sign-in is
    /// left alone; the old one goes at the next launch, or with the account.
    func testAnotherSpellingIsAnotherItem() async throws {
        let old: String = "\(SecretStore.keychainService)|one@example.com"
        let new: String = "\(SecretStore.keychainService)|One@example.com"
        for relaunches in [true, false] {
            let items: Items = Items()
            let preferences: MemoryPreferences = MemoryPreferences()
            items.stored.update { $0 = [old: "s3cret"] }
            items.refused.update { $0 = [SecretStore.keychainService] }
            let (service, model) = await launch(items, preferences)
            try await model.removeAccount(1)
            items.refused.update { $0 = [] }
            let connected: Int64? = try await connect("One@example.com", in: model)
            let added: Int64 = try XCTUnwrap(connected)
            XCTAssertEqual(items.stored.value, [old: "s3cret", new: "fresh"])
            XCTAssertEqual(model.leftSecrets.addresses, ["one@example.com"])
            if relaunches {
                let later: LeftSecrets = LeftSecrets(preferences: preferences, secrets: items.secrets)
                await later.retry(service: service)
                XCTAssertEqual(items.stored.value, [new: "fresh"], "the account keeps its own")
            }
            try await model.removeAccount(added)
            XCTAssertEqual(items.stored.value, [:], "relaunches: \(relaunches)")
            XCTAssertNil(preferences.object(forKey: LeftSecrets.addressesKey))
        }
    }

    /// The address is noted before the account goes, so an app that ends
    /// between the two still deletes the secret at the next launch; until
    /// the account is gone a retry leaves its secret alone.
    func testAnInterruptedRemoval() async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        items.fill("one@example.com")
        let (service, model) = await launch(items, preferences)
        service.holdRemoval()
        let removal: Task<Void, Error> = Task { try await model.removeAccount(1) }
        try await QuickReplyFixtures.waitUntil { service.isRemoving(1) }
        XCTAssertEqual(preferences.object(forKey: LeftSecrets.addressesKey) as? [String], ["one@example.com"])
        await model.leftSecrets.retry(service: service)
        XCTAssertEqual(items.deletions.value, [], "the account is still there")
        XCTAssertEqual(model.leftSecrets.addresses, ["one@example.com"])

        // The app ended here, once with the account removed and once with it still there.
        for isRemoved in [true, false] {
            let kept: MemoryPreferences = MemoryPreferences()
            kept.set(["one@example.com"], forKey: LeftSecrets.addressesKey)
            let left: Items = Items()
            left.fill("one@example.com")
            let (next, later) = await launch(left, kept)
            if isRemoved {
                _ = try next.removeAccount(accountId: 1, keptDrafts: [], deletedDrafts: [])
            }
            await later.leftSecrets.retry(service: next)
            XCTAssertEqual(left.stored.value.isEmpty, isRemoved)
            XCTAssertEqual(later.leftSecrets.addresses, [])
        }
        service.releaseRemoval()
        try await removal.value
        XCTAssertEqual(items.stored.value, [:])
        XCTAssertEqual(model.leftSecrets.addresses, [])
    }

    /// A removal that fails keeps the account's secret, now and at the next launch.
    func testAFailedRemoval() async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        items.fill("one@example.com")
        let (service, model) = await launch(items, preferences)
        service.failRemove(with: CocoaError(.fileWriteOutOfSpace))
        do {
            try await model.removeAccount(1)
            XCTFail("the removal fails")
        } catch {}
        XCTAssertNil(preferences.object(forKey: LeftSecrets.addressesKey))
        await model.leftSecrets.retry(service: service)
        XCTAssertEqual(items.secrets.secret(for: "one@example.com"), "s3cret")
        XCTAssertEqual(items.deletions.value, [])
    }

    /// Fill in the form for an account and connect.
    ///
    /// - Parameters:
    ///   - address: The address.
    ///   - model: The app.
    /// - Returns: The new account's id.
    private func connect(_ address: String, in model: AppModel) async throws -> Int64? {
        model.onboardingClosed()
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.setEmail(address)
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "fresh"
        return await onboarding.connect()
    }

    /// When the account cannot be added, what the Keychain held before is
    /// there again: another item, only a former name's, or nothing.
    func testAnAccountThatCannotBeAdded() async throws {
        let current: String = "\(SecretStore.keychainService)|new@example.com"
        let former: String = "\(SecretStore.legacyKeychainServices[0])|new@example.com"
        for before in [[:], [current: "older"], [former: "oldest"]] {
            let items: Items = Items()
            items.stored.update { $0 = before }
            let (service, model) = await launch(items, MemoryPreferences())
            service.failAddAccount(with: CocoaError(.fileWriteOutOfSpace))
            let failed: Int64? = try await connect("new@example.com", in: model)
            XCTAssertNil(failed)
            XCTAssertEqual(items.stored.value, before)
            XCTAssertEqual(model.leftSecrets.addresses, [])

            service.failAddAccount(with: nil)
            let added: Int64? = try await connect("new@example.com", in: model)
            XCTAssertNotNil(added)
            await model.leftSecrets.retry(service: service)
            XCTAssertEqual(items.secrets.secret(for: "new@example.com"), "fresh")
        }
    }

    /// The same for an address whose old secret was still to be deleted: old
    /// and new go, and what cannot be deleted then is tried again at the next launch.
    func testAFailedAddingOverALeftSecret() async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(["new@example.com"], forKey: LeftSecrets.addressesKey)
        items.fill("new@example.com")
        items.refused.update { $0 = [SecretStore.keychainService] }
        let (service, model) = await launch(items, preferences)
        service.failAddAccount(with: CocoaError(.fileWriteOutOfSpace))
        let failed: Int64? = try await connect("New@example.com", in: model)
        XCTAssertNil(failed)
        XCTAssertEqual(Set(model.leftSecrets.addresses), ["new@example.com", "New@example.com"], "both are left")

        items.refused.update { $0 = [] }
        let (next, later) = await launch(items, preferences)
        await later.leftSecrets.retry(service: next)
        XCTAssertEqual(items.stored.value, [:])
        XCTAssertNil(preferences.object(forKey: LeftSecrets.addressesKey))
    }

    /// A Keychain that does not take the new secret leaves the old one to be deleted.
    func testASecretThatCannotBeStored() async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(["new@example.com"], forKey: LeftSecrets.addressesKey)
        items.fill("new@example.com")
        items.refused.update { $0 = [SecretStore.keychainService] }
        items.refusesWrites.update { $0 = true }
        let (_, model) = await launch(items, preferences)
        let failed: Int64? = try await connect("new@example.com", in: model)
        XCTAssertNil(failed)
        XCTAssertEqual(model.leftSecrets.addresses, ["new@example.com"])
    }

    /// An account that is there keeps its working secret when connecting it again fails.
    func testAnExistingAccountKeepsItsSecret() async throws {
        let items: Items = Items()
        items.fill("one@example.com")
        let (service, model) = await launch(items, MemoryPreferences())
        service.failAddAccount(with: CocoaError(.fileWriteOutOfSpace))
        let failed: Int64? = try await connect("one@example.com", in: model)
        XCTAssertNil(failed)
        XCTAssertEqual(items.secrets.secret(for: "one@example.com"), "s3cret")
        await model.leftSecrets.retry(service: service)
        XCTAssertEqual(items.secrets.secret(for: "one@example.com"), "s3cret")
    }

    /// Fill in the form for "one", which is being removed or signed in again.
    ///
    /// - Parameters:
    ///   - model: The app.
    ///   - address: The account's address, in any spelling.
    /// - Returns: The form.
    private func formForOne(in model: AppModel, address: String = "one@example.com") async throws -> OnboardingModel {
        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.setEmail(address)
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "fresh"
        return onboarding
    }

    /// The address is connected again when the core has removed the account
    /// and its open draft is still being saved in the other one: the new
    /// account keeps its sign-in, now and after a relaunch.
    func testAddingTheAddressDuringItsRemoval() async throws {
        for address in ["one@example.com", "One@example.com"] {
            try await addDuringRemoval(address)
        }
    }

    /// Remove "one" and connect it again before its drafts are settled.
    ///
    /// - Parameter address: The address as it is typed then.
    private func addDuringRemoval(_ address: String) async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        items.fill("one@example.com")
        let (service, model) = await launch(items, preferences)
        model.openCompose(ComposeDraft.new(from: try XCTUnwrap(model.sidebar.accounts.first)), focus: .to)
        try XCTUnwrap(model.compose.models.values.first).setSubject("Kept")
        let onboarding: OnboardingModel = try await formForOne(in: model, address: address)
        service.saveDelay = 0.3
        model.askToRemove(1)
        let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
        try await QuickReplyFixtures.waitUntil { service.removedAccounts == [1] }
        let connected: Int64? = await onboarding.connect()
        let added: Int64 = try XCTUnwrap(connected)
        let outcome: RemovalOutcome = await removal.value
        XCTAssertEqual(outcome, .removed)
        XCTAssertTrue(try service.accounts().contains { $0.id == added })
        XCTAssertEqual(items.stored.value, ["\(SecretStore.keychainService)|\(address)": "fresh"], "only the old one went")
        XCTAssertEqual(model.leftSecrets.addresses, [])

        let (next, later) = await launch(items, preferences)
        await later.leftSecrets.retry(service: next)
        XCTAssertEqual(items.secrets.secret(for: address), "fresh")
    }

    /// The account is removed while a new sign-in for it is being stored:
    /// the removal comes after that, and nothing of either is left.
    func testRemovingAnAccountThatSignsInAgain() async throws {
        let items: Items = Items()
        items.fill("one@example.com")
        let (service, model) = await launch(items, MemoryPreferences())
        let left: [String] = await model.leftSecrets.keep("one@example.com")
        XCTAssertEqual(left, [])
        let removal: Task<Void, Error> = Task { try await model.removeAccount(1) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(service.removedAccounts, [], "it waits")
        try items.secrets.store("fresh", for: "one@example.com")
        model.leftSecrets.settled("one@example.com")
        try await removal.value
        XCTAssertEqual(service.removedAccounts, [1])
        XCTAssertEqual(items.stored.value, [:])
    }

    /// Cancel counts while the removal still waits for a sign-in with the
    /// address: the account, its draft and its sign-in are as they were. The
    /// dialog opened again is another question, whose answer counts.
    func testCancelWhileTheRemovalWaits() async throws {
        for asksAgain in [false, true] {
            let items: Items = Items()
            items.fill("one@example.com")
            let (service, model) = await launch(items, MemoryPreferences())
            let draft: Int64 = try service.saveDraft(
                draftId: nil, draft: ComposeDraft(accountID: 1, to: "", subject: "Kept", markdown: "Words").info())
            await model.openSavedDraft(draft)
            _ = await model.leftSecrets.keep("one@example.com")
            model.askToRemove(1)
            await model.compose.closeWindow(try XCTUnwrap(model.compose.models.values.first))
            let removal: Task<RemovalOutcome, Never> = Task { await model.confirmRemoval(keepsDrafts: true) }
            try await QuickReplyFixtures.waitUntil { model.accountRemovals[1] != nil }
            model.settings.cancelRemoval()
            var second: Task<RemovalOutcome, Never>?
            if asksAgain {
                model.askToRemove(1)
                second = Task { await model.confirmRemoval() }
                try await Task.sleep(for: .milliseconds(50))
            }
            model.leftSecrets.settled("one@example.com")
            let outcome: RemovalOutcome = await removal.value
            XCTAssertEqual(outcome, .notRemoved)
            if let second {
                let answered: RemovalOutcome = await second.value
                XCTAssertEqual(answered, .removed)
                XCTAssertEqual(items.stored.value, [:])
                continue
            }
            XCTAssertNil(model.settings.removalRequest)
            XCTAssertEqual(service.removedAccounts, [])
            XCTAssertEqual(try service.drafts().map(\.accountId), [1])
            XCTAssertEqual(items.secrets.secret(for: "one@example.com"), "s3cret")
            XCTAssertEqual(model.leftSecrets.addresses, [])
            XCTAssertNil(model.accountRemovals[1])
        }
    }

    /// A sign-in that failed, in each way, leaves the address free.
    func testAFailedSignInFreesTheAddress() async throws {
        for storing in [true, false] {
            let items: Items = Items()
            items.fill("one@example.com")
            let (service, model) = await launch(items, MemoryPreferences())
            items.refusesWrites.update { $0 = !storing }
            service.failAddAccount(with: CocoaError(.fileWriteOutOfSpace))
            let failed: Int64? = await (try await formForOne(in: model)).connect()
            XCTAssertNil(failed)
            try await model.removeAccount(1)
            XCTAssertEqual(service.removedAccounts, [1])
        }
    }

    /// A secret that is there but cannot be read is neither replaced nor
    /// deleted, whether the account could be updated or not, and the form
    /// says what the Keychain said; a missing one is no error.
    func testASecretThatCannotBeRead() async throws {
        for updating in [false, true] {
            let items: Items = Items()
            items.fill("one@example.com")
            let before: [String: String] = items.stored.value
            let (service, model) = await launch(items, MemoryPreferences())
            service.failAddAccount(with: updating ? nil : CocoaError(.fileWriteOutOfSpace))
            items.refusesReads.update { $0 = true }
            let failed: Int64? = try await connect("one@example.com", in: model)
            XCTAssertNil(failed)
            let reason: String = SystemKeychain.WriteError(status: errSecInteractionNotAllowed).localizedDescription
            XCTAssertEqual(model.onboarding?.phase, .failed(.keychain(reason)))
            XCTAssertEqual(items.stored.value, before)
            XCTAssertEqual(items.deletions.value, [])

            items.refusesReads.update { $0 = false }
            await model.leftSecrets.retry(service: service)
            XCTAssertEqual(items.secrets.secret(for: "one@example.com"), "s3cret")
            service.failAddAccount(with: nil)
            let added: Int64? = try await connect("new@example.com", in: model)
            XCTAssertNotNil(added)
        }
    }

    /// Adding the address again while the retry deletes: the new secret is
    /// stored after that, and no later retry takes it.
    func testAddingTheAddressAgain() async throws {
        let items: Items = Items()
        let preferences: MemoryPreferences = MemoryPreferences()
        preferences.set(["new@example.com"], forKey: LeftSecrets.addressesKey)
        items.fill("new@example.com")
        let gate: DispatchSemaphore = DispatchSemaphore(value: 0)
        items.gate.update { $0 = gate }
        let (service, model) = await launch(items, preferences)
        let retry: Task<Void, Never> = Task { await model.leftSecrets.retry(service: service) }
        try await QuickReplyFixtures.waitUntil { !items.deletions.value.isEmpty }

        model.beginOnboarding()
        let onboarding: OnboardingModel = try XCTUnwrap(model.onboarding)
        onboarding.choose(.other)
        onboarding.setEmail("new@example.com")
        await onboarding.guessTask?.value
        await onboarding.hostingTask?.value
        onboarding.password = "fresh"
        let adding: Task<Int64?, Never> = Task { await onboarding.connect() }
        try await QuickReplyFixtures.waitUntil { onboarding.phase == .adding }
        XCTAssertEqual(items.stored.value.values.filter { $0 == "fresh" }.count, 0, "it waits for the deletion")
        items.gate.update { $0 = nil }
        gate.signal()
        await retry.value
        _ = await adding.value
        XCTAssertEqual(items.secrets.secret(for: "new@example.com"), "fresh")
        await model.leftSecrets.retry(service: service)
        XCTAssertEqual(items.secrets.secret(for: "new@example.com"), "fresh")
    }
}
