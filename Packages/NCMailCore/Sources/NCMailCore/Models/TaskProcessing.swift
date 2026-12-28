// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// `GET /ocs/v2.php/taskprocessing/tasktypes`, inside the OCS wrapper — the
/// user-readable source for the `llm_*` and `context_chat_available` flags
/// (`docs/reference/server-flags.md`).
///
/// `types` is an object keyed by task type id (`core:text2text:summary`,
/// `context_chat:context_chat`, …). With no provider PHP serialises the empty
/// map as `[]` (verified live: `{"types":[]}`), hence the PHP-dictionary
/// decode. Only the ids are read; each type's description is kept raw.
public struct TaskTypes: Decodable, Sendable, Hashable {
    public let types: [String: AnyJSON]

    /// The task type ids Mail's flags test for.
    public enum Known {
        public static let summary = "core:text2text:summary"
        public static let freePrompt = "core:text2text"
        public static let translate = "core:text2text:translate"
        public static let contextChat = "context_chat:context_chat"
        public static let proofread = "core:text2text:proofread"
        public static let improve = "core:text2text:improve"
        public static let reformulate = "core:text2text:reformulation"
        public static let changeTone = "core:text2text:changetone"
        public static let simplify = "core:text2text:simplification"
    }

    public func isAvailable(_ id: String) -> Bool {
        types[id] != nil
    }

    private enum CodingKeys: String, CodingKey {
        case types
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        types = try container.decodePHPDictionary(AnyJSON.self, forKey: .types)
    }
}

/// One TaskProcessing task, as `schedule`, `task/{id}` and `tasks/app/{appId}` answer it.
///
/// The payload echoes the whole input back. It is not decoded: the client has it, and it is
/// the user's draft.
public struct ServerTask: Decodable, Sendable, Hashable {
    public enum Status: String, Sendable {
        case scheduled = "STATUS_SCHEDULED"
        case running = "STATUS_RUNNING"
        case successful = "STATUS_SUCCESSFUL"
        case failed = "STATUS_FAILED"
        case cancelled = "STATUS_CANCELLED"
        case unknown = "STATUS_UNKNOWN"
    }

    public let id: Int
    public let status: Status
    public let customId: String?
    /// The `output` slot of a finished text task; nil until then.
    public let output: String?
    /// What the provider wants the user to read about a failure (Nextcloud 33 and newer).
    public let userFacingErrorMessage: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case status
        case customId
        case output
        case userFacingErrorMessage
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        status = Status(rawValue: try container.decode(String.self, forKey: .status)) ?? .unknown
        customId = try container.decodeIfPresent(String.self, forKey: .customId)
        output = try container.decodePHPDictionary(AnyJSON.self, forKey: .output)["output"]?.stringValue
        userFacingErrorMessage = try container.decodeIfPresent(String.self, forKey: .userFacingErrorMessage)
    }
}

/// `{"task": …}`, what `schedule`, `task/{id}` and `cancel` answer.
public struct ServerTaskEnvelope: Decodable, Sendable, Hashable {
    public let task: ServerTask
}

/// `{"tasks": […]}`, what `tasks/app/{appId}` answers.
public struct ServerTaskList: Decodable, Sendable, Hashable {
    public let tasks: [ServerTask]
}
