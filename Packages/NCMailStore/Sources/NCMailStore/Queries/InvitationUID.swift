// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The UID that ties a message to its event, read out of the server's `scheduling` array.
///
/// The one function behind `message.invitationUID`, for a new body and for the migration that
/// fills the bodies already mirrored.
enum InvitationUID {
    /// The first UID among the message's iMIP objects, or nil when it carries none that parses.
    ///
    /// The first and not all of them: an iMIP message is about one event, and a series with its
    /// overrides shares one UID.
    static func first(in schedulingJSON: String?) -> String? {
        guard let schedulingJSON, schedulingJSON != "[]",
            let entries = try? JSONDecoder().decode([AnyJSON].self, from: Data(schedulingJSON.utf8))
        else { return nil }
        for entry in entries {
            guard let contents = entry.objectValue?["contents"]?.stringValue,
                let calendar = try? ICalendar.parse(contents),
                let uid = calendar.events.first?.uid ?? calendar.todos.first?.uid, !uid.isEmpty
            else { continue }
            return uid
        }
        return nil
    }
}
