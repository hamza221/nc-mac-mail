// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

/// Each property web Contacts edits, on cards recorded from a server: read, changed, removed,
/// with every other line byte for byte what it was.
@Suite("vCard properties")
struct VCardPropertyTests {
    static let as30 = "contact-full-as30-ws62.vcf"
    static let as40 = "contact-full-as40-ws62.vcf"
    static let web = "contact-web-ws62.vcf"

    static func card(_ name: String) throws -> VCard {
        try #require(try VCardParser.parse(try FixtureBytes.data(name)).first)
    }

    static func card(lines: String...) throws -> VCard {
        let text = (["BEGIN:VCARD"] + lines + ["END:VCARD"]).joined(separator: "\r\n")
        return try #require(try VCardParser.parse(text).first)
    }

    /// The card's lines as the server would get them.
    static func lines(_ card: VCard) -> [String] {
        VCardTests.logicalLines(VCardSerializer.serialize(card))
    }

    /// What an edit did: the lines that went, and the ones that came. That the rest is in the
    /// same order is part of the check.
    static func change(_ card: VCard, _ edit: (inout VCard) -> Void) -> (gone: [String], new: [String]) {
        var edited = card
        edit(&edited)
        let difference = lines(edited).difference(from: lines(card))
        var gone: [String] = []
        var new: [String] = []
        for step in difference {
            switch step {
            case .remove(_, let line, _): gone.append(line)
            case .insert(_, let line, _): new.append(line)
            }
        }
        return (gone.sorted(), new.sorted())
    }

    struct Edit: Sendable, CustomTestStringConvertible {
        var name: String
        var fixture: String
        var edit: @Sendable (inout VCard) -> Void
        var gone: [String]
        var new: [String]
        var testDescription: String { "\(name) in \(fixture)" }

        init(
            _ name: String, _ fixture: String = as30, gone: [String], new: [String] = [],
            _ edit: @escaping @Sendable (inout VCard) -> Void
        ) {
            (self.name, self.fixture, self.edit, self.gone, self.new) = (name, fixture, edit, gone, new)
        }
    }

