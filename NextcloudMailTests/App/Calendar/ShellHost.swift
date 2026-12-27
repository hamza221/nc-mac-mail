// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailNet
import NCMailStore
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// The app's real main window over an in-memory mirror, off every display and never in front.
///
/// Nothing is started: no engine, no Keychain read, no request. What it shows is what a sync would
/// have left in the mirror.
@MainActor
final class ShellHost {
    struct Look {
        var appearance = NSAppearance.Name.aqua
        var isRightToLeft = false
        var locale = Locale(identifier: "en_GB")
    }

    let mirror: ShellMirror
    let session: AppSession
    let window: OffScreenWindow
    private let defaultsName: String

    /// - Parameters:
    ///   - takesClicks: a window without a title bar or toolbar. AppKit gives the grid's gestures
    ///     nothing in a titled window that is not really in front, wherever the grid is.
    ///   - content: another root than the main window's.
    init(
        _ mirror: ShellMirror, size: CGSize = CGSize(width: 1_300, height: 760), look: Look = Look(),
        takesClicks: Bool = false, content: ((AppSession) -> AnyView)? = nil
    ) throws {
        self.mirror = mirror
        let accounts = try mirror.identities.map { identity in
            AccountSession(
                server: try #require(URL(string: identity.serverURL)),
                credentials: Credentials(
                    server: try #require(URL(string: identity.serverURL)), loginName: identity.loginName,
                    appPassword: "not-a-password"))
        }
        let session = AppSession(store: mirror.store, initialTheme: .nextcloud, accounts: accounts)
        self.session = session
        session.calendar.editor = EventEditorCenter(shell: session.calendar, mirror: mirror.store) {
            [navigation = session.navigation] in navigation.isShowingCalendar
        }
        defaultsName = "shell-host-\(UUID().uuidString)"
        let updater = AppUpdater(defaults: try #require(UserDefaults(suiteName: defaultsName)))
        let root = content?(session) ?? AnyView(RootSplitView(session: session))
        let controller = NSHostingController(
            rootView:
                root
                .environment(session)
                .environment(updater)
                .ncTheme(.nextcloud)
                .environment(\.locale, look.locale)
                .environment(\.layoutDirection, look.isRightToLeft ? .rightToLeft : .leftToRight))
        // What a scene does for its window: toolbar and title.
        controller.sceneBridgingOptions = .all
        window = OffScreenWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: takesClicks ? .borderless : [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.pretendsToBeKey = takesClicks
        window.isRestorable = false
        window.appearance = NSAppearance(named: look.appearance)
        window.contentViewController = controller
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
    }

    func close() {
        window.close()
        UserDefaults.standard.removePersistentDomain(forName: defaultsName)
    }

    /// Lets observations deliver and SwiftUI draw them.
    func settle(_ duration: Duration = .milliseconds(300)) async throws {
        try await Task.sleep(for: duration)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func views<View: NSView>(_ type: View.Type) -> [View] {
        func all(_ view: NSView) -> [View] { ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return window.contentView.map(all) ?? []
    }

    /// The message list's table: the one with as many rows as there are messages.
    func messageTable() throws -> NSTableView {
        try #require(views(NSTableView.self).max { $0.numberOfRows < $1.numberOfRows })
    }

    /// - Parameter point: from the bottom left of the window.
    func click(_ point: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1))
            window.sendEvent(event)
            try await settle(.milliseconds(50))
        }
    }

    func key(_ code: UInt16, _ characters: String) throws {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try #require(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
    }

    /// Every element in the window with what it says, asked the way VoiceOver does.
    ///
    /// SwiftUI's elements answer the messages without adopting `NSAccessibilityProtocol`, and SwiftUI builds
    /// them only once something announces itself as an assistive technology would.
    func elements() -> [(element: AnyObject, words: String)] {
        NSApp.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        func collect(_ element: AnyObject) -> [(AnyObject, String)] {
            let words = [#selector(NSView.accessibilityLabel), #selector(NSView.accessibilityValue)].compactMap {
                element.responds(to: $0) ? element.perform($0)?.takeUnretainedValue() as? String : nil
            }
            let children =
                element.perform(#selector(NSView.accessibilityChildren))?.takeUnretainedValue() as? [AnyObject]
            return [(element, words.joined(separator: ", "))] + (children ?? []).flatMap(collect)
        }
        return window.contentView.map(collect) ?? []
    }

    func says(_ words: String) -> Bool { elements().contains { $0.words.contains(words) } }

    var visibleToolbarItems: [String] {
        (window.toolbar?.items ?? []).filter { !$0.isHidden }.map(\.itemIdentifier.rawValue)
    }

    /// The window as the window server has it, glass and toolbar included, which drawing the views
    /// again does not give. A process may always read its own windows.
    func image(of window: NSWindow? = nil) throws -> NSBitmapImageRep { try Self.image(of: window ?? self.window) }

    static func image(of window: NSWindow) throws -> NSBitmapImageRep {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let symbol = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"))
        let create = unsafeBitCast(symbol, to: Create.self)
        // This window only, without its shadow.
        let number = UInt32(window.windowNumber)
        return NSBitmapImageRep(cgImage: try #require(create(.null, 1 << 3, number, 1)).takeRetainedValue())
    }
}

/// AppKit moves a titled window back to a display when it is ordered in.
final class OffScreenWindow: NSWindow {
    /// SwiftUI moves the focus only in the key window. This one says it is, without coming to the
    /// front.
    var pretendsToBeKey = false
    override var isKeyWindow: Bool { pretendsToBeKey }

    /// The keys nothing in the window wanted. From here AppKit takes them to the menu bar.
    private(set) var unhandledKeys: [String] = []

    override func keyDown(with event: NSEvent) { unhandledKeys.append(event.charactersIgnoringModifiers ?? "") }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Mail and calendars of one or two logins, around the real today: the window shows the system's
/// clock.
struct ShellMirror {
    let store: MailStore
    private(set) var identities: [ServerIdentity] = []
    private(set) var inboxId: Int64 = 0
    private(set) var messageIds: [Int64] = []

    @MainActor
    static func seed(
        logins: Int = 1, calendars: Bool = true, messages: Int = 80, names: [String] = ["lorelai", "rory"]
    ) async throws -> ShellMirror {
        var mirror = ShellMirror(store: try MailStore.inMemory())
        for (index, name) in names.prefix(logins).enumerated() {
            let identity = ServerIdentity(serverURL: "https://cloud\(index).example.invalid", loginName: name)
            mirror.identities.append(identity)
            try await mirror.addMail(identity, index: index, messages: index == 0 ? messages : 3)
            let loginId = try #require(try await mirror.store.ensureLogin(identity).id)
            try await mirror.store.setMetaValue(
                "[\"\(name)@example.invalid\"]", forKey: MailStore.calendarOwnAddressesKey(loginId: loginId))
            if calendars { try await mirror.addCalendars(loginId, index: index, name: name) }
        }
        return mirror
    }

    @MainActor
    private mutating func addMail(_ identity: ServerIdentity, index: Int, messages: Int) async throws {
        let account = try #require(
            try await store.upsert(accounts: [
                AccountWrite(
                    identity: identity, remoteId: 1, name: identity.loginName,
                    emailAddress: "\(identity.loginName)@example.invalid")
            ]).first)
        let folders = [("INBOX", "inbox"), ("Sent", "sent"), ("Archive", "archive"), ("Trash", "trash")]
        let boxes = try await store.upsert(
            mailboxes: folders.enumerated().map { offset, folder in
                MailboxWrite(
                    accountId: account.id, remoteId: Int64(index * 100 + offset + 1), name: folder.0, delimiter: ".",
                    displayName: folder.0, specialRole: folder.1, isSubscribed: true)
            }, accountId: account.id)
        let inbox = try #require(boxes.first { $0.specialRole == "inbox" })
        let subjects = ["Menu tasting", "Front desk rota", "The Dragonfly opening", "Coffee order", "Flour delivery"]
        let people = [("Sookie St. James", "sookie"), ("Michel Gerard", "michel"), ("Luke Danes", "luke")]
        let now = Int64(Date.now.timeIntervalSince1970)
        let ids = try await store.upsert(
            envelopes: (0..<messages).map { offset in
                let person = people[offset % people.count]
                let sentAt = now - Int64(offset) * 5_000
                var flags = MessageFlags()
                flags.isSeen = offset > 3
                return EnvelopeWrite(
                    remoteId: Int64(index * 1_000 + offset + 1), mailboxId: inbox.id, accountId: account.id,
                    sentAt: sentAt, syncedAt: sentAt, messageId: "<\(index)-\(offset)@example.invalid>",
                    threadRootId: "<\(index)-\(offset)@example.invalid>",
                    subject: subjects[offset % subjects.count],
                    previewText: "I moved the risotto to the second course.",
                    flags: flags, fromEmail: "\(person.1)@example.invalid", fromLabel: person.0,
                    addresses: [EnvelopeAddress(kind: .from, email: "\(person.1)@example.invalid", label: person.0)])
            })
        if index == 0 {
            inboxId = inbox.id
            messageIds = ids
            let text = (0..<120).map { "Line \($0): tell me what you think about the second course." }
            try await store.upsert(
                body: MessageBodyWrite(fetchedAt: now, plainBody: text.joined(separator: "\n")), for: ids[0])
        }
    }

    @MainActor
    private func addCalendars(_ loginId: Int64, index: Int, name: String) async throws {
        func calendar(
            _ title: String, _ color: String, _ position: Int, change: (inout CalendarRecord) -> Void = { _ in }
        ) async throws -> Int64 {
            var row = CalendarRecord(
                loginId: loginId, url: "/calendars/\(name)/\(title)/", displayName: title, color: color,
                position: position, fetchedAt: 0)
            change(&row)
            return try #require(try await store.upsert(calendar: row).id)
        }
        if index == 1 {
            let yale = try await calendar("Yale", "#00286D", 0)
            try await add("Seminar", to: yale, day: 0, from: 13, minutes: 90)
            try await add("Paper due", to: yale, day: 1)
            return
        }
        let inn = try await calendar("Dragonfly Inn", "#0082C9", 0)
        let home = try await calendar("Personal", "#E9A227", 1)
        let kitchen = try await calendar("Kitchen", "#46BA61", 2) {
            $0.sharedBy = "/principals/users/sookie/"
            $0.ownerName = "Sookie St. James"
        }
        _ = try await calendar("Old events", "#9750A4", 3) { $0.isEnabled = false }
        let desk = try await calendar("Front desk", "#C98879", 4) { $0.delegatorURL = "/principals/users/michel/" }
        _ = try await calendar("Public holidays", "#B6469D", 5) { $0.sourceURL = "https://example.invalid/h.ics" }

        let me = "mailto:\(name)@example.invalid"
        let sookie = "ATTENDEE;CN=Sookie St. James;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid"
        try await add("Stand-up", to: inn, day: -3, from: 9, minutes: 30, ["RRULE:FREQ=DAILY"])
        try await add(
            "Supplier meeting", to: inn, day: 0, from: 10, minutes: 90,
            [
                "LOCATION:Library", "DESCRIPTION:Bring the price list from last year.",
                "ORGANIZER;CN=Sookie St. James:mailto:sookie@example.invalid", sookie,
                "ATTENDEE;PARTSTAT=ACCEPTED:\(me)",
            ])
        try await add(
            "Wine list", to: inn, day: 0, from: 14, minutes: 60,
            ["ORGANIZER:mailto:sookie@example.invalid", sookie, "ATTENDEE;PARTSTAT=NEEDS-ACTION:\(me)"])
        try await add("Town meeting", to: home, day: 0, from: 19, minutes: 120, ["STATUS:TENTATIVE"])
        try await add("Movie night", to: home, day: 1, from: 20, minutes: 150, ["TRANSP:TRANSPARENT"])
        try await add("Winter fair", to: home, day: 0, days: 3)
        try await add("Tasting", to: kitchen, day: 2, from: 11, minutes: 120)
        try await add("Cancelled delivery", to: kitchen, day: -1, from: 8, minutes: 60, ["STATUS:CANCELLED"])
        try await add("Late shift", to: desk, day: -2, from: 16, minutes: 240)
    }

    /// An event `day` days from today, on the clock of this Mac.
    @MainActor
    private func add(
        _ title: String, to calendar: Int64, day: Int, from hour: Int, minutes: Int, _ lines: [String] = []
    ) async throws {
        let start = "\(Self.date(day))T\(String(format: "%02d", hour))0000"
        try await write(title, ["DTSTART:\(start)", "DURATION:PT\(minutes)M"] + lines, to: calendar)
    }

    @MainActor
    private func add(_ title: String, to calendar: Int64, day: Int, days: Int = 1) async throws {
        try await write(
            title, ["DTSTART;VALUE=DATE:\(Self.date(day))", "DTEND;VALUE=DATE:\(Self.date(day + days))"], to: calendar)
    }

    @MainActor
    private func write(_ title: String, _ lines: [String], to calendar: Int64) async throws {
        try await CalendarMirrorFixture.write(
            title.replacingOccurrences(of: " ", with: "-"), ["SUMMARY:\(title)"] + lines, component: "VEVENT",
            others: [],
            to: calendar, in: store, own: ["lorelai@example.invalid", "rory@example.invalid"])
    }

    @MainActor
    private static func date(_ offset: Int) -> String {
        let zone = TimeZone.current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let day = CivilDay(calendar.date(byAdding: .day, value: offset, to: .now) ?? .now, in: zone)
        return String(format: "%04d%02d%02d", day.year, day.month, day.day)
    }
}
