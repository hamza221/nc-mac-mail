// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The sidebar of the full calendar: a mini month and the calendars to show or hide
/// ([ux-spec.md](../../../docs/product/ux-spec.md#calendar-list)).
struct CalendarSidebar: View {
    let shell: CalendarShell
    let view: CalendarViewState

    @State private var failed: CalendarInfo?
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let list = CalendarListSections(shell.catalog.logins)
        List {
            ForEach(list.sections) { section in
                Section {
                    ForEach(Array(section.calendars.enumerated()), id: \.element.id) { index, calendar in
                        CalendarListRow(
                            calendar: calendar,
                            setShown: shell.visibilityChange(of: calendar, sessionId: section.id.login) {
                                failed = calendar
                            }
                        ) { menu(calendar, at: index, of: section, in: list) }
                    }
                    .onMove(perform: section.id.group.canReorder ? { move($0, to: $1, in: section, of: list) } : nil)
                } header: {
                    if section.id.group == .own {
                        NCNavigationCaption(title(section)) {
                            CalendarAddMenu(login: section.id.login, shell: shell, view: view)
                        }
                    } else {
                        NCNavigationCaption(title(section))
                    }
                }
            }
            if let booking = shell.booking { BookingSidebarSections(center: booking, view: view) }
            CalendarSidebarPlaces(shell: shell, view: view)
        }
        .listStyle(.sidebar)
        .modifier(BookingSidebarWork(center: shell.booking))
        .safeAreaInset(edge: .top, spacing: 0) {
            MiniMonth(selected: shell.clock.day(of: view.anchor), clock: shell.clock) { view.show($0) }
                .padding(.horizontal, theme.metrics.spacing.standard)
                .padding(.vertical, theme.metrics.spacing.tight)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { CalendarRemovedLines(center: shell.management) }
        .modifier(CalendarManagementSheets(shell: shell, view: view))
        .task(id: shell.catalog.logins.compactMap(\.rowId)) { await shell.management.askForTrash() }
        .alert(
            "Could not change the calendar",
            isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } }), presenting: failed
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { calendar in
            Text("“\(calendar.name)” is as it was. Try again later.")
        }
    }

    private func menu(
        _ calendar: CalendarInfo, at index: Int, of section: CalendarListSections.Section,
        in list: CalendarListSections
    ) -> CalendarRowMenu {
        let canMove = section.id.group.canReorder
        let up = { move([index], to: index - 1, in: section, of: list) }
        let down = { move([index], to: index + 2, in: section, of: list) }
        return CalendarRowMenu(
            calendar: calendar, shell: shell, view: view, moveUp: canMove && index > 0 ? up : nil,
            moveDown: canMove && index < section.calendars.count - 1 ? down : nil)
    }

    private func move(
        _ offsets: IndexSet, to destination: Int, in section: CalendarListSections.Section,
        of list: CalendarListSections
    ) {
        shell.management.reorder(
            list.order(moving: offsets, to: destination, in: section.id), sessionId: section.id.login)
    }

    private func title(_ section: CalendarListSections.Section) -> String {
        let title =
            switch section.id.group {
            case .own: String(localized: "My calendars")
            case .shared: String(localized: "Shared with me")
            case .deck: String(localized: "Deck")
            case .tasks: String(localized: "Tasks")
            case .delegated(let name): String(localized: "Delegated by \(name)")
            case .subscription: String(localized: "Subscriptions")
            }
        return section.login.map { "\(title) · \($0)" } ?? title
    }
}

/// The trash bin and the delegates, under all calendars.
private struct CalendarSidebarPlaces: View {
    let shell: CalendarShell
    let view: CalendarViewState

    var body: some View {
        let places = CalendarManagementPlaces(shell)
        if places.trash != nil || places.delegates != nil {
            Section {
                if let login = places.trash {
                    button(String(localized: "Trash Bin"), .trash) { .trash(login: login) }
                }
                if let login = places.delegates {
                    button(String(localized: "Delegates"), .group) { .delegates(login: login) }
                }
            }
        }
    }

