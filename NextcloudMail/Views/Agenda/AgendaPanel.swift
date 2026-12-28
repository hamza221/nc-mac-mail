// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The day beside the message: mini month, day navigation, and the day itself
/// ([ux-spec.md](../../../docs/product/ux-spec.md#agenda-panel)).
///
/// `invitations` is the place on top for the invitations waiting for an answer.
struct AgendaPanel<Invitations: View>: View {
    let shell: CalendarShell
    var now: Date?
    @ViewBuilder let invitations: () -> Invitations

    @State private var source: CalendarEventsSource
    @State private var selection: CalendarGridSelection?
    @Environment(\.ncTheme) private var theme

    init(shell: CalendarShell, now: Date? = nil, @ViewBuilder invitations: @escaping () -> Invitations) {
        self.shell = shell
        self.now = now
        self.invitations = invitations
        _source = State(initialValue: shell.makeSource())
    }

    private var focus: AgendaFocus { shell.focus }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                header
                if editing == nil {
                    invitations()
                    MiniMonth(selected: focus.day, clock: shell.clock) { focus.pick($0) }
                    AgendaDayNavigation(focus: focus, clock: shell.clock)
                }
            }
            .padding(theme.metrics.spacing.standard)
            // The editor takes the place of the month, and the day under it is the event's.
            if let editing, let center = shell.eventEditor {
                Divider()
                QuickEventEditor(center: center, model: editing)
            }
            Divider()
            CalendarSurface(
                shell: shell, source: source, mode: .compactDay, date: date, proposal: focus.proposal, now: now,
                reveal: reveal, selection: $selection, onIntent: handle)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Agenda"))
    }

    private var editing: EventEditorModel? { shell.eventEditor?.quickSession(at: .panel)?.model }

    private var editedTime: DateInterval? {
        editing.map { $0.draft.times.interval(in: $0.zones, displayZone: shell.clock.timeZone) }
    }

    private var date: Date {
        guard let editedTime else { return focus.date }
        return shell.clock.day(of: editedTime.start).start(in: shell.clock.timeZone)
    }

    private var reveal: DateInterval? {
        guard let editing else { return focus.time }
        return editing.draft.times.isAllDay ? nil : editedTime
    }

    private var header: some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                if editing != nil { shell.eventEditor?.requestClose() } else { shell.setAgendaOpen(false) }
            } label: {
                MailSymbol.remove.view(size: .small, label: .content(closeTitle))
            }
            .buttonStyle(.borderless)
            .help(closeTitle)
        }
    }

    private var title: LocalizedStringKey {
        guard let editing else { return "Agenda" }
        return editing.isNew ? "New event" : "Event"
    }

    private var closeTitle: String {
        editing == nil ? String(localized: "Close agenda") : String(localized: "Close event")
    }

    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .reveal(let date), .showDay(let date): focus.pick(shell.clock.day(of: date))
        // The surface does the rest itself, and a compact day has no weeks to show.
        case .open, .create, .move, .resize, .drop, .showWeek: break
        }
    }
}

/// The day a panel shows, with the buttons for the ones beside it.
struct AgendaDayNavigation: View {
    let focus: AgendaFocus
    let clock: CalendarClock

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.tight) {
            button(.previousPage, String(localized: "Previous day")) { focus.step(by: -1) }
            Text(dayTitle)
                .font(.subheadline.weight(theme.typography.element))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
            Button("Today") { focus.pickToday() }
                .controlSize(.small)
                .disabled(focus.day == clock.today)
            button(.nextPage, String(localized: "Next day")) { focus.step(by: 1) }
        }
    }

    private var dayTitle: String {
        let calendar = clock.calendar
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        return focus.date.formatted(style.weekday(.abbreviated).day().month(.wide))
    }

    private func button(_ symbol: MailSymbol, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { symbol.view(size: .small, label: .content(label)) }
            .buttonStyle(.borderless)
            .help(Text(verbatim: label))
    }
}

extension AgendaPanel where Invitations == EmptyView {
    init(shell: CalendarShell, now: Date? = nil) {
        self.init(shell: shell, now: now) { EmptyView() }
    }
}

/// The panel in the window, with its leading edge to drag and, over the message, a shadow.
struct AgendaColumn: View {
    let shell: CalendarShell
    let placement: AgendaPlacement
    var now: Date?

    /// The width when the drag began; the drag is measured from it.
    @State private var dragOrigin: Double?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.ncTheme) private var theme

    private static let handleWidth: CGFloat = 7
    private static let shadowRadius: CGFloat = 12

    var body: some View {
        AgendaPanel(shell: shell, now: now) { WaitingInvitations(shell: shell, now: now) }
            .frame(width: shell.agendaWidth)
            // The shadow is the background's: on the panel itself every line of text would have
            // one too. A shape stays below the toolbar, where a background style would not.
            .background {
                Rectangle()
                    .fill(.background)
                    .shadow(color: .black.opacity(placement == .over ? 0.25 : 0), radius: Self.shadowRadius)
            }
            // In a row, or the divider lies across the middle of the panel.
            .overlay(alignment: .leading) { HStack(spacing: 0) { Divider() } }
            .overlay(alignment: .leading) { handle }
    }

    private var handle: some View {
        Color.clear
            .frame(width: Self.handleWidth)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                // Global: the edge moves with the drag, and so would its own coordinates.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let origin = dragOrigin ?? shell.agendaWidth
                        dragOrigin = origin
                        let outward = layoutDirection == .rightToLeft ? 1.0 : -1.0
                        shell.resizeAgenda(to: origin + outward * value.translation.width)
                    }
                    .onEnded { _ in
                        dragOrigin = nil
                        shell.saveAgendaWidth()
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(Text("Width of the agenda"))
            .accessibilityValue(Text(shell.agendaWidth, format: .number.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                shell.resizeAgenda(to: shell.agendaWidth + (direction == .increment ? 20 : -20))
                shell.saveAgendaWidth()
            }
    }
}
