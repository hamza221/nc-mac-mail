// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// Appointment schedules and meeting proposals under the calendars, by login
/// ([ux-spec.md](../../../docs/product/ux-spec.md#in-the-calendars-sidebar)).
struct BookingSidebarSections: View {
    let center: BookingCenter
    let view: CalendarViewState

    @Environment(\.ncTheme) private var theme

    var body: some View {
        // One loop: a list takes two sections with the same id for one, and an account has both.
        ForEach(
            BookingList.allCases.flatMap { list in center.accounts(with: list).map { Part(list: list, account: $0) } }
        ) {
            part in
            switch part.list {
            case .appointments: appointments(part.account)
            case .proposals: proposals(part.account)
            }
        }
    }

    private struct Part: Identifiable, Hashable {
        let list: BookingList
        let account: BookingAccount

        var id: String { list.rawValue + account.id }
    }

    // MARK: - Appointments

    private func appointments(_ account: BookingAccount) -> some View {
        Section {
            if !account.hasEmail {
                NoAddressRow(center: center, account: account)
            } else {
                switch center.appointments[account.loginId] ?? .waiting {
                case .items(let configs) where !configs.isEmpty:
                    ForEach(center.sorted(configs)) { config in row(config, account) }
                case .items: hint("Others can book a time with you.")
                case .waiting: waiting
                case .failed: hint("Could not be loaded.")
                }
            }
        } header: {
            header(
                String(localized: "Appointment schedules"), account, add: String(localized: "New appointment schedule")
            ) { center.open(.new, in: account, view: view) }
        }
    }

    private func row(_ config: AppointmentConfig, _ account: BookingAccount) -> some View {
        BookingRow(title: config.settings.name, symbol: .appointment) {
            center.open(.existing(config), in: account, view: view)
        } actions: {
            if let page = account.bookingPage(config) {
                Button("Preview") { center.services.open(page) }
                Button("Copy Link") { center.services.copy(page) }
                Divider()
            }
            Button("Duplicate…") { center.open(.copy(config), in: account, view: view) }
            Button("Edit…") { center.open(.existing(config), in: account, view: view) }
            Button("Delete…", role: .destructive) { center.doomed = .appointment(config, account) }
                .disabled(center.services.isOffline())
        }
    }

    // MARK: - Proposals

    private func proposals(_ account: BookingAccount) -> some View {
        Section {
            if !account.hasEmail {
                NoAddressRow(center: center, account: account)
            } else {
                switch center.proposals[account.loginId] ?? .waiting {
                case .items(let proposals) where !proposals.isEmpty:
                    ForEach(proposals, id: \.id) { proposal in row(proposal, account) }
                case .items: hint("Let people vote on a time.")
                case .waiting: waiting
                case .failed: hint("Could not be loaded.")
                }
            }
        } header: {
            header(String(localized: "Meeting proposals"), account, add: String(localized: "New meeting proposal")) {
                center.newProposal(in: account, view: view)
            }
        }
    }

    private func row(_ proposal: MeetingProposal, _ account: BookingAccount) -> some View {
        let (answered, total) = (proposal.answered, proposal.participants.count)
        return BookingRow(
            title: proposal.title.isEmpty ? String(localized: "Untitled proposal") : proposal.title,
            symbol: proposal.isAnswered ? .proposalAnswered : .proposal, count: "\(answered)/\(total)",
            spokenCount: String(localized: "\(answered) of \(total) people answered")
        ) {
            center.open(proposal, page: .answers, in: account, view: view)
        } actions: {
            Button("Show Answers") { center.open(proposal, page: .answers, in: account, view: view) }
            Button("Edit…") { center.open(proposal, page: .form, in: account, view: view) }
            Button("Delete…", role: .destructive) { center.doomed = .proposal(proposal, account) }
                .disabled(center.services.isOffline())
        }
    }

    // MARK: - Parts

    private func header(
        _ title: String, _ account: BookingAccount, add: String, action: @escaping () -> Void
    ) -> some View {
        NCNavigationCaption(account.title.map { "\(title) · \($0)" } ?? title) {
            if account.hasEmail {
                Button(action: action) { MailSymbol.add.view(size: .small, label: .content(add)) }
                    .buttonStyle(.plain)
                    .padding(.trailing, theme.metrics.spacing.standard)
                    .help(add)
            }
        }
    }

    private var waiting: some View { hint(center.services.isOffline() ? "Shown once you are online." : "Loading…") }

    private func hint(_ text: LocalizedStringKey) -> some View {
        // A sidebar gives a text one line unless told otherwise.
        Text(text).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
    }
}

