// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import SwiftUI

/// Everything one can do with one calendar: the `…` button's menu and the right click's.
struct CalendarRowMenu: View {
    let calendar: CalendarInfo
    let shell: CalendarShell
    let view: CalendarViewState
    /// Moves it one place up or down within its group. Nil where there is no such place.
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?

    @Environment(\.openWindow) private var openWindow

    private var center: CalendarManagementCenter { shell.management }

    var body: some View {
        if Self.canEdit(calendar) { Button("Edit…") { center.open(.edit(calendar.id), in: view) } }
        if calendar.canShare { Button("Share…") { center.open(.share(calendar.id), in: view) } }
        let login = center.find(calendar.id)?.login
        let links = CalendarLinks(calendar, server: login?.server, hasPages: center.has(.publicCalendarPages, login))
        Divider()
        // Only its owner is told the link.
        if calendar.canShare, let link = links.publicLink {
            Button("Copy Public Link") { NSPasteboard.general.copy(link.absoluteString) }
        }
        if let link = links.internalLink {
            Button("Copy Internal Link") { NSPasteboard.general.copy(link.absoluteString) }
        }
        Divider()
        Button("Export…") { Task { await center.export(calendar) } }
        if calendar.isWritable {
            Button("Import Events…") { CalendarImport.start(into: calendar.id, openWindow) }
        }
        if moveUp != nil || moveDown != nil {
            Divider()
            Button("Move Up") { moveUp?() }.disabled(moveUp == nil)
            Button("Move Down") { moveDown?() }.disabled(moveDown == nil)
        }
        if let kind = CalendarRemoval.kind(of: calendar) {
            Divider()
            Button(CalendarRemoval.action(kind), role: .destructive) {
                Task { await center.askToRemove(calendar, in: view) }
            }
        }
    }

    /// Who may only read a delegated calendar cannot rename it: that would be the delegator's name for it.
    static func canEdit(_ calendar: CalendarInfo) -> Bool { !calendar.isDelegated || calendar.isWritable }
}

/// Opens an import window for each file somebody picks.
enum CalendarImport {
    static func start(into calendarId: CalendarInfo.ID? = nil, _ openWindow: OpenWindowAction) {
        for url in CalendarManagementCenter.chooseFiles() {
            let file = CalendarIntake.File(url: url, isTemporary: false, calendarId: calendarId)
            openWindow(id: CalendarIntakeScene.id, value: CalendarIntake.file(file))
        }
    }
}

/// The `+` in the heading of a login's own calendars.
struct CalendarAddMenu: View {
    let login: String
    let shell: CalendarShell
    let view: CalendarViewState

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Menu {
            Button("New Calendar…") { shell.management.open(.new(login: login), in: view) }
            Button("New Subscription…") { shell.management.open(.subscribe(login: login), in: view) }
            Button("Public Holidays…") { shell.management.open(.holidays(login: login), in: view) }
            Divider()
            Button("Import Events…") { CalendarImport.start(openWindow) }
        } label: {
            MailSymbol.add.view(size: .small, label: .text("Add a calendar"))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a calendar")
    }
}

/// File ▸, for the calendar window in front.
struct CalendarFileMenuItems: View {
    let shell: CalendarShell

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let view = shell.commands.calendar
        Button("New Calendar…") { open { .new(login: $0) } }.disabled(view == nil)
        Button("New Calendar Subscription…") { open { .subscribe(login: $0) } }.disabled(view == nil)
        Divider()
        Button("Import Events…") { CalendarImport.start(openWindow) }.disabled(!shell.catalog.hasCalendars)
        Menu("Export Calendar") {
            ForEach(shell.catalog.logins.flatMap(\.calendars)) { calendar in
                Button(calendar.name) { Task { await shell.management.export(calendar) } }
            }
        }
        .disabled(!shell.catalog.hasCalendars)
    }

    private func open(_ sheet: (String) -> CalendarManagementCenter.Sheet) {
        guard let view = shell.commands.calendar, let login = shell.catalog.logins.first else { return }
        shell.management.open(sheet(login.id), in: view)
    }
}

