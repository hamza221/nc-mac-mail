// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Testing

@testable import NextcloudMail

/// Choices that write or delete at once must never read the same.
@Suite("Telling choices apart")
struct DisambiguationTests {
    private func contact(
        _ name: String?, emails: [String] = [], phones: [String] = [], organization: String? = nil,
        book: String? = "Contacts"
    ) -> Disambiguation.Item {
        .contact(name: name, emails: emails, phones: phones, organization: organization, bookName: book)
    }

    private func texts(_ items: Disambiguation.Item...) -> [String] { Disambiguation.labels(items).map(\.text) }

    @Test func namesakesShowTheirAddressElsePhoneElseOrganisation() {
        #expect(
            texts(
                contact("Alice", emails: ["a@one.example"], phones: ["1"]), contact("Alice", phones: ["2"]),
                contact("Alice", organization: "Acme"))
                == ["Alice (a@one.example)", "Alice (2)", "Alice (Acme)"])
    }

    @Test func theAddressBookIsAddedOnlyWhereItHelps() {
        #expect(
            texts(
                contact("Alice", emails: ["a@x.example"], book: "Home"),
                contact("alice", emails: ["A@x.example"], book: "Work"),
                contact("Bob", emails: ["b@x.example"], book: "Work"))
                == ["Alice (a@x.example, Home)", "alice (A@x.example, Work)", "Bob (b@x.example)"])
    }

    @Test func oneBookFallsBackToTheRestOfTheCardThenToNumbers() {
        #expect(
            texts(
                contact("Alice", emails: ["a@x.example"], phones: ["1"]),
                contact("Alice", emails: ["a@x.example"], phones: ["2"]))
                == ["Alice (a@x.example, 1)", "Alice (a@x.example, 2)"])
        let same = contact("Alice", emails: ["a@x.example"])
        #expect(texts(same, same) == ["Alice (a@x.example, 1 of 2)", "Alice (a@x.example, 2 of 2)"])
    }

    @Test func unnamedContactsDiffer() {
        #expect(
            texts(contact(nil, phones: ["1"]), contact("", book: "Home"), contact(nil, book: "Work"))
                == ["Unnamed contact (1)", "Unnamed contact (Home)", "Unnamed contact (Work)"])
    }

    @Test func aCardNamedAfterItsAddressDoesNotRepeatIt() {
        #expect(texts(contact("a@x.example", emails: ["a@x.example"], phones: ["1"])) == ["a@x.example (1)"])
    }

    @Test func aRecordIsReadFromItsCard() {
        let record = ContactRecord(
            addressBookId: 1, href: "/a.vcf",
            vcard: "BEGIN:VCARD\r\nVERSION:3.0\r\nFN:Alice\r\nEMAIL:a@x.example\r\nTEL:1\r\nEND:VCARD\r\n",
            displayName: "Alice", syncedAt: 0)
        #expect(
            Disambiguation.Item.contact(record, bookName: "Home")
                == Disambiguation.Item(name: "Alice", detail: "a@x.example", extras: ["Home", "1"]))
    }

    @MainActor
    @Test func addressBookSwitchesHaveUniqueNames() {
        let books = [
            AddressBookRecord(loginId: 1, url: "https://c.example/me/contacts/", displayName: "Contacts"),
            AddressBookRecord(
                loginId: 1, url: "https://c.example/me/contacts_shared_by_alice/", displayName: "Contacts",
                sharedBy: "principals/users/alice"),
            AddressBookRecord(loginId: 1, url: "https://c.example/me/work/", displayName: "Work"),
        ]
        let labels = AddressBooksSheet.switchLabels(books)
        #expect(
            books.map { labels[$0.url] } == [
                "Show Contacts in Contacts", "Show Contacts (shared by alice) in Contacts", "Show Work in Contacts",
            ])
    }
}
