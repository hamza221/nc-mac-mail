// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailCore

/// What the composer can ask an AI provider for (ADR-0255).
public enum WritingAction: String, Sendable, CaseIterable {
    case proofread
    case rewrite
    case changeTone
    case simplify
    case compose
}

/// One request, ready to be sent: the task type and its input.
public struct WritingCall: Sendable, Equatable {
    public var action: WritingAction
    public var typeId: String
    public var input: [String: String]

    /// The result is a list of corrections to read, not a text that could replace the draft.
    public static func isAdvice(typeId: String) -> Bool { typeId == TaskTypes.Known.proofread }
}

/// The writing tools one server offers, derived from its task types. An action the server has
/// no provider for is not in ``actions``.
public struct WritingToolset: Sendable, Equatable {
    /// A tone of `core:text2text:changetone`: the name in the user's language, and the value
    /// the provider takes. Both are the server's.
    public struct Tone: Sendable, Hashable {
        public var name: String
        public var value: String
    }

    static let known: Set<String> = [
        TaskTypes.Known.freePrompt, TaskTypes.Known.proofread, TaskTypes.Known.improve,
        TaskTypes.Known.reformulate, TaskTypes.Known.changeTone, TaskTypes.Known.simplify,
    ]
    /// The value every provider of `changetone` lists for simpler wording.
    private static let simpler = "simpler"

    public private(set) var typeIds: Set<String> = []
    public private(set) var tones: [Tone] = []

    public init() {}

    init(_ taskTypes: TaskTypes) {
        typeIds = Self.known.intersection(taskTypes.types.keys)
        tones = Self.tones(
            taskTypes.types[TaskTypes.Known.changeTone]?.objectValue?["inputShapeEnumValues"]?.objectValue?["tone"])
    }

    /// Reads a stored `taskTypes` row; anything but a `ready` one offers nothing.
    public init(_ payload: ServerResultPayload) {
        guard case .ready(let data) = payload, let fields = data.objectValue else { return }
        if case .array(let ids)? = fields["types"] { typeIds = Set(ids.compactMap(\.stringValue)) }
        tones = Self.tones(fields["tones"])
    }

    var json: AnyJSON {
        .object([
            "types": .array(typeIds.sorted().map(AnyJSON.string)),
            "tones": .array(tones.map { .object(["name": .string($0.name), "value": .string($0.value)]) }),
        ])
    }

    private static func tones(_ list: AnyJSON?) -> [Tone] {
        guard case .array(let items)? = list else { return [] }
        return items.compactMap { item in
            guard let fields = item.objectValue, let value = fields.string("value") else { return nil }
            return Tone(name: fields.string("name") ?? value, value: value)
        }
    }

    public var actions: [WritingAction] {
        WritingAction.allCases.filter { call($0, text: "", tone: tones.first) != nil }
    }

    /// The request for an action, or nil when the server offers no task type for it.
    ///
    /// - Parameter text: the part of the draft to work on, or the user's prompt.
    public func call(_ action: WritingAction, text: String, tone: Tone? = nil) -> WritingCall? {
        func call(_ typeId: String, _ input: [String: String]) -> WritingCall? {
            typeIds.contains(typeId) ? WritingCall(action: action, typeId: typeId, input: input) : nil
        }
        switch action {
        case .proofread:
            // `improve` (Nextcloud 35) answers the corrected text. `proofread` only lists what
            // is wrong.
            return call(
                TaskTypes.Known.improve,
                [
                    "input": text,
                    "instructions": """
                    Correct the spelling, grammar and punctuation. Keep the wording, tone, language and line breaks. \
                    Change nothing else.
                    """,
                ]) ?? call(TaskTypes.Known.proofread, ["input": text])
        case .rewrite:
            return call(TaskTypes.Known.reformulate, ["input": text])
        case .changeTone:
            guard let tone else { return nil }
            return call(TaskTypes.Known.changeTone, ["input": text, "tone": tone.value])
        case .simplify:
            if let own = call(TaskTypes.Known.simplify, ["input": text]) { return own }
            guard tones.contains(where: { $0.value == Self.simpler }) else { return nil }
            return call(TaskTypes.Known.changeTone, ["input": text, "tone": Self.simpler])
        case .compose:
            return call(
                TaskTypes.Known.freePrompt,
                [
                    "input": """
                    Write the text of an email that follows the request below. Answer with the text of the email only, \
                    as plain text: no subject line, no Markdown, no comments before or after it, no placeholders, and no \
                    sender name or signature at the end. Write in the language of the request.

                    Request:
                    \(text)
                    """
                ])
        }
    }
}
