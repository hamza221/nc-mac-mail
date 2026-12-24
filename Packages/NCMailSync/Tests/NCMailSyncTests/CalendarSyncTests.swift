// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

@Suite("CalendarSync against recorded CalDAV answers")
struct CalendarSyncTests {
    private typealias H = CalendarHarness

    // MARK: - The list

    @Test func everyListedPropertyReachesItsColumn() async throws {
        let harness = try await H()
        await harness.stub(H.home, "dav-calendar-home-ws46.xml")
        await harness.stub(.propfind && .pathSuffix("/calendars/user"), "dav-calendar-home-subscriptions-ws46.xml")
        await harness.stub(.propfind && .pathContains("/ncmail-ws46-sub-"), "dav-sync-empty.xml")
        try await harness.stubDefaults()

        let report = try #require(await harness.calendarSync().syncNow())

        let rows = try await harness.store.calendars(loginId: harness.loginId)
        #expect(rows.count == report.calendarsListed && report.homesListed == 1)
        // Every one was mirrored, the hidden one too.
        #expect(rows.allSatisfy { $0.lastSyncAt != nil })
        #expect(!rows.contains { $0.url.hasSuffix("/inbox/") || $0.url.hasSuffix("/trashbin/") })

        let full = try #require(rows.first { $0.url.contains("/ncmail-ws46-a-") })
        #expect(!full.isEnabled && full.position == 7 && full.color == "#0082c9")
        #expect(full.isWritable && full.isTransparent && full.isMuted)
        #expect(full.defaultAlarmPartDay == -900 && full.defaultAlarmFullDay == 32_400)
        #expect(full.canShare && full.canPublish)
        #expect(full.publishURL?.contains("/public-calendars/") == true)
        let shares = try JSONDecoder().decode([CalendarShare].self, from: Data(full.sharesJSON.utf8))
        #expect(shares.map(\.principal).contains("principal:principals/users/alice"))
        #expect(full.sharedBy == nil && full.delegatorURL == nil && full.ownerName == "admin")

        let personal = try #require(rows.first { $0.url.hasSuffix("/personal/") })
        #expect(personal.isDefaultSchedule && personal.isEnabled)
        // Not answered, so not known: no reminder, no mute.
        #expect(personal.defaultAlarmPartDay == nil && !personal.isMuted && personal.sourceURL == nil)
        let birthdays = try #require(rows.first { $0.url.hasSuffix("/contact_birthdays/") })
        #expect(!birthdays.isWritable && !birthdays.isDefaultSchedule)
        let subscribed = try #require(rows.first { $0.url.contains("/ncmail-ws46-sub-") })
        #expect(subscribed.sourceURL == "https://holidays.example.org/ws46.ics" && !subscribed.isWritable)
    }

    @Test func aCalendarWithAWaitingWriteKeepsItsRow() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let pending = PendingWrites()
        let sync = harness.calendarSync(pending: { await pending.writes })
        _ = await sync.syncNow()
        var renamed = try await harness.calendar()
        renamed.displayName = "Renamed offline"
        try await harness.store.upsert(calendar: renamed)
        let new = "https://cloud.example.com/remote.php/dav/calendars/user/made-offline/"
        try await harness.store.upsert(calendar: CalendarRecord(loginId: harness.loginId, url: new, fetchedAt: 1))
        await pending.set([
            DAVWrite(
                operationId: 1, kind: .calendarCollectionUpdate,
                payload: DAVWritePayload(loginId: harness.loginId, href: H.path)),
            DAVWrite(
                operationId: 2, kind: .calendarCollectionCreate,
                payload: DAVWritePayload(
                    loginId: harness.loginId, href: "/remote.php/dav/calendars/user/made-offline/")),
        ])

        _ = await sync.syncNow()

        #expect(try await harness.calendar().displayName == "Renamed offline")
        #expect(try await harness.names().count == 4)
        _ = try await harness.calendar(new)

