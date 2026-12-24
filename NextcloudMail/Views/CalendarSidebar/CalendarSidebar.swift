// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import OSLog
import SwiftUI

/// The sidebar of the full calendar: a mini month and the calendars to show or hide
/// ([ux-spec.md](../../../docs/product/ux-spec.md#calendar-list)).
struct CalendarSidebar: View {
    let shell: CalendarShell
    let view: CalendarViewState

    @State private var failed: CalendarInfo?
    @Environment(\.ncTheme) private var theme

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    var body: some View {
        List {
            ForEach(CalendarListSections(shell.catalog.logins).sections) { section in
                Section {
                    ForEach(section.calendars) { calendar in
                        CalendarListRow(calendar: calendar, setShown: setShown(calendar, sessionId: section.id.login))
                    }
                } header: {
                    NCNavigationCaption(title(section))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            MiniMonth(selected: shell.clock.day(of: view.anchor), clock: shell.clock) { view.show($0) }
                .padding(.horizontal, theme.metrics.spacing.standard)
                .padding(.vertical, theme.metrics.spacing.tight)
        }
        .alert(
            "Could not change the calendar",
            isPresented: Binding(get: { failed != nil }, set: { if !$0 { failed = nil } }), presenting: failed
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { calendar in
            Text("“\(calendar.name)” is as it was. Try again later.")
        }
    }

    private func title(_ section: CalendarListSections.Section) -> String {
        let title =
            switch section.id.group {
            case .own: String(localized: "My calendars")
            case .shared: String(localized: "Shared with me")
            case .delegated(let name): String(localized: "Delegated by \(name)")
            case .subscription: String(localized: "Subscriptions")
            }
        return section.login.map { "\(title) · \($0)" } ?? title
    }

    /// Nil while nothing can write it, and the row is no control then.
    private func setShown(_ calendar: CalendarInfo, sessionId: String) -> (@MainActor (Bool) -> Void)? {
        guard let writer = shell.visibility else { return nil }
        return { isShown in
            Task {
                do {
                    try await writer.setShown(isShown, calendar: calendar, sessionId: sessionId)
                } catch {
                    Self.logger.error("showing a calendar failed: \(String(describing: error), privacy: .private)")
                    failed = calendar
                }
            }
        }
    }
}

/// One calendar: a checkbox in its colour, or only the colour where it cannot be changed.
struct CalendarListRow: View {
    let calendar: CalendarInfo
    let setShown: (@MainActor (Bool) -> Void)?

    @Environment(\.ncTheme) private var theme

    var body: some View {
        Group {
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
        .help(help)
    }

    private var name: some View {
        Text(verbatim: calendar.name).lineLimit(1).truncationMode(.middle)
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
private struct CalendarToggleStyle: ToggleStyle {
    let color: NCRGB

    @Environment(\.ncTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: theme.metrics.spacing.standard) {
                CalendarSwatch(color: color, isShown: configuration.isOn)
                configuration.label.foregroundStyle(configuration.isOn ? .primary : .secondary)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // What the system says of a checkbox.
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}
