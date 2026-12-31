// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// The contact groups of one login in the sidebar: a row with a menu for each, "Not grouped" while
/// there are such people, the action under way, and "New group…"
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#contact-groups-ws-64)).
struct ContactGroupRows: View {
    let model: ContactsLoginModel

    @Environment(ContactsBrowser.self) private var browser
    @State private var isCreating = false

    var body: some View {
        ForEach(model.groups) { ContactGroupRow(group: $0, model: model) }
        if model.counts.ungrouped > 0 {
            NCNavigationItem(
                String(localized: "Not grouped"), icon: MailSymbol.account.symbol, count: model.counts.ungrouped
            )
            .sidebarRowAccessibility(
                title: String(localized: "Not grouped"), count: .contacts(model.counts.ungrouped)
            )
            .tag(SidebarSelection.contacts(sessionId: model.sessionId, scope: .notGrouped))
        }
        ContactGroupWorkRow(work: browser.groupWork, sessionId: model.sessionId)
        if !ContactsByRight.writableBooks(model.books).isEmpty {
            Button {
                isCreating = true
            } label: {
                NCNavigationItem(String(localized: "New group…"), icon: MailSymbol.add.symbol)
            }
            .buttonStyle(.plain)
            .disabled(browser.groupWork.isBusy)
            .sheet(isPresented: $isCreating) { ContactGroupPeopleSheet(model: model, group: nil) }
        }
    }
}

/// One group: opens its list, takes contacts dropped on it, and has the group's menu both behind
/// "⋯" and as a context menu.
struct ContactGroupRow: View {
    let group: ContactGroupSummary
    let model: ContactsLoginModel

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.openComposer) private var openComposer
    @Environment(\.ncTheme) private var theme
    @AppStorage(ContactsSortOrder.storageKey) private var orderKey = ContactsSortOrder.default.rawValue

    @State private var sheet: Sheet?
    @State private var deleting: ContactsByRight?
    @State private var mail: ContactGroupMail?
    @State private var export: VCardFile?
    @State private var isTargeted = false

    enum Sheet: String, Identifiable {
        case add
        case rename
        var id: String { rawValue }
    }

    var body: some View {
        NCNavigationItem(
            group.name, icon: MailSymbol.group.symbol, count: group.count,
            actionsLabel: .text("Actions for the group \(group.name)")
        ) {
            menu
        }
        .sidebarRowAccessibility(title: group.name, count: .contacts(group.count))
        .contextMenu { menu }
        .background {
            if isTargeted {
                RoundedRectangle(cornerRadius: theme.metrics.radius.small).fill(theme.colors.primarySurface)
            }
        }
        .dropDestination(for: ContactDragPayload.self) { payloads, _ in
            guard payloads.contains(where: { browser.canDrop($0, sessionId: model.sessionId) }) else { return false }
            Task { await browser.drop(payloads, on: group.name, sessionId: model.sessionId) }
            return true
        } isTargeted: {
            isTargeted = $0 && !browser.groupWork.isBusy
        }
        .tag(SidebarSelection.contacts(sessionId: model.sessionId, scope: .group(group.name)))
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: ContactGroupPeopleSheet(model: model, group: group.name)
            case .rename: ContactGroupRenameSheet(model: model, group: group)
            }
        }
        .confirmationDialog(
            String(localized: "Delete the group “\(group.name)”?"), isPresented: isPresent($deleting),
            titleVisibility: .visible, presenting: deleting
        ) { _ in
            Button("Delete group", role: .destructive) {
                Task {
                    await browser.removeGroup(
                        group.name, sessionId: model.sessionId, navigation: session.navigation)
                }
            }
        } message: { split in
            Text(ContactGroupWording.deleting(split))
        }
        .alert(
            mail?.recipients.isEmpty == true
                ? String(localized: "Nobody in this group has an email address")
                : String(localized: "Some people have no email address"),
            isPresented: isPresent($mail), presenting: mail
        ) { mail in
            if mail.recipients.isEmpty {
                Button("OK", role: .cancel) {}
            } else {
                Button("Write to the others") { open(mail) }
                Button("Cancel", role: .cancel) {}
            }
        } message: { mail in
            if !mail.recipients.isEmpty {
                Text("The message will not reach \(mail.namesWithoutAddress).")
            }
        }
        .fileExporter(
            isPresented: isPresent($export), document: export, contentType: .vCard, defaultFilename: export?.name
        ) { _ in }
    }

    @ViewBuilder
    private var menu: some View {
        let isBusy = browser.groupWork.isBusy
        Button("Add contacts…") { sheet = .add }
            .disabled(isBusy || ContactsByRight.writableBooks(model.books).isEmpty)
        Button("Rename…") { sheet = .rename }.disabled(isBusy || !canChange)
        Button("Export…") {
            export = VCardFile(
                data: VCardExport.data(model.members(of: group.name).map(\.record)),
                name: VCardExport.fileName(group.name))
        }
        Divider()
        Button("Send email") { write(.to) }
        Button("Send email as BCC") { write(.bcc) }
        Divider()
        Button("Delete…", role: .destructive) {
            deleting = ContactsByRight(model.members(of: group.name), books: model.books)
        }
        .disabled(isBusy || !canChange)
    }

    private var canChange: Bool {
        !ContactsByRight(model.members(of: group.name), books: model.books).writable.isEmpty
    }

    private func write(_ field: ContactGroupMail.Field) {
        let mail = ContactGroupMail(
            model.members(of: group.name), field: field, order: ContactsSortOrder(rawValue: orderKey) ?? .default)
        if mail.withoutAddress.isEmpty { open(mail) } else { self.mail = mail }
    }

    private func open(_ mail: ContactGroupMail) {
        guard let mailto = mail.mailto else { return }
        openComposer(.new(accountId: model.accountIds.first, mailto: mailto))
    }
}

