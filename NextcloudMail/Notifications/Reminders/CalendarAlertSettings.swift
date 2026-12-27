// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Observation

/// What the user chose about reminders and about banners during meetings.
///
/// Kept on this Mac and never sent anywhere: they are about this Mac's Notification Centre. The
/// controls are on Settings' Calendar page; ``CalendarReminders`` and ``MeetingQuiet`` follow a change at once.
@MainActor
@Observable
final class CalendarAlertSettings {
    nonisolated static let snoozeChoices = [5, 10, 15, 30, 60]

    /// Whether events ring on this Mac.
    var showsReminders: Bool {
        didSet { defaults.set(showsReminders, forKey: Key.reminders) }
    }
    /// How long Snooze waits: one of ``snoozeChoices``.
    var snoozeMinutes: Int {
        didSet { defaults.set(snoozeMinutes, forKey: Key.snooze) }
    }
    /// Whether banners for new mail wait until the running event ends.
    var isQuietDuringMeetings: Bool {
        didSet { defaults.set(isQuietDuringMeetings, forKey: Key.quiet) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let reminders = "calendar.reminders.enabled"
        static let snooze = "calendar.reminders.snoozeMinutes"
        static let quiet = "calendar.quietDuringMeetings"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showsReminders = defaults.object(forKey: Key.reminders) as? Bool ?? true
        let minutes = defaults.integer(forKey: Key.snooze)
        snoozeMinutes = Self.snoozeChoices.contains(minutes) ? minutes : 10
        isQuietDuringMeetings = defaults.bool(forKey: Key.quiet)
    }
}
