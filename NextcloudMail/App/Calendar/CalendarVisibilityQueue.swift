// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailSync

/// Shows or hides a calendar through its login's queue, so it works offline and the web client
/// follows (ADR-0141).
nonisolated struct CalendarVisibilityQueue: CalendarVisibilityWriting {
    enum Failure: Error {
        /// The login signed out while its calendars were still on screen.
        case signedOut
    }

    let engine: AccountEngine

    func setShown(_ isShown: Bool, calendar: CalendarInfo, sessionId: String) async throws {
        guard let queue = await engine.loginQueue(sessionId: sessionId) else { throw Failure.signedOut }
        try await queue.calendar.update(calendarId: calendar.id, CalendarChange(isEnabled: isShown))
    }
}
