// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Contact groups: offline")
@MainActor
struct ContactGroupsTests {
    private func fixture() async throws -> ContactGroupsFixture {
        let fixture = try await ContactGroupsFixture()
        try await fixture.loaded()
        return fixture
    }

    private func settled(_ fixture: ContactGroupsFixture, _ group: String, _ count: Int) async -> Bool {
        await waitUntil { fixture.model.members(of: group).count == count }
    }

    private func navigation(_ fixture: ContactGroupsFixture, _ scope: ContactsScope) -> NavigationState {
        let navigation = NavigationState(store: fixture.store)
        navigation.select(.contacts(sessionId: fixture.sessionId, scope: scope))
        return navigation
    }

    @Test func aGroupIsMadeRenamedFilledAndRemovedWithoutANetwork() async throws {
        let f = try await fixture()
        let before = try await f.groups()
        let navigation = navigation(f, .group("Town"))
        await f.browser.addToGroups(
            ["Town"], contactIds: f.ids("Luke Danes", "Kirk Gleason", "Paris Geller"), sessionId: f.sessionId)
        #expect(await settled(f, "Town", 3))
        await f.browser.renameGroup("Town", to: "Stars Hollow", sessionId: f.sessionId, navigation: navigation)
        #expect(await settled(f, "Stars Hollow", 3))
        #expect(navigation.selection == .contacts(sessionId: f.sessionId, scope: .group("Stars Hollow")))
        await f.browser.drop(
            [f.browser.dragPayload(for: try #require(f.ids("Miss Patty").first), sessionId: f.sessionId)],
            on: "Stars Hollow", sessionId: f.sessionId)
        #expect(await settled(f, "Stars Hollow", 4))
        #expect(try await f.groups()["Paris Geller"] == ["Friends", "Stars Hollow"])
        await f.browser.removeGroup("Stars Hollow", sessionId: f.sessionId, navigation: navigation)
        #expect(try await f.groups() == before)
        #expect(navigation.selection == .contacts(sessionId: f.sessionId, scope: .all))
        #expect(f.browser.groupWork.notice == nil)
        // One request for each of the four, however much was done to them.
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).count == 4)
    }

    @Test func readOnlyMembersAreCountedAndKeepTheGroup() async throws {
        let f = try await fixture()
        let split = ContactsByRight(f.model.members(of: "Hep Alien"), books: f.model.books)
        #expect(split.writable.count == 3)
        #expect(split.readOnly.map(\.formattedName) == ["Gil"])
        #expect(ContactGroupWording.deleting(split).contains("1 member is read-only and keeps the group"))
        let navigation = navigation(f, .group("Hep Alien"))
        await f.browser.removeGroup("Hep Alien", sessionId: f.sessionId, navigation: navigation)
        #expect(try await f.groups()["Gil"] == ["Hep Alien"])
        #expect(try await f.groups()["Lane Kim"] == ["Friends"])
        // Gil still carries it, so there is still something to look at.
        #expect(navigation.selection == .contacts(sessionId: f.sessionId, scope: .group("Hep Alien")))
    }

