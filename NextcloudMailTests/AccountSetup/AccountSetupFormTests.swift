// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import Testing

@testable import NextcloudMail

@Suite("Account setup form")
struct AccountSetupFormTests {
    @Test func defaultsAreIMAP993SSLAndSMTP587STARTTLS() {
        let form = AccountSetupForm()
        #expect(form.mode == .auto)
        #expect(form.imapPort == 993 && form.imapSecurity == .ssl)
        #expect(form.smtpPort == 587 && form.smtpSecurity == .tls)
    }

    @Test(
        "security sets the port",
        arguments: [
            (AccountSetupForm.Security.none, 143, 587),
            (.tls, 143, 587),
            (.ssl, 993, 465),
        ])
    func securityCouplesThePort(security: AccountSetupForm.Security, imap: Int, smtp: Int) {
        var form = AccountSetupForm()
        form.setIMAPSecurity(security)
        form.setSMTPSecurity(security)
        #expect(form.imapPort == imap)
        #expect(form.smtpPort == smtp)
    }

    @Test func smtpMirrorsIMAPUntilAnSMTPFieldIsEdited() {
        var form = AccountSetupForm()
        form.setIMAPHost("mail.example.com")
        form.setIMAPUser("alice")
        form.setIMAPPassword("secret")
        #expect(form.smtpHost == "mail.example.com")
        #expect(form.smtpUser == "alice")
        #expect(form.smtpPassword == "secret")

        form.setSMTPHost("smtp.example.com")
        form.setIMAPHost("imap.example.com")
        form.setIMAPUser("bob")
        form.setIMAPPassword("other")
        #expect(form.smtpHost == "smtp.example.com")
        #expect(form.smtpUser == "alice")
        #expect(form.smtpPassword == "secret")
    }

    @Test func anyEditedSMTPFieldSeversTheCoupling() {
        for edit: (inout AccountSetupForm) -> Void in [
            { $0.setSMTPUser("x") }, { $0.setSMTPPassword("x") }, { $0.setSMTPPort(25) }, { $0.setSMTPSecurity(.ssl) },
        ] {
            var form = AccountSetupForm()
            edit(&form)
            form.setIMAPHost("imap.example.com")
            #expect(form.smtpHost.isEmpty)
        }
    }

    @Test func imapSecurityDoesNotTouchSMTP() {
        var form = AccountSetupForm()
        form.setIMAPSecurity(.tls)
        #expect(form.smtpPort == 587 && form.smtpSecurity == .tls)
    }

    @Test func enteringManualFillsUsersAndPasswordsFromAuto() {
        var form = AccountSetupForm()
        form.emailAddress = "alice@example.com"
        form.password = "secret"
        form.setMode(.manual)
        #expect(form.imapUser == "alice@example.com" && form.smtpUser == "alice@example.com")
        #expect(form.imapPassword == "secret" && form.smtpPassword == "secret")

        var edited = AccountSetupForm()
        edited.emailAddress = "alice@example.com"
        edited.imapUser = "kept"
        edited.setMode(.manual)
        #expect(edited.imapUser == "kept")
    }

    @Test(
        "the web client's email check",
        arguments: [
            ("name@example.com", true), ("a.b+c@sub.example.org", true), ("user@localhost", true),
            ("user@[127.0.0.1]", true), ("\"quoted name\"@example.com", true),
            ("name@example", false), ("name", false), ("@example.com", false), ("a b@example.com", false),
        ])
    func emailValidation(address: String, valid: Bool) {
        #expect(AccountSetupForm.isValidEmail(address) == valid)
    }

    @Test func theFormatHintShowsOnlyForATypedInvalidAddress() {
        var form = AccountSetupForm()
        #expect(!form.showsEmailFormatHint)
        form.emailAddress = "name@"
        #expect(form.showsEmailFormatHint)
        form.emailAddress = "name@example.com"
        #expect(!form.showsEmailFormatHint)
    }

