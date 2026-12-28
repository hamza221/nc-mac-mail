// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailCore

@Suite("Contact search text")
struct ContactSearchTextTests {
    @Test(arguments: [
        ("+49 30 123-456", "4930123456"), ("+49 (0)30 123 456", "4930123456"), ("0049 (0)30/123.456", "004930123456"),
        ("(030) 123", "030123"), ("(0)30 1", "0301"), ("tel:+1-555-0100;ext=12", "15550100"), ("٠١٢", "012"),
        ("none", ""),
    ])
    func onlyTheDigitsCount(_ number: String, _ digits: String) {
        #expect(ContactSearchText.phoneDigits(number) == digits)
    }

    @Test func takesWhatAPersonWouldType() throws {
        let text = ContactSearchText(card: try VCardPropertyTests.card(VCardPropertyTests.as30))
        #expect(text.phones.split(separator: " ").contains("123456"))
        #expect(text.categories == ["Sailing", "Book club"])
        #expect(text.title == "Navigator")
        #expect(text.notes.contains("regatta, and tea"))
        #expect(text.related == "Kirk Gleason Grace Boss")
        #expect(text.phonetic == "Eida Fohti")
    }
}
