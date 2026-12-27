// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures of the widgets and of the import and subscribe windows for a person to look at, so off
/// unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_SYSTEM_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/SystemRenderingTests
/// ```
///
/// The files go to `ncmail-system` in the sandbox's temporary directory.
@Suite(
    "System: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_SYSTEM_RENDER"] != nil))
@MainActor
struct SystemRenderingTests {
    private static let looks: [(suffix: String, look: ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-system")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String) async throws {
        try await host.settle(.seconds(1))
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    // MARK: Widgets

    private static func content(_ locale: Locale, now: String, isEmpty: Bool = false) throws -> CalendarWidgetContent {
        let grid = try GridFixture()
        func event(
            _ title: String, _ start: String, _ end: String, _ color: String, _ location: String? = nil,
            isAllDay: Bool = false
        ) throws -> WidgetSnapshot.Event {
            let clock = isAllDay ? try GridFixture(zone: "GMT") : grid
            return WidgetSnapshot.Event(
                objectId: 1, recurrenceID: title, title: title, location: location,
                start: Int64(try clock.date(start).timeIntervalSince1970),
                end: Int64(try clock.date(end).timeIntervalSince1970), isAllDay: isAllDay, color: color,
                calendar: "Dragonfly Inn")
        }
        let events = try [
            event(
                "Supplier meeting about the new kitchen", "2027-01-14 10:00", "2027-01-14 11:30", "#0082C9", "Library"),
            event("Wine list", "2027-01-14 14:00", "2027-01-14 15:00", "#46BA61"),
            event("Movie night", "2027-01-15 20:00", "2027-01-15 22:30", "#E9A227"),
            event("Winter fair", "2027-01-16", "2027-01-19", "#E9A227", isAllDay: true),
            event("Tasting", "2027-01-18 11:00", "2027-01-18 13:00", "#46BA61"),
            event("Town meeting", "2027-01-20 19:00", "2027-01-20 21:00", "#0082C9"),
            event("Late shift", "2027-01-21 16:00", "2027-01-21 20:00", "#C98879"),
            event("Paper due", "2027-01-22", "2027-01-23", "#00286D", isAllDay: true),
        ]
        let mail = [("Sookie St. James", "Menu tasting"), ("Michel Gerard", "Front desk rota for next week")]
            .enumerated().map {
                WidgetSnapshot.Item(
                    id: Int64($0.offset), subject: $0.element.1, sender: $0.element.0, sentAt: 0, isUnread: true)
            }
        return CalendarWidgetContent(
            WidgetSnapshot(
                writtenAt: 0, important: [], unread: isEmpty ? [] : mail, unreadCount: isEmpty ? 0 : 12,
                events: isEmpty ? [] : events),
            now: try grid.date(now), calendar: grid.calendar, locale: locale)
    }

    private struct Card<Content: View>: View {
        let width: CGFloat
        let height: CGFloat
        @ViewBuilder let content: Content
        @Environment(\.ncTheme) private var theme

        var body: some View {
            // The size and margin macOS gives a widget.
            content.padding(theme.metrics.spacing.loose).frame(width: width, height: height)
                .background(.background, in: .rect(cornerRadius: 24)).clipShape(.rect(cornerRadius: 24))
        }
    }

    @Test func widgets() async throws {
        let mirror = try await ShellMirror.seed(calendars: false, messages: 1)
        for (suffix, look) in Self.looks {
            let day = try Self.content(look.locale, now: "2027-01-14 10:40")
            let evening = try Self.content(look.locale, now: "2027-01-14 18:00")
            let empty = try Self.content(look.locale, now: "2027-01-14 18:00", isEmpty: true)
            let gallery = VStack(alignment: .leading) {
                HStack {
                    Card(width: 170, height: 170) { UpcomingEventsWidgetView(content: day, visibleCount: 2) }
                    Card(width: 364, height: 170) { UpcomingEventsWidgetView(content: day, visibleCount: 3) }
                    Card(width: 170, height: 170) { UpcomingEventsWidgetView(content: empty, visibleCount: 2) }
                    Card(width: 170, height: 170) { UpcomingEventsWidgetView(content: nil, visibleCount: 2) }
                }
                HStack {
                    Card(width: 170, height: 170) { TodayWidgetView(content: day, messageCount: 0) }
                    Card(width: 364, height: 170) { TodayWidgetView(content: day, messageCount: 2) }
                    Card(width: 170, height: 170) { TodayWidgetView(content: evening, messageCount: 0) }
                    Card(width: 170, height: 170) { TodayWidgetView(content: empty, messageCount: 0) }
                }
                HStack {
                    Card(width: 364, height: 382) { UpcomingEventsWidgetView(content: day, visibleCount: 7) }
                    Card(width: 364, height: 170) { TodayWidgetView(content: evening, messageCount: 2) }
                    Card(width: 170, height: 170) {
                        TodayWidgetView(content: day, messageCount: 0).redacted(reason: .privacy)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary)
            let host = try ShellHost(mirror, size: CGSize(width: 1_000, height: 860), look: look) { _ in
                AnyView(gallery)
            }
            defer { host.close() }
            try await save(host, "widgets\(suffix)")
        }
    }

    // MARK: Windows

    private static let file = """
        BEGIN:VCALENDAR\r\nVERSION:2.0\r
        BEGIN:VEVENT\r\nUID:n\r\nSUMMARY:New Year's Day\r\nDTSTART;VALUE=DATE:20270101\r\nEND:VEVENT\r
        BEGIN:VEVENT\r\nUID:s\r\nSUMMARY:Stand-up\r\nDTSTART:20270104T083000Z\r\nRRULE:FREQ=DAILY\r\nEND:VEVENT\r
        BEGIN:VEVENT\r\nUID:g\r\nSUMMARY:A tasting with a name that does not fit on one line of this window at all\r
        DTSTART:20270114T090000Z\r\nATTENDEE:mailto:sookie@example.invalid\r\nEND:VEVENT\r
        BEGIN:VEVENT\r\nUID:Supplier-meeting\r\nSUMMARY:Supplier meeting\r\nDTSTART:20270114T090000Z\r\nEND:VEVENT\r
        BEGIN:VEVENT\r\nUID:Tasting\r\nSUMMARY:Tasting\r\nDTSTART:20270116T090000Z\r\nEND:VEVENT\r
        BEGIN:VTODO\r\nUID:t\r\nSUMMARY:Order flour\r\nEND:VTODO\r
        END:VCALENDAR\r\n
        """

    @Test func importing() async throws {
        for (suffix, look) in Self.looks {
            let mirror = try await ShellMirror.seed(logins: 2, messages: 1)
            let url = FileManager.default.temporaryDirectory.appending(path: "Dragonfly calendar.ics")
            for (name, text) in [("import", Self.file), ("import-broken", "hello")] {
                try Data(text.utf8).write(to: url)
                let host = try ShellHost(mirror, size: CGSize(width: 520, height: 420), look: look) { session in
                    let queue = MutationQueue(store: mirror.store)
                    session.calendar.writer = { _ in queue.calendar }
                    return AnyView(
                        CalendarIntakeWindow(
                            intake: .file(url, isTemporary: false), shell: session.calendar, store: mirror.store))
                }
                defer { host.close() }
                try await host.settle(.seconds(1))
                try await save(host, name + suffix)
            }
        }
    }

    @Test func imported() async throws {
        let mirror = try await ShellMirror.seed(logins: 2, messages: 1)
        let url = FileManager.default.temporaryDirectory.appending(path: "Dragonfly calendar.ics")
        try Data(Self.file.utf8).write(to: url)
        let session = AppSession(store: mirror.store, initialTheme: .nextcloud, accounts: [])
        let shell = session.calendar
        let queue = MutationQueue(store: mirror.store)
        shell.writer = { _ in queue.calendar }
        shell.catalog.watch(mirror.identities.map { ("\($0.serverURL)#\($0.loginName)", $0) })
        #expect(await waitUntil { shell.catalog.isLoaded })
        let model = CalendarImportModel(.init(url: url, isTemporary: false), shell: shell, store: mirror.store)
        await model.load()
        model.start()
        await model.finish()
        #expect(model.phase == .finished(imported: 3, failed: 0))
        let host = try ShellHost(mirror, size: CGSize(width: 520, height: 420)) { _ in
            AnyView(CalendarImportView(model: model))
        }
        defer { host.close() }
        try await save(host, "import-done")
    }

    @Test func subscribing() async throws {
        let url = try #require(URL(string: "webcal://feeds.example.org/school/2027/holidays.ics?class=7b"))
        for (suffix, look) in Self.looks {
            let mirror = try await ShellMirror.seed(logins: 2, messages: 1)
            let host = try ShellHost(mirror, size: CGSize(width: 460, height: 260), look: look) { session in
                AnyView(
                    CalendarIntakeWindow(intake: .subscription(url), shell: session.calendar, store: mirror.store))
            }
            defer { host.close() }
            try await save(host, "subscribe\(suffix)")
        }
    }
}
