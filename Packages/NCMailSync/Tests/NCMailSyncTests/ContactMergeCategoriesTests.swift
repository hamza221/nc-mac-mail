// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import Testing

@testable import NCMailSync

/// `CATEGORIES` after a 412, value by value (ADR-0268).
@Suite("ContactMerge: contact groups")
struct ContactMergeCategoriesTests {
    private static func card(_ lines: String...) throws -> VCard {
        let text = (["BEGIN:VCARD", "VERSION:3.0", "UID:1", "FN:Rory"] + lines + ["END:VCARD", ""])
        return try #require(try VCardParser.parse(text.joined(separator: "\r\n")).first)
    }

    private static func merge(local: VCard, server: VCard, base: VCard?) -> (merged: VCard, conflicts: [String]) {
        ContactMerge.reapply(
            local: local, onto: server, base: base,
            editedProperties: ContactMerge.editedProperties(from: base, to: local))
    }

    @Test(arguments: [
        // A group added there survives a rename here, and the other way round.
        ("Band", "Combo", "Band,Family", ["Family", "Combo"]),
        ("Band", "Band,Family", "Combo", ["Combo", "Family"]),
        // Taken away on one side.
        ("Band,Family", "Family", "Band,Family,Yale", ["Family", "Yale"]),
        ("Band,Family", "Band,Family,Yale", "Family", ["Family", "Yale"]),
        // The same on both sides.
        ("Band", "Combo", "Combo", ["Combo"]),
        ("Band,Family", "Family", "Family", ["Family"]),
        // Renamed to two names: neither person's word is dropped.
        ("Band", "Combo", "Orchestra", ["Orchestra", "Combo"]),
        // Case is part of a name.
        ("band", "Band", "band,Family", ["Family", "Band"]),
        ("Band", "Band,yale", "Band,Yale", ["Band", "Yale", "yale"]),
        // Names that need escaping.
        (#"Stars Hollow\, CT"#, #"Hollow\; Stars 🌟"#, #"Stars Hollow\, CT,Yale"#, ["Yale", "Hollow; Stars 🌟"]),
    ])
    func eachGroupIsMergedOnItsOwn(base: String, local: String, server: String, expected: [String]) throws {
        let result = Self.merge(
            local: try Self.card("CATEGORIES:\(local)"), server: try Self.card("CATEGORIES:\(server)"),
            base: try Self.card("CATEGORIES:\(base)"))
        #expect(result.merged.categories == expected)
        #expect(result.conflicts.isEmpty)
    }

    @Test func severalLinesAreOneListAndStayWhenNothingChanges() throws {
        let base = try Self.card("CATEGORIES:Band", "CATEGORIES:Family")
        var local = base
        local.categories = ["Combo", "Family"]
        let server = try Self.card("CATEGORIES:Band", "CATEGORIES:Family", "CATEGORIES:Yale")
        #expect(Self.merge(local: local, server: server, base: base).merged.categories == ["Family", "Yale", "Combo"])

        let same = try Self.card("CATEGORIES:Family", "CATEGORIES:Combo")
        #expect(Self.merge(local: local, server: same, base: base).merged == same)
    }

    @Test func theLastGroupTakesTheLineWithIt() throws {
        let base = try Self.card("CATEGORIES:Band")
        let result = Self.merge(local: try Self.card(), server: base, base: base)
        #expect(result.merged.property("CATEGORIES") == nil)
        #expect(Self.merge(local: try Self.card(), server: try Self.card(), base: base).merged.categories.isEmpty)
    }

    /// A card created on both sides under one name, or a base that cannot be read.
    @Test func withoutABaseNothingIsTakenAway() throws {
        let result = Self.merge(
            local: try Self.card("CATEGORIES:Band"), server: try Self.card("CATEGORIES:Family"), base: nil)
        #expect(result.merged.categories == ["Family", "Band"])
    }

    @Test func otherEditedPropertiesStillGoByName() throws {
        let base = try Self.card("CATEGORIES:Band", "NOTE:a")
        let result = Self.merge(
            local: try Self.card("CATEGORIES:Combo", "NOTE:b"), server: try Self.card("CATEGORIES:Band", "NOTE:c"),
            base: base)
        #expect(result.merged.categories == ["Combo"])
        #expect(result.merged.property("NOTE")?.rawValue == "b")
        #expect(result.conflicts == ["NOTE"])
    }
}