        // Discarded: the server's list is the truth again.
        await pending.set([])
        _ = await sync.syncNow()
        #expect(try await harness.calendar().displayName == "WS49 scratch")
        #expect(try await !harness.store.calendars(loginId: harness.loginId).contains { $0.url == new })
    }

    // MARK: - Objects

    @Test func firstSyncWritesEveryObject() async throws {
        let harness = try await H()
        try await harness.stubDefaults()

        let report = try #require(await harness.calendarSync().syncNow())

        #expect(try await harness.names() == ["allday.ics", "series.ics", "single.ics", "task.ics"])
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/5")
        #expect(report.objectsUnreadable == 0 && report.calendarsFailed == 0)
        let series = try #require(try await harness.object("series.ics"))
        // Ten weeks, of which the last ends on 8 March 2027 at 08:30 UTC.
        #expect(series.firstStart == 1_799_049_600 && series.lastEnd == 1_804_494_600)
        #expect(series.etag != nil && series.version == 1)
        let task = try #require(try await harness.object("task.ics"))
        #expect(task.component == "VTODO")
        // The login's address, as its principal lists it.
        #expect(try await harness.object("allday.ics")?.ownPartstat == "ACCEPTED")
        let key = CalendarSync.ownAddressesKey(loginId: harness.loginId)
        #expect(try await harness.store.metaValue(forKey: key) == #"["admin@example.net"]"#)
    }

    @Test func aCalendarWhoseTokenDidNotMoveIsNotAskedAbout() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()

        _ = await sync.syncNow()

        #expect(await harness.bodies(H.sync).count == 1)
        #expect(await harness.bodies(.propfind && .pathSuffix("/ncmail-ws49-sub")).count == 1)
        #expect(await harness.bodies(H.home).count == 2)
    }

    @Test func incrementalSyncEditsDeletesAndAdds() async throws {
        let harness = try await H()
        try await harness.stub(
            H.home, sequence: [("dav-calendar-home-ws49.xml", 207), ("dav-calendar-home-changed-ws49.xml", 207)])
        try await harness.stub(
            H.sync,
            sequence: [("dav-calendar-sync-initial-ws49.xml", 207), ("dav-calendar-sync-incremental-ws49.xml", 207)])
        try await harness.stub(
            H.multiget,
            sequence: [("dav-calendar-multiget-ws49.xml", 207), ("dav-calendar-multiget-changed-ws49.xml", 207)])
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()
        let before = try #require(try await harness.object("series.ics"))

        let report = try #require(await sync.syncNow())

        #expect(await harness.bodies(H.sync).last?.contains("http://sabre.io/ns/sync/5<") == true)
        #expect(report.objectsWritten == 2 && report.objectsDeleted == 1)
        #expect(try await harness.names() == ["added.ics", "series.ics", "single.ics", "task.ics"])
        let after = try #require(try await harness.object("series.ics"))
        #expect(after.id == before.id && after.version == 2 && after.summary == "WS49 series, renamed")
        // No COUNT any more: it never ends.
        #expect(after.lastEnd == nil)
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/8")
    }

    /// Nextcloud marks a truncated answer for address books only, so that is where it was
    /// recorded; the shape is sabre's for both.
    @Test func aTruncatedAnswerGoesOnFromItsToken() async throws {
        let harness = try await H()
        try await harness.stub(
            H.sync, sequence: [("dav-sync-truncated.xml", 207), ("dav-calendar-sync-initial-ws49.xml", 207)])
        await harness.stub(H.multiget && .bodyContains(".vcf"), "dav-sync-empty.xml")
        try await harness.stubDefaults()

        _ = await harness.calendarSync().syncNow()

        let requests = await harness.bodies(H.sync)
        #expect(requests.count == 2)
        #expect(requests.last?.contains("init_126_63") == true)
        #expect(try await harness.names().count == 4)
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/5")
    }

    @Test func anInterruptedRoundFetchesOnlyTheRest() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()
        // As after a quit between two batches: rows, and no token.
        let id = try #require(try await harness.calendar().id)
        try await harness.store.deleteCalendarObjects(hrefs: [H.path + "task.ics"], calendarId: id)
        try await harness.store.setCalendarSyncToken(nil, lastSyncAt: 0, calendarId: id)

        let report = try #require(await sync.syncNow())

        #expect(report.objectsWritten == 1)
        let last = try #require(await harness.bodies(H.multiget).last)
        #expect(last.contains("task.ics") && !last.contains("series.ics"))
        #expect(try await harness.names().count == 4)
    }

    @Test func aRefusedTokenComparesEverythingAndWipesNothing() async throws {
        let harness = try await H()
        try await harness.stub(
            H.sync,
            sequence: [
                ("dav-calendar-sync-initial-ws49.xml", 207), ("dav-error-invalid-sync-token.xml", 403),
                ("dav-calendar-sync-full-ws49.xml", 207),
            ])
        try await harness.stub(
            H.multiget,
            sequence: [("dav-calendar-multiget-ws49.xml", 207), ("dav-calendar-multiget-changed-ws49.xml", 207)])
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()
        let single = try #require(try await harness.object("single.ics"))
        try await harness.store.setCalendarSyncToken(
            "ws49-not-a-token", lastSyncAt: 1_800_000_000, calendarId: single.calendarId)

        let report = try #require(await sync.syncNow())

        // The two that differ were fetched, the one the server no longer has is gone.
        #expect(report.objectsWritten == 2 && report.objectsDeleted == 1)
        #expect(try await harness.names() == ["added.ics", "series.ics", "single.ics", "task.ics"])
        #expect(try await harness.object("single.ics") == single)
        #expect(await harness.bodies(H.multiget).last?.contains("single.ics") == false)
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/8")
    }

    @Test func aTokenTheServerMayHaveForgottenIsNotUsed() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func token(age: TimeInterval, listed: String?) -> String? {
            CalendarObjectSync.usableToken(
                of: CalendarRecord(
                    loginId: 1, url: "", fetchedAt: 0, syncToken: "http://sabre.io/ns/sync/12",
                    lastSyncAt: Int64(now.timeIntervalSince1970 - age)),
                listed: listed, now: now)
        }
        #expect(token(age: 3600, listed: "http://sabre.io/ns/sync/13") != nil)
        #expect(token(age: 3600, listed: nil) != nil)
        // Pruned, for all we know.
        #expect(token(age: 8 * 86_400, listed: "http://sabre.io/ns/sync/13") == nil)
        // Another calendar under the same name.
        #expect(token(age: 3600, listed: "http://sabre.io/ns/sync/2") == nil)
    }

    // MARK: - Subscriptions

    /// `sync-collection` on a subscription answers from another calendar's change log, so it is
    /// never sent there.
    @Test func aSubscriptionIsComparedByETag() async throws {
        let harness = try await H()
        await harness.stub(
            .report && .pathSuffix("/ncmail-ws49-sub") && .bodyContains("sync-collection"),
            "dav-subscription-sync-refused-ws49.xml", status: 403)
        try await harness.stubDefaults()

        let report = try #require(await harness.calendarSync().syncNow())

        #expect(report.calendarsFailed == 0)
        #expect(try await harness.names(H.subscription).count == 3)
        #expect(try await harness.calendar(H.subscription).syncToken == "http://sabre.io/ns/sync/4")
        #expect(
            await harness.bodies(.report && .pathSuffix("/ncmail-ws49-sub") && .bodyContains("sync-collection"))
                .isEmpty)
    }

    @Test func aCalendarRefusingItsFirstSyncIsEmptyAndTriedAgain() async throws {
        let harness = try await H()
        try await harness.stub(
            H.sync,
            sequence: [
                ("dav-subscription-sync-refused-ws49.xml", 403), ("dav-calendar-sync-initial-ws49.xml", 207),
            ])
        await harness.stub(.propfind && .pathSuffix("/ncmail-ws49-a"), "dav-sync-empty.xml")
        try await harness.stubDefaults()
        let sync = harness.calendarSync()

        let report = try #require(await sync.syncNow())
        #expect(report.calendarsFailed == 0)
        #expect(try await harness.names().isEmpty)

        _ = await sync.syncNow()
        #expect(try await harness.names().count == 4)
    }

    // MARK: - Waiting writes

    @Test func aChangeUnderAWaitingWriteIsLeftAloneAndComesAfterIt() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let pending = PendingWrites()
        await pending.set([harness.put("series.ics")])
        let sync = harness.calendarSync(pending: { await pending.writes })

        let held = try #require(await sync.syncNow())

        #expect(held.objectsHeld == 1)
        #expect(try await harness.names() == ["allday.ics", "single.ics", "task.ics"])
        #expect(await harness.bodies(H.multiget).allSatisfy { !$0.contains("series.ics") })
        #expect(try await harness.calendar().syncToken == nil)

        await pending.set([])
        let released = try #require(await sync.syncNow())
        #expect(released.objectsWritten == 1)
        #expect(try await harness.object("series.ics") != nil)
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/5")
    }

    @Test func bothEndsOfAWaitingMoveAreHeld() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let move = DAVWrite(
            operationId: 1, kind: .calendarMove,
            payload: DAVWritePayload(
                loginId: harness.loginId, href: H.path + "single.ics", destinationHref: H.path + "task.ics"))

        _ = await harness.calendarSync(pending: { [move] }).syncNow()

        #expect(try await harness.names() == ["allday.ics", "series.ics"])
    }

    @Test func anEditMadeWhileTheAnswerIsOnItsWayWins() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let write = harness.put("series.ics")
        let transport = harness.transport
        let sync = harness.calendarSync(pending: {
            await transport.requests.contains(where: H.multiget.matches) ? [write] : []
        })

        _ = await sync.syncNow()

        #expect(await harness.bodies(H.multiget).first?.contains("series.ics") == true)
        #expect(try await harness.names() == ["allday.ics", "single.ics", "task.ics"])
    }

    @Test func aDeletionUnderAWaitingWriteIsHeld() async throws {
        let harness = try await H()
        try await harness.stub(
            H.home, sequence: [("dav-calendar-home-ws49.xml", 207), ("dav-calendar-home-changed-ws49.xml", 207)])
        try await harness.stub(
            H.sync,
            sequence: [("dav-calendar-sync-initial-ws49.xml", 207), ("dav-calendar-sync-incremental-ws49.xml", 207)])
        try await harness.stub(
            H.multiget,
            sequence: [("dav-calendar-multiget-ws49.xml", 207), ("dav-calendar-multiget-changed-ws49.xml", 207)])
        try await harness.stubDefaults()
        let pending = PendingWrites()
        let sync = harness.calendarSync(pending: { await pending.writes })
        _ = await sync.syncNow()
        await pending.set([harness.put("allday.ics")])

        let report = try #require(await sync.syncNow())

        #expect(report.objectsHeld == 1 && report.objectsDeleted == 0)
        #expect(try await harness.object("allday.ics") != nil)
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/5")
    }

    // MARK: - Objects that cannot be read

    @Test func aDamagedObjectIsSkippedAndNotAskedForAgain() async throws {
        let harness = try await H()
        await harness.stub(H.sync, "dav-calendar-sync-full-ws49.xml")
        await harness.stub(H.multiget, "dav-calendar-multiget-cut-ws49.xml")
        try await harness.stubDefaults()
        let sync = harness.calendarSync()

        let report = try #require(await sync.syncNow())

        #expect(report.objectsUnreadable == 1 && report.objectsWritten >= 3)
        #expect(try await harness.names() == ["added.ics", "series.ics", "task.ics"])
        #expect(try await harness.calendar().syncToken == "http://sabre.io/ns/sync/8")

        let id = try #require(try await harness.calendar().id)
        try await harness.store.setCalendarSyncToken(nil, lastSyncAt: 0, calendarId: id)
        _ = await sync.syncNow()
        #expect(await harness.bodies(H.multiget).count == 1)
    }

    /// A vertical tab in one event makes the whole answer something no XML parser reads.
    @Test func anObjectThatSpoilsTheAnswerIsFoundAndSkipped() async throws {
        let harness = try await H()
        await harness.stub(H.multiget && .bodyContains("task.ics"), "dav-calendar-multiget-task-not-xml-ws49.xml")
        try await harness.stubDefaults()
        let sync = harness.calendarSync()

        let report = try #require(await sync.syncNow())

        #expect(report.objectsUnreadable == 1 && report.calendarsFailed == 0)
        #expect(try await harness.names() == ["allday.ics", "series.ics", "single.ics"])
        // It could have been a passing error, so the next launch asks once more, and not the
        // next pass.
        #expect(try await harness.calendar().syncToken == nil)
        let asked = await harness.bodies(H.multiget).count
        _ = await sync.syncNow()
        #expect(await harness.bodies(H.multiget).count == asked)
    }

    @Test func aFailingServerIsNotTakenForDamagedObjects() async throws {
        let harness = try await H()
        await harness.transport.stub(H.multiget, with: .status(500))
        try await harness.stubDefaults()

        let report = try #require(await harness.calendarSync().syncNow())

        #expect(report.calendarsFailed == 1)
        #expect(try await harness.names().isEmpty)
        // The other calendars had their round.
        #expect(try await harness.names(H.subscription).count == 3)
    }

    // MARK: - Delegated homes

    private func delegated() async throws -> CalendarHarness {
        let harness = try await H()
        await harness.stub(H.delegators, "dav-delegators-ws46.xml")
        return harness
    }

    @Test func aDelegatorsCalendarsAreMirroredUnderTheirName() async throws {
        let harness = try await delegated()
        try await harness.stubDefaults()

        let report = try #require(await harness.calendarSync().syncNow())

        #expect(report.homesListed == 2)
        let rows = try await harness.store.calendars(loginId: harness.loginId).filter { $0.delegatorURL == H.alice }
        #expect(rows.count == 2)
        // The login's own calendar, which alice sees because it is shared with her, is not here.
        #expect(!rows.contains { $0.url.contains("_shared_by_") })
        let personal = try #require(rows.first { $0.url.hasSuffix("/calendars/alice/personal/") })
        #expect(personal.isWritable && personal.sharedBy == "principals/users/alice" && personal.ownerName == "alice")
        #expect(!personal.isDefaultSchedule)
    }

    @Test(arguments: [33, nil]) func withoutTheFeatureNobodyIsAskedForDelegators(version: Int?) async throws {
        let harness = try await delegated()
        try await harness.stubDefaults()

        let report = try #require(await harness.calendarSync(version: version).syncNow())

        #expect(report.homesListed == 1)
        #expect(await harness.bodies(H.delegators).isEmpty)
    }

    @Test func oneHomeFailingCostsTheOtherNothing() async throws {
        let harness = try await delegated()
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()
        let before = try await harness.store.calendars(loginId: harness.loginId)

        // The same store, first with alice's home failing and then with the login's own.
        for failing in [H.aliceHome, H.home] {
            let broken = try await delegated()
            await broken.transport.stub(failing, with: .status(500))
            try await broken.stubDefaults()
            let next = CalendarSync(
                store: harness.store, client: broken.base.client, loginId: harness.loginId, pendingWrites: { [] },
                snapshot: {
                    ServerSnapshot(
                        version: ServerVersion(36), apps: [], capabilities: .object([:]), checkedAt: .distantPast)
                })

            let report = try #require(await next.syncNow())

            #expect(report.homesListed == 1 && report.homesFailed == 1)
            let after = try await harness.store.calendars(loginId: harness.loginId)
            #expect(Set(after.map(\.url)) == Set(before.map(\.url)))
            #expect(try await harness.names().count == 4)
        }
    }

    @Test func aHomeNoLongerDelegatedIsForgotten() async throws {
        let harness = try await H()
        try await harness.stub(
            H.delegators,
            sequence: [
                ("dav-delegators-ws46.xml", 207), ("dav-delegators-forbidden-ws46.xml", 207),
                ("dav-delegators-none-ws49.xml", 207),
            ])
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()
        let all = try await harness.store.calendars(loginId: harness.loginId).count

        // No answer is not "nobody".
        let unanswered = try #require(await sync.syncNow())
        #expect(unanswered.homesFailed == 1)
        #expect(try await harness.store.calendars(loginId: harness.loginId).count == all)

        _ = await sync.syncNow()
        let rows = try await harness.store.calendars(loginId: harness.loginId)
        #expect(rows.count == all - 2 && rows.allSatisfy { $0.delegatorURL == nil })
    }

    // MARK: - Scheduling

    @Test func onePassForOneCalendarListsNothing() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        _ = await sync.syncNow()
        let before = await harness.transport.requests.count

        let id = try #require(try await harness.calendar().id)
        let report = try #require(await sync.syncNow(calendarId: id))

        #expect(report.calendarsSynced == 1)
        let new = await harness.transport.requests.dropFirst(before)
        #expect(new.count == 1 && new.allSatisfy(H.sync.matches))
    }

    @Test func aRequestDuringAPassGetsAPassOfItsOwn() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        async let release = harness.transport.stall(H.home)
        async let first = sync.syncNow()
        let held = await release
        async let second = sync.syncNow()
        held.resume()

        #expect(await first != nil)
        #expect(await second != nil)
        #expect(await harness.bodies(H.home).count == 2)
    }

    @Test func stoppingEndsThePassInFlight() async throws {
        let harness = try await H()
        try await harness.stubDefaults()
        let sync = harness.calendarSync()
        async let release = harness.transport.stall(H.home)
        async let pass = sync.syncNow()
        _ = await release

        await sync.stop()

        #expect(await pass == nil)
        #expect(try await harness.store.calendars(loginId: harness.loginId).isEmpty)
        let sent = await harness.transport.sendCount
        #expect(await sync.syncNow() == nil)
        #expect(await harness.transport.sendCount == sent)
    }

    @Test func offlineTouchesNothing() async throws {
        let harness = try await H()
        let sync = harness.calendarSync()
        await sync.apply(conditions: MirrorConditions(isOffline: true))

        #expect(await sync.syncNow() == nil)
        #expect(await harness.transport.sendCount == 0)
    }
}
