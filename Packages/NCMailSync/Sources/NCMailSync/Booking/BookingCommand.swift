// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import NCMailCore

/// The two lists of a login that others book from. Each is one `serverResult` row.
public enum BookingList: String, Sendable, CaseIterable {
    /// `[AppointmentConfig]`
    case appointments = "appointmentConfigs"
    /// `[MeetingProposal]`, votes included
    case proposals = "meetingProposals"

    /// `serverResult.kind`. The key is always ``key``.
    public var kind: String { rawValue }
    public static let key = "all"

    public var feature: ServerFeature {
        switch self {
        case .appointments: .appointments
        case .proposals: .proposals
        }
    }
}

/// A change the server has to agree to, so it is sent now or not at all
/// ([ADR-0068](../../../../docs/decisions/0068-settings-commands.md)). The ids are the server's.
public enum BookingCommand: Sendable, Equatable {
    case createAppointment(AppointmentSettings)
    /// The whole configuration: what is left out goes back to its default.
    case updateAppointment(id: Int, AppointmentSettings)
    /// Its bookings go with it, their events stay.
    case deleteAppointment(id: Int)
    /// Emails every participant, as do changing and deleting one.
    case createProposal(MeetingProposal)
    case modifyProposal(MeetingProposal)
    case deleteProposal(id: Int)
    /// Makes the meeting at one of the dates, invites everyone and ends the proposal.
    /// `timezone` is the zone the event is written in.
    case convertProposal(id: Int, date: Int, timezone: String)

    var list: BookingList {
        switch self {
        case .createAppointment, .updateAppointment, .deleteAppointment: .appointments
        case .createProposal, .modifyProposal, .deleteProposal, .convertProposal: .proposals
        }
    }

    var name: String {
        switch self {
        case .createAppointment: "createAppointment"
        case .updateAppointment: "updateAppointment"
        case .deleteAppointment: "deleteAppointment"
        case .createProposal: "createProposal"
        case .modifyProposal: "modifyProposal"
        case .deleteProposal: "deleteProposal"
        case .convertProposal: "convertProposal"
        }
    }
}
