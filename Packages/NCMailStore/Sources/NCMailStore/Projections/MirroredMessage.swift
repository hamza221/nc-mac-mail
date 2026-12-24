// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import GRDB

/// What the sync engine has to know about a stored message: which row is which server id,
/// where it sits in the mailbox, and whether its body arrived.
///
/// Four columns rather than ``MessageRow``, because the engine reads these for 250 messages
/// on every pass and for the whole mailbox in a reconcile, and draws none of them.
public struct MirroredMessage: FetchableRecord, Decodable, Sendable, Equatable, Identifiable {
    public var id: Int64
    public var remoteId: Int64
    public var sentAt: Int64
    public var bodyState: BodyState
}
