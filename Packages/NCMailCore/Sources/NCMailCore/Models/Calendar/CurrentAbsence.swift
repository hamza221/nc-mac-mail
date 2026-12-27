// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

/// An absence that is on right now: what `outOfOffice/{userId}/now` answers.
///
/// The route without `/now` answers another shape, with days in place of instants, and also for an
/// absence that is over or still to come.
public struct CurrentAbsence: Codable, Sendable, Hashable {
    public var userId: String
    /// Unix seconds: midnight before the first day, in the zone of the person who is away.
    public var startDate: Int64
    /// Unix seconds: 23:59 of the last day, in the same zone.
    public var endDate: Int64
    public var shortMessage: String?
    public var message: String?
    public var replacementUserId: String?
    public var replacementUserDisplayName: String?
}