    static let edits: [Edit] = [
        Edit(
            "phonetic first name", gone: ["X-PHONETIC-FIRST-NAME:Eida"], new: ["X-PHONETIC-FIRST-NAME:Ay\\, da"]
        ) { $0.phoneticFirstName = "Ay, da" },
        Edit("phonetic last name", gone: ["X-PHONETIC-LAST-NAME:Fohti"]) { $0.phoneticLastName = nil },
        Edit("location", gone: ["GEO:geo:52.52,13.405"], new: ["GEO:geo:-33.86,151.2094"]) { card in
            edit(&card, .location) { $0[0].geo = VCardGeo(latitude: -33.86, longitude: 151.2094) }
        },
        Edit("location, a pair", web, gone: ["GEO:52.5200;13.4050"], new: ["GEO:0.00001;-1.5"]) { card in
            edit(&card, .location) { $0[0].geo = VCardGeo(latitude: 0.00001, longitude: -1.5) }
        },
        Edit(
            "cloud id", gone: ["CLOUD;TYPE=HOME:ada@cloud.example.org"], new: ["CLOUD;TYPE=WORK:ada@other.example.org"]
        ) { card in
            edit(&card, .cloud) {
                $0[0].value = "ada@other.example.org"
                $0[0].choose("WORK")
            }
        },
        Edit("birthplace", gone: ["BIRTHPLACE:Berlin\\, Mitte"], new: ["BIRTHPLACE:Bonn\\; Beuel"]) {
            $0.birthplace = "Bonn; Beuel"
        },
        Edit("deathplace", gone: ["DEATHPLACE:Potsdam"], new: ["DEATHPLACE:Trier"]) { $0.deathplace = "Trier" },
        Edit("gender", gone: ["GENDER:F;Lady"], new: ["GENDER:O;Lady"]) { $0.gender?.code = "O" },
        Edit("pronouns", gone: ["PRONOUNS;LANGUAGE=de:sie"], new: ["PRONOUNS;LANGUAGE=de:dey"]) { card in
            edit(&card, .pronouns) { $0[1].value = "dey" }
        },
        Edit("time zone", gone: ["TZ:Europe/Berlin"], new: ["TZ:Asia/Tokyo"]) { $0.timeZone = "Asia/Tokyo" },
        Edit("language", gone: ["LANG;TYPE=PREF:en"], new: ["LANG;TYPE=PREF:fr-ca"]) { card in
            edit(&card, .language) { $0[0].value = "fr-ca" }
        },
        Edit("relationship", gone: ["RELATIONSHIP:FRIEND"], new: ["RELATIONSHIP:SPOUSE"]) {
            $0.relationship = "SPOUSE"
        },
        Edit(
            "line manager", gone: ["X-MANAGERSNAME;UID=ws62-boss:Grace Boss"],
            new: ["X-MANAGERSNAME;UID=ws62-next:Boss\\, Next"]
        ) { $0.manager = VCardManager(name: "Boss, Next", uid: "ws62-next") },
        Edit("birthday exclusion", gone: ["X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR:true"]) {
            $0.isExcludedFromBirthdayCalendar = false
        },
        Edit(
            "birthday without a year", gone: ["BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14"],
            new: ["BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-29"]
        ) { $0.birthday = VCardDate(year: nil, month: 2, day: 29) },
        Edit(
            "a year for the birthday", gone: ["BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14"], new: ["BDAY:1984-02-14"]
        ) { $0.birthday = VCardDate(year: 1984, month: 2, day: 14) },
        Edit(
            "no year, as web Contacts wrote it", web, gone: ["BDAY;X-APPLE-OMIT-YEAR=1990:1990-03-05"],
            new: ["BDAY:1990-03-05"]
        ) { $0.birthday = VCardDate(year: 1990, month: 3, day: 5) },
        Edit("birthday in 4.0", as40, gone: ["BDAY:--0214"], new: ["BDAY:19840214"]) {
            $0.birthday = VCardDate(year: 1984, month: 2, day: 14)
        },
        Edit("anniversary in 4.0 loses its year", as40, gone: ["ANNIVERSARY:20100621"], new: ["ANNIVERSARY:--0621"]) {
            $0.anniversary = VCardDate(year: nil, month: 6, day: 21)
        },
        Edit("date of death", gone: ["DEATHDATE;X-APPLE-OMIT-YEAR=1604:1604-03-01"]) { $0.deathDate = nil },
        Edit(
            "anniversary as the server writes it in 3.0",
            gone: [
                "ITEM1.X-ABDATE;VALUE=DATE-AND-OR-TIME:20100621", "X-ANNIVERSARY;VALUE=DATE-AND-OR-TIME:20100621",
            ],
            new: [
                "ITEM1.X-ABDATE;VALUE=DATE-AND-OR-TIME:20110622", "X-ANNIVERSARY;VALUE=DATE-AND-OR-TIME:20110622",
            ]
        ) { $0.anniversary = VCardDate(year: 2011, month: 6, day: 22) },
        Edit(
            "no anniversary",
            gone: [
                "ITEM1.X-ABDATE;VALUE=DATE-AND-OR-TIME:20100621", "ITEM1.X-ABLABEL:_$!<Anniversary>!$_",
                "X-ANNIVERSARY;VALUE=DATE-AND-OR-TIME:20100621",
            ]
        ) { $0.anniversary = nil },
        Edit("groups", gone: ["CATEGORIES:Sailing,Book club"], new: ["CATEGORIES:Sailing,a\\,b\\;c 🚣"]) {
            $0.categories = ["Sailing", "a,b;c 🚣", "Sailing"]
        },
        Edit("title", gone: ["TITLE:Navigator"], new: ["TITLE:First\\nmate"]) {
            $0.setText("First\nmate", for: "TITLE")
        },
        Edit(
            "phone types", gone: ["TEL;TYPE=work,cell,PREF:+49 30 123-456"], new: ["TEL;TYPE=HOME,PREF:+49 30 123-456"]
        ) { card in edit(&card, .phone) { $0[0].choose("HOME") } },
        Edit(
            "a number that was a URI", gone: ["TEL;TYPE=\"voice,home\";VALUE=URI:tel:+1-555-0100"],
            new: ["TEL;TYPE=\"voice,home\":+1 555 0199"]
        ) { card in edit(&card, .phone) { $0[1].value = "+1 555 0199" } },
        Edit(
            "address", gone: ["ADR;TYPE=HOME:;;Hauptstr. 5;Potsdam;;14467;Germany"],
            new: ["ADR;TYPE=HOME:;;Hauptstr. 5\\, 2;Potsdam;;14467;Germany"]
        ) { card in edit(&card, .address) { $0[0].components[2] = "Hauptstr. 5, 2" } },
        Edit(
            "website", gone: ["URL;VALUE=URI:https://example.org/a?b=c\\,d;e"],
            new: ["URL;VALUE=URI:https://example.org/x,y"]
        ) { card in edit(&card, .url) { $0[0].value = "https://example.org/x,y" } },
        Edit("a line emptied is removed", gone: ["LANG:de"]) { card in edit(&card, .language) { $0[1].value = "" } },
        Edit("a related person", as40, gone: [], new: ["RELATED;TYPE=SISTER;VALUE=text:Smith\\, Jo"]) { card in
            edit(&card, .related) { $0.append(VCardRow(.related, value: "Smith, Jo", types: "SISTER")) }
        },
        Edit("a new location in 4.0", as40, gone: [], new: ["GEO:geo:1,2"]) { card in
            edit(&card, .location) { $0.append(VCardRow(.location, value: "1, 2")) }
        },
        Edit("a new location in 3.0", gone: [], new: ["GEO:1;2"]) { card in
            edit(&card, .location) { $0.append(VCardRow(.location, value: "1, 2")) }
        },
        Edit("a new phone", gone: [], new: ["TEL;TYPE=HOME,VOICE:123"]) { card in
            edit(&card, .phone) { $0 += [VCardRow(.phone, value: "123"), VCardRow(.phone)] }
        },
    ]

