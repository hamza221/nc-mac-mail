// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import NextcloudMail

@Suite("What the reader's controls say")
@MainActor
struct MessageReaderLabelTests {
    // MARK: - Collapsed messages

    private func spoken(
        _ overrides: [String: Any], threadSubject: String? = "Opening menu", mailbox: ThreadMailboxBadge? = nil
    ) throws -> String {
        ThreadEnvelopeRow(
            row: try SampleRow.make(overrides), threadSubject: threadSubject, mailbox: mailbox, toggle: {}
        ).spokenDescription
    }

    @Test("a collapsed message says unread, sender, preview, date and mailbox")
    func collapsedRow() throws {
        let inbox = MailboxRecord(
            id: 1, accountId: 1, remoteId: 1, name: "INBOX", delimiter: ".", displayName: "INBOX",
            specialRole: "inbox", rawJSON: "{}")
        let label = try spoken(
            ["isSeen": false, "subject": "Re: Opening menu", "previewText": "See you Friday"],
            mailbox: ThreadMailboxBadge(mailbox: inbox, snoozeMailboxId: nil))
        #expect(
            label
                == "Unread, from Sookie <sookie@dragonfly.example>, See you Friday, \(SampleRow.spokenDate), in Inbox")
    }

    @Test("its own subject is said when the thread's is not the same")
    func ownSubject() throws {
        let label = try spoken(["subject": "Dessert", "previewText": "Pie"])
        #expect(label.contains("Dessert — Pie"))
    }

    @Test("an encrypted message says so, never the preview")
    func encrypted() throws {
        let label = try spoken(["isEncrypted": true, "previewText": "-----BEGIN PGP MESSAGE-----"])
        #expect(label.contains("Encrypted message"))
        #expect(!label.contains("BEGIN PGP"))
    }

    @Test("with no preview the subject stands in, and with neither the row says that")
    func fallbacks() throws {
        #expect(try spoken(["subject": "Re: Opening menu"]).contains("Re: Opening menu"))
        #expect(try spoken([:]).contains("No subject"))
    }

    // MARK: - Focus across a toggle

    @Test("focus goes to the control that replaces the pressed one, in the form it had")
    func focusFollows() throws {
        let keyboard = try #require(
            PendingDisclosureFocus(pressed: .expand(4), keyboardFocus: .expand(4), voiceOverFocus: nil))
        #expect(keyboard.control == .collapse(4) && keyboard.keyboard && !keyboard.voiceOver)
        let voiceOver = try #require(
            PendingDisclosureFocus(pressed: .collapse(4), keyboardFocus: .expand(9), voiceOverFocus: .collapse(4)))
        #expect(voiceOver.control == .expand(4) && !voiceOver.keyboard && voiceOver.voiceOver)
    }

    @Test("a click on a control that has no focus moves none")
    func clickMovesNoFocus() {
        #expect(PendingDisclosureFocus(pressed: .expand(4), keyboardFocus: nil, voiceOverFocus: .expand(9)) == nil)
    }

    // MARK: - Reply

    @Test("a follow-up is named and drawn as one, however many recipients it has")
    func replyNames() {
        let followUp = ReplyMode.primary(severalRecipients: true, isFollowUp: true)
        #expect(followUp.title == "Follow up" && followUp.symbol == .answered)
        let all = ReplyMode.primary(severalRecipients: true, isFollowUp: false)
        #expect(all.title == "Reply all" && all.symbol == .replyAll)
        let sender = ReplyMode.primary(severalRecipients: false, isFollowUp: false)
        #expect(sender.title == "Reply" && sender.symbol == .answered)
    }

    // MARK: - Attachments

    private func attachment(_ id: String, name: String?, mime: String?, size: Int64?) throws -> AttachmentRecord {
        var columns: [String: Any] = [
            "messageId": 1, "attachmentId": id, "isInline": false, "isImage": false, "isCalendarEvent": false,
        ]
        columns["fileName"] = name
        columns["mime"] = mime
        columns["size"] = size
        return try JSONDecoder().decode(
            AttachmentRecord.self, from: JSONSerialization.data(withJSONObject: columns))
    }

    @Test("an attachment says its kind and size; same-name ones also say which they are")
    func attachmentDetails() throws {
        let pdf = try #require(UTType.pdf.localizedDescription)
        let size = Int64(2_000_000).formatted(.byteCount(style: .file))
        let files = [
            try attachment("2", name: "scan.pdf", mime: "application/pdf", size: 2_000_000),
            try attachment("3", name: "notes.pdf", mime: "application/octet-stream", size: nil),
            try attachment("4", name: "scan.pdf", mime: "application/pdf", size: 2_000_000),
        ]
        let details = files.map { MessageAttachmentsView<EmptyView>.spokenDetails(of: $0, among: files) }
        #expect(
            details == ["\(pdf), \(size), attachment 1 of 3", pdf, "\(pdf), \(size), attachment 3 of 3"])
    }

    @Test("an attachment with nothing known about it says nothing more")
    func unknownAttachment() throws {
        let file = try attachment("2", name: "README", mime: nil, size: nil)
        #expect(MessageAttachmentsView<EmptyView>.spokenDetails(of: file, among: [file]).isEmpty)
    }
}
