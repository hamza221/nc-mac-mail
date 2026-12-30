// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NCMailCore

/// jCard from the server's CardDAV route and xCard from its vCard library, against the vCard 4.0
/// the server gives out for the same contact.
@Suite("jCard and xCard")
struct VCardFileReaderTests {
    typealias Support = VCardPropertyTests

    /// Name, group and types without case, because sabre writes groups in capitals.
    private static func comparable(_ card: VCard) -> Set<String> {
        Set(
            card.properties.map { property in
                let parameters = property.parameters.map {
                    $0.name.uppercased() + "=" + $0.values.joined(separator: ",").lowercased()
                }
                return [property.group?.uppercased() ?? "", property.name.uppercased(), property.rawValue]
                    .joined(separator: "|") + parameters.sorted().joined(separator: ";")
            })
    }

    @Test func jCardGivesTheCardTheServerHas() throws {
        let contents = try JCardReader.read(try FixtureBytes.data("contact-full-ws62.jcard.json"))
        let card = try #require(contents.cards.first)
        #expect(contents.skippedCount == 0)
        #expect(card.version == "4.0")
        // sabre reads `Mary,Jane` as one name before it writes jCard.
        var expected = Self.comparable(try Support.card(Support.as40))
        expected.remove("|N|Forty;Ada;Mary,Jane;Dr.;")
        #expect(Self.comparable(card).symmetricDifference(expected) == ["|N|Forty;Ada;Mary\\,Jane;Dr.;"])
        #expect(
            try VCardParser.parse(VCardSerializer.serialize(card)).first.map(Self.comparable) == Self.comparable(card))
    }

    @Test func xCardGivesTheCardTheServerHas() throws {
        let contents = try XCardReader.read(try FixtureBytes.data("contact-full-ws62.xcard.xml"))
        let card = try #require(contents.cards.first)
        #expect(contents.cards.count == 1 && contents.skippedCount == 0)
        // Recorded with one type fewer, because sabre's xCard writer cannot write two.
        var expected = Self.comparable(try Support.card(Support.as40))
        expected.subtract(["|N|Forty;Ada;Mary,Jane;Dr.;", "|TEL|+49 30 123-456PREF=1;TYPE=work,cell"])
        #expect(
            Self.comparable(card).symmetricDifference(expected)
                == ["|N|Forty;Ada;Mary\\,Jane;Dr.;", "|TEL|+49 30 123-456PREF=1;TYPE=cell"])
    }

    @Test func jCardReadsAListAndCountsWhatItCannot() throws {
        let one = #"["vcard",[["version",{},"text","4.0"],["fn",{},"text","One"]]]"#
        let contents = try JCardReader.read(
            Data(#"[\#(one),["vcard",[["fn",{},"text"]]],["vcard",[["fn:x\nEMAIL",{},"text","a"]]],7]"#.utf8))
        #expect(contents.cards.map(\.formattedName) == ["One"])
        #expect(contents.skippedCount == 3)
        #expect(try JCardReader.read(Data(one.utf8)).cards.count == 1)
        #expect(try JCardReader.read(Data("[]".utf8)).cards.isEmpty)
    }

    @Test func jCardValuesKeepTheirMeaning() throws {
        let card = try #require(
            try JCardReader.read(
                Data(
                    #"""
                    ["vcard",[["bday",{},"date","1985-04-12"],["bday",{},"text","circa; 1800"],
                    ["rev",{},"timestamp","2020-01-02T03:04:05-05:00"],["anniversary",{},"date","1985-04"],
                    ["tz",{},"utc-offset","-05:00"],["x-flag",{},"boolean",true],["x-count",{},"integer",3],
                    ["n",{},"text",["A;b",["C","D,e"],"","",""]],["url",{"x-a":"q\"\n"},"uri","http://a/\r\nEMAIL:evil"]]]
                    """#.utf8)
            ).cards.first)
        #expect(
            Support.lines(card).dropFirst(2).dropLast() == [
                "BDAY:19850412", "BDAY;VALUE=text:circa\\; 1800", "REV:20200102T030405-0500", "ANNIVERSARY:1985-04",
                "TZ;VALUE=utc-offset:-0500", "X-FLAG;VALUE=boolean:true", "X-COUNT;VALUE=integer:3",
                "N:A\\;b;C,D\\,e;;;", "URL;X-A=q\\n:http://a/EMAIL:evil",
            ])
    }

    @Test func xCardReadsSeveralAndLeavesOutWhatIsNotItsOwn() throws {
        let contents = try XCardReader.read(
            Data(
                """
                <?xml version="1.0"?>
                <vcards xmlns="urn:ietf:params:xml:ns:vcard-4.0">
                <vcard><fn><text>One &amp; only</text></fn><other xmlns="urn:x"><fn><text>No</text></fn></other>
                <adr><locality>Bonn</locality><country>Germany</country></adr>
                <n><surname>One</surname><given>A</given><given>B</given></n></vcard>
                <vcard/><vcard><fn><text><![CDATA[Two]]></text></fn></vcard></vcards>
                """.utf8))
        #expect(contents.cards.map(\.formattedName) == ["One & only", "Two"])
        #expect(contents.skippedCount == 1)
        #expect(contents.cards.first?.properties("FN").count == 1)
        #expect(contents.cards.first?.addresses.first?.locality == "Bonn")
        #expect(contents.cards.first?.property("N")?.rawValue == "One;A,B;;;")
    }

    // MARK: - Files that want something else

    @Test func aFileOverTheLimitIsNotRead() {
        #expect(throws: VCardFileError.tooLarge(maximumBytes: 10)) {
            try JCardReader.read(Data(repeating: 0x20, count: 11), maximumBytes: 10)
        }
        #expect(throws: VCardFileError.tooLarge(maximumBytes: 10)) {
            try XCardReader.read(Data(repeating: 0x20, count: 11), maximumBytes: 10)
        }
    }

    @Test func aFileWithTooManyCardsIsNotImported() throws {
        let card = "BEGIN:VCARD\nVERSION:3.0\nFN:a\nEND:VCARD\n"
        let cards = String(repeating: card, count: 3)
        #expect(try VCardFileReader.read(Data(cards.utf8), maximumCards: 3).cards.count == 3)
        #expect(throws: VCardFileError.tooManyCards(maximum: 3)) {
            try VCardFileReader.read(Data((cards + "BEGIN:VCARD\nbroken\nEND:VCARD\n").utf8), maximumCards: 3)
        }
    }

    /// Before, each of these took minutes or gigabytes at the size limit, far below which they are here.
    @Test func whatOnlyCostsTimeOrMemoryIsRefused() {
        func file(_ inside: String) -> Data {
            Data("<vcards xmlns=\"urn:ietf:params:xml:ns:vcard-4.0\"><vcard>\(inside)</vcard></vcards>".utf8)
        }
        let attributes = (0..<20_000).map { " a\($0)=\"\"" }.joined()
        #expect(throws: VCardFileError.unreadable) {
            try XCardReader.read(file("<fn\(attributes)><text>Ada</text></fn>"))
        }
        #expect(throws: VCardFileError.unreadable) {
            try XCardReader.read(file(String(repeating: "<a/>", count: 100_001)))
        }
        // A long text, with what looks like a tag in a comment, is none of that.
        let note = String(repeating: "long ", count: 20_000)
        #expect(throws: Never.self) {
            try XCardReader.read(file("<!-- a <b --><note><text>\(note)</text></note>"))
        }
    }

    @Test(arguments: ["", "{}", "[1,2]", #"["vcalendar",[]]"#, #"["vcard""#, "BEGIN:VCARD"])
    func whatIsNoJCardIsUnreadable(_ text: String) {
        #expect(throws: VCardFileError.unreadable) { try JCardReader.read(Data(text.utf8)) }
    }

    @Test(arguments: ["", "<html/>", "<vcards>", "BEGIN:VCARD", "<vcards xmlns=\"urn:x\"/>"])
    func whatIsNoXCardIsUnreadable(_ text: String) {
        #expect(throws: VCardFileError.unreadable) { try XCardReader.read(Data(text.utf8)) }
    }

    @Test func entitiesAreRefused() throws {
        let secret = FileManager.default.temporaryDirectory.appending(path: "ws62-\(UUID().uuidString)")
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        let declarations = [
            "<!ENTITY a \"aaaaaaaaaa\"><!ENTITY b \"&a;&a;&a;&a;&a;&a;&a;&a;\">",
            "<!ENTITY b SYSTEM \"\(secret.absoluteString)\">",
        ]
        for declaration in declarations {
            let file = "<!DOCTYPE vcards [\(declaration)]><vcards><vcard><fn><text>&b;</text></fn></vcard></vcards>"
            #expect(throws: VCardFileError.unreadable) { try XCardReader.read(Data(file.utf8)) }
            // In UTF-16 the parser has to do it. Refused or empty, the declaration comes to nothing.
            let wide = try #require(file.data(using: .utf16))
            let name = (try? XCardReader.read(wide))?.cards.first?.formattedName ?? ""
            #expect(name.isEmpty)
        }
        let note =
            "<vcards><vcard><note><text><![CDATA[<!DOCTYPE]]></text></note><fn><text>A</text></fn></vcard></vcards>"
        #expect(try XCardReader.read(Data(note.utf8)).cards.count == 1)
    }

    @Test func elementsWithoutEndAreRefused() {
        let deep = "<vcard>" + String(repeating: "<a>", count: 10_000)
        #expect(throws: VCardFileError.unreadable) { try XCardReader.read(Data(deep.utf8)) }
    }

    @Test func theFormatIsReadFromTheFile() throws {
        for name in ["contact-full-ws62.jcard.json", "contact-full-ws62.xcard.xml", Support.as40] {
            let contents = try VCardFileReader.read(try FixtureBytes.data(name))
            #expect(contents.cards.count == 1 && contents.skippedCount == 0, "\(name)")
        }
        #expect(try VCardFileReader.read(Data(" \r\n".utf8)).cards.isEmpty)
        for text in ["{}", "[1,2]", "Name;Phone\r\nAda;1", "%PDF-1.7", "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n"] {
            #expect(throws: VCardFileError.unreadable) { try VCardFileReader.read(Data(text.utf8)) }
        }
        #expect(throws: VCardFileError.tooLarge(maximumBytes: 2)) {
            try VCardFileReader.read(Data("BEGIN".utf8), maximumBytes: 2)
        }
    }

    @Test func oneUnreadableVCardDoesNotCostTheOthers() throws {
        let file = [
            "BEGIN:VCARD", "FN:One", "END:VCARD", "BEGIN:VCARD", "FN:Broken", "no colon here", "END:VCARD",
            "BEGIN:VCARD", "FN:Never ended", "BEGIN:VCARD", "FN:Zoë", "END:VCARD", "BEGIN:VCARD", "FN:Cut",
        ].joined(separator: "\r\n")
        for encoding in [String.Encoding.utf8, .utf16, .isoLatin1] {
            let contents = try VCardFileReader.read(try #require(file.data(using: encoding)))
            #expect(contents.cards.map(\.formattedName) == ["One", "Zoë"], "\(encoding)")
            #expect(contents.skippedCount == 3)
        }
        let marked = Data([0xEF, 0xBB, 0xBF]) + Data("BEGIN:VCARD\nFN:Marked\nEND:VCARD".utf8)
        #expect(try VCardFileReader.read(marked).cards.map(\.formattedName) == ["Marked"])
    }
}
