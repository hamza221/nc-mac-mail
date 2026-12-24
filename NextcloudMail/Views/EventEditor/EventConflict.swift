// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailSync

/// Two versions of an event, for the user to choose from.
nonisolated struct EventConflict: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// It got another time while it was open here (`CalendarWriteError.changedSinceOpened`).
        case changed
        /// It was deleted while it was open here.
        case deleted
        /// An earlier edit waits in the queue for a decision (ADR-0198).
        case waiting(Int64, loginId: Int64)
    }

    var kind: Kind
    /// Why the queue stopped, for ``Kind/waiting(_:loginId:)``.
    var reason: CalendarConflict.Reason?
    /// Nil: deleted here.
    var mine: EventDraft?
    /// Nil: not on the server.
    var theirs: EventDraft?

    struct Difference: Identifiable, Equatable, Sendable {
        var id: String { label }
        let label: String
        let mine: String
        let theirs: String
    }

    /// The fields the two do not agree about, in the editor's order.
    func differences(_ text: EventEditorText) -> [Difference] {
        guard let mine, let theirs else { return [] }
        func row(_ label: String, _ one: String, _ other: String) -> Difference? {
            let none = String(localized: "None")
            return one == other
                ? nil
                : Difference(label: label, mine: one.isEmpty ? none : one, theirs: other.isEmpty ? none : other)
        }
        return [
            row(String(localized: "Title"), mine.title, theirs.title),
            row(String(localized: "Time"), text.when(mine.times), text.when(theirs.times)),
            row(
                String(localized: "Repeat"), text.repetition.summary(mine.repetition),
                text.repetition.summary(theirs.repetition)),
            row(String(localized: "Location"), mine.location, theirs.location),
            row(String(localized: "Description"), mine.notes, theirs.notes),
        ].compactMap(\.self)
    }

    var title: String {
        switch (kind, reason) {
        case (.deleted, _), (_, .deleted): String(localized: "This event was deleted in the calendar.")
        case (_, .refused): String(localized: "The server did not take your change to this event.")
        case (_, .duplicate): String(localized: "The calendar has this event already.")
        default: String(localized: "This event was also changed somewhere else.")
        }
    }

    var keepMineTitle: String {
        switch (kind, reason) {
        case (.deleted, _), (_, .deleted): String(localized: "Create It Again")
        case (_, .refused): String(localized: "Try Again")
        default: String(localized: "Keep Mine")
        }
    }

    var useTheirsTitle: String {
        switch (kind, reason) {
        case (.deleted, _): String(localized: "Close")
        case (_, .refused), (_, .deleted): String(localized: "Discard Mine")
        default: String(localized: "Use the Other")
        }
    }
}

/// The link from an event to the message it was made from.
nonisolated enum EventMessageLink {
    /// `ncmail://open/…` as the web Mail app's page for the same message.
    static func web(for link: String, server: URL) -> URL? {
        guard case .openMessageId(let header)? = URL(string: link).flatMap(SystemLink.init(url:)) else { return nil }
        // The same spelling as in `ncmail:`, so that a slash in the id stays in it.
        let id = SystemLink.openMessageId(header).url?.path(percentEncoded: true) ?? ""
        return URL(string: server.appending(path: "index.php/apps/mail/open").absoluteString + id)
    }

    /// Either spelling, as a link this app opens.
    static func link(from text: String) -> SystemLink? {
        guard let url = URL(string: text) else { return nil }
        if let link = SystemLink(url: url) {
            if case .openMessageId = link { return link }
            return nil
        }
        let marker = "/apps/mail/open/"
        guard let range = url.path(percentEncoded: true).range(of: marker) else { return nil }
        let id = url.path(percentEncoded: true)[range.upperBound...]
        return id.removingPercentEncoding.flatMap { $0.isEmpty ? nil : .openMessageId($0) }
    }
}
