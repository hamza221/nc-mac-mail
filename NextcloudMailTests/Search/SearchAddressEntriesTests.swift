// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Addresses still being typed when Search is pressed")
struct SearchAddressEntriesTests {
    @Test("text left in every field becomes part of the query")
    func pendingTextIsCommitted() {
        var entries = SearchAddressEntries()
        var parameters = SearchQuery.Parameters(to: ["a@example.com"])
        entries[.from] = " luke@diner.example "
        entries[.to] = "b@example.com"
        entries[.cc] = "Sookie <sookie@dragonfly.example>"
        entries[.bcc] = "c@example.com, d@example.com"

        #expect(entries.commitAll(into: &parameters).isEmpty)
        #expect(parameters.from == "luke@diner.example")
        #expect(parameters.to == ["a@example.com", "b@example.com"])
        #expect(parameters.cc == ["sookie@dragonfly.example"])
        #expect(parameters.bcc == ["c@example.com", "d@example.com"])
        #expect(SearchAddressKind.allCases.allSatisfy { entries[$0].isEmpty })
    }

    @Test("an incomplete address is refused, kept and marked; the valid fields still commit")
    func invalidIsKept() {
        var entries = SearchAddressEntries()
        var parameters = SearchQuery.Parameters()
        entries[.to] = "sookie"
        entries[.cc] = "a@example.com"
        entries[.bcc] = "b@example.com, nobody"

        #expect(entries.commitAll(into: &parameters) == [.to, .bcc])
        #expect(entries.invalid == [.to, .bcc])
        #expect(entries[.to] == "sookie")
        #expect(entries[.bcc] == "b@example.com, nobody")
        #expect(parameters.to.isEmpty)
        #expect(parameters.cc == ["a@example.com"])
        #expect(parameters.bcc.isEmpty)
    }

    @Test("editing the text clears its mark, and so does correcting it")
    func editingClearsTheMark() {
        var entries = SearchAddressEntries()
        var parameters = SearchQuery.Parameters()
        entries[.to] = "sookie"
        entries.commit(.to, into: &parameters)
        entries[.to] = "sookie@"
        #expect(entries.invalid.isEmpty)
        #expect(!entries.commit(.to, into: &parameters))
        entries[.to] = "sookie@dragonfly.example"
        #expect(entries.commit(.to, into: &parameters))
        #expect(entries.invalid.isEmpty)
        #expect(parameters.to == ["sookie@dragonfly.example"])
    }

    @Test("From takes one address: a second one replaces it, two at once are refused")
    func oneFrom() {
        var entries = SearchAddressEntries()
        var parameters = SearchQuery.Parameters(from: "a@example.com")
        entries[.from] = "b@example.com"
        #expect(entries.commit(.from, into: &parameters))
        #expect(parameters.from == "b@example.com")
        entries[.from] = "c@example.com, d@example.com"
        #expect(!entries.commit(.from, into: &parameters))
        #expect(parameters.from == "b@example.com")
    }

    @Test("blank text is nothing to correct, and a duplicate adds nothing")
    func blankAndDuplicate() {
        var entries = SearchAddressEntries()
        var parameters = SearchQuery.Parameters(to: ["a@example.com"])
        entries[.to] = "A@Example.com"
        entries[.cc] = "   "
        #expect(entries.commitAll(into: &parameters).isEmpty)
        #expect(parameters.to == ["a@example.com"])
        #expect(parameters.cc.isEmpty)
    }
}
