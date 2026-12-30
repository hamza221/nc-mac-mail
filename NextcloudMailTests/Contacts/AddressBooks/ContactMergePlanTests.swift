// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import Testing

@testable import NextcloudMail

/// WS-36's merge matrix: which properties become choices, what each choice writes, and what
/// is never touched.
@Suite("Merge two contacts")
struct ContactMergePlanTests {
    private static let now = Date(timeIntervalSince1970: 1_791_115_200)  // 2026-10-04T12:00:00Z

    private func card(_ lines: [String]) throws -> VCard {
        let text = (["BEGIN:VCARD", "VERSION:3.0"] + lines + ["END:VCARD", ""]).joined(separator: "\r\n")
        return try #require(try VCardParser.parse(text).first)
    }

    private var kept: VCard {
        get throws {
            try card([
                "UID:kept-uid",
                "FN:Rory Gilmore",
                "N:Gilmore;Rory;;;",
                "NOTE:Kept note",
                "item1.EMAIL;TYPE=INTERNET:Rory@Example.org",
                "item1.X-ABLabel:_$!<Work>!$_",
                "TEL;TYPE=CELL:+1 (555) 0100",
                "X-KEPT-UNKNOWN;X-PARAM=\"a, b\":opaque\\;value",
                "CATEGORIES:Yale,Friends",
            ])
        }
    }

    private var other: VCard {
        get throws {
            try card([
                "UID:other-uid",
                "FN:Lorelai Rory Gilmore",
                "N:Gilmore;Rory;;;",
                "TITLE:Reporter",
                "item1.EMAIL;TYPE=INTERNET:rory@example.org",
                "item2.EMAIL;TYPE=HOME:rory@home.example",
                "item2.X-ABLabel:Home-ish",
                "TEL:+15550100",
                "TEL;TYPE=WORK:+1 555 0199",
                "CATEGORIES:friends,Chilton",
                "X-OTHER-UNKNOWN:kept too",
            ])
        }
    }

    @Test func singlesAreOnlyTheDisagreementsAndGapsWithKeptWinningByDefault() throws {
        let plan = ContactMergePlan(kept: try kept, other: try other)
        // N is equal, NOTE only on the kept card: neither is a choice.
        #expect(plan.singles.map(\.name) == ["FN", "TITLE"])
        #expect(plan.singles.first { $0.name == "FN" }?.pick == .kept)
        // A gap on the kept card is filled from the other by default.
        #expect(plan.singles.first { $0.name == "TITLE" }?.pick == .other)
    }

