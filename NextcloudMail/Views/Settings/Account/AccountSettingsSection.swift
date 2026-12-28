// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore

/// One entry of the account settings' section list, in the web client's order (§8).
enum AccountSettingsSection: String, CaseIterable, Identifiable, Sendable {
    case aliases
    case certificates
    case writingMode
    case signature
    case defaultFolders
    case trashRetention
    case folderSearch
    case autoresponder
    case classification
    case quickActions
    case calendar
    case filters
    case mailServer
    case sieveServer
    case sieveScript
    case delegation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .aliases: String(localized: "Aliases")
        case .certificates: String(localized: "Alias to S/MIME certificate mapping")
        case .writingMode: String(localized: "Writing mode")
        case .signature: String(localized: "Signature")
        case .defaultFolders: String(localized: "Default folders")
        case .trashRetention: String(localized: "Automatic trash deletion")
        case .folderSearch: String(localized: "Folder search")
        case .autoresponder: String(localized: "Autoresponder")
        case .classification: String(localized: "Classification")
        case .quickActions: String(localized: "Quick actions")
        case .calendar: String(localized: "Calendar settings")
        case .filters: String(localized: "Filters")
        case .mailServer: String(localized: "Mail server")
        case .sieveServer: String(localized: "Sieve server")
        case .sieveScript: String(localized: "Sieve script editor")
        case .delegation: String(localized: "Delegation")
        }
    }

    /// The §8 visibility row, decided from the account row alone.
    ///
    /// Autoresponder and Filters are always listed: without Sieve they show the hint card
    /// that points at Sieve server, as the web does. The calendar switch exists on servers
    /// whose account payload carries `imipCreate` (Mail on Nextcloud 33 and later) — the
    /// payload is the evidence, not a version number.
    static func visible(for account: AccountRecord) -> [AccountSettingsSection] {
        let facts = AccountFacts(account)
        return allCases.filter { section in
            switch section {
            case .calendar: facts.offersImipCreate
            case .mailServer: !account.isDelegated
            case .sieveScript: account.sieveEnabled
            case .delegation: !account.isDelegated && account.provisioningId == nil
            default: true
            }
        }
    }

    /// Provisioned accounts take their servers from the administrator's provisioning
    /// configuration (§9), so these sections show the explanation instead of a form.
    func isLocked(for account: AccountRecord) -> Bool {
        switch self {
        case .mailServer, .sieveServer: account.provisioningId != nil
        default: false
        }
    }

    /// Whether the section's view is a whole `Form` (it carries sheets or dialogs, which
    /// must hang off one view, not off a section inside a shared form). Such a section is
    /// alone on its ``AccountSettingsGroup`` page; the others are form sections that their
    /// page stacks in one form.
    var ownsForm: Bool {
        switch self {
        case .signature, .autoresponder, .quickActions, .filters, .mailServer, .delegation: true
        default: false
        }
    }
}

/// One page of an account's settings: the Accounts tab lists these under each account, and
/// shows one at a time, so the sixteen §8 sections never stack in a single endless form.
/// Every section belongs to exactly one group; the group's page shows its visible
/// sections in §8 order.
enum AccountSettingsGroup: String, CaseIterable, Identifiable, Sendable {
    case general
    case signature
    case folders
    case autoresponder
    case filters
    case quickActions
    case mailServer
    case sieve
    case delegation

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .signature: String(localized: "Signature")
        case .folders: String(localized: "Folders")
        case .autoresponder: String(localized: "Autoresponder")
        case .filters: String(localized: "Filters")
        case .quickActions: String(localized: "Quick actions")
        case .mailServer: String(localized: "Mail server")
        case .sieve: String(localized: "Sieve")
        case .delegation: String(localized: "Delegation")
        }
    }

    /// The §8 sections this page hosts, in §8 order, before visibility.
    var sections: [AccountSettingsSection] {
        AccountSettingsSection.allCases.filter { Self.containing($0) == self }
    }

    /// The page a section lives on: where "Go to Sieve settings" and "Edit" land.
    static func containing(_ section: AccountSettingsSection) -> AccountSettingsGroup {
        switch section {
        case .aliases, .certificates, .writingMode, .classification, .calendar: .general
        case .signature: .signature
        case .defaultFolders, .trashRetention, .folderSearch: .folders
        case .autoresponder: .autoresponder
        case .filters: .filters
        case .quickActions: .quickActions
        case .mailServer: .mailServer
        case .sieveServer, .sieveScript: .sieve
        case .delegation: .delegation
        }
    }

    /// The pages an account shows: those with at least one visible section, in this
    /// enum's order.
    static func visible(for account: AccountRecord) -> [AccountSettingsGroup] {
        visible(among: AccountSettingsSection.visible(for: account))
    }

    static func visible(among sections: [AccountSettingsSection]) -> [AccountSettingsGroup] {
        allCases.filter { group in sections.contains { containing($0) == group } }
    }

    /// The page to show for `account` when `self` was asked for: itself when the account
    /// has it, General otherwise (a delegated account has no Mail server or Delegation).
    func resolved(for account: AccountRecord) -> AccountSettingsGroup {
        Self.visible(for: account).contains(self) ? self : .general
    }
}

