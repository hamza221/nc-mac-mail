// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Testing

@testable import NextcloudMail

@Suite("What a sidebar row says")
struct SidebarRowAccessibilityTests {
    @Test("a count is spoken with the noun it counts, singular and plural")
    func nouns() {
        #expect(SidebarCount.contacts(1).spoken == "1 contact")
        #expect(SidebarCount.contacts(7).spoken == "7 contacts")
        #expect(SidebarCount.members(1).spoken == "1 member")
        #expect(SidebarCount.members(12).spoken == "12 members")
        #expect(SidebarCount.outgoingMessages(1).spoken == "1 outgoing message")
        #expect(SidebarCount.outgoingMessages(3).spoken == "3 outgoing messages")
    }

    @Test("a row that draws no number says none")
    func zero() {
        #expect(SidebarCount.contacts(0).spoken == nil)
        #expect(SidebarCount.members(0).spoken == nil)
        #expect(SidebarCount.outgoingMessages(0).spoken == nil)
    }

    @Test("a folder says every state that applies, and an ordinary one says nothing")
    func folderStates() {
        #expect(MailboxRowState.spoken(isSubscribed: true, isShared: false, hasSyncFailure: false).isEmpty)
        #expect(
            MailboxRowState.spoken(isSubscribed: false, isShared: false, hasSyncFailure: false) == "Not subscribed")
        #expect(
            MailboxRowState.spoken(isSubscribed: false, isShared: true, hasSyncFailure: true)
                == "Shared folder, Not subscribed, Last sync failed")
    }
}
