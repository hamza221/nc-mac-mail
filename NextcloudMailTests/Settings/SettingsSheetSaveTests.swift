// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@MainActor
@Suite("Saving from a settings sheet")
struct SettingsSheetSaveTests {
    private final class Spoken {
        var statuses: [SettingsStatus] = []
    }

    /// Whether the login's engine is there to queue on.
    private final class Engine {
        var isRunning = false
    }

    @Test func aFailureStaysInTheSheetIsAnnouncedAndClearsOnTheRetry() async {
        let spoken = Spoken()
        let saving = SettingsSheetSave(announce: { spoken.statuses.append($0) })

        let first = await saving.run { "Could not save filter" }
        #expect(!first)
        #expect(saving.status == .failure("Could not save filter"))
        #expect(!saving.isRunning)

        let second = await saving.run { nil }
        #expect(second)
        #expect(saving.status == nil)
        #expect(spoken.statuses == [.failure("Could not save filter")])
    }

    @Test func aSecondSubmitWhileOneRunsWritesNothing() async {
        let saving = SettingsSheetSave(announce: { _ in })
        var nested: Bool?
        let outer = await saving.run {
            nested = await saving.run { "never" }
            return nil
        }
        #expect(outer)
        #expect(nested == false)
        #expect(saving.status == nil)
    }

    @Test func anAddressAndATextBlockThatCannotBeQueuedReportToTheSheetAndCanBeRetried() async throws {
        let store = try MailStore.inMemory()
        let identity = ServerIdentity(serverURL: "https://one.example.com", loginName: "lorelai")
        let login = try await store.ensureLogin(identity)
        let loginId = try #require(login.id)
        try await store.upsert(accounts: [
            AccountWrite(identity: identity, remoteId: 1, name: "Work", emailAddress: "l@example.com")
        ])
        let engine = Engine()
        let list = MessageListPreferenceStore(store: store) { _ in MutationQueue(store: store) }
        let model = AppSettingsModel(
            store: store, listPreferences: list,
            services: AppSettingsServices(
                queue: { _ in engine.isRunning ? MutationQueue(store: store) : nil },
                run: { _, _ in .success },
                searchSharees: { _, _ in }))
        model.start()
        defer { model.stop() }
        for _ in 0..<500 where model.logins.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.logins.isEmpty)

        #expect(
            await model.addInternalAddress("@corp.example") == "Could not add internal address corp.example")
        #expect(await model.createTextBlock(title: "Hi", content: "<p>Hi</p>") == "Could not save text block")
        // Nothing on the tab behind the sheet as well.
        #expect(model.errorMessage == nil)

        engine.isRunning = true
        #expect(await model.addInternalAddress("@corp.example") == nil)
        #expect(await model.createTextBlock(title: "Hi", content: "<p>Hi</p>") == nil)
        #expect(try await store.internalAddresses(loginId: loginId).map(\.address) == ["corp.example"])
    }
}
