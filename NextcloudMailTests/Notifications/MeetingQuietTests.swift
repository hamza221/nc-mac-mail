// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Quiet during meetings")
@MainActor
struct MeetingQuietTests {
    /// ``CalendarMirrorFixture/ownAddress``.
    private nonisolated static let me = "mailto:lorelai@example.invalid"

    private func quiet(_ mirror: CalendarMirrorFixture, at now: String, isOn: Bool = true) async throws -> MeetingQuiet
    {
        let settings = CalendarAlertSettings(
            defaults: try #require(UserDefaults(suiteName: "ws58-\(UUID().uuidString)")))
        settings.isQuietDuringMeetings = isOn
        let (date, zone) = (try GridFixture().date(now), try GridFixture().calendar.timeZone)
        return MeetingQuiet(
            store: mirror.store, catalog: await mirror.catalog(), settings: settings, now: { date },
            timeZone: { zone })
    }

    @Test(arguments: [
        ([], true), (["ATTENDEE;PARTSTAT=ACCEPTED:\(me)", "ORGANIZER:mailto:a@example.invalid"], true),
        (["ATTENDEE;PARTSTAT=TENTATIVE:\(me)"], false), (["ATTENDEE;PARTSTAT=DECLINED:\(me)"], false),
        (["ATTENDEE;PARTSTAT=NEEDS-ACTION:\(me)"], false), (["TRANSP:TRANSPARENT"], false),
        (["STATUS:CANCELLED"], false), (["STATUS:TENTATIVE"], false),
    ])
    func whatCounts(_ lines: [String], _ isBusy: Bool) async throws {
        let mirror = try await CalendarMirrorFixture()
        let id = try await mirror.calendar("Inn")
        try await mirror.add(
            "a", ["DTSTART;TZID=Europe/Berlin:20270114T100000", "DURATION:PT1H"] + lines, to: id)
        let end = try await quiet(mirror, at: "2027-01-14 10:30").busyUntil()
        #expect(try end == (isBusy ? GridFixture().date("2027-01-14 11:00") : nil))
    }

    @Test func whoseCalendarAndWhatKind() async throws {
        let mirror = try await CalendarMirrorFixture()
        let hour = ["DTSTART;TZID=Europe/Berlin:20270114T100000", "DURATION:PT1H"]
        try await mirror.add(
            "a", hour, to: try await mirror.calendar("Kitchen") { $0.sharedBy = "/principals/users/s/" })
        try await mirror.add("b", hour, to: try await mirror.calendar("Feed") { $0.sourceURL = "https://a.b/c" })
        try await mirror.add("c", hour, to: try await mirror.calendar("Never busy") { $0.isTransparent = true })
        try await mirror.add("d", hour, to: try await mirror.calendar("Hidden") { $0.isEnabled = false })
        let own = try await mirror.calendar("Inn")
        try await mirror.add("e", ["DTSTART;VALUE=DATE:20270114"], to: own)
        try await mirror.add("f", ["DTSTART;TZID=Europe/Berlin:20270113T100000", "DURATION:P3D"], to: own)
        try await mirror.add("g", ["DUE;TZID=Europe/Berlin:20270114T103000"], to: own, component: "VTODO")
        #expect(try await quiet(mirror, at: "2027-01-14 10:30").busyUntil() == nil)
        try await mirror.add("h", hour, to: own)
        #expect(try await quiet(mirror, at: "2027-01-14 10:30").busyUntil() != nil)
        #expect(try await quiet(mirror, at: "2027-01-14 10:30", isOn: false).busyUntil() == nil)
        // The end is not part of it.
        #expect(try await quiet(mirror, at: "2027-01-14 11:00").busyUntil() == nil)
    }

    // MARK: Banners

    @MainActor
    private final class Meeting {
        var end: Date?
        init(end: Date?) { self.end = end }
    }

    @Test func mailWaitsAndComesAsOneSummary() async throws {
        let mirror = try await TriageMirror.seed(accounts: [.all, .all])
        let center = FakeNotificationCenter()
        let notifier = MailNotifier(
            store: mirror.store, center: center,
            defaults: try #require(UserDefaults(suiteName: "ws58-\(UUID().uuidString)")))
        defer { notifier.stop() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let meeting = Meeting(end: start.addingTimeInterval(1_800))
        let pause = ManualPause()
        notifier.setBadge = { _ in }
        notifier.now = { start }
        notifier.busyUntil = { meeting.end }
        notifier.pause = { try await pause.wait($0) }
        let store = mirror.store
        notifier.start(navigation: NavigationState(store: store), queue: { _ in MutationQueue(store: store) })
        for account in mirror.accounts {
            try await store.setEnvelopeCursor(nil, complete: true, mailboxId: account.inboxId, lastSyncAt: 1)
        }
        #expect(
            await waitUntil { mirror.accounts.allSatisfy { notifier.watermark(mailboxId: $0.inboxId) != nil } })

        var ids = try await mirror.addMessages(count: 2, account: mirror.accounts[0], firstRemoteId: 100)
        ids += try await mirror.addMessages(count: 7, account: mirror.accounts[1], firstRemoteId: 900)
        var waits = 0
        for _ in 0..<500 where waits == 0 {
            try await Task.sleep(for: .milliseconds(10))
            waits = await pause.asked.count
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(center.requests.isEmpty)
        // It looks again every minute, because the event can be moved.
        #expect(await pause.asked == [.seconds(60)])

        // The next meeting follows at once: still busy.
        await pause.finish()
        for _ in 0..<500 where waits < 2 {
            try await Task.sleep(for: .milliseconds(10))
            waits = await pause.asked.count
        }
        #expect(center.requests.isEmpty)

        // One was read on the phone meanwhile.
        try await MutationQueue(store: store).perform(
            .setFlags(messageIds: [ids[0]], flags: ["seen": true]), accountId: mirror.accounts[0].id)
        meeting.end = nil
        await pause.finish()
        #expect(await waitUntil { !center.requests.isEmpty })
        #expect(center.requests.count == 1)
        #expect(center.requests.first?.body == "8 new messages")
        #expect(center.requests.first?.category == .summary)
        #expect(center.requests.first?.mailboxId == nil)

        // Afterwards everything is as before.
        try await mirror.addMessages(count: 1, account: mirror.accounts[0], firstRemoteId: 300)
        #expect(await waitUntil { center.requests.count == 2 })
        #expect(center.requests.last?.category == .message)
    }
}
