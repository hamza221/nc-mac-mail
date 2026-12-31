// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The organisation chart over `X-MANAGERSNAME`: levels, missing managers, cycles.
@Suite("Organisation chart")
struct OrgChartTests {
    private static func person(
        _ id: Int64, _ name: String, uid: String? = nil, manager: String? = nil, managerName: String? = nil,
        book: Int64 = 1
    ) -> OrgPerson {
        OrgPerson(
            id: id, bookId: book, uid: uid ?? name.lowercased(), name: name, managerUid: manager,
            managerName: managerName)
    }

    /// Every chart, one after the other.
    private static func rows(_ chart: OrgChart) -> [OrgChart.Row] { chart.roots.flatMap(chart.rows(containing:)) }

    private func layout(_ chart: OrgChart) -> [String] {
        Self.rows(chart).map { String(repeating: "  ", count: $0.depth) + $0.person.name }
    }

    @Test func levelsIndentUnderTheirManagerInNameOrder() {
        let chart = OrgChart([
            Self.person(1, "Ceo"),
            Self.person(2, "Zed", manager: "ceo"),
            Self.person(3, "Amy", manager: "ceo"),
            Self.person(4, "Bob", manager: "amy"),
            Self.person(5, "Loner"),
        ])
        #expect(layout(chart) == ["Ceo", "  Amy", "    Bob", "  Zed"])
        #expect(chart.chain(of: 4).map(\.name) == ["Amy", "Ceo"])
        #expect(chart.directReports(of: 1).map(\.name) == ["Amy", "Zed"])
        #expect(
            Self.rows(chart).map { $0.spokenPlace(isCurrent: $0.person.id == 4) } == [
                "Level 1", "Level 2, reports to Ceo", "Level 3, reports to Amy, current contact",
                "Level 2, reports to Ceo",
            ])
        // Someone with no manager and no reports is on no chart, as on the web.
        #expect(chart.people[5] != nil && !Self.rows(chart).contains { $0.person.id == 5 })
    }

    @Test func aMissingManagerMakesItsReportATopNotAGap() {
        let chart = OrgChart([
            Self.person(1, "Amy", manager: "gone", managerName: "Gone Person"),
            Self.person(2, "Bob", manager: "amy"),
        ])
        #expect(layout(chart) == ["Amy", "  Bob"])
        #expect(chart.isManagerMissing(1))
        #expect(!chart.isManagerMissing(2))
        #expect(chart.chain(of: 1).isEmpty)
    }

    @Test func aMissingManagerWithNoReportsStillShows() {
        let chart = OrgChart([Self.person(1, "Amy", manager: "gone")])
        #expect(layout(chart) == ["Amy"])
        #expect(chart.isManagerMissing(1))
    }

    @Test func aTwoPersonCycleIsCutAtTheFirstName() {
        let chart = OrgChart([
            Self.person(1, "Bob", manager: "amy"),
            Self.person(2, "Amy", manager: "bob"),
            Self.person(3, "Cat", manager: "bob"),
        ])
        #expect(layout(chart) == ["Amy", "  Bob", "    Cat"])
        #expect(chart.isCycleBroken(2))
        #expect(!chart.isCycleBroken(1))
        #expect(chart.chain(of: 3).map(\.name) == ["Bob", "Amy"])
    }

    @Test func aLongerCycleBelowARootKeepsTheRootAndCutsTheLoop() {
        // Dan → Eve → Fay → Dan, and Gus reports into the loop.
        let chart = OrgChart([
            Self.person(1, "Dan", manager: "fay"),
            Self.person(2, "Eve", manager: "dan"),
            Self.person(3, "Fay", manager: "eve"),
            Self.person(4, "Gus", manager: "eve"),
        ])
        #expect(chart.brokenCycles == [1])
        #expect(layout(chart) == ["Dan", "  Eve", "    Fay", "    Gus"])
        // Every person appears exactly once: the walk cannot loop.
        #expect(Self.rows(chart).count == 4)
    }

    @Test func aSelfManagerIsAMissingManager() {
        let chart = OrgChart([Self.person(1, "Amy", manager: "amy"), Self.person(2, "Bob", manager: "amy")])
        #expect(chart.isManagerMissing(1))
        #expect(layout(chart) == ["Amy", "  Bob"])
    }

    @Test func managersResolveInsideTheCardsOwnBookOnly() {
        let chart = OrgChart([
            Self.person(1, "Boss", book: 1),
            Self.person(2, "Amy", manager: "boss", book: 2),
        ])
        #expect(chart.isManagerMissing(2))
        #expect(chart.chain(of: 2).isEmpty)
    }

    @Test func aNameOnlyManagerResolvesWhenTheNameIsUnique() {
        let unique = OrgChart([
            Self.person(1, "Big Boss", uid: "x1"),
            Self.person(2, "Amy", managerName: "big boss"),
        ])
        #expect(unique.chain(of: 2).map(\.name) == ["Big Boss"])

        let ambiguous = OrgChart([
            Self.person(1, "Big Boss", uid: "x1"),
            Self.person(3, "Big Boss", uid: "x2"),
            Self.person(2, "Amy", managerName: "Big Boss"),
        ])
        #expect(ambiguous.isManagerMissing(2))
    }

    @Test func rowsContainingAPersonAreTheirWholeChart() {
        let chart = OrgChart([
            Self.person(1, "Ceo"),
            Self.person(2, "Amy", manager: "ceo"),
            Self.person(3, "Other Top"),
            Self.person(4, "Zoe", manager: "other top"),
        ])
        #expect(chart.rows(containing: 2).map(\.person.name) == ["Ceo", "Amy"])
        #expect(chart.rows(containing: 3).map(\.person.name) == ["Other Top", "Zoe"])
    }

    @Test func aManagerSaysHowManyReportAndHowManyAreBelow() {
        let chart = OrgChart([
            Self.person(1, "Ceo"),
            Self.person(2, "Amy", manager: "ceo"),
            Self.person(3, "Bob", manager: "amy"),
            Self.person(4, "Cat", manager: "bob"),
            Self.person(5, "Dan", manager: "ceo"),
        ])
        #expect(OrgChartRows.counts(1, in: chart) == "Manages 2 · Oversees 4")
        #expect(OrgChartRows.counts(2, in: chart) == "Manages 1 · Oversees 2")
        #expect(OrgChartRows.counts(4, in: chart) == nil)
    }

    @Test func thePickerNamesEveryChartByItsTop() {
        let chart = OrgChart([
            OrgPerson(id: 1, bookId: 1, uid: "l", name: "Lorelai", organization: "Dragonfly Inn"),
            Self.person(2, "Michel", manager: "l"),
            Self.person(3, "Al", uid: "al"),
            Self.person(4, "Kirk", manager: "al"),
            Self.person(5, "Loner"),
        ])
        #expect(chart.charts.map(\.title) == ["Al", "Dragonfly Inn (Lorelai)"])
        #expect(chart.charts.map(\.id) == [3, 1])
        #expect(!chart.contains(5) && chart.contains(4))
    }

    /// The sidebar row, the chart and the card ask the same model, which follows the cards.
    @MainActor
    @Test func theSharedChartFollowsTheCards() async throws {
        let store = try MailStore.inMemory()
        let identity = ServerIdentity(serverURL: "https://cloud.example.com", loginName: "chart")
        let login = try #require(try await store.ensureLogin(identity).id)
        let book = try #require(
            try await store.syncAddressBooks([AddressBookRecord(loginId: login, url: "/books/chart/")], loginId: login)
                .first?.id)
        func add(_ uid: String, manager: String? = nil) async throws {
            let line = manager.map { "X-MANAGERSNAME;UID=\($0):\($0)\r\n" } ?? ""
            try await store.upsert(
                contact: ContactRecord(
                    addressBookId: book, href: "/\(uid).vcf", uid: uid,
                    vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:\(uid)\r\nFN:\(uid)\r\n\(line)END:VCARD\r\n", syncedAt: 1),
                emails: [])
        }
        try await add("boss")
        let contacts = ContactsLoginModel(
            sessionId: AccountSession.identifier(server: identity.serverURL, loginName: "chart"), store: store)
        contacts.start()
        #expect(await waitUntil { contacts.entries.count == 1 })
        let model = OrgChartModel.model(contacts)
        #expect(OrgChartModel.model(contacts) === model)
        #expect(model.chart.isEmpty)

        try await add("amy", manager: "boss")
        #expect(await waitUntil { model.chart.charts.map(\.title) == ["boss"] })
    }

    @Test func theManagerIsReadFromTheCardsXManagersName() throws {
        let vcard =
            [
                "BEGIN:VCARD", "VERSION:3.0", "UID:alice", "FN:Alice", "TITLE:Engineer", "ORG:Nextcloud",
                "X-MANAGERSNAME;UID=admin:Admin Person", "END:VCARD",
            ].joined(separator: "\r\n") + "\r\n"
        let entry = try #require(
            ContactEntry(
                record: ContactRecord(
                    id: 7, addressBookId: 3, href: "/alice.vcf", uid: "alice", vcard: vcard, displayName: "Alice",
                    syncedAt: 0)))
        let person = try #require(OrgPerson(entry: entry))
        #expect(person.managerUid == "admin")
        #expect(person.managerName == "Admin Person")
        #expect(person.subtitle == "Engineer · Nextcloud")
    }

    @Test func twoThousandCardsParseAndBuildQuickly() throws {
        let entries = (1...2000).compactMap { index -> ContactEntry? in
            let manager = index == 1 ? "" : "X-MANAGERSNAME;UID=u\(index / 10):Boss\r\n"
            let vcard = "BEGIN:VCARD\r\nVERSION:3.0\r\nUID:u\(index)\r\nFN:Person \(index)\r\n\(manager)END:VCARD\r\n"
            return ContactEntry(
                record: ContactRecord(
                    id: Int64(index), addressBookId: 1, href: "/\(index).vcf", uid: "u\(index)", vcard: vcard,
                    syncedAt: 0))
        }
        let clock = ContinuousClock()
        let start = clock.now
        let chart = OrgChart(entries.compactMap(OrgPerson.init(entry:)))
        let elapsed = clock.now - start
        FileHandle.standardError.write(Data("org chart: 2000 cards parsed and built in \(elapsed)\n".utf8))
        #expect(Self.rows(chart).count == 2000)
        #expect(elapsed < .seconds(2))
    }
}