    @Test func autoNeedsAValidAddressAndAPasswordUnlessBothProvidersAreConfigured() {
        var form = AccountSetupForm()
        form.emailAddress = "name@example.com"
        #expect(!form.canSubmitAuto)
        form.password = "secret"
        #expect(form.canSubmitAuto)
        form.password = ""
        form.googleOAuthURL = "https://accounts.google.com/?state=_state_"
        #expect(!form.canSubmitAuto)
        form.microsoftOAuthURL = "https://login.microsoftonline.com/?state=_state_"
        #expect(form.canSubmitAuto)
        form.emailAddress = "invalid"
        #expect(!form.canSubmitAuto)
    }

    @Test func manualNeedsEveryField() {
        var form = AccountSetupForm()
        form.mode = .manual
        form.emailAddress = "name@example.com"
        form.setIMAPHost("mail.example.com")
        form.setIMAPUser("name")
        #expect(!form.canSubmitManual)
        form.setIMAPPassword("secret")
        #expect(form.canSubmitManual)
        form.smtpPort = 0
        #expect(!form.canSubmitManual)
    }

    @Test func providersAreDetectedAndOAuthHidesThePasswords() {
        var form = AccountSetupForm()
        form.mode = .manual
        form.setIMAPHost("imap.gmail.com")
        #expect(form.provider == .google)
        #expect(!form.usesOAuth)
        #expect(form.submitLabel == "Connect")
        form.googleOAuthURL = "https://accounts.google.com/o?state=_state_&login_hint=_email_"
        #expect(form.usesOAuth)
        #expect(form.submitLabel == "Sign in with Google")

        form.setIMAPHost("outlook.office365.com")
        #expect(form.provider == .microsoft)
        #expect(!form.usesOAuth)
        form.microsoftOAuthURL = "https://login.microsoftonline.com/?state=_state_"
        #expect(form.submitLabel == "Sign in with Microsoft")
        form.mode = .auto
        #expect(form.submitLabel == "Connect")
    }

    @Test func theRequestTrimsHostsAndDropsPasswordsForOAuth() {
        var form = AccountSetupForm()
        form.emailAddress = "name@gmail.com"
        form.setIMAPHost(" imap.gmail.com ")
        form.setIMAPPassword("secret")
        #expect(form.request.imapHost == "imap.gmail.com")
        #expect(form.request.smtpHost == "imap.gmail.com")
        #expect(form.request.authMethod == "password")
        #expect(form.request.imapPassword == "secret")

        form.setIMAPHost("imap.gmail.com")
        form.googleOAuthURL = "https://accounts.google.com/o?state=_state_"
        #expect(form.request.authMethod == "xoauth2")
        #expect(form.request.imapPassword == nil && form.request.smtpPassword == nil)
    }

    @Test func theOAuthURLCarriesTheStateAndTheEncodedAddress() {
        var form = AccountSetupForm()
        form.setIMAPHost("imap.gmail.com")
        form.googleOAuthURL = "https://accounts.google.com/o?state=_state_&login_hint=_email_"
        let url = form.oauthURL(state: "abc", email: "a+b@gmail.com")
        #expect(url?.absoluteString == "https://accounts.google.com/o?state=abc&login_hint=a%2Bb%40gmail.com")
    }

    // MARK: - OIDC (nextcloud/mail#13317)

    /// The `oidc_providers` initial-state entry's shape, as `PageController::index` builds it.
    static func oidc(
        name: String = "Corp SSO", domain: String = "corp.example", imapHost: String = "imap.corp.example"
    ) -> OidcProvider {
        OidcProvider(
            name: name, emailDomain: domain, imapHost: imapHost, imapPort: 143, imapSslMode: "tls",
            smtpHost: "smtp.corp.example", smtpPort: 465, smtpSslMode: "ssl",
            authorizeUrl:
                "https://cloud.example.com/index.php/apps/mail/integration/oidc-auth/start?providerId=3&state=_state_")
    }

    @Test func providersMatchTheDomainAfterTheLastAtCaseInsensitively() {
        let corp = Self.oidc()
        let other = Self.oidc(name: "Other", domain: "other.example")
        #expect(OidcProvider.matching("Alice@CORP.Example", in: [other, corp]) == corp)
        #expect(OidcProvider.matching("\"a@b\"@other.example", in: [corp, other]) == other)
        #expect(OidcProvider.matching("alice@sub.corp.example", in: [corp]) == nil)
        #expect(OidcProvider.matching("alice", in: [corp]) == nil)
        #expect(OidcProvider.matching("alice@corp.example", in: []) == nil)
    }