/// The fields of the server's account payload the mirror keeps only in `rawJSON`: the
/// IMAP/SMTP connection (a JMAP account's endpoint and session `path`), and which newer
/// settings the server knows.
struct AccountFacts: Equatable, Sendable {
    var imapHost = ""
    var imapPort = 993
    var imapSslMode = "ssl"
    var imapUser = ""
    var smtpHost = ""
    var smtpPort = 587
    var smtpSslMode = "tls"
    var smtpUser = ""
    var authMethod: String?
    /// The server could not renew the OAuth token and the user has to sign in at the
    /// provider again (`oauthNeedsReauth`, nextcloud/mail#13317).
    var oauthNeedsReauth = false
    var path: String?
    var offersImipCreate = false
    /// Mail 6.0 or newer. The server reports no Mail version, so the payload is the evidence:
    /// `saveSentCopy` first shipped in 6.0.0-beta.1, the same release as the `true` filter
    /// operator and the `removeTags` step, and no 5.x sends it (server-flags.md).
    var hasMail6 = false
    /// Default folders' "Save a copy of sent messages" switch. The web shows it to every
    /// IMAP account that is not provisioned (the administrator's provisioning sets it,
    /// nextcloud/mail#14209); here it also needs a payload that carries `saveSentCopy`,
    /// because an older server ignores the key a PATCH sends it.
    var offersSaveSentCopy = false

    init(_ account: AccountRecord) {
        let fields = Self.fields(account.rawJSON)
        imapHost = fields["imapHost"]?.stringValue ?? ""
        imapPort = fields["imapPort"].flatMap(Self.int) ?? imapPort
        imapSslMode = fields["imapSslMode"]?.stringValue ?? imapSslMode
        imapUser = fields["imapUser"]?.stringValue ?? ""
        smtpHost = fields["smtpHost"]?.stringValue ?? ""
        smtpPort = fields["smtpPort"].flatMap(Self.int) ?? smtpPort
        smtpSslMode = fields["smtpSslMode"]?.stringValue ?? smtpSslMode
        smtpUser = fields["smtpUser"]?.stringValue ?? ""
        authMethod = fields["authMethod"]?.stringValue
        oauthNeedsReauth = fields["oauthNeedsReauth"] == .bool(true)
        path = fields["path"]?.stringValue
        offersImipCreate = fields["imipCreate"] != nil
        hasMail6 = fields["saveSentCopy"] != nil
        offersSaveSentCopy =
            hasMail6 && account.mailProtocol != .jmap && account.provisioningId == nil
    }

    /// An OAuth account (Google, Microsoft, OIDC) signs in with a token; it has no password.
    var usesOAuth: Bool { authMethod == "xoauth2" }

    static func fields(_ rawJSON: String) -> [String: AnyJSON] {
        (try? JSONDecoder().decode(AnyJSON.self, from: Data(rawJSON.utf8)))?.objectValue ?? [:]
    }

    private static func int(_ value: AnyJSON) -> Int? {
        switch value {
        case .int(let number): number
        case .string(let text): Int(text)
        default: nil
        }
    }
}
