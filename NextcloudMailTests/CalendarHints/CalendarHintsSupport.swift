// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// What an assistive technology finds in a window, and presses.
@MainActor
enum Spoken {
    /// SwiftUI's elements answer the messages without adopting `NSAccessibilityProtocol`, and builds
    /// them only once something announces itself as an assistive technology would.
    static func elements(_ window: NSWindow) -> [(label: String, element: NSObject)] {
        NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        _ = everything(in: window)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        return everything(in: window)
    }

    private static func everything(in window: NSWindow) -> [(label: String, element: NSObject)] {
        var seen = Set<ObjectIdentifier>()
        var found: [(label: String, element: NSObject)] = []
        if let content = window.contentView { collect(content, &seen, &found) }
        for view in window.toolbar?.items.compactMap(\.view) ?? [] { collect(view, &seen, &found) }
        return found
    }

    static func labels(_ window: NSWindow) -> [String] { elements(window).map(\.label) }

    static func has(_ text: String, in window: NSWindow) -> Bool { labels(window).contains { $0.contains(text) } }

    static func press(_ label: String, in window: NSWindow) throws {
        let found = elements(window)
        let element = try #require(found.first { $0.label == label }?.element, "\(found.map(\.label))")
        _ = element.perform(#selector(NSView.accessibilityPerformPress))
    }

    /// Views as well as accessibility children: a list builds the elements of a row only when it is asked
    /// for that row, and the row's view has them.
    private static func collect(
        _ element: NSObject, _ seen: inout Set<ObjectIdentifier>, _ found: inout [(label: String, element: NSObject)]
    ) {
        guard seen.insert(ObjectIdentifier(element)).inserted else { return }
        func answer(_ selector: Selector) -> AnyObject? {
            element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        // A static text says what it is in its value.
        let texts = [
            #selector(NSView.accessibilityLabel), #selector(NSView.accessibilityTitle),
            #selector(NSView.accessibilityValue),
        ].compactMap { answer($0) as? String }
        if let text = texts.first(where: { !$0.isEmpty }) { found.append((text, element)) }
        for child in answer(#selector(NSView.accessibilityChildren)) as? [NSObject] ?? [] {
            collect(child, &seen, &found)
        }
        for view in (element as? NSView)?.subviews ?? [] { collect(view, &seen, &found) }
    }
}

/// The titles of a menu as it opens, and the action of one.
@MainActor
extension NSMenu {
    var titles: [String] { items.filter { !$0.isSeparatorItem }.map(\.title) }

    func item(titled prefix: String) throws -> NSMenuItem {
        try #require(items.first { $0.title.hasPrefix(prefix) }, "\(titles)")
    }

    func choose(_ prefix: String) throws {
        let item = try item(titled: prefix)
        performActionForItem(at: index(of: item))
    }
}

/// ``ShellMirror``'s mail and calendars with an invitation in them.
@MainActor
struct HintMirror {
    let mirror: ShellMirror
    let account: AccountRecord
    let loginId: Int64
    let calendar: Int64
    let queue: MutationQueue
    var store: MailStore { mirror.store }

    init(messages: Int = 80) async throws {
        mirror = try await ShellMirror.seed(messages: messages)
        account = try #require(try await mirror.store.accounts().first)
        loginId = try #require(try await mirror.store.logins().first?.id)
        // The first calendar is where answers go, as the server marks it.
        var first = try #require(try await mirror.store.calendars(loginId: loginId).first)
        first.isDefaultSchedule = true
        calendar = try #require(try await mirror.store.upsert(calendar: first).id)
        queue = MutationQueue(store: mirror.store)
    }

    static func day(_ offset: Int) -> String {
        let day = CivilDay(Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now, in: .current)
        return String(format: "%04d%02d%02d", day.year, day.month, day.day)
    }

    /// A message on top of the list with an invitation for ten o'clock on the clock of this Mac.
    @discardableResult
    func invite(
        day: Int = 1, uid: String = "tasting", remoteId: Int64 = 9_000, title: String = "Menu tasting"
    ) async throws -> Int64 {
        let ics = MailCalendarFixture.ics(
            uid: uid, start: "\(Self.day(day))T100000", end: "\(Self.day(day))T113000", title: title
        ).replacingOccurrences(of: ";TZID=Europe/Berlin", with: "")
        return try await message(remoteId, subject: title, ics: ics)
    }

    @discardableResult
    func message(
        _ remoteId: Int64, subject: String, ics: String? = nil, from: String = MailCalendarFixture.sookie
    ) async throws -> Int64 {
        let now = Int64(Date.now.timeIntervalSince1970) + 60 + remoteId - 9_000
        let id = try #require(
            try await store.upsert(envelopes: [
                EnvelopeWrite(
                    remoteId: remoteId, mailboxId: mirror.inboxId, accountId: account.id, sentAt: now, syncedAt: now,
                    messageId: "<\(remoteId)@example.invalid>", threadRootId: "<\(remoteId)@example.invalid>",
                    subject: subject, previewText: "Shall we try the new menu?", fromEmail: from,
                    fromLabel: "Sookie St. James",
                    addresses: [
                        EnvelopeAddress(kind: .from, email: from, label: "Sookie St. James"),
                        EnvelopeAddress(kind: .to, email: MailCalendarFixture.me, label: "Lorelai"),
                    ])
            ]).first)
        try await store.upsert(
            body: MessageBodyWrite(
                fetchedAt: now, plainBody: "Shall we try the new menu?\n\nSookie",
                schedulingJSON: try ics.map { try CalendarInvitationTests.scheduling(method: "REQUEST", $0) }), for: id)
        return id
    }

    @discardableResult
    func event(_ title: String, _ lines: [String], to calendar: Int64? = nil) async throws -> Int64 {
        try await CalendarMirrorFixture.write(
            title.replacingOccurrences(of: " ", with: "-"), ["SUMMARY:\(title)"] + lines, component: "VEVENT",
            others: [], to: calendar ?? self.calendar, in: store, own: [MailCalendarFixture.me])
    }

    /// The main window on the inbox, with everything mail knows about the calendar read.
    func host(_ size: CGSize = CGSize(width: 1_300, height: 760), look: ShellHost.Look = .init()) async throws
        -> ShellHost
    {
        let host = try ShellHost(mirror, size: size, look: look)
        let shell = host.session.calendar
        shell.writer = { [queue] _ in queue.calendar }
        host.session.navigation.select(.mailbox(mirror.inboxId))
        #expect(await waitUntil { shell.isInMail && shell.catalog.logins.allSatisfy { !$0.addresses.isEmpty } })
        #expect(await waitUntil { ((try? host.messageTable().numberOfRows) ?? 0) >= 60 })
        #expect(await waitUntil { host.session.triage.listStore != nil })
        return host
    }
}