    @Test func aMatchingAddressPrefillsTheProvidersServersWithTheAddressAsUser() {
        var form = AccountSetupForm()
        form.oidcProviders = [Self.oidc()]
        form.emailAddress = "alice@corp.example"
        #expect(form.imapHost == "imap.corp.example" && form.imapPort == 143 && form.imapSecurity == .tls)
        #expect(form.smtpHost == "smtp.corp.example" && form.smtpPort == 465 && form.smtpSecurity == .ssl)
        #expect(form.imapUser == "alice@corp.example" && form.smtpUser == "alice@corp.example")

        // A list that arrives after the address was typed fills them in just the same.
        var late = AccountSetupForm()
        late.emailAddress = "bob@corp.example"
        #expect(late.imapHost.isEmpty)
        late.oidcProviders = [Self.oidc()]
        #expect(late.imapHost == "imap.corp.example" && late.smtpUser == "bob@corp.example")
    }

    @Test func anOIDCAddressSignsInThroughItsProviderWithoutAPassword() {
        var form = AccountSetupForm()
        form.oidcProviders = [Self.oidc()]
        form.emailAddress = "alice@corp.example"
        #expect(form.provider == .oidc("Corp SSO"))
        #expect(form.isOidcAccount && form.usesOAuth)
        #expect(form.canSubmitAuto)
        #expect(!form.isMissingPassword)
        #expect(form.submitLabel == "Connect to Corp SSO")
        form.setMode(.manual)
        #expect(form.canSubmitManual)
        #expect(form.submitLabel == "Connect to Corp SSO")

        let request = form.request
        #expect(request.authMethod == "xoauth2")
        #expect(request.imapPassword == nil && request.smtpPassword == nil)
        #expect(request.imapHost == "imap.corp.example" && request.smtpPort == 465)
    }

