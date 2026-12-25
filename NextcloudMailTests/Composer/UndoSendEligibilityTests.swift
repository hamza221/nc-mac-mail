// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// Undo is offered exactly while the sender would accept it, and losing it is said.
@Suite("Undo-send eligibility")
@MainActor
struct UndoSendEligibilityTests {
    typealias Notice = PendingSendsModel.Notice

    private func draft(_ state: String?, sendAt: Int64? = nil) -> DraftRecord {
        var draft = DraftRecord(accountId: 1, createdAt: 0, updatedAt: 0)
        draft.sendState = state
        draft.sendRequestedAt = 100
        draft.sendAt = sendAt
        return draft
    }

    private func kind(
        _ state: String?, sendAt: Int64? = nil, refused: Bool = false, at now: TimeInterval
    )
        -> Notice.Kind?
    {
        PendingSendsModel.kind(
            of: draft(state, sendAt: sendAt), undoRefused: refused, now: Date(timeIntervalSince1970: now))
    }

    @Test func undoLastsAsLongAsTheWindow() {
        let deadline = Date(timeIntervalSince1970: 110)
        #expect(kind("undo", at: 109.9) == Notice.Kind.undoable(until: deadline))
        // The row can sit in `undo` past its window while another send holds the drain.
        #expect(kind("undo", at: 110) == Notice.Kind.sending(undoRefused: false))
        #expect(kind("queued", at: 101) == Notice.Kind.sending(undoRefused: false))
        #expect(kind("sending", at: 101) == Notice.Kind.sending(undoRefused: false))
        #expect(kind("undo", refused: true, at: 101) == Notice.Kind.sending(undoRefused: true))
    }

    @Test func scheduledAndClosingDraftsHaveNoNotice() {
        #expect(kind("undo", sendAt: 5_000, at: 101) == nil)
        #expect(kind("closing", at: 101) == nil)
        #expect(kind(nil, at: 101) == nil)
    }

    private func announcement(
        _ kind: Notice.Kind, after previous: Notice.Kind?, wasSending: Bool = true
    ) -> PendingSendsModel.Announcement? {
        PendingSendsModel.announcement(
            for: Notice(draftId: 1, accountId: 1, subject: "Lunch", kind: kind), previous: previous,
            wasSending: wasSending)
    }

    @Test func expiryIsAnnouncedOnceAndNamesTheDraft() throws {
        let undoable = Notice.Kind.undoable(until: .distantFuture)
        let expired = try #require(announcement(.sending(undoRefused: false), after: undoable))
        #expect(expired.urgent)
        #expect(expired.message.contains("Lunch"))
        #expect(announcement(.sending(undoRefused: false), after: .sending(undoRefused: false)) == nil)
        // The refusal was announced where it happened.
        #expect(announcement(.sending(undoRefused: true), after: undoable) == nil)
    }

    @Test func aFailureIsAnnouncedOnlyWhenItHappens() {
        let failed = Notice.Kind.failed(reason: nil)
        #expect(announcement(failed, after: .sending(undoRefused: false))?.urgent == true)
        #expect(announcement(failed, after: failed, wasSending: false) == nil)
        #expect(announcement(failed, after: nil, wasSending: false) == nil)
    }

    @Test func draftsWithoutASubjectStillHaveAName() {
        let notice = Notice(draftId: 1, accountId: 1, subject: " ", kind: .sent)
        #expect(notice.displaySubject == String(localized: "No subject"))
    }
}
