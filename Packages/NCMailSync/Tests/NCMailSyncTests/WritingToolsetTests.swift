// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import Testing

@testable import NCMailSync

@Suite("Writing toolset (ADR-0255)")
struct WritingToolsetTests {
    private func recorded(_ fixture: String) throws -> TaskTypes {
        try JSONDecoder().decode(OCSResponse<TaskTypes>.self, from: FixtureBytes.data(fixture)).data
    }

    private func toolset(_ types: [String], tones: [String] = []) throws -> WritingToolset {
        let object: [String: Any] = [
            "status": "ready",
            "data": ["types": types, "tones": tones.map { ["name": $0.uppercased(), "value": $0] }],
        ]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return WritingToolset(try ServerResultPayload(payloadJSON: json))
    }

    @Test("the recorded server offers every action, and the stored row says the same")
    func recordedServer() throws {
        let live = WritingToolset(try recorded("taskprocessing-tasktypes-populated.json"))
        #expect(live.actions == WritingAction.allCases)
        #expect(live.tones.contains { $0.value == "more formal" && $0.name == "More formal" })
        #expect(WritingToolset(.ready(live.json)) == live)
    }

    @Test("no provider, a failed row and an empty row offer nothing")
    func nothing() throws {
        #expect(WritingToolset(try recorded("taskprocessing-tasktypes.json")).actions.isEmpty)
        #expect(WritingToolset(.failed("notFound")).actions.isEmpty)
        #expect(WritingToolset(.empty).actions.isEmpty)
    }

    @Test(
        "each action needs its own task type",
        arguments: [
            ("core:text2text:improve", [WritingAction.proofread]), ("core:text2text:proofread", [.proofread]),
            ("core:text2text:reformulation", [.rewrite]), ("core:text2text:simplification", [.simplify]),
            ("core:text2text", [.compose]), ("core:text2text:changetone", []),
        ])
    func oneTypeOneAction(type: String, expected: [WritingAction]) throws {
        #expect(try toolset([type]).actions == expected)
    }

    @Test("Simplify falls back to the simpler tone, and only when the server lists it")
    func simplifyByTone() throws {
        let type = TaskTypes.Known.changeTone
        #expect(try toolset([type], tones: ["funnier"]).actions == [.changeTone])
        let call = try #require(try toolset([type], tones: ["simpler"]).call(.simplify, text: "Text"))
        #expect(call.typeId == type)
        #expect(call.input == ["input": "Text", "tone": "simpler"])
        let own = try toolset([type, TaskTypes.Known.simplify], tones: ["simpler"]).call(.simplify, text: "Text")
        #expect(own?.typeId == TaskTypes.Known.simplify)
    }

    @Test("Proofread prefers the corrected text over a list of corrections")
    func proofread() throws {
        let both = try toolset([TaskTypes.Known.proofread, TaskTypes.Known.improve]).call(.proofread, text: "Text")
        #expect(both?.typeId == TaskTypes.Known.improve)
        let list = try #require(try toolset([TaskTypes.Known.proofread]).call(.proofread, text: "Text"))
        #expect(WritingCall.isAdvice(typeId: list.typeId))
    }
}
