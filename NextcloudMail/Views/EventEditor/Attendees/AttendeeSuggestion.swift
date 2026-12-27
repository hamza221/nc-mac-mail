// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync

/// A line under the field that people are typed into.
nonisolated struct AttendeeSuggestion: Identifiable, Hashable, Sendable {
    enum Choice: Hashable, Sendable {
        case person(EventInvitee)
        /// A contact group with its members, both known here.
        case group(name: String, members: [EventInvitee])
        /// A team, whose members' addresses only the server has.
        case team(remoteId: String, name: String)
        /// A user of the server who has no address. The server invites addresses only.
        case unreachable
    }

    let id: String
    let name: String
    /// Under the name; nil when it would say the same.
    let detail: String?
    let choice: Choice

    var canBeChosen: Bool { choice != .unreachable }
}

/// The merge of what this Mac and the server know, for one term: contacts and mail first
/// ([ADR-0072](../../../../docs/decisions/0072-local-first-autocomplete.md)), then teams, then users of
/// the server nobody here knew. Pure, so that the rule is tested without a store.
nonisolated enum AttendeeSuggestions {
    static let limit = 8

    /// - Parameter invited: who is on the event already, lowercased, the organiser included.
    static func merge(
        term: String, local: [RecipientSuggestion], teams: [TeamRecord] = [], users: [FoundPrincipal] = [],
        invited: Set<String>
    ) -> [AttendeeSuggestion] {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var seen = invited
        var result: [AttendeeSuggestion] = []
        for suggestion in local {
            if case .group(let id, let members) = suggestion.kind {
                let address = EventInvitee.address(ofContactGroup: suggestion.displayName)
                guard !seen.contains(address.lowercased()) else { continue }
                let people = members.map {
                    EventInvitee(email: $0.email, name: $0.label, group: "mailto:" + address)
                }
                result.append(
                    AttendeeSuggestion(
                        id: "group:\(id)", name: suggestion.displayName, detail: count(people.count),
                        choice: .group(name: suggestion.displayName, members: people)))
            } else if let email = suggestion.email, seen.insert(email.lowercased()).inserted {
                result.append(person(email, suggestion.label))
            }
        }
        let query = RecipientTerm(term)
        for team in teams
        where query.matches(emailLowercased: "", words: RecipientTerm.words(team.displayName))
            && !invited.contains(where: { $0.hasPrefix("circle+\(team.remoteId)@".lowercased()) })
        {
            result.append(
                AttendeeSuggestion(
                    id: "team:" + team.remoteId, name: team.displayName, detail: String(localized: "Team"),
                    choice: .team(remoteId: team.remoteId, name: team.displayName)))
        }
        for user in users {
            if let email = user.email, !email.isEmpty {
                if seen.insert(email.lowercased()).inserted { result.append(person(email, user.name)) }
            } else {
                result.append(
                    AttendeeSuggestion(
                        id: "user:" + user.userId, name: user.name ?? user.userId,
                        detail: String(localized: "Has no email address and cannot be invited"),
                        choice: .unreachable))
            }
        }
        // Those who cannot be chosen are there to explain, not to be in the way.
        let shown = Array((result.filter(\.canBeChosen) + result.filter { !$0.canBeChosen }).prefix(limit))
        // An address typed in full is always offered, first, where nobody has it.
        guard isAddress(term), !seen.contains(term.lowercased()) else { return shown }
        return [person(term, nil)] + shown.prefix(limit - 1)
    }

    /// Something that could be a whole address, and not the beginning of one.
    static func isAddress(_ text: String) -> Bool {
        guard ComposerAddress(email: text).isValid, let dot = text.lastIndex(of: "."), let at = text.lastIndex(of: "@")
        else { return false }
        return dot > text.index(after: at) && text.distance(from: dot, to: text.endIndex) > 2
    }

    private static func person(_ email: String, _ name: String?) -> AttendeeSuggestion {
        let name = name.flatMap { $0.isEmpty || $0.lowercased() == email.lowercased() ? nil : $0 }
        return AttendeeSuggestion(
            id: email.lowercased(), name: name ?? email, detail: name == nil ? nil : email,
            choice: .person(EventInvitee(email: email, name: name)))
    }

    static func count(_ members: Int) -> String {
        members == 1 ? String(localized: "1 member") : String(localized: "\(members) members")
    }
}
