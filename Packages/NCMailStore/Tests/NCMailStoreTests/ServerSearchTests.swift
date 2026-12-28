// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NCMailStore

/// What a search sends to the server, and what its hits may write (ADR-0160).
@Suite("Server search")
struct ServerSearchTests {
    typealias Flags = SearchQuery.FlagFilter
    typealias Parameters = SearchQuery.Parameters

    @Test(arguments: [
        // The longest word only: the server would join several with OR.
        (SearchQuery(text: "the hedgehog"), "subject:hedgehog from:hedgehog to:hedgehog match:anyof"),
        (SearchQuery(text: "a@dragonfly.org"), "subject:dragonfly from:dragonfly to:dragonfly match:anyof"),
        (SearchQuery(text: "Müll"), "subject:M%C3%BCll from:M%C3%BCll to:M%C3%BCll match:anyof"),
        // `match:anyof` would turn the sheet's sender into an alternative to the text.
        (
            SearchQuery(text: "rota", parameters: Parameters(subject: "rescue", from: "a@b.c", cc: ["d@e.f"])),
            "subject:rota from:rota to:rota match:anyof cc:d%40e%2Ef"
        ),
        (
            SearchQuery(text: "", parameters: Parameters(subject: "rescue", from: " a+b:c@d ", to: ["x@y", "z@y"])),
            "subject:rescue from:a%2Bb%3Ac%40d to:x%40y to:z%40y"
        ),
        (SearchQuery(text: "", parameters: Parameters(sentAfter: 100, sentBefore: 200)), "start:100 end:199"),
        (
            SearchQuery(
                text: "",
                flags: Flags(
                    unreadOnly: true, starredOnly: true, withAttachmentsOnly: true, importantOnly: true,
                    mentionsMeOnly: true)),
            "is:unread is:starred is:important flags:attachments mentions:true"
        ),
    ])
    func filterSentToTheServer(_ query: SearchQuery, _ expected: String) {
        #expect(query.serverFilter == expected)
    }

    @Test(arguments: [
        SearchQuery(text: ""),
        SearchQuery(text: "a"),
        SearchQuery(text: "a-b"),
        SearchQuery(text: "hedgehog", parameters: Parameters(body: "census")),
        SearchQuery(text: "", flags: Flags(toMeOnly: true)),
        SearchQuery(text: "", parameters: Parameters(tags: ["$label1"])),
    ])
    func nothingToAskTheServer(_ query: SearchQuery) {
        #expect(query.serverFilter == nil)
    }

    @Test("a hit never overwrites a mirrored row, or brings back one with a queued operation")
    func insertMissingLeavesLocalChangesAlone() async throws {
        let store = try MailStore.inMemory()
        let account = try #require(
            try await store.upsert(accounts: [
                AccountWrite(
                    identity: ServerIdentity(serverURL: "https://one.example.invalid/", loginName: "lorelai"),
                    remoteId: 1, name: "Work", emailAddress: "lorelai@example.invalid")
            ]).first)
        let mailbox = try #require(
            try await store.upsert(
                mailboxes: [
                    MailboxWrite(
                        accountId: account.id, remoteId: 5, name: "INBOX", displayName: "Inbox", isSubscribed: true)
                ],
                accountId: account.id
            ).first)
        func envelope(_ remoteId: Int64, subject: String = "server", thread: String? = nil) -> EnvelopeWrite {
            EnvelopeWrite(
                remoteId: remoteId, mailboxId: mailbox.id, accountId: account.id,
                sentAt: remoteId, syncedAt: 1, threadRootId: thread, subject: subject)
        }
        let known = try #require(try await store.upsert(envelopes: [envelope(1, subject: "local")]).first)
        _ = try await store.enqueue(
            [
                PendingOperationRecord(
                    kind: "delete", accountId: account.id, messageId: 90, payloadJSON: #"{"remoteId":2}"#,
                    createdAt: 1, baseSyncedAt: 1),
                PendingOperationRecord(
                    kind: "deleteThread", accountId: account.id, messageId: 91, threadRootId: "<root>",
                    payloadJSON: #"{"remoteId":30}"#, createdAt: 1, baseSyncedAt: 1),
            ],
            applying: [LocalEffect(messageIds: []), LocalEffect(messageIds: [])])

        let inserted = try await store.insertMissing(envelopes: [
            envelope(1), envelope(2), envelope(3, thread: "<root>"), envelope(4), envelope(5, thread: "<other>"),
        ])

        #expect(inserted == 2)
        let rows = try await store.messages(mailboxId: mailbox.id, view: .flat, range: 0..<10)
        #expect(rows.map(\.remoteId) == [5, 4, 1])
        #expect(try await store.message(id: known)?.subject == "local")
        #expect(try await store.search(SearchQuery(text: "server"), limit: 10).count == 2)
    }
}
