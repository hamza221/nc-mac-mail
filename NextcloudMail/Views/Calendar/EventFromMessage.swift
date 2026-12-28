// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import SwiftUI

/// What a message fills in of an event
/// ([ADR-0218](../../../docs/decisions/0218-an-event-from-a-message-starts-in-the-editor.md)).
nonisolated enum MessageEventSeed {
    /// The subject without "Re:" and "Fwd:", in the spellings mail clients use.
    static func title(_ subject: String?) -> String {
        var text = (subject ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        while let range = text.range(
            of: #"^(re|fwd|fw|aw|wg|antw|tr|rép|rv)\s*(\[\d+\])?\s*:\s*"#,
            options: [.regularExpression, .caseInsensitive])
        {
            text.removeSubrange(range)
        }
        return text
    }

    /// The sender and the To recipients without the user. Nobody from a list or a no-reply address:
    /// saving the event sends each of them an email.
    static func people(from sender: Address?, to: [Address], own: Set<String>, isList: Bool) -> [EventSeed.Person] {
        guard !isList else { return [] }
        var seen = own
        return ([sender].compactMap(\.self) + to).compactMap { address in
            guard let email = address.email, !email.isEmpty, !isNoReply(email), seen.insert(email.lowercased()).inserted
            else { return nil }
            return EventSeed.Person(email: email, name: address.label.flatMap { $0.isEmpty || $0 == email ? nil : $0 })
        }
    }

    static func isNoReply(_ email: String) -> Bool {
        let local = email.lowercased().prefix { $0 != "@" }.filter(\.isLetter)
        return local.hasPrefix("noreply") || local.hasPrefix("donotreply")
    }

    /// - Parameters:
    ///   - isMeeting: "Reply with meeting", which starts with the opening of the message as its
    ///     description until the server's assistant has read the thread.
    ///   - range: where it was dropped. Nil: the date the text names, if that is still to come.
    static func seed(
        messageId: Int64, in store: MailStore, isMeeting: Bool = false, at range: CalendarGridRange? = nil,
        now: Date, timeZone: TimeZone
    ) async -> EventSeed? {
        guard let message = try? await store.message(id: messageId),
            let account = try? await store.account(id: message.accountId),
            let loginId = try? await store.login(for: account.identity)?.id
        else { return nil }
        let addresses = (try? await store.addresses(messageId: messageId)) ?? []
        let body = (try? await store.body(messageId: messageId))?.body
        func list(_ kind: AddressKind) -> [Address] {
            addresses.filter { $0.kind == kind }.map { Address(label: $0.label, email: $0.email) }
        }

        var seed = EventSeed()
        seed.title = title(message.subject)
        seed.loginId = loginId
        seed.messageId = messageId
        seed.attendees = people(
            from: list(.from).first ?? Address(label: message.fromLabel, email: message.fromEmail), to: list(.to),
            own: await store.ownAddresses(account: account, loginId: loginId),
            isList: body?.unsubscribeUrl != nil || body?.unsubscribeMailto != nil)
        if let range {
            (seed.start, seed.end, seed.isAllDay) = (range.start, range.end, range.isAllDay)
        } else {
            let sentAt = Date(timeIntervalSince1970: TimeInterval(message.sentAt))
            let finder = MessageDateFinder(sentAt: sentAt, now: now, timeZone: timeZone)
            let (html, plain, subject) = (body?.html, body?.plainBody, message.subject)
            let found = await Task.detached { finder.date(subject: subject, html: html, plain: plain) }.value
            if let found, found.interval.end > now {
                (seed.start, seed.end, seed.isAllDay) = (found.start, found.end, !found.hasTime)
            }
        }
        if isMeeting {
            seed.notes = CalendarPreview.text(MessageOwnText.text(html: body?.html, plain: body?.plainBody))
            seed.usesThreadSummary = true
        }
        return seed
    }
}

/// The `eventData` row: `{"summary", "description"}`, either possibly null.
nonisolated struct MeetingSuggestion: Equatable, Sendable {
    var summary: String?
    var description: String?

    init?(_ data: AnyJSON) {
        guard let fields = data.objectValue else { return nil }
        summary = fields["summary"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        description = fields["description"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        if summary == nil, description == nil { return nil }
    }
}

// MARK: - Opening the editor

extension CalendarShell {
    /// Without an editor, or a calendar to put it in, nothing offers to make an event.
    var canCreateEvents: Bool { editor != nil && catalog.hasCalendars }

    /// "Create event", from the menu and the date chip, and "Reply with meeting".
    func createEvent(from messageId: Int64, isMeeting: Bool = false) {
        Task { await openEditor(from: messageId, isMeeting: isMeeting) }
    }

    func openEditor(from messageId: Int64, isMeeting: Bool = false, at range: CalendarGridRange? = nil) async {
        guard let editor else { return }
        let seed = await MessageEventSeed.seed(
            messageId: messageId, in: store, isMeeting: isMeeting, at: range, now: .now, timeZone: clock.timeZone)
        if let seed { editor.edit(.new(seed)) }
    }

    /// "Schedule Meeting" with people, from a contact and from a message being written.
    ///
    /// - Parameter accountId: the mail account it is about, which decides whose calendars come first.
    func scheduleMeeting(with people: [EventSeed.Person], title: String = "", accountId: Int64?) {
        guard let editor else { return }
        Task { [store] in
            var seed = EventSeed()
            seed.title = title
            seed.attendees = people
            seed.loginId = await PeopleLogin.resolve(store: store, accountId: accountId)?.loginId
            editor.edit(.new(seed))
        }
    }
}

/// "Schedule Meeting" in the composer's … menu.
struct ComposerMeetingButton: View {
    let model: ComposerModel

    @Environment(AppSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if session.calendar.canCreateEvents {
            Button("Schedule Meeting") {
                let people = (model.to + model.cc).map { address in
                    EventSeed.Person(email: address.email, name: address.label)
                }
                session.calendar.scheduleMeeting(
                    with: people, title: MessageEventSeed.title(model.subject), accountId: model.accountId)
                // The editor is there, and the composer in front of it.
                MainWindow.bringForward(openWindow)
            }
            Divider()
        }
    }
}