    @Test func multisDedupeSpellingsAndKeepEverythingByDefault() throws {
        let plan = ContactMergePlan(kept: try kept, other: try other)
        let values = plan.multis.map { "\($0.side == .kept ? "k" : "o"):\($0.row.field.rawValue):\($0.row.value)" }
        // The address in other case and the number in other punctuation are one line each.
        #expect(
            values == [
                "k:EMAIL:Rory@Example.org", "o:EMAIL:rory@home.example", "k:TEL:+1 (555) 0100", "o:TEL:+1 555 0199",
            ])
        #expect(plan.multis.allSatisfy { $0.include })
    }

    @Test func defaultMergeKeepsUnknownLinesAndBringsTheRestIn() throws {
        let plan = ContactMergePlan(kept: try kept, other: try other)
        let merged = plan.merged(now: Self.now)
        let lines = merged.properties.map(\.serializedLine)
        #expect(merged.uid == "kept-uid")
        #expect(merged.formattedName == "Rory Gilmore")
        #expect(merged.title == "Reporter")
        #expect(merged.note == "Kept note")
        #expect(lines.contains("X-KEPT-UNKNOWN;X-PARAM=\"a, b\":opaque\\;value"))
        #expect(lines.contains("X-OTHER-UNKNOWN:kept too"))
        #expect(merged.emails.map(\.value) == ["Rory@Example.org", "rory@home.example"])
        #expect(merged.phones.map(\.value) == ["+1 (555) 0100", "+1 555 0199"])
        #expect(merged.rev == "20261004T120000Z")
    }

    @Test func aBroughtLineKeepsItsLabelUnderAFreeGroup() throws {
        let plan = ContactMergePlan(kept: try kept, other: try other)
        let merged = plan.merged(now: Self.now)
        // item1 is the kept card's; the other card's item2 is free and stays item2.
        let home = try #require(
            merged.properties.first { $0.isNamed("EMAIL") && $0.decodedValue() == "rory@home.example" })
        #expect(home.group == "item2")
        #expect(
            merged.properties.contains { $0.group == "item2" && $0.isNamed("X-ABLabel") && $0.rawValue == "Home-ish" })
        #expect(merged.properties.count { $0.isNamed("X-ABLabel") } == 2)
    }

    @Test func aCollidingGroupIsRenamed() throws {
        let keptCard = try card(["UID:k", "FN:A", "item1.TEL:1", "item1.X-ABLabel:One", "item2.URL:https://a.example"])
        let otherCard = try card(["UID:o", "FN:A", "item1.EMAIL:x@example.org", "item1.X-ABLabel:Mine"])
        let merged = ContactMergePlan(kept: keptCard, other: otherCard).merged(now: Self.now)
        let email = try #require(merged.properties.first { $0.isNamed("EMAIL") })
        #expect(email.group == "item3")
        #expect(merged.properties.contains { $0.group == "item3" && $0.rawValue == "Mine" })
        #expect(merged.properties.contains { $0.group == "item1" && $0.rawValue == "One" })
    }

    @Test func choosingTheOtherSingleReplacesInPlace() throws {
        var plan = ContactMergePlan(kept: try kept, other: try other)
        let index = try #require(plan.singles.firstIndex { $0.name == "FN" })
        plan.singles[index].pick = .other
        let merged = plan.merged(now: Self.now)
        #expect(merged.formattedName == "Lorelai Rory Gilmore")
        let keptPosition = try kept.properties.firstIndex { $0.isNamed("FN") }
        #expect(merged.properties.firstIndex { $0.isNamed("FN") } == keptPosition)
        #expect(merged.properties.count { $0.isNamed("FN") } == 1)
    }

    @Test func choosingTheKeptGapDropsTheOthersValue() throws {
        var plan = ContactMergePlan(kept: try kept, other: try other)
        let index = try #require(plan.singles.firstIndex { $0.name == "TITLE" })
        plan.singles[index].pick = .kept
        #expect(plan.merged(now: Self.now).title == nil)
    }

    @Test func uncheckingAKeptLineRemovesItAndItsOrphanedLabel() throws {
        var plan = ContactMergePlan(kept: try kept, other: try other)
        let index = try #require(plan.multis.firstIndex { $0.side == .kept && $0.row.field == .email })
        plan.multis[index].include = false
        let merged = plan.merged(now: Self.now)
        #expect(!merged.properties.contains { $0.group == "item1" })
        #expect(merged.emails.map(\.value) == ["rory@home.example"])
    }

    @Test func uncheckingAnOtherLineLeavesItOut() throws {
        var plan = ContactMergePlan(kept: try kept, other: try other)
        for index in plan.multis.indices where plan.multis[index].side == .other {
            plan.multis[index].include = false
        }
        let merged = plan.merged(now: Self.now)
        #expect(merged.emails.map(\.value) == ["Rory@Example.org"])
        #expect(merged.phones.count == 1)
        #expect(!merged.properties.contains { $0.group == "item2" })
    }

    @Test func groupsAreCombinedByDefault() throws {
        var plan = ContactMergePlan(kept: try kept, other: try other)
        #expect(plan.merged(now: Self.now).categories == ["Yale", "Friends", "friends", "Chilton"])
        plan.combinesGroups = false
        #expect(plan.merged(now: Self.now).categories == ["Yale", "Friends"])
        // Unchanged groups leave the kept line as written.
        #expect(plan.merged(now: Self.now).properties.contains { $0.serializedLine == "CATEGORIES:Yale,Friends" })
    }

    @Test func groupsComeFromTheOtherCardWhenTheKeptHasNone() throws {
        let keptCard = try card(["UID:k", "FN:A"])
        let otherCard = try card(["UID:o", "FN:A", "CATEGORIES:Team\\, A,B"])
        let merged = ContactMergePlan(kept: keptCard, other: otherCard).merged(now: Self.now)
        #expect(merged.categories == ["Team, A", "B"])
    }

    @Test func identicalCardsHaveNothingToChoose() throws {
        let plan = ContactMergePlan(kept: try kept, other: try kept)
        #expect(plan.singles.isEmpty)
        #expect(plan.multis.allSatisfy { $0.side == .kept })
        let merged = plan.merged(now: Self.now)
        // Only REV moves.
        #expect(
            merged.properties.filter { !$0.isNamed("REV") }.map(\.serializedLine)
                == (try kept).properties.map(\.serializedLine))
    }

    // MARK: - Nothing is lost (ADR-0277)

    /// The recorded card with every property the app knows, against one that shares none of its values.
    private func fullAndOther() throws -> (full: VCard, other: VCard) {
        let full = try #require(try VCardParser.parse(try FixtureBytes.data("contact-full-as30-ws62.vcf")).first)
        return (
            full,
            try card([
                "UID:o", "FN:Other", "N:Other;Person;;;", "ORG:Elsewhere;Desk", "TITLE:Chief", "ROLE:Boss",
                "PHOTO;ENCODING=b;TYPE=PNG:iVBORw0KGgo=", "NICKNAME:Oz", "NOTE:Mine", "BDAY:1999-01-02",
                "X-ANNIVERSARY:2001-02-03", "item7.X-ABDATE:2001-02-03", "item7.X-ABLABEL:_$!<Anniversary>!$_",
                "item8.X-ABDATE:2002-03-04", "item8.X-ABLABEL:First met", "DEATHDATE:2090-01-01", "BIRTHPLACE:Here",
                "DEATHPLACE:There", "GENDER:N;none", "TZ:Asia/Tokyo", "RELATIONSHIP:FRIEND",
                "X-PHONETIC-FIRST-NAME:oh", "X-PHONETIC-LAST-NAME:ther", "X-MANAGERSNAME;UID=m:Manager",
                "EMAIL;TYPE=HOME:o@example.org", "TEL;TYPE=CELL:+1 999", "ADR;TYPE=HOME:;;Else 1;Town;;1;X",
                "URL:https://else.example/Path", "IMPP;TYPE=XMPP:xmpp:o@example.org",
                "X-SOCIALPROFILE;TYPE=MASTODON:https://else.example/@o", "RELATED;TYPE=friend:Pal",
                "CLOUD:o@cloud.example", "GEO:1.5;2.5", "PRONOUNS:ze/hir", "LANG:eo", "CATEGORIES:Elsewhere",
                "X-FOO;X-BAR=1:kept", "item9.X-SHARED:one", "item9.X-ABLABEL:Labelled", "KEY:https://else.example/k",
                "SORT-STRING:Oh", "X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR:true",
            ])
        )
    }

    private func written(_ line: DirectoryProperty) -> String {
        "\(line.name.uppercased()):\(line.rawValue)"
    }

    /// Every line of the other card is a choice the sheet shows, or in the result.
    @Test func everyLineOfBothCardsIsKeptOrAsked() throws {
        let cards = try fullAndOther()
        for (kept, other) in [(cards.full, cards.other), (cards.other, cards.full)] {
            let plan = ContactMergePlan(kept: kept, other: other)
            let merged = Set(plan.merged(now: Self.now).properties.map(written))
            let own: Set<String> = ["UID", "REV", "VERSION", "PRODID", "CATEGORIES", "NOTE", "NICKNAME", "KIND"]
            let asked = Set(plan.singles.flatMap { $0.kept + $0.other }.map(written))
            for (side, card) in [("kept", kept), ("other", other)] {
                for line in card.properties where !own.contains(line.name.uppercased()) {
                    #expect(merged.contains(written(line)) || asked.contains(written(line)), "\(side): \(line.name)")
                }
            }
            let result = plan.merged(now: Self.now)
            #expect(Set(result.categories) == Set(kept.categories + other.categories))
            for note in [kept.note, other.note].compactMap(\.self) { #expect(result.note?.contains(note) == true) }
            #expect(Set(result.nicknames).isSuperset(of: kept.nicknames + other.nicknames))
            #expect(result.uid == kept.uid)
        }
    }

    @Test func takingTheOtherCardInEverythingLosesNothingOfIt() throws {
        let cards = try fullAndOther()
        for (kept, other) in [(cards.full, cards.other), (cards.other, cards.full)] {
            var plan = ContactMergePlan(kept: kept, other: other)
            for index in plan.singles.indices { plan.singles[index].pick = .other }
            let merged = Set(plan.merged(now: Self.now).properties.map(written))
            for line in other.properties
            where !["UID", "REV", "VERSION", "PRODID", "CATEGORIES", "KIND"].contains(line.name.uppercased()) {
                #expect(merged.contains(written(line)), "\(line.name)")
            }
        }
    }

    @Test func aLabelStaysWithItsLineWhicheverCardIsKept() throws {
        let plain = try card(["UID:p", "FN:A", "EMAIL:a@example.org", "TEL;TYPE=CELL:+49 1", "TEL:2"])
        let labelled = try card([
            "UID:l", "FN:A", "item1.EMAIL:A@example.org", "item1.X-ABLABEL:Boat", "item2.TEL:+491",
            "item2.X-ABLABEL:Crow’s nest", "TEL;TYPE=WORK:2", "item3.X-OWN:x", "item3.X-ABLABEL:Own",
        ])
        for (kept, other) in [(plain, labelled), (labelled, plain)] {
            let merged = ContactMergePlan(kept: kept, other: other).merged(now: Self.now)
            #expect(merged.rows(.email).map(\.label) == ["Boat"])
            #expect(Set(merged.rows(.phone).map(\.label)) == ["Crow’s nest", nil])
            #expect(merged.rows(.phone).first { $0.value == "2" }?.types == "WORK")
            #expect(merged.rows(.phone).count == 2)
            let own = try #require(merged.property("X-OWN")?.group)
            #expect(merged.properties.contains { $0.group == own && $0.rawValue == "Own" })
        }
    }

    @Test func twoLabelsAreTwoLines() throws {
        let one = try card(["UID:1", "FN:A", "item1.TEL:1", "item1.X-ABLABEL:Boat"])
        let two = try card(["UID:2", "FN:A", "item1.TEL:1", "item1.X-ABLABEL:Barn"])
        let merged = ContactMergePlan(kept: one, other: two).merged(now: Self.now)
        #expect(merged.rows(.phone).map(\.label) == ["Boat", "Barn"])
    }

    @Test func whatOnlyLooksAlikeIsNotOneLine() throws {
        let one = try card([
            "UID:1", "FN:A", "URL:https://a.example/One", "TEL:1-800-FLOWERS", "X-SOCIALPROFILE;TYPE=GITHUB:lane",
            "RELATED;TYPE=spouse:Sam",
        ])
        let two = try card([
            "UID:2", "FN:A", "URL:https://a.example/one", "TEL:1-800-PIANOS", "X-SOCIALPROFILE;TYPE=MASTODON:lane",
            "RELATED;TYPE=friend:Sam",
        ])
        #expect(ContactMergePlan(kept: one, other: two).multis.count == 8)
    }

    @Test func aDayInAnotherSpellingIsNoChoice() throws {
        let one = try card(["UID:1", "FN:A", "BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14", "ANNIVERSARY:20010203"])
        let two = try card(["UID:2", "FN:A", "BDAY:--0214", "X-ANNIVERSARY:2001-02-03"])
        #expect(ContactMergePlan(kept: one, other: two).singles.isEmpty)
        #expect(ContactMergePlan(kept: two, other: one).singles.isEmpty)
    }

    @Test func notesStandTogetherUnlessOneIsChosen() throws {
        let one = try card(["UID:1", "FN:A", "NOTE:Plays the drums", "NICKNAME:Lane,L"])
        let two = try card(["UID:2", "FN:A", "NOTE:Vegetarian\\, mostly", "NICKNAME:L,Kim"])
        var plan = ContactMergePlan(kept: one, other: two)
        #expect(plan.singles.map(\.pick) == [.both, .both])
        let both = plan.merged(now: Self.now)
        #expect(both.note == "Plays the drums\n\nVegetarian, mostly")
        #expect(both.nicknames == ["Lane", "L", "Kim"])
        // Merging the same one again adds nothing.
        #expect(ContactMergePlan(kept: both, other: two).merged(now: Self.now).note == both.note)
        for index in plan.singles.indices { plan.singles[index].pick = .kept }
        #expect(plan.merged(now: Self.now).note == "Plays the drums")
    }
}
