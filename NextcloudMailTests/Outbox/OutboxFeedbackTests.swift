// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Outbox feedback")
struct OutboxFeedbackTests {
    private func item(row: Int64, remote: Int64, status: Int = 0) -> OutboxItem {
        OutboxItem(
            OutboxMessageRecord(
                id: row, accountId: 7, remoteId: remote, failed: status != 0, syncedAt: 0,
                rawJSON: #"{"status":\#(status)}"#))
    }

    @Test func aFailureOutlivesALaterSuccess() {
        var feedback = OutboxFeedback()
        let failure = feedback.failed(.delete, on: item(row: 1, remote: 51))
        feedback.succeeded(.sendNow, on: item(row: 2, remote: 52))
        #expect(feedback.failures == [failure])
        #expect(feedback.success != nil)
        feedback.clearSuccess()
        #expect(feedback.failures == [failure])
        feedback.dismiss(failure.id)
        #expect(feedback.failures.isEmpty)
    }

    @Test func tryingAgainReplacesTheFailure() {
        var feedback = OutboxFeedback()
        let message = item(row: 1, remote: 51)
        feedback.failed(.sendNow, on: message)
        feedback.started(.sendNow, on: message)
        #expect(feedback.failures.isEmpty)
        feedback.failed(.sendNow, on: message)
        feedback.failed(.sendNow, on: message)
        #expect(feedback.failures.count == 1)
        feedback.succeeded(.delete, on: message)
        #expect(feedback.failures.isEmpty)
    }

    /// A refresh rewrites the table, so row 1 can be another message afterwards.
    @Test func recoveryFindsTheSameMessageAfterARefresh() {
        var feedback = OutboxFeedback()
        let failure = feedback.failed(.sendNow, on: item(row: 1, remote: 51))
        let moved = item(row: 2, remote: 51)
        #expect(OutboxFeedback.recovery(for: failure, in: [item(row: 1, remote: 50), moved]) == .retry(moved))
        #expect(OutboxFeedback.recovery(for: failure, in: [item(row: 1, remote: 50)]) == nil)
    }

    @Test func aSendTheMailServerRefusedIsEditedNotRepeated() {
        var feedback = OutboxFeedback()
        let refused = item(row: 1, remote: 51, status: 10)
        let send = feedback.failed(.sendNow, on: refused)
        #expect(OutboxFeedback.recovery(for: send, in: [refused]) == .edit(refused))
        let delete = feedback.failed(.delete, on: refused)
        #expect(OutboxFeedback.recovery(for: delete, in: [refused]) == .retry(refused))
    }
}
