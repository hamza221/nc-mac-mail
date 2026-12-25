// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet

/// The account form's values and every rule the web client's `AccountForm.vue` applies to
/// them, as a value type so the rules are testable without a view or a server.
///
/// Nothing here talks to anything: ``AccountSetupModel`` owns the flow and mutates this.
struct AccountSetupForm: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        case auto
        case manual

        var id: String { rawValue }
    }

    /// The server's `*SslMode` values. `tls` is STARTTLS, as in the web client.
    enum Security: String, CaseIterable, Identifiable {
        case none
        case ssl
        case tls

        var id: String { rawValue }

        var label: String {
            switch self {
            case .none: String(localized: "None")
            case .ssl: String(localized: "SSL/TLS")
            case .tls: String(localized: "STARTTLS")
            }
        }

        /// The port the web client switches to when the security changes.
        var imapPort: Int { self == .ssl ? 993 : 143 }
        var smtpPort: Int { self == .ssl ? 465 : 587 }
    }

    enum Provider: Equatable {
        case google
        case microsoft
        /// An admin-registered OIDC provider (nextcloud/mail#13317), by its display name.
        case oidc(String)
    }

    var mode: Mode = .auto
    var accountName = ""
    var emailAddress = "" {
        didSet { followOidcMatch(from: OidcProvider.matching(oldValue, in: oidcProviders ?? [])) }
    }
    /// Auto mode's password.
    var password = ""
    var classificationEnabled = true

    var imapHost = ""
    var imapPort = 993
    var imapSecurity: Security = .ssl
    var imapUser = ""
    var imapPassword = ""
    var smtpHost = ""
    var smtpPort = 587
    var smtpSecurity: Security = .tls
    var smtpUser = ""
    var smtpPassword = ""
    /// SMTP host, user and password follow IMAP's until any SMTP field is edited by hand.
    private(set) var mirrorsSMTP = true

    /// IMAP/SMTP or JMAP. Manual mode offers the choice; discovery sets it in Auto mode.
    var mailProtocol: MailProtocol = .imap
    /// Whether the server can create JMAP accounts (Mail 6.0). ``AccountSetupModel`` turns it
    /// off on evidence of an older server; unknown counts as yes (ADR-0125).
    var offersJMAP = true {
        didSet { if !offersJMAP { mailProtocol = .imap } }
    }
    /// The JMAP server as the web's `AccountFormJmap` takes it: a host or an http(s) URL with
    /// optional port and session path, parsed by ``JMAPServerLocation``.
    var jmapServer = ""
    var jmapUser = ""
    var jmapPassword = ""

    /// The login's provider sign-in URLs (`google-oauth-url`, `microsoft-oauth-url`); nil when
    /// the admin has not configured that provider.
    var googleOAuthURL: String?
    var microsoftOAuthURL: String?
    /// The admin's OIDC providers. nil means the client cannot know them, which is the case
    /// on every server today: the web page's `oidc_providers` initial state is their only
    /// user-readable source ([ADR-0124](../../../docs/decisions/0124-oidc-accounts-are-set-up-in-the-browser-until-mail-exposes-its-providers.md)).
    var oidcProviders: [OidcProvider]? {
        didSet { followOidcMatch(from: OidcProvider.matching(emailAddress, in: oldValue ?? [])) }
    }

    // MARK: - Mode

    /// Entering Manual fills empty users with the address and empty passwords with Auto's;
    /// entering Auto goes back to IMAP, which discovery then may change.
    mutating func setMode(_ newMode: Mode) {
        mode = newMode
        guard newMode == .manual else {
            mailProtocol = .imap
            return
        }
        if imapUser.isEmpty { imapUser = emailAddress }
        if imapPassword.isEmpty { imapPassword = password }
        if smtpUser.isEmpty { smtpUser = emailAddress }
        if smtpPassword.isEmpty { smtpPassword = password }
        if jmapUser.isEmpty { jmapUser = emailAddress }
        if jmapPassword.isEmpty { jmapPassword = password }
    }

    var isJMAP: Bool { mailProtocol == .jmap }

    // MARK: - IMAP edits, mirrored into SMTP while the coupling holds

    mutating func setIMAPHost(_ value: String) {
        imapHost = value
        if mirrorsSMTP { smtpHost = value }
    }

    mutating func setIMAPUser(_ value: String) {
        imapUser = value
        if mirrorsSMTP { smtpUser = value }
    }

    mutating func setIMAPPassword(_ value: String) {
        imapPassword = value
        if mirrorsSMTP { smtpPassword = value }
    }

    mutating func setIMAPSecurity(_ value: Security) {
        imapSecurity = value
        imapPort = value.imapPort
    }

    // MARK: - SMTP edits, each of which severs the coupling

    mutating func setSMTPHost(_ value: String) {
        smtpHost = value
        mirrorsSMTP = false
    }

    mutating func setSMTPUser(_ value: String) {
        smtpUser = value
        mirrorsSMTP = false
    }

    mutating func setSMTPPassword(_ value: String) {
        smtpPassword = value
        mirrorsSMTP = false
    }

    mutating func setSMTPPort(_ value: Int) {
        smtpPort = value
        mirrorsSMTP = false
    }

    mutating func setSMTPSecurity(_ value: Security) {
        smtpSecurity = value
        smtpPort = value.smtpPort
        mirrorsSMTP = false
    }

    // MARK: - Discovery

    /// Writes a discovered configuration into the Manual fields, as `applyAutoConfig` does,
    /// so a later failure leaves the user something to correct.
    mutating func apply(_ discovered: DiscoveredConfiguration) {
        if let imap = discovered.imap {
            imapUser = imap.username ?? emailAddress
            imapHost = imap.host
            imapPort = imap.port
            imapSecurity = imap.security
            imapPassword = password
        }
        if let smtp = discovered.smtp {
            smtpUser = smtp.username ?? emailAddress
            smtpHost = smtp.host
            smtpPort = smtp.port
            smtpSecurity = smtp.security
            smtpPassword = password
        }
    }

    // MARK: - OIDC

    /// The provider whose domain the address is in, whatever the servers say — the web
    /// client's `oidcProvider`.
    var oidcProvider: OidcProvider? { OidcProvider.matching(emailAddress, in: oidcProviders ?? []) }

    /// The web client's `isOidcAccount`: a matched domain, unless the servers are Google's or
    /// Microsoft's, whose own sign-in wins.
    var isOidcAccount: Bool {
        if case .oidc = provider { return true }
        return false
    }

    /// The web client's `applyOidcProvider`: the admin's servers, with the address as both
    /// users. Passwords are left alone; an OIDC account sends none.
    mutating func apply(_ oidc: OidcProvider) {
        imapHost = oidc.imapHost
        imapPort = oidc.imapPort
        imapSecurity = Security(rawValue: oidc.imapSslMode) ?? .ssl
        imapUser = emailAddress
        smtpHost = oidc.smtpHost
        smtpPort = oidc.smtpPort
        smtpSecurity = Security(rawValue: oidc.smtpSslMode) ?? .tls
        smtpUser = emailAddress
    }

    /// The web client's `oidcProvider` watcher: the servers are filled in when the address
    /// first matches a provider (or matches a different one), not on every keystroke.
    private mutating func followOidcMatch(from previous: OidcProvider?) {
        guard let match = oidcProvider, match != previous else { return }
        apply(match)
    }

    /// Whether to offer the web client's setup page for single sign-on: only while the
    /// provider list is unknown, and not for Google or Microsoft, which have their own hint.
    var offersWebSetupForSingleSignOn: Bool { oidcProviders == nil && provider == nil }

    /// Writes a unified-discovery candidate into the Manual fields of its protocol and
    /// switches to it, as the web's `applyCandidate` does.
    mutating func apply(_ candidate: DiscoveryCandidate) {
        switch candidate {
        case .imap(let imap):
            mailProtocol = .imap
            apply(
                DiscoveredConfiguration(
                    imap: DiscoveredServer(imap.incoming), smtp: imap.outgoing.map(DiscoveredServer.init)))
        case .jmap(let jmap):
            mailProtocol = .jmap
            jmapServer = JMAPServerLocation(jmap).formatted
            jmapUser = jmap.endpoint.username
            jmapPassword = password
        }
    }

    // MARK: - Validation

    /// The web client's `isValidEmail` regular expression, verbatim.
    static func isValidEmail(_ value: String) -> Bool {
        guard let emailPattern else { return false }
        return value.wholeMatch(of: emailPattern) != nil
    }

    /// A constant pattern: nil only if it stopped compiling, which the tests would catch.
    nonisolated(unsafe) private static let emailPattern = try? Regex(
        #"(([^<>()\[\]\\.,;:\s@"]+(\.[^<>()\[\]\\.,;:\s@"]+)*)|(".+"))@(localhost|((\[[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\])|(([a-zA-Z\-0-9]+\.)+[a-zA-Z]{2,})))"#
    )

    /// Shown live under the address once something has been typed.
    var showsEmailFormatHint: Bool { !emailAddress.isEmpty && !Self.isValidEmail(emailAddress) }

    /// The domain the first ISPDB lookup asks about.
    var emailDomain: String { emailAddress.split(separator: "@").last.map(String.init) ?? "" }

    /// Google, Microsoft and OIDC providers sign in to IMAP; a JMAP account never signs in
    /// through them (the web's `!this.isJmap && …`).
    var provider: Provider? {
        if isJMAP { return nil }
        if imapHost == "imap.gmail.com" || smtpHost == "smtp.gmail.com" { return .google }
        if imapHost == "outlook.office365.com" || smtpHost == "outlook.office365.com" { return .microsoft }
        return oidcProvider.map { .oidc($0.displayName) }
    }

    /// The provider's sign-in URL template, when the detected provider is configured.
    var oauthURLTemplate: String? {
        switch provider {
        case .google: googleOAuthURL
        case .microsoft: microsoftOAuthURL
        case .oidc: oidcProvider?.authorizeUrl
        case nil: nil
        }
    }

    var usesOAuth: Bool { oauthURLTemplate != nil }

    /// The web client's `isDisabledAuto`: a password is optional only when both providers
    /// are configured, whatever the address — or when the address is an OIDC provider's,
    /// whose form has no password field. (The web client still asks for one there unless
    /// Google and Microsoft are both configured, which leaves Auto unusable; ADR-0124.)
    var canSubmitAuto: Bool {
        guard Self.isValidEmail(emailAddress) else { return false }
        if isOidcAccount { return true }
        return !(googleOAuthURL == nil && password.isEmpty) && !(microsoftOAuthURL == nil && password.isEmpty)
    }

    var canSubmitManual: Bool {
        guard Self.isValidEmail(emailAddress) else { return false }
        if isJMAP {
            return JMAPServerLocation(jmapServer) != nil && !jmapUser.isEmpty && !jmapPassword.isEmpty
        }
        return ServerPort.isValid(imapPort) && ServerPort.isValid(smtpPort)
            && !imapHost.isEmpty && !imapUser.isEmpty && (usesOAuth || !imapPassword.isEmpty)
            && !smtpHost.isEmpty && !smtpUser.isEmpty && (usesOAuth || !smtpPassword.isEmpty)
    }

    var canSubmit: Bool { mode == .auto ? canSubmitAuto : canSubmitManual }

    /// The submit check after discovery: OAuth needs no password, anything else does.
    var isMissingPassword: Bool {
        guard !usesOAuth else { return false }
        if mode == .auto, password.isEmpty { return true }
        if isJMAP { return jmapPassword.isEmpty }
        return mode == .manual && (imapPassword.isEmpty || smtpPassword.isEmpty)
    }

    /// The idle label of the submit button.
    var submitLabel: String {
        // OIDC names its provider in both modes, as the web client does.
        if case .oidc(let name) = provider { return String(localized: "Connect to \(name)") }
        if mode == .manual, usesOAuth {
            return provider == .google
                ? String(localized: "Sign in with Google") : String(localized: "Sign in with Microsoft")
        }
        return String(localized: "Connect")
    }

    /// The request `createAccount` sends: hosts trimmed, passwords omitted for OAuth. A JMAP
    /// account sends its endpoint in the `imap*` fields, `protocol` and `path`, and no SMTP
    /// fields (`AccountForm.vue`'s `saveAccount`).
    var request: AccountRequest {
        if isJMAP {
            let location = JMAPServerLocation(jmapServer) ?? JMAPServerLocation.empty
            return AccountRequest(
                accountName: accountName,
                emailAddress: emailAddress,
                imapHost: location.host,
                imapPort: location.port,
                imapSslMode: location.sslMode,
                imapUser: jmapUser,
                imapPassword: jmapPassword.isEmpty ? nil : jmapPassword,
                authMethod: "password",
                classificationEnabled: classificationEnabled,
                protocol: MailProtocol.jmap.rawValue,
                path: location.path.isEmpty ? nil : location.path
            )
        }
        return AccountRequest(
            accountName: accountName,
            emailAddress: emailAddress,
            imapHost: imapHost.trimmingCharacters(in: .whitespaces),
            imapPort: imapPort,
            imapSslMode: imapSecurity.rawValue,
            imapUser: imapUser,
            smtpHost: smtpHost.trimmingCharacters(in: .whitespaces),
            smtpPort: smtpPort,
            smtpSslMode: smtpSecurity.rawValue,
            smtpUser: smtpUser,
            imapPassword: usesOAuth ? nil : imapPassword,
            smtpPassword: usesOAuth ? nil : smtpPassword,
            authMethod: usesOAuth ? "xoauth2" : "password",
            classificationEnabled: classificationEnabled
        )
    }

    /// The provider URL with the minted state and the address filled in, as the web client
    /// does (`_state_`, `_email_` URI-encoded).
    func oauthURL(state: String, email: String) -> URL? {
        guard let template = oauthURLTemplate else { return nil }
        let encoded = email.addingPercentEncoding(
            withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))
        return URL(
            string:
                template
                .replacingOccurrences(of: "_state_", with: state)
                .replacingOccurrences(of: "_email_", with: encoded ?? email))
    }
}