    @Test func aDropSaysWhomItLeftOut() async throws {
        let f = try await fixture()
        f.browser.selection = Set(f.ids("Luke Danes", "Gil", "Taylor Doose"))
        let payload = f.browser.dragPayload(for: try #require(f.ids("Gil").first), sessionId: f.sessionId)
        #expect(payload.contactIds.count == 3)
        await f.browser.drop([payload], on: "Friends", sessionId: f.sessionId)
        #expect(f.browser.groupWork.notice?.text == "2 read-only contacts were left out.")
        #expect(try await f.groups()["Luke Danes"] == ["Friends"])
        #expect(try await f.groups()["Gil"] == ["Hep Alien"])
        // A row outside the selection goes alone.
        let lane = try #require(f.ids("Lane Kim").first)
        #expect(f.browser.dragPayload(for: lane, sessionId: f.sessionId).contactIds == [lane])
        #expect(!f.browser.canDrop(.init(contactIds: [lane], sessionId: "another login"), sessionId: f.sessionId))
    }

    @Test func renamingToANameThatExistsJoinsTheGroups() async throws {
        let f = try await fixture()
        await f.browser.renameGroup(
            "Friends", to: "Hep Alien", sessionId: f.sessionId, navigation: navigation(f, .all))
        let groups = try await f.groups()
        #expect(groups["Lane Kim"] == ["Hep Alien"])
        #expect(groups["Paris Geller"] == ["Hep Alien"])
        #expect(groups.values.allSatisfy { !$0.contains("Friends") })
    }

    @Test(arguments: ["Rock, Paper", "Hay; bales", "🌟 Stars 👩‍👩‍👧", #"back\slash"#, "Größe"])
    func namesThatNeedCareSurviveMakingAndRenaming(name: String) async throws {
        let f = try await fixture()
        await f.browser.addToGroups([name], contactIds: f.ids("Luke Danes", "Paris Geller"), sessionId: f.sessionId)
        #expect(try await f.groups()["Luke Danes"] == [name])
        #expect(try await f.groups()["Paris Geller"] == ["Friends", name])
        #expect(await settled(f, name, 2))
        await f.browser.renameGroup(
            name, to: name + ", too", sessionId: f.sessionId, navigation: navigation(f, .all))
        #expect(try await f.groups()["Paris Geller"] == ["Friends", name + ", too"])
    }

    @Test func aTypedNameIsOneLine() {
        #expect(ContactGroupChange.cleaned(" Stars\r\nHollow\t ") == "Stars Hollow")
        #expect(ContactGroupChange.cleaned("👩‍👩‍👧") == "👩‍👩‍👧")
        #expect(ContactGroupChange.cleaned("\n ").isEmpty)
    }

    /// The list may be older than the mirror: a sync replaced the card after it was drawn.
    @Test func theCardIsReadAgainBeforeItIsChanged() async throws {
        let f = try await fixture()
        let actions = try #require(f.browser.actions(sessionId: f.sessionId))
        let lane = f.ids("Lane Kim")
        try await f.add(
            .init(name: "Lane Kim", lines: ["NOTE:from another device"], groups: "Hep Alien,Friends,Yale"), id: 0)
        let result = try await actions.changeGroups(
            .rename("Hep Alien", to: "Band"), of: lane, in: ContactsByRight.writableBooks(f.model.books))
        #expect(result == .init(changed: 1, failed: 0))
        let card = try #require(try await f.store.contact(id: lane[0])?.vcard)
        #expect(card.contains("NOTE:from another device"))
        #expect(card.contains("CATEGORIES:Band,Friends,Yale"))
    }

    @Test func oneThatCannotBeWrittenDoesNotStopTheOthers() async throws {
        let f = try await fixture()
        let broken = try await f.store.upsert(
            contact: ContactRecord(
                addressBookId: try #require(f.own.id), href: "/broken.vcf", vcard: "BEGIN:VCARD\r\nnonsense",
                syncedAt: 0), emails: [], phones: [])
        let actions = try #require(f.browser.actions(sessionId: f.sessionId))
        let ids = f.ids("Luke Danes") + [try #require(broken.id), 9_999] + f.ids("Miss Patty", "Gil")
        var steps: [Int] = []
        let result = try await actions.changeGroups(
            .add(["Town"]), of: ids, in: ContactsByRight.writableBooks(f.model.books)
        ) { steps.append($0) }
        // Gil is read-only and the broken card unreadable; the one that is gone is nobody's failure.
        #expect(result == .init(changed: 2, failed: 2))
        #expect(steps == [1, 2, 3, 4, 5])
        #expect(try await f.groups()["Miss Patty"] == ["Town"])
    }

    @Test func discardingOneRenameLeavesTheOthers() async throws {
        let f = try await fixture()
        await f.browser.renameGroup(
            "Hep Alien", to: "Band", sessionId: f.sessionId, navigation: navigation(f, .all))
        let zack = try #require(f.ids("Zack Van Gerbig").first)
        let write = try #require(
            try await f.queue.pendingDAVWrites(loginId: f.loginId).first { $0.payload.contactId == zack })
        await OperationDrainer(store: f.store, loginId: f.loginId, configuration: f.configuration)
            .discard(operationId: write.operationId)
        let groups = try await f.groups()
        #expect(groups["Zack Van Gerbig"] == ["Hep Alien"])
        #expect(groups["Lane Kim"] == ["Band", "Friends"])
        #expect(groups["Brian Fuller"] == ["Band"])
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).count == 2)
    }

    @Test func signedOutSaysSo() async throws {
        let f = try await fixture()
        let browser = ContactsBrowser(store: f.store, queue: { _ in nil })
        #expect(await waitUntil { browser.login(f.sessionId).hasLoaded })
        await browser.addToGroups(["Town"], contactIds: f.ids("Luke Danes"), sessionId: f.sessionId)
        #expect(browser.groupWork.notice?.text == "Sign in to this account to edit contacts.")
        #expect(!browser.groupWork.isBusy)
    }

    // MARK: - Email

    @Test func aGroupIsWrittenToAtOneAddressEach() async throws {
        let f = try await fixture()
        try await f.add(
            .init(name: "\"Kid\", Joe & Co", lines: ["EMAIL:Joe <joe+a@example.invalid>"], groups: "Hep Alien"), id: 50)
        #expect(await settled(f, "Hep Alien", 5))
        for field in [ContactGroupMail.Field.to, .bcc] {
            let mail = ContactGroupMail(f.model.members(of: "Hep Alien"), field: field, order: .displayName)
            #expect(mail.withoutAddress == ["Zack Van Gerbig"])
            let url = try #require(mail.mailto)
            let fields = try #require(MailtoFields(url: url))
            let (used, unused) = field == .to ? (fields.to, fields.bcc) : (fields.bcc, fields.to)
            #expect(unused.isEmpty)
            #expect(
                Set(used.map(\.email)) == [
                    "brian@example.invalid", "gil@example.invalid", "lane.kim@example.invalid", "joe+a@example.invalid",
                ])
            #expect(used.first { $0.email.hasPrefix("joe") }?.label == "Kid, Joe & Co")
        }
    }

