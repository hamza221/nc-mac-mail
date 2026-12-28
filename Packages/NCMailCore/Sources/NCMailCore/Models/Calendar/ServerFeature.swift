// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// Something the calendar or contacts can do only on some servers.
///
/// The table is `docs/reference/server-features.md`: a version enters it after the code was
/// read in that published release. Plain CalDAV and CardDAV are not here, because every server has them.
///
/// The raw values are stored in ``ServerSnapshot/refused``; do not rename one.
public enum ServerFeature: String, Sendable, Hashable, CaseIterable {
    /// The "is away" line of an attendee.
    case absence
    /// Sharing a calendar with someone on another server.
    case federatedCalendarSharing
    /// Default reminders per calendar.
    case defaultCalendarAlarms
    /// Choosing the calendar for invitations.
    case defaultInvitationCalendar
    /// The switch that lets attendees forward an invitation.
    case invitationForwarding
    case delegation
    /// Switching off the reminders of a whole calendar.
    case mutedCalendars
    /// Dates before 1970 and after 2037.
    case extendedDateRange
    case appointments
    case proposals
    /// Saving view settings in the Calendar app.
    case savedSettings
    /// The Calendar app's link to an event, which opens it for everybody who has it.
    case eventLinks
    /// The page and the embedded view of a published calendar.
    case publicCalendarPages
    /// The server sending the link of a published calendar by email.
    case publicLinkEmail
    case talk
    /// Making a new conversation, which an administrator can reserve for some groups.
    case talkRoomCreation
    /// Teams as attendees and sharees.
    case teams
    case openInTasks
    case openInDeck
    /// The files, conversations and boards that belong to a team.
    case teamResources
    case teamPicture
    /// The server's weekly job that takes contact pictures from social networks.
    case socialPictureSetting
    /// Inviting people on other servers. The list says 403 where an administrator left it off, so
    /// this only says whether asking makes sense.
    case externalInvitations
    /// Making a collective for a team.
    case collectives
    /// Making a calendar for a team, which the web offers with its Calendar app only.
    case teamCalendar
    /// Keeping a team from the other servers of a global scale.
    case localTeam
    /// Talk conversations, calendar events and Deck cards shared with a user. The app that knows them has
    /// neither a capability nor a navigation entry, so this only says whether asking makes sense.
    case relatedItems

    /// Whether to show it. With no snapshot yet only plain DAV shows, so the answer is no.
    public func isAvailable(on snapshot: ServerSnapshot?) -> Bool {
        guard let snapshot, !snapshot.refused.contains(self) else { return false }
        if let firstVersion, snapshot.version < firstVersion { return false }
        if let app, !snapshot.apps.contains(app) { return false }
        switch self {
        case .absence:
            // From 31 on the capability is there when absences are switched on, and missing,
            // not false, when they are off. Before that there was no way to ask.
            return snapshot.version < ServerVersion(31)
                || snapshot.capability("dav", "absence-supported") == .bool(true)
        case .talk:
            return snapshot.capability("spreed") != nil
        case .talkRoomCreation:
            return snapshot.capability("spreed", "config", "conversations", "can-create") == .bool(true)
        case .localTeam:
            return snapshot.capability("circles", "status", "globalScale") == .bool(true)
        case .teams, .teamResources, .teamPicture, .relatedItems:
            return snapshot.capability("circles") != nil
        default:
            return true
        }
    }

    /// The first release that has it, for what is part of the server.
    var firstVersion: ServerVersion? {
        switch self {
        case .absence: ServerVersion(28)
        case .defaultInvitationCalendar, .teamResources: ServerVersion(29)
        case .federatedCalendarSharing: ServerVersion(32)
        case .defaultCalendarAlarms, .invitationForwarding, .delegation, .teamPicture: ServerVersion(34)
        // Not released when this was written; read the code again once 36.0.0 is.
        case .mutedCalendars, .extendedDateRange: ServerVersion(36)
        // Calendar 6.0.0 brought them and needs Nextcloud 32.
        case .proposals: ServerVersion(32)
        // Calendar 6.4.0 brought them and needs Nextcloud 32.
        case .eventLinks: ServerVersion(32)
        case .appointments, .savedSettings, .publicCalendarPages, .publicLinkEmail, .talk, .talkRoomCreation, .teams,
            .openInTasks, .openInDeck, .socialPictureSetting, .externalInvitations, .collectives, .teamCalendar,
            .localTeam, .relatedItems:
            nil
        }
    }

    /// The app that has to be in the user's app list.
    var app: String? {
        switch self {
        case .appointments, .proposals, .savedSettings, .publicCalendarPages, .publicLinkEmail, .eventLinks,
            .teamCalendar:
            "calendar"
        case .openInTasks: "tasks"
        case .openInDeck: "deck"
        case .socialPictureSetting, .externalInvitations: "contacts"
        case .collectives: "collectives"
        default: nil
        }
    }
}