/// One admin-registered OIDC provider, in the shape `PageController::index` gives the web
/// client as its `oidc_providers` initial state (nextcloud/mail#13317).
struct OidcProvider: Equatable, Sendable {
    var name: String
    var emailDomain: String
    var imapHost: String
    var imapPort: Int
    var imapSslMode: String
    var smtpHost: String
    var smtpPort: Int
    var smtpSslMode: String
    /// `…/apps/mail/integration/oidc-auth/start?providerId=N&state=_state_`: the server
    /// resolves the provider's endpoints and redirects to it; its callback exchanges the code
    /// and stores the tokens on the account the state was minted for.
    var authorizeUrl: String

    /// What the web client's labels call the provider: its name, else its domain.
    var displayName: String { name.isEmpty ? emailDomain : name }

    /// The web client's `findProviderForEmail`: the domain after the last `@`, compared
    /// case-insensitively.
    static func matching(_ email: String, in providers: [OidcProvider]) -> OidcProvider? {
        guard let at = email.lastIndex(of: "@") else { return nil }
        let domain = email[email.index(after: at)...].lowercased()
        return providers.first { $0.emailDomain.lowercased() == domain }
    }
}

/// One discovered server, from ISPDB, the MX port probe or the unified discovery.
struct DiscoveredServer: Equatable {
    var username: String?
    var host: String
    var port: Int
    var security: AccountSetupForm.Security
}

