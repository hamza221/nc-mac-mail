// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import Testing

@testable import NextcloudMail

/// The editor's write-back: what changed is rewritten, nothing else moves (ADR-0075).
@Suite("Contact editor draft")
struct ContactDraftTests {
    /// A card as other clients write it: grouped Apple labels, an unknown X- property, a
    /// 2.1-style bare type, a quoted-printable note, and a property this app does not model.
    static let foreign = """
        BEGIN:VCARD\r
        VERSION:3.0\r
        PRODID:-//Apple Inc.//Mac OS X 10.15//EN\r
        UID:ws35-draft\r
        FN:Lorelai Gilmore\r
        N:Gilmore;Lorelai;Victoria;;\r
        ORG:Dragonfly Inn;Front desk\r
        TITLE:Owner\r
        item1.EMAIL;TYPE=INTERNET,WORK,pref:lorelai@dragonfly.example\r
        item1.X-ABLabel:_$!<Work>!$_\r
        EMAIL;TYPE=HOME:lorelai@home.example\r
        TEL;CELL:+1 555 0100\r
        ADR;TYPE=HOME:;;37 Maple St;Stars Hollow;CT;06001;USA\r
        X-SOCIALPROFILE;TYPE=mastodon:https://social.example/@lorelai\r
        CATEGORIES:Family,Inn\r
        BDAY:1968-04-25\r
        X-MS-OL-DESIGN;CHARSET=utf-8:<card xmlns="http://schemas.microsoft.com/office/outlook/12/electronicbusinesscards"/>\r
        GEO:41.56;-72.95\r
        NOTE:Coffee\\, always.\r
        REV:2024-01-01T00:00:00Z\r
        END:VCARD\r

        """

    private func parse(_ text: String) throws -> VCard {
        try #require(try VCardParser.parse(text).first)
    }

    static func card(_ lines: String..., version: String = "3.0") throws -> VCard {
        let text = (["BEGIN:VCARD", "VERSION:\(version)"] + lines + ["END:VCARD", ""]).joined(separator: "\r\n")
        return try #require(try VCardParser.parse(text).first)
    }

    private static let now = Date(timeIntervalSince1970: 1_791_000_000)

    /// The card's lines as the server would get them, without `REV`, which every save writes.
    private static func lines(_ card: VCard) -> [String] {
        String(decoding: VCardSerializer.serialize(card), as: UTF8.self)
            .replacingOccurrences(of: "\r\n ", with: "").components(separatedBy: "\r\n")
            .filter { !$0.isEmpty && !$0.hasPrefix("REV") }
    }

    private static func change(_ draft: ContactDraft) -> (gone: [String], new: [String]) {
        let difference = lines(draft.card(now: now)).difference(from: lines(draft.base))
        return (
            difference.removals.map { if case .remove(_, let line, _) = $0 { line } else { "" } }.sorted(),
            difference.insertions.map { if case .insert(_, let line, _) = $0 { line } else { "" } }.sorted()
        )
    }

    /// Changes the first line of a field.
    nonisolated private static func edit(
        _ field: VCardField, _ change: @escaping @Sendable (inout VCardRow) -> Void
    ) -> @Sendable (inout ContactDraft) -> Void {
        { draft in
            if let index = draft.rows.firstIndex(where: { $0.row.field == field }) { change(&draft.rows[index].row) }
        }
    }

    // MARK: - Reading

    @Test func readsEveryTypedProperty() throws {
        let draft = ContactDraft(card: try parse(Self.foreign))
        #expect(draft.formattedName == "Lorelai Gilmore")
        #expect(draft.given == "Lorelai" && draft.family == "Gilmore" && draft.additional == "Victoria")
        #expect(draft.organization == "Dragonfly Inn" && draft.department == "Front desk")
        #expect(draft.title == "Owner")
        #expect(draft.rows(.email).map(\.row.value) == ["lorelai@dragonfly.example", "lorelai@home.example"])
        #expect(draft.rows(.email).first?.row.label == "Work")
        #expect(draft.rows(.phone).first?.row.types == "CELL")
        #expect(draft.rows(.address).first?.row.components[2] == "37 Maple St")
        #expect(draft.rows(.social).first?.row.types == "MASTODON")
        #expect(draft.categories == ["Family", "Inn"])
        #expect(draft.birthday?.year == 1968)
        #expect(draft[.note] == "Coffee, always.")
        #expect(draft.shown == [.birthday, .detailedName, .note])
        #expect(!draft.hasChanges)
    }

