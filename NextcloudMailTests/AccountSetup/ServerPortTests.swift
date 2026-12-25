// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Testing

@testable import NextcloudMail

@Suite("Server port rule")
struct ServerPortTests {
    @Test(arguments: [("1", true), (" 993 ", true), ("65535", true), ("0", false), ("65536", false), ("-1", false)])
    func onlyPortsFromOneTo65535AreValid(typed: String, valid: Bool) {
        #expect(ServerPort.isValid(ServerPort.value(of: typed)) == valid)
    }

    @Test(arguments: ["", "imap", "99.3", "99999999999999999999"])
    func whatIsNotAWholeNumberIsNoPort(typed: String) {
        #expect(!ServerPort.isValid(ServerPort.value(of: typed)))
    }

    @Test func theReasonNamesTheField() {
        #expect(ServerPort.problem(993, field: "IMAP Port") == nil)
        #expect(
            ServerPort.problem(65_536, field: "SMTP Port") == "SMTP Port must be a whole number from 1 to 65535.")
    }

    @Test func manualSetupRefusesWhatSettingsRefuses() {
        var form = AccountSetupForm()
        form.emailAddress = "name@example.com"
        form.password = "secret"
        form.setMode(.manual)
        form.setIMAPHost("mail.example.com")
        form.imapPort = 65_535
        #expect(form.canSubmitManual)
        form.imapPort = 65_536
        #expect(!form.canSubmitManual)
        form.imapPort = 993
        form.setSMTPPort(65_536)
        #expect(!form.canSubmitManual)
    }

    @Test func aJMAPAddressWithABadPortSaysSo() {
        #expect(JMAPServerLocation.problem(in: "mail.example.com:8443") == nil)
        #expect(
            JMAPServerLocation.problem(in: "mail.example.com:65536")
                == "The port of the JMAP server must be a whole number from 1 to 65535.")
        #expect(JMAPServerLocation.problem(in: "ftp://a.example") == "Enter a server name or an http(s) address")
    }
}
