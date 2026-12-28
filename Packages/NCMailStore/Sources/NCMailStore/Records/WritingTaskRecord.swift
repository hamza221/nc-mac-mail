// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import GRDB

/// A row of `writingTask`: one AI writing tool the user started in a composer (ADR-0255).
///
/// `inputJSON`, `sourceText`, `output` and `errorMessage` can hold the user's draft. None of
/// them may be logged.
public struct WritingTaskRecord: Codable, FetchableRecord, MutablePersistableRecord, Sendable, Equatable {
    public static let databaseTableName = "writingTask"

    /// What the composer shows.
    public enum State: String, Codable, Sendable {
        case pending
        case ready
        case failed
        /// The user is done with it. The row waits, emptied, for the server's copy to go.
        case dismissed
    }

    /// What the server is known to hold.
    public enum RemoteState: String, Codable, Sendable {
        case none
        /// The request was sent and no answer has been stored: the server may have the text.
        case unconfirmed
        case scheduled
    }

    public var id: Int64?
    public var loginId: Int64
    /// Nil once the draft is gone.
    public var draftId: Int64?
    public var action: String
    public var typeId: String
    public var inputJSON: String
    /// The part of the draft the result replaces, or the user's prompt.
    public var sourceText: String
    /// Where `sourceText` was in the editor, in UTF-16 units; nil for a prompt.
    public var sourceLocation: Int?
    public var sourceLength: Int?
    public var customId: String
    public var state: State
    public var remoteState: RemoteState
    public var remoteId: Int?
    public var output: String?
    public var error: String?
    public var errorMessage: String?
    public var createdAt: Int64

    public init(
        loginId: Int64,
        draftId: Int64,
        action: String,
        typeId: String,
        inputJSON: String,
        sourceText: String,
        sourceLocation: Int? = nil,
        sourceLength: Int? = nil,
        customId: String,
        createdAt: Int64
    ) {
        self.loginId = loginId
        self.draftId = draftId
        self.action = action
        self.typeId = typeId
        self.inputJSON = inputJSON
        self.sourceText = sourceText
        self.sourceLocation = sourceLocation
        self.sourceLength = sourceLength
        self.customId = customId
        self.createdAt = createdAt
        state = .pending
        remoteState = .none
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