extension MailProtocol {
    /// `orderCandidates`: JMAP is recommended over IMAP when a server offers both.
    static let discoveryPreference: [MailProtocol] = [.jmap, .imap]

    /// The web's `protocolNames`.
    var title: String {
        switch self {
        case .imap: "IMAP"
        case .jmap: "JMAP"
        }
    }

    /// The web's `protocolHints`, shown under each choice.
    var hint: String {
        switch self {
        case .imap: String(localized: "Widely supported, sends mail through SMTP")
        case .jmap: String(localized: "Newer protocol with faster synchronization")
        }
    }
}

extension DiscoveryCandidate {
    /// `isUsableCandidate`: an account can be created from it without more input — IMAP
    /// needs an SMTP server, JMAP must accept a password (or not say which methods it takes).
    var isUsable: Bool {
        switch self {
        case .imap(let imap): imap.outgoing != nil
        case .jmap(let jmap): jmap.authentication.isEmpty || jmap.authentication.contains("password")
        }
    }
}

extension DiscoveredServer {
    init(_ endpoint: DiscoveryEndpoint) {
        self.init(
            username: endpoint.username, host: endpoint.host, port: endpoint.port,
            security: AccountSetupForm.Security(rawValue: endpoint.security) ?? .ssl)
    }
}

