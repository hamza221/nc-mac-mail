// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// What the number on a sidebar row counts, when it is not unread mail.
///
/// `NCNavigationItem` draws its count in an `NCCounterBubble` that always says "7 unread" and
/// takes no other label, so a row counting anything else says the count itself.
nonisolated enum SidebarCount: Equatable {
    case contacts(Int)
    case members(Int)
    case outgoingMessages(Int)
    case openInvitations(Int)

    /// The count with its noun; nil at zero, where the row draws no number either.
    var spoken: String? {
        switch self {
        case .contacts(let count), .members(let count), .outgoingMessages(let count), .openInvitations(let count):
            guard count > 0 else { return nil }
        }
        return switch self {
        case .contacts(1): String(localized: "1 contact")
        case .contacts(let count): String(localized: "\(count) contacts")
        case .members(1): String(localized: "1 member")
        case .members(let count): String(localized: "\(count) members")
        case .outgoingMessages(1): String(localized: "1 outgoing message")
        case .outgoingMessages(let count): String(localized: "\(count) outgoing messages")
        case .openInvitations(1): String(localized: "1 open invitation")
        case .openInvitations(let count): String(localized: "\(count) open invitations")
        }
    }
}

/// The states of a folder's row that are otherwise a glyph, a tooltip or a dimmer style.
nonisolated enum MailboxRowState {
    static var notSubscribed: String { String(localized: "Not subscribed") }

    /// Empty for an ordinary folder.
    static func spoken(isSubscribed: Bool, isShared: Bool, hasSyncFailure: Bool) -> String {
        var states: [String] = []
        if isShared { states.append(String(localized: "Shared folder")) }
        if !isSubscribed { states.append(notSubscribed) }
        if hasSyncFailure { states.append(String(localized: "Last sync failed")) }
        return states.joined(separator: ", ")
    }
}

extension View {
    /// One element per row, named by `title` alone, with the count as its value. Combining
    /// keeps the row's actions; the label replaces the bubble's "unread".
    func sidebarRowAccessibility(title: String, count: SidebarCount) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: count.spoken ?? ""))
    }
}
