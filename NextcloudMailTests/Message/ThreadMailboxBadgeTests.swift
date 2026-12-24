// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Testing

@testable import NextcloudMail

/// The mailbox icon and name beside each message of a thread (nextcloud/mail#13486).
@Suite("Thread mailbox badge")
@MainActor
struct ThreadMailboxBadgeTests {
    private func mailbox(
        remoteId: Int64 = 1010, name: String, displayName: String, role: String?, rawJSON: String = "{}"
    ) -> MailboxRecord {
        MailboxRecord(
            id: 10, accountId: 1, remoteId: remoteId, name: name, delimiter: ".", displayName: displayName,
            specialRole: role, rawJSON: rawJSON)
    }

    @Test("a special-use mailbox shows its own glyph and the translated name, not the server's")
    func specialUse() {
        let sent = ThreadMailboxBadge(
            mailbox: mailbox(name: "Sent Messages", displayName: "Sent Messages", role: "sent"), snoozeMailboxId: nil)
        #expect(sent.symbol == .sent && sent.name == "Sent")
        let inbox = ThreadMailboxBadge(
            mailbox: mailbox(name: "INBOX", displayName: "INBOX", role: "inbox"), snoozeMailboxId: nil)
        #expect(inbox.symbol == .inbox && inbox.name == "Inbox")
    }

    @Test("an ordinary mailbox shows the folder glyph and the server's display name")
    func ordinary() {
        let badge = ThreadMailboxBadge(
            mailbox: mailbox(name: "Projects", displayName: "Projects", role: nil), snoozeMailboxId: nil)
        #expect(badge.symbol == .folder && badge.name == "Projects")
    }

    @Test("a shared folder and the account's snooze folder take the sidebar's glyphs")
    func sharedAndSnooze() {
        let shared = mailbox(name: "Team", displayName: "Team", role: nil, rawJSON: #"{"shared":true}"#)
        #expect(ThreadMailboxBadge(mailbox: shared, snoozeMailboxId: nil).symbol == .sharedFolder)
        let snoozed = mailbox(remoteId: 77, name: "Snoozed", displayName: "Snoozed", role: nil)
        #expect(ThreadMailboxBadge(mailbox: snoozed, snoozeMailboxId: 77).symbol == .snooze)
        #expect(ThreadMailboxBadge(mailbox: snoozed, snoozeMailboxId: 78).symbol == .folder)
    }
}