    private static func edit(_ card: inout VCard, _ field: VCardField, _ change: (inout [VCardRow]) -> Void) {
        var rows = card.rows(field)
        change(&rows)
        card.setRows(rows, for: field)
    }

    @Test(arguments: edits)
    func anEditChangesItsOwnLinesOnly(_ edit: Edit) throws {
        let change = Self.change(try Self.card(edit.fixture), edit.edit)
        #expect(change.gone == edit.gone.sorted())
        #expect(change.new == edit.new.sorted())
    }

    @Test(arguments: [as30, as40])
    func readsEveryProperty(_ name: String) throws {
        let card = try Self.card(name)
        #expect(card.phoneticFirstName == "Eida")
        #expect(card.phoneticLastName == "Fohti")
        #expect(card.locations == [try #require(VCardGeo(latitude: 52.52, longitude: 13.405))])
        #expect(card.cloudIDs == ["ada@cloud.example.org"])
        #expect(card.birthplace == "Berlin, Mitte")
        #expect(card.deathplace == "Potsdam")
        #expect(card.gender == VCardGender(code: "F", identity: "Lady"))
        #expect(card.pronouns == ["she/her", "sie"])
        #expect(card.timeZone == "Europe/Berlin")
        #expect(card.languages == ["en", "de"])
        #expect(card.rows(.language).map(\.isPreferred) == [true, false])
        #expect(card.relationship == "FRIEND")
        #expect(card.manager == VCardManager(name: "Grace Boss", uid: "ws62-boss"))
        #expect(card.isExcludedFromBirthdayCalendar)
        #expect(card.birthday?.isSameDay(as: try #require(VCardDate(year: nil, month: 2, day: 14))) == true)
        #expect(card.deathDate?.isSameDay(as: try #require(VCardDate(year: nil, month: 3, day: 1))) == true)
        #expect(card.anniversary?.isSameDay(as: try #require(VCardDate(year: 2010, month: 6, day: 21))) == true)
        #expect(card.rows(.phone).map(\.types) == ["CELL,WORK", "HOME,VOICE"])
        #expect(card.rows(.email).map(\.label) == ["Boat house", nil])
    }

