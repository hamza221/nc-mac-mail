// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// One collapsed message of the conversation (§5.2): avatar, sender, the preview or
/// "Encrypted message", its own subject when it says something the thread's does not, and
/// the date. Clicking expands it in place; it does not change the list's selection
/// ([ADR-0085](../../../docs/decisions/0085-thread-mode-expands-one-message-at-a-time.md)).
struct ThreadEnvelopeRow: View {
    let row: MessageRow
    let threadSubject: String?
    let mailbox: ThreadMailboxBadge?
    let toggle: () -> Void

    @Environment(\.ncTheme) private var theme

    private var address: Address { Address(label: row.senderName, email: row.senderEmail) }
    private var sender: String {
        address.displayName.isEmpty ? String(localized: "Unknown sender") : address.displayName
    }
    /// The line has room for the name only, and the name is the sender's to choose, so the
    /// address rides along in the tooltip and the VoiceOver label.
    private var senderNameAndAddress: String {
        address.displayName.isEmpty ? sender : address.nameAndAddress
    }

    private var subtitle: String {
        let preview = row.isEncrypted ? String(localized: "Encrypted message") : (row.previewText ?? "")
        guard ThreadSubject.differs(row.subject, from: threadSubject), let subject = row.subject else { return preview }
        return preview.isEmpty ? subject : "\(subject) — \(preview)"
    }

    private var sentAt: Date { Date(timeIntervalSince1970: TimeInterval(row.sentAt)) }

    var body: some View {
        Button(action: toggle) {
            NCListItem(
                sender,
                subtitle: subtitle,
                leading: {
                    HStack(spacing: theme.metrics.spacing.tight) {
                        if let mailbox { ThreadMailboxIcon(badge: mailbox) }
                        NCAvatar(displayName: sender, user: row.senderEmail, size: .small, label: .decorative)
                    }
                },
                details: {
                    NCListItemDetails(date: sentAt)
                }
            )
            .fontWeight(row.isSeen ? .regular : .semibold)
            .padding(.horizontal, theme.metrics.spacing.loose)
            .contentShape(Rectangle())
            .help(Text(verbatim: "\(senderNameAndAddress)\n\(sentAt.formatted(date: .complete, time: .standard))"))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: spokenDescription))
        .accessibilityValue(Text("Collapsed"))
        .accessibilityHint(Text("Expands this message"))
    }

    /// "Unread, from Sookie St. James <sookie@dragonfly.example>, See you Friday, 3 Oct 2026
    /// at 10:12, in Inbox." One person's messages in a thread differ in everything but the
    /// name. The row's own label replaces its children's, so the icon's mailbox name rides here.
    var spokenDescription: String {
        var parts: [String] = []
        if !row.isSeen { parts.append(String(localized: "Unread")) }
        parts.append(String(localized: "from \(senderNameAndAddress)"))
        if !subtitle.isEmpty {
            parts.append(subtitle)
        } else if let subject = row.subject, !subject.isEmpty {
            // Nothing drawn under the sender, but "no preview" is not a description.
            parts.append(subject)
        } else {
            parts.append(String(localized: "No subject"))
        }
        parts.append(sentAt.formatted(date: .abbreviated, time: .shortened))
        if let mailbox { parts.append(String(localized: "in \(mailbox.name)")) }
        return parts.joined(separator: ", ")
    }
}

/// The two controls that fold and unfold one message of the thread: its collapsed row, and
/// the button in its expanded header. Only one of them exists at a time.
nonisolated enum ThreadDisclosure: Hashable {
    case expand(Int64)
    case collapse(Int64)

    /// The control that takes this one's place once it has been pressed.
    var counterpart: Self {
        switch self {
        case .expand(let id): .collapse(id)
        case .collapse(let id): .expand(id)
        }
    }
}

/// The control waiting to appear and be focused, and the kinds of focus its counterpart had
/// when it was pressed. A click moves neither.
struct PendingDisclosureFocus: Equatable {
    let control: ThreadDisclosure
    let keyboard: Bool
    let voiceOver: Bool

    /// Nil when the pressed control was not focused, which leaves nothing to preserve.
    init?(pressed: ThreadDisclosure, keyboardFocus: ThreadDisclosure?, voiceOverFocus: ThreadDisclosure?) {
        guard keyboardFocus == pressed || voiceOverFocus == pressed else { return nil }
        control = pressed.counterpart
        keyboard = keyboardFocus == pressed
        voiceOver = voiceOverFocus == pressed
    }
}

/// Ties a disclosure control to the pane's focus state, and tells the pane when the control
/// is on screen. The expanded header appears only after the mirror is read, so the pane
/// cannot move focus to it at the moment of the press.
struct ThreadDisclosureFocus: ViewModifier {
    let control: ThreadDisclosure
    let keyboard: FocusState<ThreadDisclosure?>.Binding
    let voiceOver: AccessibilityFocusState<ThreadDisclosure?>.Binding
    let appeared: (ThreadDisclosure) -> Void

    func body(content: Content) -> some View {
        content
            .focused(keyboard, equals: control)
            .accessibilityFocused(voiceOver, equals: control)
            .task(id: control) { appeared(control) }
    }
}

/// The mailbox a thread message lives in, named in its tooltip and to VoiceOver, as the
/// web's chip names it in `title` and `aria-label` (nextcloud/mail#13486).
struct ThreadMailboxIcon: View {
    let badge: ThreadMailboxBadge

    var body: some View {
        badge.symbol.view(size: .small, label: .content(badge.name))
            .foregroundStyle(.secondary)
            .help(Text(verbatim: badge.name))
    }
}
