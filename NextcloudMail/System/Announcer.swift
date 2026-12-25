// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// Speaks a change that happens away from the focused element.
///
/// A banner, an inline error or a moving highlight is silent to VoiceOver unless the app says
/// so: neither inserting a view nor `.updatesFrequently` requests an announcement. Call it once
/// from the event that caused the change, never from a view body.
@MainActor
enum Announcer {
    /// - Parameter urgent: interrupts current speech. For failures and expired actions, not
    ///   for progress or for a highlight the user is moving.
    static func announce(_ message: String, urgent: Bool = false) {
        guard !message.isEmpty else { return }
        var text = AttributedString(message)
        text.accessibilitySpeechAnnouncementPriority = urgent ? .high : .default
        AccessibilityNotification.Announcement(text).post()
    }
}