    // MARK: - One edit, one line

    nonisolated struct Edit: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// What the names of the changed lines may be.
        let property: String
        let change: @Sendable (inout ContactDraft) -> Void

        init(_ property: String, _ change: @escaping @Sendable (inout ContactDraft) -> Void) {
            testDescription = property
            self.property = property
            self.change = change
        }
    }

    nonisolated static let edits: [Edit] = [
        Edit("FN") { $0.formattedName = "Ada F." }, Edit("N") { $0.family = "Fifty" },
        Edit("N") { $0.suffix = "Jr., MD" },
        Edit("X-PHONETIC-FIRST-NAME") { $0[.phoneticFirstName] = "Ay-da" },
        Edit("X-PHONETIC-LAST-NAME") { $0[.phoneticLastName] = "" },
        Edit("BDAY") { $0.birthday = VCardDate(year: 1984, month: 2, day: 14) },
        Edit("DEATHDATE") { $0.deathDate = nil }, Edit("BIRTHPLACE") { $0[.birthplace] = "Bonn; Beuel" },
        Edit("DEATHPLACE") { $0[.deathplace] = "Kiel" }, Edit("GENDER") { $0.gender?.code = "O" },
        Edit("TZ") { $0[.timeZone] = "Asia/Tokyo" }, Edit("RELATIONSHIP") { $0[.relationship] = "SISTER" },
        Edit("X-MANAGERSNAME") { $0.manager = VCardManager(name: "Luke, Danes", uid: "luke") },
        Edit("X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR") { $0.isExcludedFromBirthdayCalendar = false },
        Edit("ORG") { $0.department = "Research;Boats" }, Edit("TITLE") { $0.title = "Captain" },
        Edit("NICKNAME") { $0.nickname = "Addie" }, Edit("CATEGORIES") { $0.categories.append("New, group") },
        Edit("NOTE") { $0[.note] = "One\r\nTwo" },
        Edit("PRONOUNS", edit(.pronouns) { $0.value = "they/them" }),
        Edit("GEO", edit(.location) { $0.value = "-33.9, 151.2" }),
        Edit("CLOUD", edit(.cloud) { $0.choose("WORK") }), Edit("LANG", edit(.language) { $0.value = "fr" }),
        Edit("TEL", edit(.phone) { $0.value = "+49 40 1" }), Edit("EMAIL", edit(.email) { $0.value = "a@b.example" }),
        Edit("ADR", edit(.address) { $0.components[3] = "Bonn; Beuel" }),
        Edit("URL", edit(.url) { $0.value = "https://other.example" }),
        Edit("RELATED", edit(.related) { $0.choose("AGENT") }),
        Edit("PHOTO") { $0.photo = .removed },
        Edit("EMAIL") { $0.rows.append(.init(.email, value: "third@example.org")) },
        Edit("IMPP") { $0.rows.append(.init(.messenger, value: "@ada:example.org", types: "MATRIX")) },
        Edit("X-SOCIALPROFILE") { $0.rows.append(.init(.social, value: "https://social.example/@ada")) },
    ]

    /// On a card with every property web Contacts edits, recorded from the server.
    @Test(arguments: edits)
    func anEditOfOneFieldLeavesEveryOtherLineByteForByte(_ edit: Edit) throws {
        let card = try #require(
            try VCardParser.parse(try FixtureBytes.data("contact-full-as30-ws62.vcf")).first)
        var draft = ContactDraft(card: card)
        #expect(!draft.hasChanges)
        edit.change(&draft)
        #expect(draft.hasChanges)
        #expect(draft.problems.isEmpty)
        let (gone, new) = Self.change(draft)
        #expect(!(gone + new).isEmpty)
        #expect(gone.count <= 1 && new.count <= 1)
        for line in gone + new {
            let name = line.prefix { !";:".contains($0) }.split(separator: ".").last.map(String.init)
            #expect(name == edit.property, "\(line)")
        }
    }

    @Test(arguments: ["contact-full-as30-ws62.vcf", "contact-full-as40-ws62.vcf", "contact-web-ws62.vcf"])
    func openingAndSavingChangesNothing(_ name: String) throws {
        let draft = ContactDraft(card: try #require(try VCardParser.parse(try FixtureBytes.data(name)).first))
        let (gone, new) = Self.change(draft)
        #expect(gone.isEmpty && new.isEmpty)
        #expect(!draft.hasChanges && draft.problems.isEmpty)
    }

    @Test func aChangeTakenBackIsNone() throws {
        var draft = ContactDraft(card: try parse(Self.foreign))
        let index = try #require(draft.rows.firstIndex { $0.row.field == .phone })
        let number = draft.rows[index].row.value
        draft.rows[index].row.value = "1"
        #expect(draft.hasChanges)
        draft.rows[index].row.value = number
        draft.birthday = VCardDate(year: 1968, month: 4, day: 25)
        #expect(!draft.hasChanges)
    }

    @Test func aChangedRowKeepsItsGroupAndOtherParameters() throws {
        var draft = ContactDraft(card: try parse(Self.foreign))
        let index = try #require(draft.rows.firstIndex { $0.row.value == "lorelai@dragonfly.example" })
        draft.rows[index].row.value = "lorelai@dragonfly-inn.example"
        let saved = draft.card(now: Self.now)
        let email = try #require(saved.properties.first { $0.isNamed("EMAIL") })
        #expect(email.group == "item1")
        #expect(email.decodedValue() == "lorelai@dragonfly-inn.example")
        #expect(saved.emails.first?.isPreferred == true)
    }

    /// A comma another client left bare in one part of a name is not this edit's business.
    @Test func thePartsOfANameThatStayKeepTheirText() throws {
        var draft = ContactDraft(card: try Self.card("UID:a", "FN:Ada", "N:Forty;Ada;Mary,Jane;;"))
        draft.family = "Fifty, Jr"
        #expect(draft.card(now: Self.now).property("N")?.rawValue == "Fifty\\, Jr;Ada;Mary,Jane;;")
    }

    // MARK: - What a pasted text cannot do

    /// `"\r\n"` is one `Character`, and an escape that looks for either half lets it through.
    @Test func aPastedLineBreakCannotStartAProperty() throws {
        let paste = "x\r\nX-INJECTED:1\nX-INJECTED:2\rX-INJECTED:3"
        var draft = ContactDraft.new(uid: paste)
        draft.formattedName = paste
        (draft.prefix, draft.given, draft.additional, draft.family, draft.suffix) = (paste, paste, paste, paste, paste)
        (draft.nickname, draft.organization, draft.department, draft.title) = (paste, paste, paste, paste)
        (draft.gender, draft.manager) = (VCardGender(code: "F", identity: paste), VCardManager(name: paste, uid: paste))
        for field in ContactField.allCases where field.rows == nil { draft[field] = paste }
        draft.categories = [paste]
        draft.rows = VCardField.allCases.map { field in
            .init(field, value: paste, components: Array(repeating: paste, count: 7), types: "HOME")
        }
        for index in draft.rows.indices where draft.rows[index].row.field != .email {
            draft.rows[index].row.choose(label: paste)
        }
        let saved = draft.card(now: Self.now)
        let read = try parse(String(decoding: VCardSerializer.serialize(saved), as: UTF8.self))
        #expect(!read.properties.contains { $0.isNamed("X-INJECTED") })
        #expect(read.formattedName?.hasPrefix("x\nX-INJECTED:1") == true)

        // The two writes of the contact card in mail go the same way.
        let new = ContactCardActions.newCard(name: paste, email: paste, uid: paste)
        #expect(Self.lines(new).count == 7)
        let base = String(decoding: VCardSerializer.serialize(try Self.card("FN:Ada")), as: UTF8.self)
        let added = try #require(try ContactCardActions.card(adding: paste, to: base))
        #expect(Self.lines(added).count == 5)
    }

    // MARK: - Lines

    @Test func addRemoveAndRetypeRows() throws {
        var draft = ContactDraft(card: try parse(Self.foreign))
        draft.rows.removeAll { $0.row.value == "lorelai@home.example" }
        let phone = try #require(draft.rows.firstIndex { $0.row.field == .phone })
        ContactRowType.choice("HOME").apply(to: &draft.rows[phone].row)
        draft.rows.append(.init(.phone, value: " +1 555 0199 ", types: "WORK"))
        draft.rows.append(.init(.url, value: "https://dragonfly.example/a,b"))
        // One that was added and left empty is not written.
        draft.add(.email)
        let saved = draft.card(now: Self.now)

        #expect(saved.emails.map(\.value) == ["lorelai@dragonfly.example"])
        #expect(saved.phones.map(\.value) == ["+1 555 0100", "+1 555 0199"])
        #expect(saved.phones.first?.types == ["HOME"])
        // URI values are written verbatim, not text-escaped.
        #expect(saved.properties("URL").first?.rawValue == "https://dragonfly.example/a,b")
    }

    @Test func aCustomLabelIsShownEditedAndReplaced() throws {
        let card = try Self.card("UID:a", "FN:Ada", "item1.TEL;TYPE=HOME:1", "item1.X-ABLABEL:Boat house", "TEL:2")
        var draft = ContactDraft(card: card)
        #expect(ContactRowType(of: draft.rows[0].row) == .label)
        #expect(ContactRowType.options(for: draft.rows[0].row).last?.title == "Custom label")
        draft.rows[0].row.label = "Boat"
        #expect(draft.card(now: Self.now).property("X-ABLABEL")?.rawValue == "Boat")

        ContactRowType.choice("WORK").apply(to: &draft.rows[0].row)
        let typed = draft.card(now: Self.now)
        #expect(typed.property("X-ABLABEL") == nil)
        #expect(typed.properties("TEL").first?.serializedLine == "TEL;TYPE=WORK:1")

        // A new label on a line without one.
        ContactRowType.label.apply(to: &draft.rows[1].row)
        draft.rows[1].row.label = "Harbour"
        let labelled = draft.card(now: Self.now)
        #expect(labelled.rows(.phone).last?.label == "Harbour")
    }

    @Test func theTypeMenuHasEachNameOnceAndKeepsWhatTheLineSays() throws {
        let card = try Self.card(
            "UID:a", "FN:Ada", "TEL;TYPE=HOME:1", "TEL;TYPE=HOME,VOICE:2", "TEL;TYPE=X-SHIP:3", "TEL:4", "URL:a.example"
        )
        let rows = card.rows(.phone)
        for row in rows {
            let titles = ContactRowType.options(for: row).map(\.title)
            #expect(Set(titles).count == titles.count)
            #expect(ContactRowType.options(for: row).contains { $0.id == ContactRowType(of: row) })
            // Choosing what is chosen writes nothing.
            var same = row
            ContactRowType(of: row).apply(to: &same)
            #expect(same == row)
        }
        #expect(ContactRowType(of: rows[0]) == .choice("HOME") && ContactRowType(of: rows[1]) == .choice("HOME,VOICE"))
        #expect(ContactRowType(of: rows[2]) == .written("X-SHIP") && ContactRowType(of: rows[3]) == .none)
        #expect(!ContactRowType.options(for: rows[0]).contains { $0.id == .none })
        #expect(ContactRowType.options(for: try #require(card.rows(.url).first)).map(\.id) == [.none, .label])
    }

    // MARK: - Checks

    @Test func whatTheUserDidNotTouchNeverBlocksSaving() throws {
        let card = try Self.card(
            "UID:a", "EMAIL:not an address", "URL:javascript:alert(1)", "GEO:somewhere", "TITLE:Cook")
        var draft = ContactDraft(card: card)
        #expect(draft.problems.isEmpty)
        draft.title = "Chef"
        #expect(draft.problems.isEmpty && draft.hasChanges)
        let (gone, new) = Self.change(draft)
        #expect(gone == ["TITLE:Cook"] && new == ["TITLE:Chef"])

        // Its type is no change of the value.
        ContactRowType.choice("WORK").apply(to: &draft.rows[0].row)
        #expect(draft.problems.isEmpty)
        // Touched, each is checked, and good again when it is put back.
        for (index, problem) in [ContactDraft.Problem.notAnEmail, .notAWebsite, .notALocation].enumerated() {
            let value = draft.rows[index].row.value
            draft.rows[index].row.value += "!"
            #expect(draft.problems == [problem])
            draft.rows[index].row.value = value
        }
        #expect(draft.problems.isEmpty)
    }

    @Test(arguments: [
        ("ada@example.org", true), ("ada.f+tag@mail.example.org", true), ("jörg@münchen.example", true),
        ("ada", false), ("ada@", false), ("@example.org", false), ("ada@example", false), ("a b@example.org", false),
        ("ada@example..org", false), ("ada@-example.org", false), ("a@b@example.org", false), ("a@1.2.3.4", false),
    ])
    func emailAddresses(_ text: String, isOne: Bool) { #expect(ContactLinks.isEmail(text) == isOne) }

    @Test(arguments: [
        ("52.52, 13.405", true), ("52.52;13.405", true), ("geo:52.52,13.405", true), ("-33.9 , 151.2", true),
        ("91, 0", false), ("Berlin", false), ("52", false),
        // A comma for the decimal point makes four numbers, and the first two are another place.
        ("52,52, 13,405", false),
    ])
    func coordinates(_ text: String, areSome: Bool) throws {
        var draft = ContactDraft(card: try Self.card("UID:a", "FN:Ada"))
        draft.rows.append(.init(.location, value: text))
        #expect(draft.problems.isEmpty == areSome)
    }

    @Test func aWebsiteGetsItsSchemeWhenItWasTyped() throws {
        var draft = ContactDraft(card: try Self.card("UID:a", "FN:Ada", "URL:old.example"))
        draft.rows.append(.init(.url, value: "new.example/page"))
        let saved = draft.card(now: Self.now)
        #expect(saved.properties("URL").map(\.rawValue) == ["old.example", "https://new.example/page"])
    }

    // MARK: - Names

    @Test func aNameThatIsMissingIsNotWrittenOnTheSide() throws {
        var draft = ContactDraft(card: try Self.card("UID:a", "N:Danes;Luke;;;", "TITLE:Cook"))
        draft.title = "Chef"
        #expect(draft.card(now: Self.now).formattedName == nil)
        draft.given = "Lucas"
        #expect(draft.card(now: Self.now).formattedName == "Lucas Danes")
    }

    @Test func aContactKeepsSomethingToCallItBy() throws {
        var draft = ContactDraft(card: try Self.card("UID:a", "FN:Ada"))
        draft.formattedName = " "
        #expect(draft.problems == [.noName])
        draft.organization = "Inn"
        #expect(draft.problems.isEmpty && draft.card(now: Self.now).formattedName == "Inn")
    }

    @Test func aNewCardHasUIDNameAndTheScopeGroup() throws {
        var draft = ContactDraft.new(uid: "new-uid", categories: ["Inn"])
        #expect(!draft.hasChanges)
        #expect(draft.rows.map(\.row.field) == [.phone, .email, .address] && draft.shown == [.note])
        draft.formattedName = "Sookie St. James"
        #expect(draft.hasChanges)
        let saved = draft.card(now: Self.now)
        #expect(
            Self.lines(saved) == [
                "BEGIN:VCARD", "VERSION:3.0", "UID:new-uid", "CATEGORIES:Inn", "FN:Sookie St. James",
                "N:James;Sookie St.;;;", "END:VCARD",
            ])
    }

    // MARK: - Fields

    @Test func aFieldThereIsOnceIsNotAddedAgain() throws {
        var draft = ContactDraft(card: try parse(Self.foreign))
        let birthday = draft.birthday
        #expect(draft.add(.birthday) == nil && draft.birthday == birthday)
        #expect(draft.add(.email) != nil && draft.rows(.email).count == 3)
        draft.add(.anniversary, today: Date(timeIntervalSince1970: 1_791_000_000))
        #expect(draft.anniversary?.year == 2026)
        draft.add(.gender)
        #expect(draft.shown.contains(.gender) && draft.gender == nil)
        draft.remove(.birthday)
        #expect(draft.card(now: Self.now).property("BDAY") == nil)
    }

    @Test func everyFieldOfTheWebCanBeAdded() {
        #expect(Set(ContactField.common + ContactField.more) == Set(ContactField.allCases))
        #expect(ContactField.common.count + ContactField.more.count == ContactField.allCases.count)
        #expect(Set(ContactField.allCases.compactMap(\.rows)) == Set(VCardField.allCases))
        for field in VCardField.allCases { #expect(ContactField(field).rows == field) }
    }

    // MARK: - Dates

    @Test func theYearCanGoAndComeBack() throws {
        let day = try #require(VCardDate(year: 1984, month: 2, day: 29))
        let yearless = try #require(ContactDay.change(day, year: nil))
        #expect(yearless.year == nil && yearless.month == 2 && yearless.day == 29)
        // 2027 has no 29 February.
        #expect(ContactDay.change(yearless, year: 2027)?.day == 28)
        #expect(ContactDay.change(day, year: nil, month: 4, number: 31)?.day == 30)
        let date = try #require(ContactDay.date(day))
        #expect(ContactDay.vcard(date) == day)
    }

    /// A 3.0 card has no way to leave a year out but Apple's, which is also the server's.
    @Test func aDateWithoutAYearIsWrittenTheWayItsVersionCan() throws {
        for (version, line) in [("3.0", "BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14"), ("4.0", "BDAY:--0214")] {
            var draft = ContactDraft(card: try Self.card("UID:a", "FN:Ada", version: version))
            draft.birthday = VCardDate(year: nil, month: 2, day: 14)
            #expect(Self.change(draft).new == [line])
        }
    }

    // MARK: - Picture and revision

    @Test func photoSetAndRemoveIn3And4() throws {
        let bytes = Data([0xFF, 0xD8, 0xFF, 0xE0])
        var three = ContactDraft(card: try parse(Self.foreign))
        three.photo = .set(bytes, subtype: "jpeg")
        let saved3 = three.card(now: Self.now)
        let photo3 = try #require(saved3.property("PHOTO"))
        #expect(photo3.parameterValues("ENCODING") == ["b"])
        #expect(saved3.photo?.data == bytes)

        let v4 = try parse(Self.foreign.replacingOccurrences(of: "VERSION:3.0", with: "VERSION:4.0"))
        var four = ContactDraft(card: v4)
        four.photo = .set(bytes, subtype: "jpeg")
        let saved4 = four.card(now: Self.now)
        #expect(saved4.property("PHOTO")?.rawValue.hasPrefix("data:image/jpeg;base64,") == true)
        #expect(saved4.photo?.data == bytes)

        var removed = ContactDraft(card: saved3)
        removed.photo = .removed
        #expect(removed.card(now: Self.now).property("PHOTO") == nil)
    }

    @Test func revisionIsUTCBasicFormat() {
        #expect(ContactDraft.revision(Date(timeIntervalSince1970: 0)) == "19700101T000000Z")
    }
}