    @Test func theAuthorizeURLCarriesTheMintedState() {
        var form = AccountSetupForm()
        form.oidcProviders = [Self.oidc()]
        form.emailAddress = "alice@corp.example"
        #expect(
            form.oauthURL(state: "1.abc", email: form.emailAddress)?.absoluteString
                == "https://cloud.example.com/index.php/apps/mail/integration/oidc-auth/start?providerId=3&state=1.abc")
    }

    @Test func aNamelessProviderIsCalledByItsDomain() {
        var form = AccountSetupForm()
        form.oidcProviders = [Self.oidc(name: "")]
        form.emailAddress = "alice@corp.example"
        #expect(form.submitLabel == "Connect to corp.example")
    }

    @Test func googlesServersWinOverAMatchedDomain() {
        var form = AccountSetupForm()
        form.oidcProviders = [Self.oidc(imapHost: "imap.gmail.com")]
        form.emailAddress = "alice@corp.example"
        #expect(form.provider == .google)
        #expect(!form.isOidcAccount && !form.usesOAuth)
        #expect(!form.canSubmitAuto)
    }

    @Test func noMatchingProviderKeepsThePasswordRules() {
        var form = AccountSetupForm()
        form.oidcProviders = [Self.oidc()]
        form.emailAddress = "alice@example.com"
        #expect(form.provider == nil && !form.usesOAuth)
        #expect(form.imapHost.isEmpty)
        #expect(!form.canSubmitAuto)
        #expect(form.request.authMethod == "password")
    }

    @Test func theWebSetupIsOfferedOnlyWhileTheProvidersAreUnknown() throws {
        var form = AccountSetupForm()
        form.emailAddress = "alice@corp.example"
        #expect(form.offersWebSetupForSingleSignOn)
        form.setIMAPHost("imap.gmail.com")
        #expect(!form.offersWebSetupForSingleSignOn)
        form.setIMAPHost("")
        form.oidcProviders = []
        #expect(!form.offersWebSetupForSingleSignOn)

        let server = try #require(URL(string: "https://cloud.example.com/nc"))
        #expect(
            MailWebPage.setup.url(server: server).absoluteString
                == "https://cloud.example.com/nc/index.php/apps/mail/setup")
        #expect(
            MailWebPage.home.url(server: server).absoluteString == "https://cloud.example.com/nc/index.php/apps/mail/")
    }

    @Test func discoveryFillsTheManualFieldsWithAutosPassword() {
        var form = AccountSetupForm()
        form.emailAddress = "name@example.com"
        form.password = "secret"
        form.apply(
            DiscoveredConfiguration(
                imap: DiscoveredServer(username: nil, host: "imap.example.com", port: 143, security: .tls),
                smtp: DiscoveredServer(username: "u", host: "smtp.example.com", port: 465, security: .ssl)))
        #expect(form.imapUser == "name@example.com" && form.imapHost == "imap.example.com")
        #expect(form.imapPort == 143 && form.imapSecurity == .tls && form.imapPassword == "secret")
        #expect(form.smtpUser == "u" && form.smtpPort == 465 && form.smtpSecurity == .ssl)
    }

    // MARK: - JMAP (nextcloud/mail#14216, #14218)

    @Test(
        "the JMAP server field reads a host or an http(s) URL as AccountFormJmap does",
        arguments: [
            ("mail.example.com", JMAPServerLocation(host: "mail.example.com", port: 443, usesTLS: true, path: "")),
            (
                " https://Mail.Example.com/.well-known/jmap ",
                JMAPServerLocation(host: "mail.example.com", port: 443, usesTLS: true, path: "/.well-known/jmap")
            ),
            (
                "http://mail.example.com",
                JMAPServerLocation(host: "mail.example.com", port: 80, usesTLS: false, path: "")
            ),
            (
                "mail.example.com:8443/jmap/",
                JMAPServerLocation(host: "mail.example.com", port: 8443, usesTLS: true, path: "/jmap/")
            ),
        ])
    func jmapServerParses(text: String, location: JMAPServerLocation) {
        #expect(JMAPServerLocation(text) == location)
    }

    @Test("anything else is not a JMAP server", arguments: ["", "   ", "ftp://mail.example.com", "https://"])
    func jmapServerRejects(text: String) {
        #expect(JMAPServerLocation(text) == nil)
    }

    @Test func theJMAPServerFieldLeavesOutTheSchemesDefaultPort() {
        #expect(
            JMAPServerLocation(host: "a.example", port: 443, usesTLS: true, path: "").formatted == "https://a.example")
        #expect(
            JMAPServerLocation(host: "a.example", port: 443, usesTLS: false, path: "/s").formatted
                == "http://a.example:443/s")
        #expect(JMAPServerLocation.empty.formatted == "")
    }

    @Test func manualJMAPSendsTheEndpointProtocolAndPathAndNoSMTP() throws {
        var form = AccountSetupForm()
        form.accountName = "J"
        form.emailAddress = "j@example.com"
        form.password = "secret"
        form.setMode(.manual)
        form.mailProtocol = .jmap
        #expect(!form.canSubmit)

        form.jmapServer = "https://jmap.example.com:8443/session"
        #expect(form.jmapUser == "j@example.com" && form.jmapPassword == "secret")
        #expect(form.canSubmit)

        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(form.request)) as? [String: Any]
        let sent = try #require(body)
        #expect(sent["protocol"] as? String == "jmap")
        #expect(sent["imapHost"] as? String == "jmap.example.com")
        #expect(sent["imapPort"] as? Int == 8443)
        #expect(sent["imapSslMode"] as? String == "yes")
        #expect(sent["imapUser"] as? String == "j@example.com")
        #expect(sent["imapPassword"] as? String == "secret")
        #expect(sent["path"] as? String == "/session")
        #expect(sent["authMethod"] as? String == "password")
        #expect(sent.keys.filter { $0.hasPrefix("smtp") }.isEmpty)
    }

    @Test func aJMAPServerWithoutAPathLetsTheServerPickIt() throws {
        var form = AccountSetupForm()
        form.mailProtocol = .jmap
        form.jmapServer = "jmap.example.com"
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(form.request)) as? [String: Any]
        #expect(try #require(body)["path"] == nil)
    }

    @Test func goingBackToAutoOrLosingJMAPIsIMAPAgain() {
        var form = AccountSetupForm()
        form.setMode(.manual)
        form.mailProtocol = .jmap
        form.setMode(.auto)
        #expect(form.mailProtocol == .imap)

        form.mailProtocol = .jmap
        form.offersJMAP = false
        #expect(form.mailProtocol == .imap)
    }

    @Test func aJMAPAccountIsNeverAGoogleOrMicrosoftSignIn() {
        var form = AccountSetupForm()
        form.googleOAuthURL = "https://accounts.google.com/o?state=_state_"
        form.setIMAPHost("imap.gmail.com")
        #expect(form.usesOAuth)
        form.mailProtocol = .jmap
        #expect(form.provider == nil && !form.usesOAuth)
    }
}

