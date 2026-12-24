// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

nonisolated extension EventReminder.LateReply {
    /// A mail account a login has.
    struct Account: Hashable, Sendable {
        var id: Int64
        var address: String
    }

    /// A message to everybody on the event but the user. Nil when that is nobody, or there is no
    /// account to write from.
    ///
    /// The addresses are the organiser's words. Each one is checked and escaped on its own, so none
    /// can bring a field or a second recipient into the message. The body is ours alone.
    init?(_ component: ICalComponent, own: Set<String>, accounts: [Account]) {
        let event = ICalEvent(component: component)
        let people = [event.organizer].compactMap(\.self) + event.attendees
        var seen = own
        var recipients: [String] = []
        for person in people {
            let kind = person.property.parameter("CUTYPE")?.values.first?.uppercased()
            guard let email = person.email, kind != "ROOM", kind != "RESOURCE", Self.isPlain(email),
                seen.insert(email.lowercased()).inserted
            else { continue }
            recipients.append(person.commonName.flatMap(Self.plainName).map { "\($0) <\(email)>" } ?? email)
        }
        let invited = Set(people.compactMap(\.email)).intersection(own)
        let account = accounts.first { invited.contains($0.address.lowercased()) } ?? accounts.first
        guard !recipients.isEmpty, let account else { return nil }

        let title = event.summary?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
        let subject = SubjectPrefix.reply(title.isEmpty ? String(localized: "Untitled event") : title)
        let body = String(localized: "I am running late and will join as soon as I can.")
        let to = recipients.compactMap(Self.escape).joined(separator: ",")
        guard let subject = Self.escape(subject), let body = Self.escape(body),
            let url = URL(string: "mailto:\(to)?subject=\(subject)&body=\(body)")
        else { return nil }
        self.init(accountId: account.id, mailto: url)
    }

    private static func isPlain(_ email: String) -> Bool {
        email.utf8.count <= 254 && ComposerAddress(email: email).isValid
            && !email.contains { "\",;:()[]\\?&%".contains($0) }
    }

    /// A name that needs no quoting. Any other is left out: the address is enough.
    private static func plainName(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.count <= 100,
            name.allSatisfy({ $0.isLetter || $0.isNumber || " .-’'".contains($0) })
        else { return nil }
        return name
    }

    private static func escape(_ text: String) -> String? {
        text.addingPercentEncoding(withAllowedCharacters: unreserved)
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