    /// Whatever is read and given back is no change, on every recorded card.
    @Test func settingWhatIsThereChangesNothing() throws {
        for name in try FixtureBytes.allNames().filter({ $0.hasSuffix(".vcf") }) {
            let change = Self.change(try Self.card(name)) { card in
                for field in VCardField.allCases { card.setRows(card.rows(field), for: field) }
                (card.birthday, card.anniversary, card.deathDate) = (card.birthday, card.anniversary, card.deathDate)
                (card.gender, card.manager, card.categories) = (card.gender, card.manager, card.categories)
                (card.phoneticFirstName, card.phoneticLastName) = (card.phoneticFirstName, card.phoneticLastName)
                (card.birthplace, card.deathplace) = (card.birthplace, card.deathplace)
                (card.timeZone, card.relationship) = (card.timeZone, card.relationship)
                card.isExcludedFromBirthdayCalendar = card.isExcludedFromBirthdayCalendar
                card.setText(card.note, for: "NOTE")
            }
            #expect(change.gone.isEmpty && change.new.isEmpty, "\(name): \(change)")
        }
    }

    // MARK: - Dates

    @Test func aBirthdayWithoutAYearSurvivesAnEditOfSomethingElse() throws {
        var card = try Self.card(Self.as30)
        #expect(card.birthday?.year == nil)
        card.setText("Somebody", for: "FN")
        let saved = Self.lines(card)
        #expect(saved.contains("BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14"))
        #expect(try Self.card(lines: saved.dropFirst().dropLast().joined(separator: "\r\n")).birthday?.year == nil)
    }

    @Test(
        arguments: [
            ("--0214", nil, 2, 14), ("--02-14", nil, 2, 14), ("19840314", 1984, 3, 14), ("1984-03-14", 1984, 3, 14),
            ("1984-03-14T10:00:00Z", 1984, 3, 14), ("1984-03-14 00:00:00", 1984, 3, 14), ("1604-02-14", nil, 2, 14),
            ("1984-03", 1984, 3, nil), ("1984", 1984, nil, nil), ("--02", nil, 2, nil), ("---14", nil, nil, 14),
            ("", nil, nil, nil), ("T102200", nil, nil, nil), ("circa 1800", nil, nil, nil),
            ("3/14/1984", nil, nil, nil),
            ("1984-13-14", nil, nil, nil),
        ] as [(String, Int?, Int?, Int?)])
    func readsADate(_ raw: String, year: Int?, month: Int?, day: Int?) throws {
        let date = try #require(try Self.card(lines: "BDAY:" + raw).birthday)
        #expect((date.year, date.month, date.day) == (year, month, day))
        #expect(date.raw == raw)
    }

    @Test func theYearCountsWhenTheParameterNamesAnother() throws {
        // A client that set a year and left Apple's parameter behind.
        let card = try Self.card(lines: "BDAY;X-APPLE-OMIT-YEAR=1604:1984-02-14")
        #expect(card.birthday?.year == 1984)
    }

    @Test func aDateThatIsNoDayCannotBeMade() {
        #expect(VCardDate(year: nil, month: 2, day: 29) != nil)
        #expect(VCardDate(year: 2024, month: 2, day: 29) != nil)
        #expect(VCardDate(year: 1900, month: 2, day: 29) == nil)
        #expect(VCardDate(year: 1984, month: 4, day: 31) == nil)
        #expect(VCardDate(year: 1984, month: 13, day: 1) == nil)
    }

    @Test func aTextDateBecomesARealOne() throws {
        let card = try Self.card(lines: "VERSION:4.0", "BDAY;VALUE=text;X-KEPT=1:circa 1800")
        let change = Self.change(card) { $0.birthday = VCardDate(year: 1800, month: 1, day: 2) }
        #expect(change.new == ["BDAY;X-KEPT=1:18000102"])
    }

    // MARK: - Types

    @Test func aTypeIsASet() {
        #expect(VCardTypeSet("WORK,CELL") == "cell,work")
        #expect(VCardTypeSet("WORK,CELL").hashValue == VCardTypeSet("cell, work").hashValue)
        #expect(VCardTypeSet("home,pref,HOME").values == ["HOME"])
        #expect(VCardTypeSet("WORK") != "WORK,CELL")
    }

