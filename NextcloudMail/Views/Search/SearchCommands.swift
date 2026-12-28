// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// ⌘F and ⌘⇧F, in the menu bar.
///
/// In `Commands` and not in a `.keyboardShortcut` on a hidden button, because
/// [ux-spec.md](../../../docs/product/ux-spec.md#keyboard) says so and the reason is sound: a
/// shortcut that exists only as a modifier is undiscoverable, and the menu is where people
/// look for one they have forgotten.
///
/// Both items act on ``SearchModel`` rather than on the field, which is what lets a command
/// built outside the window move a caret inside it.
struct SearchCommands: Commands {
    let model: SearchModel
    /// The field is mail's: behind the full calendar there is nowhere for the caret to go.
    let navigation: NavigationState
    /// `⌘F` is the calendar's field while one is in front.
    let commands: CalendarCommandCenter

    var body: some Commands {
        // `.textEditing` is where Find lives in a macOS menu bar, so ⌘F appears under Edit
        // next to the rest of the finding, rather than in a menu of our own invention.
        CommandGroup(after: .textEditing) {
            Button(commands.calendar == nil ? TriageAction.search.title : String(localized: "Search Calendar")) {
                // Asked when it is pressed: the item may be older than what is showing (ADR-0202).
                if let calendar = commands.calendar {
                    calendar.requestSearch()
                } else if !navigation.isShowingCalendar {
                    model.requestFocus()
                }
            }
            .commandShortcut(.triage(.search))
            .accessibilityLabel(
                Text(commands.calendar == nil ? "Search mail in this mailbox" : "Search events in the calendar")
            )
            .disabled(commands.calendar == nil && navigation.isShowingCalendar)
            Button(TriageAction.searchAllMail.title) { model.searchAllMail() }
                .commandShortcut(.triage(.searchAllMail))
                .accessibilityLabel(Text("Search mail in every mailbox and account"))
                .disabled(commands.calendar != nil || navigation.isShowingCalendar)
        }
    }
}
