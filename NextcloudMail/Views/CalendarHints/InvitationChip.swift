// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NextcloudUI
import SwiftUI

/// What a row of the message list says about the invitation in it.
nonisolated struct InvitationChip: Equatable, Sendable {
    enum Answer: Equatable, Sendable { case needed, accepted, tentative, declined, cancelled }

    let answer: Answer
    /// The next time it happens.
    let date: EventDate
    /// What the user has then. Empty also while that is not known: "free" is never said here.
    var clashes: [CalendarClash] = []

    /// Nil when there is nothing to say: it is over, or not the user's to answer.
    init?(_ reading: InvitationReading, now: Date) {
        guard let next = reading.dates.first, next.end > now else { return nil }
        switch reading.state {
        case .invited, .answered(.needsAction): answer = .needed
        case .answered(.accepted): answer = .accepted
        case .answered(.tentative): answer = .tentative
        case .answered(.declined): answer = .declined
        case .cancelled: answer = .cancelled
        default: return nil
        }
        date = next
    }

    var canAnswer: Bool { answer != .cancelled }
    var isClash: Bool { answer == .needed && !clashes.isEmpty }

    /// "Needs answer", or what is in the way of one.
    var status: String {
        switch answer {
        case .needed: clashes.isEmpty ? String(localized: "Needs answer") : ClashText.overlaps(clashes)
        case .accepted: String(localized: "Accepted")
        case .tentative: String(localized: "Maybe")
        case .declined: String(localized: "Declined")
        case .cancelled: String(localized: "Cancelled")
        }
    }

    /// With the titles in it, for the tooltip and VoiceOver.
    func text(_ when: EventWhen) -> String { text(when, status) }

    /// For the row, which has no room for a title: a chip that is too long loses its middle.
    func shortText(_ when: EventWhen) -> String {
        text(when, isClash ? String(localized: "Overlaps") : status)
    }

    private func text(_ when: EventWhen, _ status: String) -> String {
        // The title in it may be written in the other direction.
        "\(when.moment(date.start, hasTime: !date.isAllDay)) · \u{2068}\(status)\u{2069}"
    }
}

/// "▦ Thu 14 Jan, 10:00 · Needs answer".
struct InvitationChipView: View {
    let text: String
    let isClash: Bool

    var body: some View {
        NCChip(text, role: isClash ? .warning : .neutral) {
            (isClash ? MailSymbol.warning : .calendar).view(size: .small, label: .decorative)
        }
    }
}