    @Test func aLongListOfNamesIsCut() {
        let people = (0..<20).compactMap { index in
            ContactEntry(
                record: ContactRecord(
                    id: Int64(index + 1), addressBookId: 1, href: "/\(index)",
                    vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Person \(index)\r\nEND:VCARD\r\n", syncedAt: 0))
        }
        let mail = ContactGroupMail(people, field: .to, order: .displayName)
        #expect(mail.mailto == nil)
        #expect(mail.namesWithoutAddress.hasSuffix("12 more"))
    }

    // MARK: - The list

    @Test func notGroupedAndTheCounts() async throws {
        let f = try await fixture()
        let rows = ContactsListing.rows(
            f.model.entries, scope: .notGrouped, recentBookIds: [], matching: nil, order: .displayName)
        #expect(rows.map(\.formattedName) == ["Kirk Gleason", "Luke Danes", "Miss Patty", "Taylor Doose"])
        #expect(f.model.counts.ungrouped == 4)
        #expect(f.model.counts.all == 11)
        #expect(f.model.counts.byBook[try #require(f.shared.id)] == 2)
    }

    @Test func theSecondLineIsOrganisationThenAddressThenNumber() async throws {
        let f = try await fixture()
        func line(_ name: String) -> String? {
            f.model.entries.first { $0.formattedName == name }?.secondLine(order: .displayName)
        }
        #expect(line("Sookie St. James") == "Dragonfly Inn")
        #expect(line("Lane Kim") == "lane@example.invalid")
        #expect(line("Kirk Gleason") == "+1 860 555 0177")
        #expect(line("Miss Patty") == nil)
        let company = ContactEntry(
            record: ContactRecord(
                id: 1, addressBookId: 1, href: "/1",
                vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nORG:Doose's\r\nTEL:1\r\nEND:VCARD\r\n", syncedAt: 0))
        #expect(company?.secondLine(order: .displayName) == "1")
    }

    @Test(arguments: [("8605550134", ["Zack Van Gerbig"]), ("dragonf", ["Michel Gerard", "Sookie St. James"])])
    func theListFindsMoreThanNamesAndAddresses(text: String, names: [String]) async throws {
        let f = try await fixture()
        await f.browser.search(text, sessionId: f.sessionId)
        let found = f.model.entries.filter { f.browser.searchMatches?.contains($0.id) == true }
        #expect(found.compactMap(\.formattedName).sorted() == names)
        await f.browser.search("  ", sessionId: f.sessionId)
        #expect(f.browser.searchMatches == nil)
    }

    @Test func deleteTakesOnlyWhatItMay() async throws {
        let f = try await fixture()
        let entries = f.model.entries.filter { ["Luke Danes", "Gil", "Miss Patty"].contains($0.formattedName ?? "") }
        f.browser.selection = Set(entries.map(\.id))
        // Gil slips in, as he would when the share became read-only while the question was open.
        await f.browser.confirmDelete(.init(records: entries.map(\.record), leftOut: 0), sessionId: f.sessionId)
        #expect(f.browser.selection == Set(f.ids("Gil")))
        #expect(f.browser.failure == "1 contact could not be deleted.")
        #expect(try await f.store.contact(id: try #require(f.ids("Gil").first)) != nil)
        #expect(await waitUntil { f.model.counts.all == 9 })
    }
}

/// The saved selection between versions of the app.
@Suite("Contact groups: the saved scope")
@MainActor
struct ContactScopeCompatibilityTests {
    /// `ContactsScope` and `SidebarSelection` as 2.x shipped them, before "Not grouped".
    private enum OldScope: Hashable, Codable {
        case all, favorites, addressBook(Int64), group(String), team(String), recent
    }

    private enum OldSelection: Hashable, Codable {
        case mailbox(Int64), unifiedInbox, priorityInbox, favorites(inboxId: Int64), outbox
        case contacts(sessionId: String, scope: OldScope)
    }

    private static let key = "navigation.selection"

    @Test func anOlderVersionCannotReadItAndDoesNotCrash() throws {
        let saved = try JSONEncoder().encode(SidebarSelection.contacts(sessionId: "s", scope: .notGrouped))
        #expect((try? JSONDecoder().decode(OldSelection.self, from: saved)) == nil)
        // Every other scope still reads the same both ways.
        let group = try JSONEncoder().encode(SidebarSelection.contacts(sessionId: "s", scope: .group("Band")))
        #expect(
            try JSONDecoder().decode(OldSelection.self, from: group) == .contacts(sessionId: "s", scope: .group("Band"))
        )
        let old = try JSONEncoder().encode(OldSelection.contacts(sessionId: "s", scope: .recent))
        #expect(
            try JSONDecoder().decode(SidebarSelection.self, from: old) == .contacts(sessionId: "s", scope: .recent))
    }

    /// The code an older version runs on it: `NavigationState.load`, which has not changed.
    @Test func anUnreadableSelectionOpensOnTheStartMailbox() async throws {
        let store = try MailStore.inMemory()
        try await store.setMetaValue(
            #"{"contacts":{"sessionId":"s","scope":{"somethingNewer":{}}}}"#, forKey: Self.key)
        let navigation = NavigationState(store: store)
        navigation.startMailbox = { .unifiedInbox }
        await navigation.load()
        #expect(navigation.selection == .unifiedInbox)
    }

    @Test func notGroupedIsRestored() async throws {
        let store = try MailStore.inMemory()
        let selection = SidebarSelection.contacts(sessionId: "s", scope: .notGrouped)
        try await store.setMetaValue(
            String(decoding: try JSONEncoder().encode(selection), as: UTF8.self), forKey: Self.key)
        let navigation = NavigationState(store: store)
        await navigation.load()
        #expect(navigation.selection == selection)
    }
}
