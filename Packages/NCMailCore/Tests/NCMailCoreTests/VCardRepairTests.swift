// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

@Suite("vCard repairs")
struct VCardRepairTests {
    typealias Support = VCardPropertyTests

    @Test func theFaultsOfOneRecordedCard() throws {
        let card = try Support.card(Support.web)
        let repaired = VCardRepair.all(card)
        #expect(repaired.changes == [.movedGenderFromType(code: "F"), .removedRepeatedTypes(property: "TEL")])
        let change = Support.change(card) { $0 = repaired.card }
        #expect(change.gone == ["GENDER;TYPE=F:", "TEL;TYPE=CELL,WORK,cell:0170 5551234"])
        #expect(change.new == ["GENDER:F", "TEL;TYPE=CELL,WORK:0170 5551234"])
        #expect(VCardRepair.all(repaired.card).changes.isEmpty)
    }

    @Test(arguments: [Support.as30, Support.as40, "contact-alice.vcf", "contact-bob.vcf"])
    func aSoundCardIsLeftAlone(_ name: String) throws {
        let card = try Support.card(name)
        let repaired = VCardRepair.all(card)
        #expect(repaired.changes.isEmpty)
        #expect(repaired.card == card)
    }

    @Test(arguments: [
        ("N:Lovelace;Ada;Mary;Dr.;", "Ada Lovelace"), ("N:;;;;\r\nORG:Globex;Research", "Globex"),
        ("FN: \r\nN:Lovelace;;;;", "Lovelace"), ("NICKNAME:Addie", "Addie"), ("EMAIL:a@example.org", "a@example.org"),
    ])
    func aMissingNameIsMade(_ lines: String, _ name: String) throws {
        let repaired = VCardRepair.missingName(try Support.card(lines: lines))
        #expect(repaired.changes == [.addedName(name)])
        #expect(repaired.card.formattedName == name)
        #expect(repaired.card.properties("FN").count == 1)
    }

    @Test func aCardWithNothingToNameItByStaysAsItIs() throws {
        #expect(VCardRepair.missingName(try Support.card(lines: "TEL:1")).changes.isEmpty)
    }

    @Test func repeatedTypesGoFromEveryShape() throws {
        let card = try Support.card(
            lines: "EMAIL;TYPE=home;TYPE=HOME:a", "TEL;TYPE=\"voice,voice\";PREF=1:1", "ADR;HOME;HOME:;;x")
        let repaired = VCardRepair.repeatedTypes(card)
        #expect(repaired.changes.count == 3)
        #expect(
            Support.lines(repaired.card).dropFirst().dropLast()
                == ["EMAIL;TYPE=home:a", "TEL;TYPE=voice;PREF=1:1", "ADR;TYPE=HOME:;;x"])
    }

    @Test func aTypeThatIsNoGenderStays() throws {
        let card = try Support.card(lines: "GENDER;TYPE=HOME:M")
        #expect(VCardRepair.gender(card).card == card)
    }
}
