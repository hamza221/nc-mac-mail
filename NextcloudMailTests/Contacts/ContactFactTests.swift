// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import Testing

@testable import NextcloudMail

/// What the card says, in which order, and what of it can be opened.
@Suite("Contact card facts")
struct ContactFactTests {
    private static let english = Locale(identifier: "en_GB")

    @Test func aCardWithEverythingReadsInTheWebsOrder() throws {
        let card = try #require(try VCardParser.parse(try FixtureBytes.data("contact-full-as30-ws62.vcf")).first)
        let facts = ContactFact.all(card, locale: Self.english)
        #expect(
            facts.map(\.spoken) == [
                "Title, Navigator", "Organization, Globex, Inc. · Research", "Phone, Work mobile, +49 30 123-456",
                "Phone, Home, +1-555-0100", "Email, Boat house, boat@example.org", "Email, ada@example.org",
                "Federated Cloud ID, Home, ada@cloud.example.org",
                "Address, Home, Hauptstr. 5\n14467 Potsdam\nGermany", "Birthday, 14 February",
                "Website, https://example.org/a?b=c,d;e", "Line manager, Grace Boss", "Place of birth, Berlin, Mitte",
                "Anniversary, 21 June 2010", "Date of death, 1 March", "Place of death, Potsdam",
                "Detailed name, Dr. Ada Mary,Jane Forty", "Nickname, Addie, Countess", "Phonetic first name, Eida",
                "Phonetic last name, Fohti", "Gender, Female · Lady", "Pronouns, she/her", "Pronouns, sie",
                "Location, 52.52, 13.405", "Spoken languages, English", "Spoken languages, German",
                "Related contacts, Friend, urn:uuid:ws62-friend", "Related contacts, Assistant, Kirk Gleason",
                "Relationship to you, Friend", "Time zone, Europe/Berlin",
            ])
        // Nothing the card shows is listed again as another app's, and nothing of another app is lost.
        #expect(ContactOtherProperties.of(card).map(\.name) == ["X-CUSTOM"])
    }

    @Test func aLabelOfAnUnknownLineStaysWithIt() throws {
        let card = try ContactDraftTests.card(
            "UID:a", "item1.TEL:1", "item1.X-ABLABEL:Boat", "item2.X-ABDATE:2010-01-01", "item2.X-ABLABEL:First day",
            "item3.X-ABDATE:2011-01-01", "item3.X-ABLABEL:_$!<Anniversary>!$_")
        #expect(ContactOtherProperties.of(card).map { $0.group } == ["item2", "item2"])
    }

    @Test(arguments: [
        ("https://example.org/a?b=c", "https://example.org/a?b=c"), ("HTTP://example.org", "HTTP://example.org"),
        ("example.org", "https://example.org"), ("example.org:8080/x", "https://example.org:8080/x"),
        ("www.münchen.example/a", "https://www.xn--mnchen-3ya.example/a"),
        ("javascript:alert(1)", nil), ("  JavaScript:alert(1)", nil), ("file:///etc/passwd", nil),
        ("ftp://example.org", nil), ("mailto:a@example.org", nil), ("data:text/html,x", nil), ("tel:123", nil),
        ("nextcloud://login/server:x", nil), ("example.org:pw@evil.example", nil), ("https://", nil), ("", nil),
        ("//example.org", nil), ("just words", nil), ("https://a b.example", nil),
        ("java\nscript:alert(1)", nil),
    ])
    func onlyWebPagesOpen(_ text: String, opens: String?) {
        #expect(ContactLinks.website(text)?.absoluteString == opens)
    }

    @Test func aSocialProfileOpensOnlyWithItsScheme() throws {
        let card = try ContactDraftTests.card(
            "UID:a", "X-SOCIALPROFILE;TYPE=MASTODON:@ada@social.example", "X-SOCIALPROFILE:javascript:alert(1)",
            "X-SOCIALPROFILE:social.example/ada", "X-SOCIALPROFILE;TYPE=nextcloud:x-evil://run",
            "X-SOCIALPROFILE;TYPE=nextcloud:https://cloud.example/u/ada", "IMPP;TYPE=XMPP:xmpp:ada@example.org")
        let facts = ContactFact.all(card)
        #expect(facts.compactMap(\.link).map(\.absoluteString) == ["https://cloud.example/u/ada"])
        #expect(facts.count == 6)
        #expect(ContactLinks.profile(card)?.absoluteString == "https://cloud.example/u/ada")
    }

    @Test func numbersAndPages() throws {
        #expect(ContactLinks.tel("+49 (30) 12-34")?.absoluteString == "tel:+49301234")
        #expect(ContactLinks.tel("ask me") == nil)
        let server = try #require(URL(string: "https://cloud.example/nc"))
        #expect(
            ContactLinks.talk(with: "a&b c", on: server)?.absoluteString
                == "https://cloud.example/nc/index.php/apps/spreed/?callUser=a%26b%20c")
        #expect(
            ContactLinks.profileSettings(on: server)?.absoluteString
                == "https://cloud.example/nc/index.php/settings/user")
    }

    @Test func aRepairIsSaidInOneLine() {
        #expect(
            ContactRepairText.of([
                .removedRepeatedTypes(property: "TEL"), .removedRepeatedTypes(property: "EMAIL"),
                .addedName("Luke Danes"),
            ])
                == "This contact can be repaired: remove repeated types and add the name “Luke Danes”."
        )
    }

    @Test func peopleAreFoundByEveryWord() {
        let people = ["Luke Danes", "Mia Thermopolis", "Lukas Meier"].map { ContactPerson(uid: $0, name: $0) }
        #expect(ContactPerson.matching("", in: people).map(\.name) == ["Lukas Meier", "Luke Danes", "Mia Thermopolis"])
        #expect(ContactPerson.matching("dan luk", in: people).map(\.name) == ["Luke Danes"])
    }
}