@Suite("Account setup feedback")
struct AccountSetupFeedbackTests {
    @Test(
        "every CouldNotConnectException reason, both services",
        arguments: [
            ("IMAP", "AUTHENTICATION_WRONG_PASSWORD", "IMAP username or password is wrong"),
            ("SMTP", "AUTHENTICATION_WRONG_PASSWORD", "SMTP username or password is wrong"),
            ("IMAP", "CONNECTION_ERROR", "IMAP server is not reachable"),
            ("SMTP", "CONNECTION_ERROR", "SMTP server is not reachable"),
            ("IMAP", "AUTHENTICATION_DENIED", "IMAP server denied authentication"),
            ("SMTP", "AUTHENTICATION_DENIED", "SMTP server denied authentication"),
            ("IMAP", "AUTHENTICATION", "IMAP authentication error"),
            ("SMTP", "AUTHENTICATION", "SMTP authentication error"),
            ("IMAP", "OTHER", "IMAP connection failed"),
            ("SMTP", "OTHER", "SMTP connection failed"),
            ("JMAP", "AUTHENTICATION_WRONG_PASSWORD", "JMAP username or password is wrong"),
            ("JMAP", "CONNECTION_ERROR", "JMAP server is not reachable"),
            ("JMAP", "AUTHENTICATION_DENIED", "JMAP server denied authentication"),
            ("JMAP", "AUTHENTICATION", "JMAP connection failed"),
            ("JMAP", "OTHER", "JMAP connection failed"),
            ("SIEVE", "CONNECTION_ERROR", "There was an error while setting up your account"),
        ])
    func connectFailures(service: String, reason: String, text: String) {
        #expect(AccountSetupFeedback(.connectFailed(service: service, reason: reason)).text == text)
    }

    @Test func aRateLimitIsDiscoveryUnavailable() {
        #expect(
            AccountSetupFeedback(.rateLimited(retryAfter: nil)).text
                == "Configuration discovery temporarily not available. Please try again later.")
    }

    @Test(
        "anything else is the generic line",
        arguments: [
            MailError.server(status: 500, message: "Could not create account"), .forbidden, .notFound,
            .transport(URLError(.notConnectedToInternet)),
        ])
    func otherFailuresAreGeneric(error: MailError) {
        #expect(AccountSetupFeedback(error) == .generic)
        #expect(AccountSetupFeedback.generic.text == "There was an error while setting up your account")
    }

    @Test func theFlowsOwnLines() {
        #expect(
            AccountSetupFeedback.discoveryFailed.text
                == "Configuration discovery failed. Please use the manual settings")
        #expect(AccountSetupFeedback.consentAborted.text == "Authorization pop-up closed")
        #expect(AccountSetupFeedback.passwordRequired.text == "Password required")
        #expect(
            AccountSetupFeedback.linkProvider(.google).text
                == "Account created. Please follow the pop-up instructions to link your Google account")
        #expect(!AccountSetupFeedback.linkProvider(.microsoft).isError)
        #expect(
            AccountSetupFeedback.linkProvider(.oidc("Corp SSO")).text
                == "Account created. Please follow the pop-up instructions to link your Corp SSO account")
    }
}
