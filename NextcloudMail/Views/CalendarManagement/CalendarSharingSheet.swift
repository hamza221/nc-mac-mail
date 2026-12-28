// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NextcloudUI
import SwiftUI

/// Whom a calendar is shared with, and its links. Everything here happens at once.
struct CalendarSharingSheet: View {
    @State private var model: CalendarSharingModel
    @State private var isEmailing = false
    @State private var address = ""
    @State private var isUnpublishing = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @Environment(\.openComposer) private var openComposer

    init(model: CalendarSharingModel) { _model = State(initialValue: model) }

    var body: some View {
        CalendarManagementFrame(title: String(localized: "Share “\(model.calendar.name)”"), width: 500) {
            if model.isOffline {
                CalendarFailureLine(
                    text: String(localized: "You are offline. Sharing needs a connection to your server."))
            }
            if model.canShare { people.disabled(model.isOffline) }
            if model.canShare, model.canPublish { Divider() }
            // The addresses can be copied without a connection.
            if model.canPublish { publicLink }
            Divider()
            internalLink
            if let failure = model.failure { CalendarFailureLine(text: failure) }
            if let notice = model.notice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
                    .onAppear { AccessibilityNotification.Announcement(notice).post() }
            }
        } buttons: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .task { await model.observe() }
        .onChange(of: model.isGone) { dismiss() }
        .confirmationDialog(
            "Delete the public link of “\(model.calendar.name)”?", isPresented: $isUnpublishing
        ) {
            Button("Delete Public Link", role: .destructive) { Task { await model.unpublish() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "It stops working for everybody who has it, subscriptions included. A new link will be a different one."
            )
        }
    }

    // MARK: - People

    @ViewBuilder
    private var people: some View {
        CalendarPeopleField(
            search: model.search, prompt: String(localized: "Search for people, groups or teams"), results: model.found
        ) { person in
            Button("Share") { Task { await model.share(with: person) } }
                .disabled(model.busy.contains(person.principal))
                .accessibilityLabel(Text("Share with \(person.name)"))
        }
        if model.shares.isEmpty {
            Text("Shared with nobody.").font(.callout).foregroundStyle(.secondary)
        } else {
            sharesList
            if model.canAllowEditing {
                Text("Who can edit also sees confidential events.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static let shownShares = 5
    private static let sharesHeight: CGFloat = 170

    @ViewBuilder
    private var sharesList: some View {
        let rows = VStack(spacing: theme.metrics.spacing.standard) {
            ForEach(model.shares, id: \.principal) { row($0) }
        }
        if model.shares.count > Self.shownShares {
            ScrollView { rows }.frame(height: Self.sharesHeight)
        } else {
            rows
        }
    }

    private func row(_ share: CalendarShare) -> some View {
        let name = CalendarSharingModel.name(share)
        return CalendarPersonRow(name: name, detail: nil, kind: share.kind) {
            if model.busy.contains(share.principal) { ProgressView().controlSize(.small) }
            if model.canAllowEditing {
                Picker(
                    "What \(name) can do",
                    selection: Binding(
                        get: { share.canWrite }, set: { new in Task { await model.setCanWrite(share, new) } })
                ) {
                    Text("Can view").tag(false)
                    Text("Can edit").tag(true)
                }
                .labelsHidden()
                .fixedSize()
            }
            Button("Remove") { Task { await model.remove(share) } }
                .accessibilityLabel(Text("Stop sharing with \(name)"))
        }
        .disabled(model.busy.contains(share.principal))
    }

    // MARK: - Links

    @ViewBuilder
    private var publicLink: some View {
        let links = model.links
        let isBusy = model.busy.contains(CalendarSharingModel.linkKey)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            HStack {
                heading(
                    String(localized: "Public link"),
                    links.subscription == nil
                        ? String(localized: "There is none. With one, anybody who has it can see this calendar.")
                        : String(localized: "Anybody who has it can see this calendar."))
                Spacer()
                if isBusy { ProgressView().controlSize(.small) }
                if links.subscription == nil {
                    Button("Create Link") { Task { await model.publish() } }.disabled(model.isOffline)
                }
            }
            if links.subscription != nil {
                HStack(spacing: theme.metrics.spacing.standard) {
                    if let page = links.page { copy(String(localized: "Copy Link"), page.absoluteString) }
                    if let feed = links.subscription {
                        copy(String(localized: "Copy Subscription Link"), feed.absoluteString)
                    }
                    if let code = links.embedCode { copy(String(localized: "Copy Embed Code"), code) }
                }
                HStack(spacing: theme.metrics.spacing.standard) {
                    Button("Email Link…") { startEmail(links) }
                        .disabled(model.isOffline && model.serverSendsLink)
                    Spacer()
                    Button("Delete Link…", role: .destructive) { isUnpublishing = true }.disabled(model.isOffline)
                }
                if isEmailing { emailField }
            }
        }
        .disabled(isBusy)
    }

    private var emailField: some View {
        HStack {
            TextField("Email address", text: $address, prompt: Text("Email address")).labelsHidden().accessibilityLabel(
                Text("Email address")
            )
            .textFieldStyle(.roundedBorder).onSubmit(sendEmail)
            Button("Send", action: sendEmail).disabled(address.isEmpty)
        }
        .accessibilityElement(children: .contain)
    }

    private func startEmail(_ links: CalendarLinks) {
        if model.serverSendsLink {
            isEmailing.toggle()
        } else if let message = links.message(calendar: model.calendar.name) {
            openComposer(.new(accountId: nil, mailto: message))
        }
    }

    private func sendEmail() {
        Task {
            guard await model.email(to: address) else { return }
            isEmailing = false
            address = ""
        }
    }

    @ViewBuilder
    private var internalLink: some View {
        if let link = model.links.internalLink {
            HStack {
                heading(
                    String(localized: "Internal link"),
                    String(localized: "For your own calendar apps. It asks for your password."))
                Spacer()
                copy(String(localized: "Copy Internal Link"), link.absoluteString)
            }
        }
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title)
            Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func copy(_ title: String, _ text: String) -> some View {
        Button(title) {
            NSPasteboard.general.copy(text)
            model.say(String(localized: "Copied"))
        }
    }
}

extension NSPasteboard {
    func copy(_ text: String) {
        clearContents()
        setString(text, forType: .string)
    }
}
