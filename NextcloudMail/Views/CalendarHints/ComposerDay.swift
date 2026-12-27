// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NextcloudUI
import SwiftUI

/// The day beside a message that is being written: the user's events, and times picked for the text.
struct ComposerDay: View {
    let shell: CalendarShell
    let focus: AgendaFocus
    let hints: ComposerHints
    let model: ComposerModel
    /// A fixed "now" for pictures and tests.
    var now: Date?

    @State private var source: CalendarEventsSource
    @State private var selection: CalendarGridSelection?
    /// Whether the day on screen has a free time to insert. Not before it was read.
    @State private var hasFreeTimes = false
    /// The event whose summary is open.
    @State private var opened: CalendarGridItem.ID?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private static let pickPrefix = "pick/"

    init(
        shell: CalendarShell, focus: AgendaFocus, hints: ComposerHints, model: ComposerModel, now: Date? = nil
    ) {
        self.shell = shell
        self.focus = focus
        self.hints = hints
        self.model = model
        self.now = now
        _source = State(initialValue: shell.makeSource())
    }

    private var configuration: CalendarGridConfiguration { shell.display.configuration(shell.clock.calendar) }

    private var query: CalendarEventsQuery {
        CalendarEventsQuery(
            interval: CalendarGridDates(configuration).interval(for: .compactDay, containing: focus.date),
            timeZone: shell.clock.timeZone, logins: shell.catalog.logins, options: shell.display.events)
    }

    /// Asked for each day by itself: the events on screen are the last day's until the new ones are read.
    private func freeTimes() async -> [DateInterval] {
        let day = focus.date
        let end = shell.clock.calendar.date(byAdding: .day, value: 1, to: day) ?? day
        guard let busy = await shell.busyTimes(in: DateInterval(start: day, end: end)) else { return [] }
        return FreeTime(calendar: shell.clock.calendar).gaps(on: day, busy: busy, now: now ?? shell.clock.now)
    }

    private struct Shown: Equatable {
        let day: Date
        let events: CalendarEventsSnapshot
    }

    private var items: [CalendarGridItem] {
        source.snapshot.items.map { item in
            var item = item
            item.canMove = false
            item.canChangeAllDay = false
            return item
        }
            + hints.picks.map { time in
                CalendarGridItem(
                    id: Self.id(time), title: String(localized: "Free time"), start: time.start, end: time.end,
                    color: colorScheme == .dark ? NCBrand.nextcloud.darkPrimary : NCBrand.nextcloud.lightPrimary,
                    answer: .proposed, canChangeAllDay: false)
            }
    }

    static func id(_ time: DateInterval) -> CalendarGridItem.ID {
        "\(pickPrefix)\(Int(time.start.timeIntervalSince1970))"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                HStack {
                    Text("Agenda").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        hints.isDayOpen = false
                    } label: {
                        MailSymbol.remove.view(size: .small, label: .text("Close agenda"))
                    }
                    .buttonStyle(.borderless)
                    .help("Close agenda")
                }
                MiniMonth(selected: focus.day, clock: shell.clock) { focus.pick($0) }
                AgendaDayNavigation(focus: focus, clock: shell.clock)
            }
            .padding(theme.metrics.spacing.standard)
            Divider()
            CalendarGridView(
                mode: .compactDay, date: focus.date, items: items, configuration: configuration, now: now,
                reveal: focus.time, selection: $selection, onIntent: handle
            )
            .overlayPreferenceValue(CalendarGridSelectionAnchor.self) { anchor in
                GeometryReader { proxy in summary(at: anchor.map { proxy[$0] }, in: proxy.size) }
                    .allowsHitTesting(false)
            }
            Divider()
            footer
        }
        .onChange(of: query, initial: true) { _, new in source.show(new) }
        .onDisappear { source.stop() }
        .task(id: Shown(day: focus.date, events: source.snapshot)) {
            hasFreeTimes = false
            let free = await freeTimes()
            if !Task.isCancelled { hasFreeTimes = !free.isEmpty }
        }
        .onChange(of: selection) { _, new in
            guard case .item(let id) = new, !id.hasPrefix(Self.pickPrefix) else { return opened = nil }
            opened = id
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Agenda"))
    }

    // MARK: - Picking

    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .create(let range):
            guard !range.isAllDay else { return }
            hints.pick(DateInterval(start: range.start, end: max(range.start, range.end)))
            selection = nil
        case .move(let id, let range), .resize(let id, let range):
            guard !range.isAllDay, let time = hints.picks.first(where: { Self.id($0) == id }) else { return }
            hints.move(time, to: DateInterval(start: range.start, end: max(range.start, range.end)))
            selection = nil
        case .showDay(let date), .reveal(let date): focus.pick(shell.clock.day(of: date))
        // An event is only looked at here, which its selection does.
        case .open, .drop, .showWeek: break
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if hints.picks.isEmpty {
                Text("Drag over the times you want to offer.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(spacing: theme.metrics.spacing.hairline) {
                    ForEach(hints.picks, id: \.self) { time in
                        let text = FreeTimesText.range(time, when: shell.when(locale))
                        HStack {
                            Text(verbatim: text).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                            Button {
                                hints.unpick(time)
                            } label: {
                                MailSymbol.remove.view(size: .small, label: .text("Remove \(text)"))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.listHeight)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(insertTitle) { Task { await insert() } }
                    .buttonStyle(NCButtonStyle.primary)
                    .disabled(hints.picks.isEmpty && !hasFreeTimes)
                    .help(
                        hints.picks.isEmpty
                            ? String(
                                localized: "Writes the free times of this day between 9:00 and 17:00 into the message")
                            : String(localized: "Writes these times into the message"))
                if !hints.picks.isEmpty { Button("Clear") { hints.clearPicks() } }
                Spacer(minLength: 0)
            }
        }
        .padding(theme.metrics.spacing.standard)
    }

    private static let listHeight: CGFloat = 110

    private var insertTitle: LocalizedStringKey {
        switch hints.picks.count {
        case 0: "Insert Free Times"
        case 1: "Insert 1 Time"
        default: "Insert \(hints.picks.count) Times"
        }
    }

    private func insert() async {
        let times = hints.picks.isEmpty ? await freeTimes() : hints.picks
        guard !times.isEmpty else { return }
        model.insert(freeTimes: FreeTimesText(times: times, when: shell.when(locale)))
        hints.clearPicks()
    }

    // MARK: - An event

    private func summary(at frame: CGRect?, in size: CGSize) -> some View {
        let frame = frame ?? CGRect(x: size.width / 2, y: size.height / 3, width: 1, height: 1)
        // The anchor is measured from the left, and an offset goes from the leading edge.
        let leading = layoutDirection == .rightToLeft ? size.width - frame.maxX : frame.minX
        let item = opened.flatMap { id in source.snapshot.items.first { $0.id == id } }
        return EventPopover(
            isPresented: Binding {
                item != nil
            } set: {
                if !$0 { selection = nil }
            }, edge: .leading
        ) {
            if let item {
                CalendarEventSummary(
                    item: item, entry: source.snapshot.entries[item.id], calendar: shell.clock.calendar, login: nil,
                    shell: shell)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: leading, y: frame.minY)
        .accessibilityHidden(true)
    }
}