    @Test func theSameTypesInAnotherOrderAreNoChange() throws {
        let change = Self.change(try Self.card(Self.as30)) { card in
            var rows = card.rows(.phone)
            rows[0].choose("CELL,WORK")
            rows[1].choose("HOME,VOICE")
            card.setRows(rows, for: .phone)
        }
        #expect(change.gone.isEmpty && change.new.isEmpty)
    }

    @Test(arguments: [
        ("cell,work", VCardField.phone, "Work mobile"), ("HOME,VOICE", .phone, "Home"),
        ("HOME,CELL,VOICE", .phone, "Home mobile"), ("VOICE,FAX", .phone, "Fax"),
        ("work,x-desk", .email, "Work"), ("whatsapp", .messenger, "WhatsApp"), ("coworker", .related, "Co-worker"),
    ])
    func picksTheChoiceThatSaysMost(_ types: String, _ field: VCardField, _ name: String) {
        #expect(ContactChoice.best(for: VCardTypeSet(types), in: field.typeChoices)?.name == name)
    }

    @Test func offersWhatWebContactsOffers() {
        #expect(VCardField.messenger.typeChoices.count == 15)
        #expect(VCardField.social.typeChoices.count == 15)
        #expect(VCardField.related.typeChoices.count == 16)
        #expect(VCardField.phone.typeChoices.count == 15)
        #expect(ContactChoice.relationships.count == 12)
        #expect(ContactChoice.best(for: "SIBLING", in: VCardField.related.typeChoices) == nil)
        for field in VCardField.allCases where !field.typeChoices.isEmpty {
            #expect(field.typeChoices.contains { $0.types == field.defaultTypes }, "\(field)")
        }
    }

    // MARK: - Labels

    @Test func aLabelIsReadSetAndCleared() throws {
        let card = try Self.card(Self.web)
        #expect(card.rows(.phone).map(\.label) == ["Boat house", nil])
        #expect(card.rows(.url).first?.label == "HomePage")

        let renamed = Self.change(card) { card in Self.edit(&card, .phone) { $0[0].choose(label: "Dock, east") } }
        #expect(renamed.gone == ["NEXTCLOUD2.X-ABLABEL:Boat house"])
        #expect(renamed.new == ["NEXTCLOUD2.X-ABLABEL:Dock\\, east"])

        let cleared = Self.change(card) { card in Self.edit(&card, .phone) { $0[0].choose("WORK") } }
        #expect(cleared.gone == ["NEXTCLOUD2.TEL:+49 (0)30 123-456", "NEXTCLOUD2.X-ABLABEL:Boat house"])
        #expect(cleared.new == ["TEL;TYPE=WORK:+49 (0)30 123-456"])

        let added = Self.change(card) { card in Self.edit(&card, .phone) { $0[1].choose(label: "Desk") } }
        #expect(added.gone == ["TEL;TYPE=CELL,WORK,cell:0170 5551234"])
        #expect(added.new == ["nextcloud1.TEL:0170 5551234", "nextcloud1.X-ABLABEL:Desk"])
    }

    @Test func aGroupThatIsThereIsUsedForTheLabel() throws {
        let card = try Self.card(Self.web)
        let change = Self.change(card) { card in Self.edit(&card, .email) { $0[0].label = "Boat" } }
        #expect(change.gone.isEmpty)
        #expect(change.new == ["ITEM2.X-ABLABEL:Boat"])
    }