    private func button(
        _ title: String, _ symbol: MailSymbol, _ sheet: @escaping () -> CalendarManagementCenter.Sheet
    ) -> some View {
        Button {
            shell.management.open(sheet(), in: view)
        } label: {
            // As the names above it: the system greys what has no style while the window is not in front.
            NCNavigationItem(title, icon: symbol.symbol).foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }
}

/// One calendar: a checkbox in its colour, or only the colour where it cannot be changed, and a menu.
struct CalendarListRow<MenuItems: View>: View {
    let calendar: CalendarInfo
    let setShown: (@MainActor (Bool) -> Void)?
    @ViewBuilder let menu: () -> MenuItems

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            content.frame(maxWidth: .infinity, alignment: .leading).help(help)
            sign
            Menu {
                menu()
            } label: {
                MailSymbol.more.view(size: .small, label: .content(String(localized: "Actions for \(calendar.name)")))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
        }
        // The whole row can be clicked with the right button, and dragged.
        .contentShape(Rectangle())
        .contextMenu { menu() }
    }

    @ViewBuilder
    private var content: some View {
        if let setShown {
            Toggle(isOn: Binding(get: { calendar.isShown }, set: { setShown($0) })) { name }
                .toggleStyle(CalendarToggleStyle(color: calendar.color))
        } else {
            HStack(spacing: theme.metrics.spacing.standard) {
                CalendarSwatch(color: calendar.color, isShown: calendar.isShown)
                name.foregroundStyle(calendar.isShown ? .primary : .secondary)
                if !calendar.isShown {
                    Spacer(minLength: 0)
                    Text("Hidden").font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// One sign at most, as on the web: that it is quiet matters more than that others see it.
    @ViewBuilder
    private var sign: some View {
        if calendar.isMuted {
            MailSymbol.reminderOff.view(size: .small).foregroundStyle(.secondary).help("Reminders muted")
        } else if calendar.isShared || calendar.publishURL != nil, calendar.group == .own {
            let title = calendar.isShared ? String(localized: "Shared by you") : String(localized: "Has a public link")
            MailSymbol.shared.view(size: .small, label: .content(title)).foregroundStyle(.secondary).help(title)
        }
    }

    private var name: some View {
        Text(verbatim: title).lineLimit(1).truncationMode(.middle)
    }

    /// Under the heading "Deck" the server's prefix says nothing.
    private var title: String {
        calendar.isDeck && calendar.name.hasPrefix("Deck: ") ? String(calendar.name.dropFirst(6)) : calendar.name
    }

    private var help: String {
        calendar.ownerName.map { String(localized: "\(calendar.name), from \($0)") } ?? calendar.name
    }
}

/// The colour of a calendar, with a tick while it is shown.
private struct CalendarSwatch: View {
    let color: NCRGB
    let isShown: Bool

    @Environment(\.ncTheme) private var theme

    private static let size: CGFloat = 14

    var body: some View {
        let ink = CalendarEventInk(color: color)
        let shape = RoundedRectangle(cornerRadius: theme.metrics.radius.small)
        shape
            .fill(isShown ? AnyShapeStyle(ink) : AnyShapeStyle(.clear))
            .strokeBorder(ink, lineWidth: 1.5)
            .overlay {
                if isShown {
                    MailSymbol.checkmark.tabImage
                        .resizable().scaledToFit()
                        .fontWeight(.bold)
                        .foregroundStyle(NCContrast.preferredForeground(on: color).color)
                        .padding(theme.metrics.spacing.hairline)
                }
            }
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
    }
}

/// A checkbox the system cannot tint per row.
///
/// Only the box is a button. A button takes the mouse for itself, and then the list cannot be
/// reordered by dragging the name.
private struct CalendarToggleStyle: ToggleStyle {
    let color: NCRGB

    @Environment(\.ncTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Button {
                configuration.isOn.toggle()
            } label: {
                CalendarSwatch(color: color, isShown: configuration.isOn)
            }
            .buttonStyle(.plain)
            configuration.label.foregroundStyle(configuration.isOn ? .primary : .secondary)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .onTapGesture { configuration.isOn.toggle() }
        // What the system says of a checkbox.
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