/// Calendar ▸, while a calendar is in front.
struct CalendarMenuManagementItems: View {
    let shell: CalendarShell

    var body: some View {
        if let view = shell.commands.calendar {
            let places = CalendarManagementPlaces(shell)
            if let login = places.trash {
                Button("Trash Bin…") { shell.management.open(.trash(login: login), in: view) }
            }
            if let login = places.delegates {
                Button("Delegates…") { shell.management.open(.delegates(login: login), in: view) }
            }
            Divider()
        }
    }
}

/// The login each of the two starts with. Nil where no login has it.
struct CalendarManagementPlaces: Equatable {
    var trash: String?
    var delegates: String?

    @MainActor
    init(_ shell: CalendarShell) {
        let logins = shell.catalog.logins.filter { $0.rowId != nil }
        trash = logins.first { !shell.management.isTrashOff($0) }?.id
        delegates = logins.first { shell.management.has(.delegation, $0) }?.id
    }
}

/// The sheets, the questions and the failures of calendar management. Apply it once per window, with
/// its calendar.
struct CalendarManagementSheets: ViewModifier {
    let shell: CalendarShell
    let view: CalendarViewState

    private var center: CalendarManagementCenter { shell.management }
    private var place: ObjectIdentifier { ObjectIdentifier(view) }

    func body(content: Content) -> some View {
        @Bindable var center = shell.management
        content
            .sheet(
                item: Binding(
                    get: { center.presented?.place == place ? center.presented : nil },
                    set: { if $0 == nil { center.presented = nil } })
            ) { sheet($0.sheet) }
            .alert(
                removal?.title ?? "",
                isPresented: Binding(get: { removal != nil }, set: { if !$0 { center.cancelRemoval() } }),
                presenting: removal
            ) { removal in
                Button(removal.button, role: .destructive) { Task { await center.confirmRemoval() } }
                Button("Cancel", role: .cancel) {}
            } message: { removal in
                Text(verbatim: removal.message)
            }
            .alert(
                center.failure?.title ?? "",
                isPresented: Binding(get: { center.failure != nil }, set: { if !$0 { center.failure = nil } }),
                presenting: center.failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(verbatim: failure.message)
            }
    }

    private var removal: CalendarRemoval? { center.question?.place == place ? center.question?.removal : nil }

    @ViewBuilder
    private func sheet(_ sheet: CalendarManagementCenter.Sheet) -> some View {
        switch sheet {
        case .new(let login): CalendarFormSheet(model: CalendarFormModel(login: login, center: center))
        case .subscribe(let login): CalendarSubscriptionSheet(shell: shell, login: login)
        case .holidays(let login): HolidayCalendarsSheet(model: HolidayCalendarsModel(login: login, shell: shell))
        case .edit(let id): CalendarEditSheet(id: id, center: center)
        case .share(let id):
            if let found = center.find(id) {
                CalendarSharingSheet(model: CalendarSharingModel(found.calendar, login: found.login, center: center))
            }
        case .trash(let login):
            CalendarTrashSheet(model: CalendarTrashModel(login: login, center: center), calendar: shell.clock.calendar)
        case .delegates(let login): CalendarDelegatesSheet(login: login, center: center)
        }
    }
}

/// "“Kitchen” was deleted   Undo", at the bottom of the calendar list.
struct CalendarRemovedLines: View {
    let center: CalendarManagementCenter

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(spacing: theme.metrics.spacing.tight) {
            ForEach(center.removed) { line in
                HStack {
                    Text(verbatim: line.text).font(.callout).lineLimit(2)
                    Spacer(minLength: theme.metrics.spacing.tight)
                    Button("Undo") { Task { await center.undo(line) } }
                }
                .padding(theme.metrics.spacing.standard)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: theme.metrics.radius.element))
                .accessibilityElement(children: .contain)
                .onAppear { AccessibilityNotification.Announcement(line.text).post() }
            }
        }
        .padding(.horizontal, theme.metrics.spacing.standard)
        .padding(.bottom, center.removed.isEmpty ? 0 : theme.metrics.spacing.standard)
    }
}