    @Test func removingALineTakesItsLabelAlong() throws {
        let change = Self.change(try Self.card(Self.web)) { card in
            Self.edit(&card, .url) { $0.removeAll() }
            Self.edit(&card, .email) { $0.removeAll() }
        }
        #expect(
            change.gone
                == [
                    "ITEM1.URL:https://example.org", "ITEM1.X-ABLABEL:_$!<HomePage>!$_",
                    "ITEM2.EMAIL;TYPE=INTERNET,HOME,pref:web@example.org",
                    "ITEM2.X-ABADR:de",
                ].sorted())
        #expect(change.new.isEmpty)
    }

    @Test func aLabelTwoLinesShareStaysForTheOther() throws {
        let card = try Self.card(lines: "item1.TEL:1", "item1.EMAIL:a@example.org", "item1.X-ABLabel:Boat")
        let cleared = Self.change(card) { card in Self.edit(&card, .phone) { $0[0].choose("WORK") } }
        #expect(cleared.gone == ["item1.TEL:1"])
        #expect(cleared.new == ["TEL;TYPE=WORK:1"])
        let renamed = Self.change(card) { card in Self.edit(&card, .phone) { $0[0].label = "Car" } }
        #expect(renamed.gone == ["item1.TEL:1"])
        #expect(renamed.new == ["nextcloud1.TEL:1", "nextcloud1.X-ABLABEL:Car"])
        let removed = Self.change(card) { card in Self.edit(&card, .phone) { $0.removeAll() } }
        #expect(removed.gone == ["item1.TEL:1"])
    }

    @Test func newLabelledLinesGetGroupsOfTheirOwn() throws {
        var card = try Self.card(Self.web)
        var rows = card.rows(.phone)
        for (number, label) in [("1", "One"), ("2", "Two")] {
            var row = VCardRow(.phone, value: number)
            row.choose(label: label)
            rows.append(row)
        }
        card.setRows(rows, for: .phone)
        #expect(card.rows(.phone).map(\.label) == ["Boat house", nil, "One", "Two"])
        // NEXTCLOUD2 was taken.
        #expect(
            card.properties.compactMap(\.group).filter { $0.hasPrefix("nextcloud") } == [
                "nextcloud1", "nextcloud1", "nextcloud3", "nextcloud3",
            ])
    }

    // MARK: - Values made of parts

    @Test func aPartThatStaysKeepsItsText() throws {
        let card = try Self.card(lines: "VERSION:3.0", "N:Forty;Ada;Mary,Jane;;", "ORG:Globex\\, Inc.;Research")
        let name = Self.change(card) { $0.setComponents(["F;ifty", "Ada", "Mary,Jane"], separator: ";", for: "N") }
        #expect(name.gone == ["N:Forty;Ada;Mary,Jane;;"] && name.new == ["N:F\\;ifty;Ada;Mary,Jane"])
        // The same parts, empty ones at the end or not, are no change.
        let same = Self.change(card) {
            $0.setComponents(["Forty", "Ada", "Mary,Jane"], separator: ";", for: "N")
            $0.setComponents(["Globex, Inc.", "Research", ""], separator: ";", for: "ORG")
            $0.setComponents(["", ""], separator: ",", for: "NICKNAME")
        }
        #expect(same.gone.isEmpty && same.new.isEmpty)
        #expect(Self.change(card) { $0.setComponents(["", ""], separator: ";", for: "ORG") }.new.isEmpty)
        #expect(
            Self.change(card) { $0.setComponents(["A,b", "x\r\nTEL:1"], separator: ",", for: "NICKNAME") }.new
                == ["NICKNAME:A\\,b,x\\nTEL:1"])
    }

    // MARK: - What must not get out of its line

    @Test func aLineBreakCannotStartAnotherProperty() throws {
        var card = try Self.card(lines: "VERSION:3.0")
        let evil = "x\r\nEMAIL:evil@example.org"
        for field in VCardField.allCases where field != .address {
            card.setRows([VCardRow(field, value: evil, types: VCardTypeSet([evil]))], for: field)
        }
        card.manager = VCardManager(name: evil, uid: evil)
        card.gender = VCardGender(code: evil, identity: evil)
        card.birthplace = evil
        let parsed = try #require(try VCardParser.parse(VCardSerializer.serialize(card)).first)
        #expect(parsed.properties.map(\.name) == card.properties.map(\.name))
        #expect(parsed.emails.count == 1)
    }

    @Test(arguments: [
        ("geo:52.52,13.405", 52.52, 13.405), ("52.52;13.405", 52.52, 13.405), ("52.52, 13.405", 52.52, 13.405),
        ("GEO:-1.5,2,34;u=10", -1.5, 2), ("52.52\\,13.405", 52.52, 13.405),
    ])
    func readsALocation(_ text: String, latitude: Double, longitude: Double) {
        #expect(VCardGeo(text) == VCardGeo(latitude: latitude, longitude: longitude))
    }

    @Test(arguments: ["", "Berlin", "91;0", "0;181", "52.52", "nan;nan"])
    func refusesWhatIsNoLocation(_ text: String) {
        #expect(VCardGeo(text) == nil)
    }
}