/// How far a long group action is, or what the last one could not do.
struct ContactGroupWorkRow: View {
    let work: ContactGroupWork
    let sessionId: String

    @Environment(\.ncTheme) private var theme

    var body: some View {
        if let progress = work.progress, progress.sessionId == sessionId, progress.isShown {
            ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))) {
                Text(verbatim: progress.title).lineLimit(1).truncationMode(.middle)
            } currentValueLabel: {
                Text("\(progress.done) of \(progress.total)")
            }
            .font(.caption)
            .padding(.vertical, theme.metrics.spacing.tight)
            .accessibilityElement(children: .combine)
        } else if let notice = work.notice, notice.sessionId == sessionId {
            HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.tight) {
                Text(verbatim: notice.text).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    work.notice = nil
                } label: {
                    MailSymbol.remove.view(size: .small, label: .text("Dismiss"))
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
            .padding(.vertical, theme.metrics.spacing.tight)
        }
    }
}

/// The sentences about whom an action reaches, said before it starts where somebody is asked.
nonisolated enum ContactGroupWording {
    static func deleting(_ members: ContactsByRight) -> String {
        let stay = String(localized: "The contacts stay. Only the group is removed from them.")
        let count = members.readOnly.count
        guard count > 0 else { return stay }
        return stay + " "
            + (count == 1
                ? String(localized: "1 member is read-only and keeps the group.")
                : String(localized: "\(count) members are read-only and keep the group."))
    }

    static func renaming(readOnly count: Int) -> String {
        count == 1
            ? String(localized: "1 member is read-only and keeps the old name.")
            : String(localized: "\(count) members are read-only and keep the old name.")
    }

    /// Before: what will be passed over.
    static func leavingOut(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 read-only contact is left out.")
            : String(localized: "\(count) read-only contacts are left out.")
    }

    /// After a drop, which asks nothing.
    static func leftOut(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 read-only contact was left out.")
            : String(localized: "\(count) read-only contacts were left out.")
    }

    static func notListed(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 read-only contact is not listed.")
            : String(localized: "\(count) read-only contacts are not listed.")
    }

    static func failed(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 contact could not be changed. Try again.")
            : String(localized: "\(count) contacts could not be changed. Try again.")
    }

    static func batch(readOnly count: Int, canDeleteAll: Bool = false) -> String {
        if canDeleteAll {
            return count == 1
                ? String(localized: "1 contact is read-only. Add to groups leaves it out.")
                : String(localized: "\(count) contacts are read-only. Add to groups leaves them out.")
        }
        return count == 1
            ? String(localized: "1 contact is read-only. Add to groups and Delete leave it out.")
            : String(localized: "\(count) contacts are read-only. Add to groups and Delete leave them out.")
    }

    static func adding(_ count: Int) -> String {
        count == 1
            ? String(localized: "Add 1 contact to groups") : String(localized: "Add \(count) contacts to groups")
    }
}

/// Whether there is something to present; false forgets it.
private func isPresent<Value: Sendable>(_ value: Binding<Value?>) -> Binding<Bool> {
    Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
}
