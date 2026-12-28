// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

#if DEBUG
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// Window ▸ Calendar Grid Playground: every view over a generated busy year, without an account.
struct CalendarGridPlaygroundScene: Scene {
    static let id = "calendar-grid-playground"

    var body: some Scene {
        Window("Calendar Grid Playground", id: Self.id) {
            CalendarGridPlayground().ncTheme(.nextcloud)
        }
        .defaultSize(width: 1_200, height: 800)
        // Never opens by itself, not even because it was open at the last quit.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // Links are `SystemAppDelegate`'s; see the main `WindowGroup` in `NextcloudMailApp`.
        .handlesExternalEvents(matching: [])
    }
}

/// Plays the caller: applies the intents to its own items, and writes them down.
struct CalendarGridPlayground: View {
    @State private var mode = CalendarGridMode.week
    @State private var date = Date.now
    @State private var configuration = CalendarGridConfiguration(showsWeekNumbers: true)
    @State private var isRightToLeft = false
    @State private var isDark = false
    @State private var showsLegend = false
    @State private var items: [CalendarGridItem] = []
    @State private var selection: CalendarGridSelection?
    @State private var log: [String] = []
    @State private var created = 0
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            controls
            CalendarGridView(
                mode: mode, date: date, items: items, configuration: configuration, dropTypes: [.text, .fileURL],
                selection: $selection, onIntent: handle
            )
            .frame(maxWidth: mode == .compactDay ? Self.compactWidth : .infinity)
            Divider()
            Text(log.last ?? "No intent yet")
                .font(.caption.monospaced())
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(theme.metrics.spacing.tight)
        }
        .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)
        .preferredColorScheme(isDark ? .dark : nil)
        .task {
            items = CalendarGridSampleYear(yearOf: date, calendar: configuration.calendar).items
        }
    }

    private static let compactWidth: CGFloat = 260

    private var controls: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Picker("View", selection: $mode) {
                ForEach(CalendarGridMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            DatePicker("Date", selection: $date, displayedComponents: .date)
            Picker("Density", selection: $configuration.density) {
                ForEach(CalendarGridConfiguration.Density.allCases, id: \.self) { Text("\($0.minutes) min").tag($0) }
            }
            Toggle("Weekends", isOn: $configuration.showsWeekends)
            Toggle("Week numbers", isOn: $configuration.showsWeekNumbers)
            Toggle("Event limit", isOn: $configuration.limitsEvents)
            Toggle("Right to left", isOn: $isRightToLeft)
            Toggle("Dark", isOn: $isDark)
            Text("Drag me").draggable("Unscheduled task")
            Button("Legend") { showsLegend = true }
                .popover(isPresented: $showsLegend) {
                    CalendarGridLegend().padding(theme.metrics.spacing.loose)
                }
        }
        .fixedSize()
        .padding(theme.metrics.spacing.standard)
    }

    private func handle(_ intent: CalendarGridIntent) {
        log.append(String(describing: intent))
        switch intent {
        case .open: break
        case .create(let range): add("New event", range)
        case .drop(_, let range): add("Dropped", range)
        case .move(let id, let range), .resize(let id, let range):
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            items[index].start = range.start
            items[index].end = range.end
            items[index].isAllDay = range.isAllDay
        case .showDay(let day):
            date = day
            mode = .day
        case .showWeek(let day):
            date = day
            mode = .week
        case .reveal(let day): date = day
        }
    }

    private func add(_ title: String, _ range: CalendarGridRange) {
        created += 1
        let id = "created-\(created)"
        items.append(
            CalendarGridItem(
                id: id, title: title, start: range.start, end: range.end, isAllDay: range.isAllDay,
                color: NCRGB(red8: 122, green8: 60, blue8: 180)))
        selection = .item(id)
    }
}

#Preview {
    CalendarGridPlayground()
}
#endif