/// One line of either list. A click opens it; what else there is, is in the menu.
private struct BookingRow<Actions: View>: View {
    let title: String
    let symbol: MailSymbol
    var count: String?
    var spokenCount: String?
    let open: () -> Void
    @ViewBuilder let actions: () -> Actions

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Button(action: open) {
                HStack(spacing: theme.metrics.spacing.standard) {
                    // A plain button is faint in a window that is not in front; a calendar's name is not.
                    symbol.view(size: .small, label: .decorative).foregroundStyle(.secondary)
                    Text(verbatim: title).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if let count {
                        Text(verbatim: count).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: spokenCount ?? ""))
            Menu(content: actions) {
                MailSymbol.more.view(size: .small, label: .text("Actions for “\(title)”"))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .contextMenu(menuItems: actions)
        .help(title)
    }
}

/// The server sends invitations in the user's name, and has no address to do it with.
private struct NoAddressRow: View {
    let center: BookingCenter
    let account: BookingAccount

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            Text("Your Nextcloud account needs an email address for this.").foregroundStyle(.secondary).lineLimit(4)
            if let page = account.settingsPage {
                Button("Open Personal Settings") { center.services.open(page) }.buttonStyle(.link)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The toolbar's way to something new. Only there where there is more than an event to make.
struct BookingNewMenu: View {
    let center: BookingCenter
    let view: CalendarViewState

    var body: some View {
        Menu {
            if let newEvent = view.newEvent {
                Button("New Event", action: newEvent)
                Divider()
            }
            items(.appointments, String(localized: "New Appointment Schedule…")) {
                center.open(.new, in: $0, view: view)
            }
            items(.proposals, String(localized: "New Meeting Proposal…")) { center.newProposal(in: $0, view: view) }
        } label: {
            MailSymbol.add.view(label: .text("New"))
        }
        .menuIndicator(.hidden)
        .help("New event, appointment schedule or meeting proposal")
    }

    @ViewBuilder
    private func items(
        _ list: BookingList, _ title: String, open: @escaping (BookingAccount) -> Void
    ) -> some View {
        let accounts = center.accounts(with: list).filter(\.hasEmail)
        if accounts.count > 1 {
            Menu(title) {
                ForEach(accounts) { account in Button(account.title ?? "") { open(account) } }
            }
        } else if let account = accounts.first {
            Button(title) { open(account) }
        }
    }
}

/// Puts the sheet, and the questions of the sidebar, on a window. Once per window, with its calendar.
struct BookingSheet: ViewModifier {
    let shell: CalendarShell
    let view: CalendarViewState

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: isPresented) {
                if let center = shell.booking, let session = center.session(in: view) {
                    switch session.content {
                    case .appointment(let form): AppointmentFormView(center: center, model: form)
                    case .proposal(let form): ProposalSheet(center: center, model: form)
                    }
                }
            }
    }

    private var isPresented: Binding<Bool> {
        // It goes only by its own buttons, which ask first.
        Binding(get: { shell.booking?.session(in: view) != nil }, set: { _ in })
    }
}

/// What the sidebar does besides drawing: it brings both lists up to date when it comes on screen, and
/// asks before something is deleted.
struct BookingSidebarWork: ViewModifier {
    let center: BookingCenter?

    private struct Reachable: Hashable {
        let account: BookingAccount
        let list: BookingList
    }

    func body(content: Content) -> some View {
        if let center {
            let reachable = BookingList.allCases.flatMap { list in
                center.accounts(with: list).map { Reachable(account: $0, list: list) }
            }
            content
                .modifier(BookingDeletion(center: center))
                .onChange(of: reachable, initial: true) { center.opened() }
        } else {
            content
        }
    }
}

/// The question before something is deleted from the sidebar, and why it was not.
private struct BookingDeletion: ViewModifier {
    @Bindable var center: BookingCenter

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: isAsking, presenting: center.doomed) { doomed in
                Button("Delete", role: .destructive) { Task { await center.delete(doomed) } }
                Button("Cancel", role: .cancel) {}
            } message: { doomed in
                Text(verbatim: message(doomed))
            }
            .alert(
                "It was not deleted",
                isPresented: Binding(get: { center.failure != nil }, set: { if !$0 { center.failure = nil } }),
                presenting: center.failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: {
                Text(verbatim: $0)
            }
    }

    private var isAsking: Binding<Bool> {
        Binding(get: { center.doomed != nil }, set: { if !$0 { center.doomed = nil } })
    }

    private var title: String {
        switch center.doomed {
        case .appointment(let config, _): String(localized: "Delete “\(config.settings.name)”?")
        case .proposal(let proposal, _): String(localized: "Delete “\(proposal.title)”?")
        case nil: ""
        }
    }

    private func message(_ doomed: BookingCenter.Doomed) -> String {
        switch doomed {
        case .appointment: String(localized: "Its link stops working at once. Events that were booked stay.")
        case .proposal: String(localized: "Everybody in it gets an email that it is cancelled.")
        }
    }
}
