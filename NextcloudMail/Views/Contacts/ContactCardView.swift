// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NextcloudUI
import SwiftUI

/// What the card asks of the pane it is in.
enum ContactCardAction {
    case edit
    /// Saves the card as repaired.
    case repair(VCard)
    case export
    case qrCode
    case birthdayCalendar(isExcluded: Bool)
    case uploadPicture
    case pictureFromFiles
    case removePicture
    case showPicture
    case downloadPicture
    case socialPicture(String)
}

/// View mode: the head with its actions, everything the card says, and what mail and the calendar know
/// about the person.
struct ContactCardView: View {
    let record: ContactRecord
    let card: VCard
    let book: AddressBookRecord?
    let login: ContactsLoginModel
    let perform: (ContactCardAction) -> Void

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.ncTheme) private var theme
    @Environment(\.openComposer) private var openComposer
    @Environment(\.openURL) private var openURL

    private var readOnlyReason: String? { ContactsActions.readOnlyReason(book) }
    private var canEdit: Bool { readOnlyReason == nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.loose) {
                NCProfileCard(
                    displayName: displayName,
                    user: emails.first,
                    secondaryLines: [
                        [card.title, card.organization.first].compactMap { $0 }.filter { !$0.isEmpty }
                            .joined(separator: " · "),
                        card.nicknames.joined(separator: ", "),
                        book?.displayName ?? "",
                    ],
                    load: photoLoader
                ) {
                    VStack(spacing: theme.metrics.spacing.standard) {
                        actions
                        pages
                    }
                }
                if let readOnlyReason, !isOwnAccount {
                    Label {
                        Text(readOnlyReason)
                    } icon: {
                        MailSymbol.encrypted.view(size: .small, label: .decorative)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                if canEdit { repair }
                ContactDetails(card: card)
                if let email = emails.first {
                    ContactMeetings(addresses: emails, name: displayName, accountId: login.accountIds.first)
                    VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                        Text("Recent mail").font(.headline)
                        RecentMailList(email: email, sessionId: login.sessionId, limit: 10)
                    }
                }
                ContactTeamsExtras(record: record, book: book, login: login)
                if let modified = card.rev.flatMap(ContactEntry.parseRevision) {
                    HStack(spacing: theme.metrics.spacing.tight) {
                        Text("Last modified")
                        NCRelativeDateText(modified)
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .accessibilityElement(children: .combine)
                    .help(modified.formatted(date: .long, time: .shortened))
                }
            }
            .padding(theme.metrics.spacing.loose)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var displayName: String {
        let name = card.formattedName ?? record.displayName ?? ""
        return name.isEmpty ? String(localized: "No name") : name
    }

    /// The preferred ones first, each once.
    private var emails: [String] { Self.ordered(card.emails) }

    static func ordered(_ values: [VCardTypedValue]) -> [String] {
        var seen: Set<String> = []
        return (values.filter(\.isPreferred) + values.filter { !$0.isPreferred }).map(\.value)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The card's own PHOTO when inline; a URI photo is not fetched by a view, so the mirror's
    /// avatar for the address stands in.
    private var photoLoader: (@Sendable () async throws -> Image)? {
        if let data = card.photo?.data {
            return {
                guard let image = NSImage(data: data) else { throw AvatarUnavailable.undecodable }
                return Image(nsImage: image)
            }
        }
        return session.store.avatarLoader(for: emails.first)
    }

    // MARK: - Actions

    private var actions: some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            ContactValueMenu(
                title: String(localized: "New message"), choose: String(localized: "Write to another address"),
                values: emails, isPrimary: true
            ) { email in
                openComposer(.new(accountId: login.accountIds.first, mailto: ContactLinks.mailto(email)))
            }
            ContactValueMenu(
                title: String(localized: "Call"), choose: String(localized: "Call another number"), values: phones
            ) { number in
                if let url = ContactLinks.tel(number) { openURL(url) }
            }
            Button {
                browser.toggleFavorite(record, sessionId: login.sessionId)
            } label: {
                (record.isFavorite ? MailSymbol.star : MailSymbol.favoriteOff)
                    .view(
                        size: .small,
                        label: .text(record.isFavorite ? "Remove from favorites" : "Add to favorites"))
            }
            .buttonStyle(.secondary)
            .disabled(!canEdit)
            .help(
                record.isFavorite ? String(localized: "Remove from favorites") : String(localized: "Add to favorites"))
            if !isOwnAccount {
                Button("Edit") { perform(.edit) }
                    .buttonStyle(.secondary)
                    .disabled(!canEdit)
                    .help(readOnlyReason ?? String(localized: "Edit this contact"))
            }
            menu
        }
    }

    private var phones: [String] {
        Self.ordered(card.phones).filter { ContactLinks.tel($0) != nil }
    }

    private var menu: some View {
        Menu {
            Menu("Picture") { pictureMenu }
            Divider()
            Button("Export…") { perform(.export) }
            Button("QR Code…") { perform(.qrCode) }
            if !isAccount {
                let isExcluded = card.isExcludedFromBirthdayCalendar
                Button(isExcluded ? "Add to Birthday Calendar" : "Exclude from Birthday Calendar") {
                    perform(.birthdayCalendar(isExcluded: !isExcluded))
                }
                .disabled(!canEdit)
            }
            Divider()
            ContactMovingMenu(contacts: [record], sessionId: login.sessionId)
            Divider()
            Button("Delete contact", role: .destructive) { browser.requestDelete([record]) }
                .disabled(book?.canRemoveCards != true)
        } label: {
            MailSymbol.more.view(size: .small, label: .text("More actions"))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder
    private var pictureMenu: some View {
        let photo = card.photo
        Button("Upload picture…") { perform(.uploadPicture) }.disabled(!canEdit)
        Button("From Nextcloud Files…") { perform(.pictureFromFiles) }.disabled(!canEdit)
        if photo?.data != nil {
            Button("Show full size") { perform(.showPicture) }
            Button("Download picture…") { perform(.downloadPicture) }
        }
        if photo != nil {
            Button("Remove picture") { perform(.removePicture) }.disabled(!canEdit)
        }
        let networks = ContactsActions.socialNetworks(for: card)
        if !networks.isEmpty {
            Menu("Get picture from") {
                ForEach(networks, id: \.self) { network in
                    Button(network.capitalized) { perform(.socialPicture(network)) }
                }
            }
            .disabled(!canEdit || card.uid == nil)
        }
    }

    // MARK: - Pages of the server

    /// A contact of the server's own address book is an account on it, and its `UID` the user's id.
    private var isAccount: Bool { book.map(SharedItemsScope.isSystemAddressBook) ?? false }

    private var account: AccountSession? { session.accounts.first { $0.id == login.sessionId } }

    private var isOwnAccount: Bool {
        guard isAccount, let uid = card.uid, let account else { return false }
        return uid.caseInsensitiveCompare(account.loginName) == .orderedSame
    }

    private var talk: URL? {
        guard isAccount, !isOwnAccount, let uid = card.uid, let server = account?.server, let loginId = login.loginId,
            session.calendar.features.has(.talk, loginId: loginId)
        else { return nil }
        return ContactLinks.talk(with: uid, on: server)
    }

    @ViewBuilder
    private var pages: some View {
        let profile = ContactLinks.profile(card)
        let talk = talk
        let settings = isOwnAccount ? account.flatMap { ContactLinks.profileSettings(on: $0.server) } : nil
        if profile != nil || talk != nil || settings != nil {
            HStack(spacing: theme.metrics.spacing.tight) {
                if let profile { page("View profile", profile) }
                if let talk { page("Talk", talk) }
                if let settings { page("Edit profile", settings) }
            }
        }
    }

    private func page(_ title: LocalizedStringKey, _ url: URL) -> some View {
        Button(title) { openURL(url) }
            .buttonStyle(.secondary)
            .help(String(localized: "Opens in the browser"))
    }

    // MARK: - Repair

    @ViewBuilder
    private var repair: some View {
        let repair = VCardRepair.all(card)
        if !repair.changes.isEmpty {
            QuestionBar(title: ContactRepairText.of(repair.changes)) {
                Button("Save") { perform(.repair(repair.card)) }
                    .accessibilityLabel(Text("Save the repaired contact"))
            }
        }
    }
}

/// What a repair would do, in one line.
nonisolated enum ContactRepairText {
    static func of(_ changes: [VCardRepair.Change]) -> String {
        var parts: [String] = []
        for change in changes {
            let part =
                switch change {
                case .addedName(let name): String(localized: "add the name “\(name)”")
                case .removedRepeatedTypes: String(localized: "remove repeated types")
                case .movedGenderFromType: String(localized: "correct how the gender is written")
                }
            if !parts.contains(part) { parts.append(part) }
        }
        return String(localized: "This contact can be repaired: \(parts.formatted(.list(type: .and))).")
    }
}

/// A button for the first of several values, and a menu of all of them beside it. A split button of the system
/// would be one control, but takes no colour.
private struct ContactValueMenu: View {
    let title: String
    /// What the menu says to somebody who does not see it.
    let choose: String
    let values: [String]
    var isPrimary = false
    let action: (String) -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        if let first = values.first {
            HStack(spacing: theme.metrics.spacing.hairline) {
                let button = Button(title) { action(first) }.help(first)
                if isPrimary { button.buttonStyle(.primary) } else { button.buttonStyle(.secondary) }
                if values.count > 1 {
                    Menu {
                        ForEach(values, id: \.self) { value in Button(value) { action(value) } }
                    } label: {
                        MailSymbol.expand.view(size: .small, label: .text("\(choose)"))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.secondary)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(choose)
                }
            }
        }
    }
}
