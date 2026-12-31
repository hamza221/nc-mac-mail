// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import OSLog

/// Turns a ``SystemLink`` into what the user sees: a composer, or a row selected in the main
/// window. It only reads the mirror; nothing here reaches the network.
///
/// Selecting a message is the sidebar's mailbox, then the list's selection — the same two
/// writes a click makes. A new mailbox makes the list clear its selection when it starts
/// showing that mailbox (`MessageListStore.show`), so the row is selected only once the
/// list reports the mailbox as its source, or after ``settle`` if it never does (the window
/// is closed): the selection is then simply what the next window opens on.
@MainActor
final class SystemRouter {
    private let store: MailStore
    private let navigation: NavigationState
    private let openComposer: @MainActor (ComposeRequest) -> Void
    /// The message on its own, for when there is no main window to select it in.
    private let openMessageWindow: @MainActor (Int64) -> Void
    private let settle: Duration

    /// The main window's list and contacts models, attached by `.systemRouting`. Weak: the
    /// window owns them.
    weak var messageList: MessageListStore?
    weak var contacts: ContactsBrowser?
    /// The calendars, the full view and the event editor.
    weak var calendar: CalendarShell?
    /// A calendar window, for when there is no main window to show the calendar in.
    var openCalendarWindow: @MainActor (CalendarWindowRequest) -> Void = { _ in }
    /// The window that reviews a calendar file or a subscription.
    var openIntake: @MainActor (CalendarIntake) -> Void = { _ in }
    /// The window that reviews files with contacts.
    var openContactFiles: @MainActor (ContactFiles) -> Void = { _ in }
    var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    var activate: @MainActor () -> Void = { NSApp?.activate() }
    var now: @MainActor () -> Date = { .now }
    var sharedInbox: URL? = SharedInbox.inboxURL

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "system")

    init(
        store: MailStore,
        navigation: NavigationState,
        openComposer: @escaping @MainActor (ComposeRequest) -> Void,
        openMessageWindow: @escaping @MainActor (Int64) -> Void,
        settle: Duration = .seconds(2)
    ) {
        self.store = store
        self.navigation = navigation
        self.openComposer = openComposer
        self.openMessageWindow = openMessageWindow
        self.settle = settle
    }

    /// What a link resolved to, for the log and the tests.
    enum Outcome: Equatable {
        case composer(ComposeRequest)
        case message(Int64)
        case contact(Int64)
        /// The full calendar on the event's day, and which occurrence it is.
        case event(objectId: Int64, recurrenceID: String)
        case editor(EventEditorRequest)
        case intake(CalendarIntake)
        case contactFiles(ContactFiles)
        case browser(URL)
        case notFound
    }

    @discardableResult
    func handle(_ link: SystemLink) async -> Outcome {
        switch link {
        case .compose(let mailto):
            let request = ComposeRequest.new(accountId: nil, mailto: mailto)
            openComposer(request)
            return .composer(request)
        case .shared(let itemId):
            let request = ComposeRequest.shared(inboxItemId: itemId)
            openComposer(request)
            return .composer(request)
        case .openMessageId(let header):
            guard let message = try? await store.messages(messageIdHeader: header).first else {
                Self.logger.info("direct link names no mirrored message")
                return .notFound
            }
            await select(message)
            return .message(message.id)
        case .message(let id):
            guard let message = try? await store.message(id: id) else { return .notFound }
            await select(message)
            return .message(id)
        case .contact(let id):
            guard await selectContact(id) else { return .notFound }
            return .contact(id)
        case .composeFrom(let accountId, let mailto):
            let request = ComposeRequest.new(accountId: accountId, mailto: mailto)
            openComposer(request)
            return .composer(request)
        case .event(let id, let recurrenceID):
            guard let object = try? await store.calendarObject(id: id), isSignedIn(object) else { return .notFound }
            return await show(object, recurrenceID.map(EventLocator.Wanted.recurrence) ?? .next)
        case .webEvent(let link):
            guard let object = await object(of: link) else {
                openURL(link.url)
                return .browser(link.url)
            }
            return await show(object, link.recurrence.map(EventLocator.Wanted.start) ?? .next)
        case .calendarFile(let url):
            return intake(.file(url, isTemporary: false))
        case .contactFiles(let urls):
            let files = ContactFiles(urls: urls)
            activate()
            openContactFiles(files)
            return .contactFiles(files)
        case .subscribe(let url):
            return intake(.subscription(url))
        case .newEvent(let text):
            return edit(EventSeed(text, calendar: calendar?.clock.calendar ?? .current))
        case .sharedEvent(let itemId):
            return await sharedEvent(itemId)
        }
    }

    // MARK: - Events

    /// Whether a link in a message opens here rather than in the browser. The answer is needed at
    /// once, so it is about the server; an event this Mac does not have goes to the browser later.
    func takes(_ url: URL) -> SystemLink? {
        switch SystemLink(url: url) {
        case .webEvent(let link):
            servers().contains { link.isOn(server: $0.server) } ? .webEvent(link) : nil
        case .subscribe(let url): .subscribe(url)
        default: nil
        }
    }

    /// The signed-in logins that have calendars, with their server's address.
    private func servers() -> [(login: CalendarLogin, server: String)] {
        (calendar?.catalog.logins ?? []).compactMap { login in
            // `AccountSession.identifier`: the address, `#`, the login name.
            let ending = "#" + login.loginName
            return login.id.hasSuffix(ending) ? (login, String(login.id.dropLast(ending.count))) : nil
        }
    }

    private func isSignedIn(_ object: CalendarObjectRecord) -> Bool {
        calendar?.catalog.logins.contains { $0.calendars.contains { $0.id == object.calendarId } } ?? false
    }

    private func object(of link: WebEventLink) async -> CalendarObjectRecord? {
        for (login, server) in servers() where link.isOn(server: server) {
            guard let loginId = login.calendars.first?.loginId else { continue }
            switch link.target {
            case .uid(let uid):
                if let object = try? await store.calendarObjects(uid: uid, loginId: loginId).first { return object }
            case .path(let path):
                if let object = await object(at: path, loginId: loginId) { return object }
            }
        }
        return nil
    }

    /// Paths are compared decoded: a link and a multistatus escape them differently.
    private func object(at path: String, loginId: Int64) async -> CalendarObjectRecord? {
        func parts(_ path: String) -> [String] {
            path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        }
        let wanted = parts(path)
        guard wanted.count >= 3, let calendars = try? await store.calendars(loginId: loginId) else { return nil }
        let (owner, name) = (wanted[wanted.count - 3], wanted[wanted.count - 2])
        // Somebody else's link to their calendar. Shared to this login it has another name.
        let shared = "\(name)_shared_by_\(owner)"
        let found =
            calendars.first { parts(URL(string: $0.url)?.path(percentEncoded: true) ?? "") == wanted.dropLast() }
            ?? calendars.first { parts($0.url).last == shared }
        guard let calendarId = found?.id,
            let hrefs = try? await store.calendarObjectETags(calendarId: calendarId).keys,
            let href = hrefs.first(where: { parts($0).last == wanted.last })
        else { return nil }
        return try? await store.calendarObject(calendarId: calendarId, href: href)
    }

    /// The full calendar on the day, then the event as if it had been clicked: in the editor, or
    /// selected in the grid while there is none.
    private func show(_ object: CalendarObjectRecord, _ wanted: EventLocator.Wanted) async -> Outcome {
        guard let calendar else { return .notFound }
        let (now, zone) = (now(), calendar.clock.timeZone)
        let found = await Task.detached(priority: .userInitiated) {
            EventLocator.find(wanted, in: object, now: now, timeZone: zone)
        }.value
        guard let found else { return .notFound }
        activate()
        let day = calendar.clock.day(of: found.start)
        if messageList == nil {
            openCalendarWindow(CalendarWindowRequest(day: day, mode: nil))
        } else {
            calendar.view.selection = nil
            calendar.view.show(day)
            navigation.setShowingCalendar(true)
        }
        if let editor = calendar.editor {
            editor.edit(.existing(objectId: object.id, recurrenceID: found.recurrenceID))
        } else if messageList != nil {
            // The grid opens what is selected while it is there, not what already was.
            try? await Task.sleep(for: .milliseconds(200))
            calendar.view.selection = await gridItem(object, found, in: calendar).map(CalendarGridSelection.item)
        }
        return .event(objectId: object.id, recurrenceID: found.recurrenceID.rawValue)
    }

    private func gridItem(
        _ object: CalendarObjectRecord, _ found: EventLocator.Found, in calendar: CalendarShell
    ) async -> CalendarGridItem.ID? {
        let query = CalendarEventsQuery(
            interval: DateInterval(start: found.start, duration: 1), timeZone: calendar.clock.timeZone,
            logins: calendar.catalog.logins)
        return await CalendarExpander().snapshot(of: [object], for: query)?.entries
            .first { $0.value.event.recurrenceID == found.recurrenceID }?.key
    }

    private func intake(_ intake: CalendarIntake) -> Outcome {
        activate()
        openIntake(intake)
        return .intake(intake)
    }

    /// There is one editor, and nothing is created here (ADR-0148).
    private func edit(_ seed: EventSeed) -> Outcome {
        guard let editor = calendar?.editor else { return .notFound }
        activate()
        editor.edit(.new(seed))
        return .editor(.new(seed))
    }

    /// What the extension for events left: a calendar file is reviewed, anything else is a new event.
    private func sharedEvent(_ itemId: String) async -> Outcome {
        guard let inbox = sharedInbox else { return .notFound }
        // Without an editor the user still gets what they shared, in a message.
        let isFile = SharedInbox.holdsCalendarFile(itemId: itemId, inbox: inbox)
        guard calendar?.editor != nil || isFile else { return await handle(.shared(inboxItemId: itemId)) }
        guard let item = SharedInbox.take(itemId: itemId, inbox: inbox) else { return .notFound }
        let files = item.stagedFiles.map { (name: $0.name, url: URL(fileURLWithPath: $0.path)) }
        var outcome = Outcome.notFound
        for file in files where SystemLink.calendarFileExtensions.contains(file.url.pathExtension.lowercased()) {
            outcome = intake(.file(file.url, isTemporary: true))
        }
        guard outcome == .notFound else { return outcome }
        var text = EventText(title: item.subject, text: item.text, urls: item.urls)
        if let file = files.first {
            let read = EventText(file: file.url)
            text.title = text.title ?? read.title
            text.text = text.text ?? read.text
        }
        for file in files { AttachmentStaging.discard(path: file.url.path) }
        return edit(EventSeed(text, calendar: calendar?.clock.calendar ?? .current))
    }

    // MARK: - Messages and contacts

    private func select(_ message: MessageRecord) async {
        NSApp?.activate()
        guard let list = messageList else {
            openMessageWindow(message.id)
            return
        }
        navigation.select(.mailbox(message.mailboxId))
        await waitUntil { list.source?.mailboxId == message.mailboxId }
        list.selection = [message.id]
        // The list layout has no detail column: there the message opens in place.
        list.openedMessageId = message.id
    }

    /// The contact's address book in its login's Contacts section, then the row.
    private func selectContact(_ id: Int64) async -> Bool {
        guard let contact = try? await store.contact(id: id), !contact.isGroup,
            let logins = try? await store.logins()
        else { return false }
        for login in logins {
            guard let loginId = login.id,
                let books = try? await store.addressBooks(loginId: loginId),
                books.contains(where: { $0.id == contact.addressBookId })
            else { continue }
            NSApp?.activate()
            let sessionId = AccountSession.identifier(server: login.serverURL, loginName: login.loginName)
            let target = SidebarSelection.contacts(sessionId: sessionId, scope: .addressBook(contact.addressBookId))
            let changed = navigation.selection != target
            navigation.select(target)
            // The list clears its selection on a new scope, in `onChange` after the next
            // render; there is no model state to wait on, so this waits a render or two.
            if changed, contacts != nil { try? await Task.sleep(for: .milliseconds(200)) }
            contacts?.reveal(id)
            return true
        }
        return false
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: settle)
        while !condition(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
