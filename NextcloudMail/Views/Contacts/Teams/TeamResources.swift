// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// What can be made for a team.
nonisolated enum TeamResourceKind: String, CaseIterable, Identifiable, Sendable {
    case folder, conversation, collective, calendar

    var id: Self { self }

    /// Each only with its app. Files is part of every server; whether an administrator hides the folder in
    /// web Contacts cannot be read.
    static func offered(_ has: (ServerFeature) -> Bool) -> [TeamResourceKind] {
        allCases.filter { kind in
            switch kind {
            case .folder: true
            case .conversation: has(.talkRoomCreation)
            case .collective: has(.collectives)
            case .calendar: has(.teamCalendar)
            }
        }
    }

    var menuTitle: String {
        switch self {
        case .folder: String(localized: "Folder…")
        case .conversation: String(localized: "Talk conversation…")
        case .collective: String(localized: "Collective…")
        case .calendar: String(localized: "Calendar…")
        }
    }

    var sheetTitle: String {
        switch self {
        case .folder: String(localized: "New team folder")
        case .conversation: String(localized: "New team conversation")
        case .collective: String(localized: "New team collective")
        case .calendar: String(localized: "New team calendar")
        }
    }

    /// Who can do what with it afterwards.
    func explanation(team: String) -> String {
        switch self {
        case .folder:
            String(
                localized:
                    "A folder in your files that \(team) can read and change. For a Team Folder, ask your administrator."
            )
        case .conversation: String(localized: "A group conversation in Talk with everybody in \(team).")
        case .collective:
            String(localized: "A place for shared pages. It has the name of the team, and \(team) can edit it.")
        case .calendar:
            String(
                localized:
                    "A calendar of yours that \(team) can see. Let them edit it in the calendar’s sharing settings.")
        }
    }

    var symbol: MailSymbol {
        switch self {
        case .folder: .folder
        case .conversation: .conversation
        case .collective: .collective
        case .calendar: .calendar
        }
    }

    /// The name goes into a path, and there a slash starts a folder of its own.
    func isValid(_ name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !(self == .folder && (name.contains("/") || name == "." || name == ".."))
    }
}

/// Asks for the name, and says what will be there.
struct TeamResourceSheet: View {
    let kind: TeamResourceKind
    let team: TeamSummary
    /// Nil when it worked, else the sentence to show.
    let make: (String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var name: String
    @State private var isWorking = false
    @State private var failure: String?

    init(kind: TeamResourceKind, team: TeamSummary, make: @escaping (String) async -> String?) {
        self.kind = kind
        self.team = team
        self.make = make
        _name = State(initialValue: team.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text(verbatim: kind.sheetTitle).font(.headline)
            Text(verbatim: kind.explanation(team: team.name)).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if kind != .collective {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(Text("Name"))
                    .onSubmit(create)
                if kind == .folder, name.contains("/") {
                    Text("A folder’s name cannot have a slash in it.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let failure { TeamFailureText(text: failure) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create", action: create)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!kind.isValid(name) || isWorking)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 400)
        .interactiveDismissDisabled(isWorking)
    }

    private func create() {
        guard kind.isValid(name), !isWorking else { return }
        isWorking = true
        failure = nil
        Task {
            failure = await make(name.trimmingCharacters(in: .whitespacesAndNewlines))
            isWorking = false
            if failure == nil { dismiss() }
        }
    }
}

/// Why something did not work, said aloud as well.
struct TeamFailureText: View {
    let text: String

    @Environment(\.ncTheme) private var theme

    var body: some View {
        Text(verbatim: text).font(.callout).foregroundStyle(theme.colors.error.element)
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: text, initial: true) { AccessibilityNotification.Announcement(text).post() }
    }
}

/// The team's files, collectives and so on, under the names the server gives them, and the user's
/// calendars that the team sees.
struct TeamResourceSections: View {
    let items: [TeamResourceItem]
    let calendars: [CalendarRecord]
    let server: URL?
    let openCalendar: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.ncTheme) private var theme

    var body: some View {
        ForEach(TeamResourceGroup.groups(items)) { group in
            Section {
                ForEach(group.items) { item in
                    let url = WebAddress.url(item.url, on: server)
                    row(item.name, emoji: item.emoji, group.symbol) { if let url { openURL(url) } }
                        .disabled(url == nil)
                        .help("Open in browser")
                }
            } header: {
                Text(verbatim: group.name)
            }
        }
        if !calendars.isEmpty {
            Section {
                ForEach(calendars, id: \.id) { calendar in
                    row(
                        calendar.displayName ?? String(localized: "Calendar"), emoji: nil, .calendar, open: openCalendar
                    )
                }
            } header: {
                Text("Calendars")
            }
        }
    }

