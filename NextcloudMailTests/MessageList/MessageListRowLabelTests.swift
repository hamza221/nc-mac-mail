// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("What a message row says")
@MainActor
struct MessageListRowLabelTests {
    private func attachments(_ names: [String]) -> MessageRowAdornments {
        MessageRowAdornments(
            attachments: names.enumerated().map { index, name in
                AttachmentChip(messageId: 1, attachmentId: "\(index)", fileName: name)
            })
    }

    @Test("a thread says how many of its messages are unread; a single message only that it is")
    func unread() throws {
        let several = try SampleRow.make(["threadCount": 5, "threadUnreadCount": 3])
        #expect(MessageListRow(row: several).spokenDescription.hasPrefix("3 unread messages, from Sookie"))
        let one = try SampleRow.make(["threadCount": 5, "threadUnreadCount": 1])
        #expect(MessageListRow(row: one).spokenDescription.hasPrefix("1 unread message, from Sookie"))
        let single = try SampleRow.make(["threadUnreadCount": 1])
        #expect(MessageListRow(row: single).spokenDescription.hasPrefix("Unread, from Sookie"))
        let read = try SampleRow.make(["threadCount": 5])
        #expect(MessageListRow(row: read).spokenDescription.hasPrefix("from Sookie"))
    }

    @Test("the value names the attachments the row draws and counts the rest")
    func attachmentNames() throws {
        let row = try SampleRow.make(["hasAttachments": true])
        #expect(
            MessageListRow(row: row, adornments: attachments(["a.pdf"])).spokenAttachments == "Attachment: a.pdf")
        #expect(
            MessageListRow(row: row, adornments: attachments(["a.pdf", "b.pdf", "c.pdf", "d.pdf", "e.pdf"]))
                .spokenAttachments == "Attachments: a.pdf, b.pdf, c.pdf and 2 more")
    }

    @Test("a row that draws no attachment names says none")
    func noNames() throws {
        let row = try SampleRow.make(["hasAttachments": true])
        #expect(MessageListRow(row: row).spokenAttachments == nil)
        #expect(MessageListRow(row: row, adornments: attachments(["a.pdf"]), isCompact: true).spokenAttachments == nil)
    }
}
