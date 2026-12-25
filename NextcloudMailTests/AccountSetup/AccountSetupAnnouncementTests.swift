// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@MainActor
@Suite("Account setup announcements")
struct AccountSetupAnnouncementTests {
    private final class NoConsent: OAuthConsenting {
        func obtainConsent(
            at url: URL, isConnected: @escaping @MainActor () async -> Bool
        ) async -> OAuthConsentResult { .aborted }
    }

    private final class Spoken {
        var feedback: [AccountSetupFeedback] = []
    }

    @Test func everyFailedTryIsAnnouncedOnceEvenWithTheSameError() async throws {
        let server = try #require(URL(string: "https://cloud.example.com"))
        var form = AccountSetupForm()
        form.emailAddress = "name@example.com"
        form.password = "secret"
        form.setMode(.manual)
        form.setIMAPHost("mail.example.com")
        let spoken = Spoken()
        let model = AccountSetupModel(
            store: try MailStore.inMemory(),
            identity: ServerIdentity(serverURL: server, loginName: "user"),
            run: { _ in .failure(.connectFailed(service: "SMTP", reason: "CONNECTION_ERROR")) },
            consent: NoConsent(),
            form: form,
            announce: { spoken.feedback.append($0) })

        for _ in 0..<2 {
            model.submit()
            await model.finish()
        }
        #expect(spoken.feedback == [.unreachable(.smtp), .unreachable(.smtp)])
        #expect(model.feedback == .unreachable(.smtp))
        #expect(model.form.imapHost == "mail.example.com")
    }
}