    private func row(_ name: String, emoji: String?, _ symbol: MailSymbol, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            NCListItem(name) {
                Group {
                    if let emoji, !emoji.isEmpty {
                        Text(verbatim: emoji).accessibilityHidden(true)
                    } else {
                        symbol.view(size: .small, label: .decorative)
                    }
                }
                // In line with the members' avatars below.
                .frame(width: theme.metrics.avatar.small)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// One provider's things, in the order the server lists them.
nonisolated struct TeamResourceGroup: Identifiable, Equatable {
    let id: String
    let name: String
    var items: [TeamResourceItem]

    static func groups(_ items: [TeamResourceItem]) -> [TeamResourceGroup] {
        items.reduce(into: []) { groups, item in
            if let index = groups.firstIndex(where: { $0.id == item.provider }) {
                groups[index].items.append(item)
            } else {
                groups.append(TeamResourceGroup(id: item.provider, name: item.providerName, items: [item]))
            }
        }
    }

    var symbol: MailSymbol {
        switch id {
        case "files", "groupfolders": .folder
        case "talk": .conversation
        case "collectives": .collective
        case "calendar": .calendar
        case "deck": .task
        default: .link
        }
    }
}

/// A calendar for a team: one of the user's own, made and shared the way calendar management does it.
@MainActor
struct TeamCalendars {
    let center: CalendarManagementCenter
    let store: MailStore
    /// How long the server gets to make it. Somebody is waiting.
    var patience: Duration = .seconds(30)

    static var offline: String {
        String(localized: "The server could not be reached. Try again when online.")
    }

    nonisolated static func principal(_ teamId: String) -> String { "principal:principals/circles/" + teamId }

    /// The server does not list them with a team's other things. Only the owner is told whom a calendar is
    /// shared with, so these are the user's own.
    nonisolated static func shared(with teamId: String, among calendars: [CalendarRecord]) -> [CalendarRecord] {
        calendars.filter { calendar in
            calendar.shares.contains { ($0.principal.removingPercentEncoding ?? $0.principal) == principal(teamId) }
        }
    }

    /// Nil when the team has it. When it cannot be shared it goes away again, like everything that is made
    /// for a team (ADR-0281).
    func make(_ name: String, for teamId: String, sessionId: String, loginId: Int64) async -> String? {
        guard !center.isOffline(), let writer = center.shell?.writer(sessionId), center.manager(sessionId) != nil
        else { return Self.offline }
        do {
            let color = WidgetSnapshot.Event.hex(NCUsernameColor.rgb(for: name))
            // As the web client makes it, for events and tasks.
            let calendar = try await writer.createCalendar(
                CalendarChange(name: name, color: color), components: ["VEVENT", "VTODO"], loginId: loginId)
            guard let id = calendar.id else { return String(localized: "The calendar could not be made.") }
            guard await isMade(id, loginId: loginId) else {
                try? await writer.deleteCalendar(id)
                return String(localized: "The server did not make the calendar. Try again later.")
            }
            let outcome = await center.run(
                .share(calendarId: id, with: Self.principal(teamId), canWrite: false), sessionId: sessionId)
            guard case .failure(let error) = outcome else { return nil }
            try? await writer.deleteCalendar(id)
            return CalendarManagementText.failure(
                error, refused: String(localized: "The server does not let you share a calendar with this team."))
        } catch {
            TeamsModel.logger.error("team calendar failed: \(String(describing: type(of: error)), privacy: .public)")
            return String(localized: "The calendar could not be made.")
        }
    }

    /// Whether the queued request went out and was accepted.
    private func isMade(_ calendarId: Int64, loginId: Int64) async -> Bool {
        let store = store
        let patience = patience
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    for try await rows in store.observePendingOperations(loginId: loginId) {
                        guard let row = rows.first(where: { Self.makes(calendarId, $0) }) else { return true }
                        if row.state == .failed { return false }
                    }
                } catch {}
                return false
            }
            group.addTask {
                try? await Task.sleep(for: patience)
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }

    private nonisolated static func makes(_ calendarId: Int64, _ row: PendingOperationRecord) -> Bool {
        struct Payload: Decodable {
            struct DAV: Decodable { var calendarId: Int64? }
            var dav: DAV?
        }
        guard row.kind == OperationKind.calendarCollectionCreate.rawValue,
            let payload = try? JSONDecoder().decode(Payload.self, from: Data(row.payloadJSON.utf8))
        else { return false }
        return payload.dav?.calendarId == calendarId
    }
}
