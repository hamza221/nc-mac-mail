// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailFixtures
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

    /// - Parameter login: another name for what the app keeps by login for as long as it runs, as it does
    ///   with teams.
    init(messages: Int = 80, login: String = "lorelai") async throws {
        mirror = try await ShellMirror.seed(messages: messages, names: [login])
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

    static func isoDay(_ offset: Int) -> String {
        let day = day(offset)
        return "\(day.prefix(4))-\(day.dropFirst(4).prefix(2))-\(day.suffix(2))"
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
    func host(
        _ size: CGSize = CGSize(width: 1_300, height: 760), look: ShellHost.Look = .init()
    ) async throws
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

extension ShellHost {
    /// Every menu of a button in the window or its toolbar.
    private var menus: [NSMenu] {
        func menus(_ view: NSView) -> [NSMenu?] {
            let own: [NSMenu?] =
                switch view {
                case let button as NSPopUpButton: [Self.filled(button)]
                case let button as NSComboButton: [button.menu]
                case let control as NSSegmentedControl: (0..<control.segmentCount).map(control.menu(forSegment:))
                default: []
                }
            return own + view.subviews.flatMap(menus)
        }
        let items = window.toolbar?.items ?? []
        return
            (items.map { ($0 as? NSMenuToolbarItem)?.menu }
            + (items.compactMap(\.view) + [window.contentView].compactMap(\.self)).flatMap(menus)).compactMap(\.self)
    }

    /// What the cell asks before it shows its menu, which is when SwiftUI fills it.
    private static func filled(_ button: NSPopUpButton) -> NSMenu? {
        let willShow = NSSelectorFromString("popUpButtonCell:willShowMenu:")
        if let menu = button.menu, let delegate = menu.delegate as? NSObject, delegate.responds(to: willShow) {
            _ = delegate.perform(willShow, with: button.cell, with: menu)
        }
        return button.menu
    }

    /// SwiftUI fills other menus when they are about to open.
    static func open(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        menu.update()
    }

    /// The menu with such an item, open.
    func menu(with prefix: String) throws -> NSMenu {
        let menus = menus
        menus.forEach(Self.open)
        return try #require(
            menus.first { $0.titles.contains { $0.hasPrefix(prefix) } }, "\(prefix) is not in \(menus.map(\.titles))")
    }
}

extension HintMirror {
    /// Sookie and Luke as the server's own address book has them, and a server that knows absences.
    func addUsers(isAbsenceOn: Bool = true) async throws {
        let books = try await store.syncAddressBooks(
            [AddressBookRecord(loginId: loginId, url: "/books/lorelai/z-server-generated--system/")], loginId: loginId)
        for user in ["sookie", "luke"] {
            try await store.upsert(
                contact: ContactRecord(
                    addressBookId: try #require(books.first?.id), href: "\(user).vcf", uid: user, vcard: "",
                    syncedAt: 1),
                emails: [ContactEmailRecord(contactId: 0, position: 0, email: "\(user)@example.invalid")])
        }
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: loginId, serverVersion: "36.0.0", apps: ["dav", "calendar"],
                capabilitiesJSON: isAbsenceOn ? #"{"dav":{"absence-supported":true}}"# : "{}", checkedAt: 0))
    }

    /// The recorded answer of the server, for one of them and other days, counted from today. Nil: not away.
    func setAway(_ user: String, from: Int = -7, days: Int?) async throws {
        var payload = #"{"status":"empty"}"#
        if let days {
            let answer = try JSONSerialization.jsonObject(with: FixtureBytes.data("absence-ws60.json"))
            let ocs = try #require((answer as? [String: Any])?["ocs"] as? [String: Any])
            var data = try #require(ocs["data"] as? [String: Any])
            data["userId"] = user
            data["firstDay"] = Self.isoDay(from)
            data["lastDay"] = Self.isoDay(days)
            payload = String(
                decoding: try JSONSerialization.data(withJSONObject: ["status": "ready", "data": data]), as: UTF8.self)
        }
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: loginId, kind: ServerResultKind.absence.rawValue, key: user, payloadJSON: payload,
                fetchedAt: Int64(Date.now.timeIntervalSince1970)))
    }

    /// A composer in a window of its own, as its scene shows it.
    func composer(
        _ request: ComposeRequest? = nil, size: CGSize = CGSize(width: 900, height: 700),
        look: ShellHost.Look = .init(), prepare: (AppSession) -> Void = { _ in }
    ) async throws -> (ShellHost, ComposerModel) {
        var made: ComposerModel?
        let account = account.id
        let host = try ShellHost(mirror, size: size, look: look) { session in
            let model = ComposerModel(
                request: request ?? .new(accountId: account, mailto: nil), session: ComposerServices(session: session))
            made = model
            return AnyView(ComposerView(model: model))
        }
        prepare(host.session)
        let model = try #require(made)
        await model.load(restoringDraftId: nil)
        let shell = host.session.calendar
        #expect(await waitUntil { shell.isInMail && shell.catalog.logins.allSatisfy { !$0.addresses.isEmpty } })
        #expect(await waitUntil { model.phase == .editing && model.document.textView != nil })
        try await host.settle()
        return (host, model)
    }
}
