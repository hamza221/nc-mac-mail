// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Testing

@testable import NextcloudMail

@Suite("Widget row accessibility")
struct WidgetAccessibilityTests {
    @Test func onlyAnUnreadMessageIsNamedUnread() {
        var item = WidgetSnapshot.Item(id: 1, subject: "Minutes", sender: "Alice", sentAt: 0, isUnread: true)
        #expect(item.accessibleName == "Unread, Alice, Minutes")
        item.isUnread = false
        #expect(item.accessibleName == "Alice, Minutes")
    }
}
