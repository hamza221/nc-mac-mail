// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore

/// What the four toggling actions will do to a set of messages, for their titles.
///
/// The rule is ``MessageActions``': an action clears its flag when every message has it, and
/// otherwise sets it on all of them. A mixed selection is therefore starred, and read "Star".
struct TriageToggles: Equatable {
    /// The rows it describes.
    let ids: Set<Int64>
    private(set) var isStarred: Bool
    private(set) var isRead: Bool
    private(set) var isImportant: Bool
    private(set) var isJunk: Bool

    /// Exactly what the actions read: Junk decides on the selected messages, the flags on every
    /// message of the selected threads. Nil when there are none.
    init?(ids: Set<Int64>, selected: [MessageRecord], expanded: [MessageRecord]) {
        guard !selected.isEmpty else { return nil }
        self.ids = ids
        isStarred = expanded.allSatisfy(\.isFlagged)
        isRead = expanded.allSatisfy(\.isSeen)
        isImportant = expanded.allSatisfy(\.isImportant)
        isJunk = selected.allSatisfy(\.isJunk)
    }

    /// What the rows alone can tell, for a menu that opens before the threads have been read.
    init?(rows: [MessageRow]) {
        guard !rows.isEmpty else { return nil }
        ids = Set(rows.map(\.id))
        isStarred = rows.allSatisfy(\.isFlagged)
        isRead = rows.allSatisfy { $0.isSeen && $0.threadUnreadCount == 0 }
        isImportant = rows.allSatisfy(\.isImportant)
        isJunk = false
    }

    /// The title that says what the action is about to do.
    func title(of action: TriageAction) -> String {
        switch action {
        case .star where isStarred: String(localized: "Unstar")
        case .unread where !isRead: String(localized: "Mark as Read")
        case .important where isImportant: String(localized: "Mark as Unimportant")
        case .junk where isJunk: String(localized: "Mark Not Junk")
        default: action.title
        }
    }
}