/// Where a JMAP server is: the parts the account payload stores (`imapHost`, `imapPort`,
/// `imapSslMode` `yes`/`no`, `path`), read from and written as the one "JMAP Server" field the
/// web's `AccountFormJmap.vue` shows — a bare host means HTTPS on 443 and the server's
/// default session path.
nonisolated struct JMAPServerLocation: Equatable, Sendable {
    var host: String
    var port: Int
    var usesTLS: Bool
    /// Empty for the server's default, `/.well-known/jmap`.
    var path: String

    static let empty = JMAPServerLocation(host: "", port: 443, usesTLS: true, path: "")

    static func defaultPort(usesTLS: Bool) -> Int { usesTLS ? 443 : 80 }

    /// The account's `imapSslMode` for a JMAP account.
    var sslMode: String { usesTLS ? "yes" : "no" }

    init(host: String, port: Int, usesTLS: Bool, path: String) {
        self.host = host
        self.port = port
        self.usesTLS = usesTLS
        self.path = path
    }

    /// `parseServerUrl`: nil for anything but a host or an http(s) URL with a host.
    init?(_ text: String) {
        let input = text.trimmingCharacters(in: .whitespaces)
        guard !input.isEmpty,
            let url = URLComponents(string: input.contains("://") ? input : "https://\(input)"),
            let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = url.host, !host.isEmpty
        else { return nil }
        let usesTLS = scheme == "https"
        let port = url.port ?? Self.defaultPort(usesTLS: usesTLS)
        guard ServerPort.isValid(port) else { return nil }
        self.init(
            host: host.lowercased(), port: port, usesTLS: usesTLS,
            path: url.percentEncodedPath == "/" ? "" : url.percentEncodedPath)
    }

    /// Why `text` names no JMAP server, or nil when it does.
    static func problem(in text: String) -> String? {
        guard JMAPServerLocation(text) == nil else { return nil }
        let input = text.trimmingCharacters(in: .whitespaces)
        if let port = URLComponents(string: input.contains("://") ? input : "https://\(input)")?.port,
            let problem = ServerPort.problem(port, field: String(localized: "The port of the JMAP server"))
        {
            return problem
        }
        return String(localized: "Enter a server name or an http(s) address")
    }

    /// `toJmapServerConfig`: discovery's `ssl` is HTTPS, anything else plain HTTP.
    init(_ discovery: JmapDiscovery) {
        self.init(
            host: discovery.endpoint.host, port: discovery.endpoint.port,
            usesTLS: discovery.endpoint.security == "ssl", path: discovery.path)
    }

    /// `formatServerUrl`: the default port for the scheme is left out.
    var formatted: String {
        guard !host.isEmpty else { return "" }
        let portSuffix = port == Self.defaultPort(usesTLS: usesTLS) ? "" : ":\(port)"
        return "\(usesTLS ? "https" : "http")://\(host)\(portSuffix)\(path)"
    }
}

struct DiscoveredConfiguration: Equatable {
    var imap: DiscoveredServer?
    var smtp: DiscoveredServer?

    var isEmpty: Bool { imap == nil && smtp == nil }
}
