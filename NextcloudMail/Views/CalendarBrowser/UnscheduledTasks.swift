// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreTransferable
import Foundation
import NCMailStore
import NextcloudUI
import OSLog
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// An open task without a date.
nonisolated struct UnscheduledTask: Identifiable, Hashable, Sendable {
    /// The object's.
    let id: Int64
    let details: CalendarEvent.Details
    let calendar: CalendarInfo
    let canMove: Bool

    /// As the grid would draw it, for its colour, box and title.
    var item: CalendarGridItem { entry.item(order: 0) }

    /// It has no time. Whoever shows this leaves that line out.
    var entry: CalendarEventEntry {
        CalendarEventEntry(
            event: CalendarEvent(
                id: "\(id)/unscheduled", objectId: id, recurrenceID: .init(rawValue: ""), details: details,
                start: .distantPast, end: .distantPast, isAllDay: false, isRecurring: false),
            calendar: calendar, ownAnswer: nil, isOrganizer: false, limit: nil, canMove: canMove)
    }
}

/// The unscheduled tasks of every login, live. One for the app: the toolbar asks whether there are
/// any, and every calendar window lists them.
@MainActor
@Observable
final class UnscheduledTasks {
    private(set) var tasks: [UnscheduledTask] = []

    @ObservationIgnored private var objects: [CalendarObjectRecord] = []
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var reading: Task<Void, Never>?
    private let catalog: CalendarCatalog
    private let expander: CalendarExpander

    init(store: MailStore, catalog: CalendarCatalog, expander: CalendarExpander) {
        self.catalog = catalog
        self.expander = expander
        observation = Task { [weak self] in
            do {
                for try await rows in store.observeUnscheduledTasks() {
                    guard let self else { return }
                    objects = rows
                    read()
                }
            } catch {
                Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")
                    .error("task observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    deinit {
        observation?.cancel()
        reading?.cancel()
    }

    func matching(_ terms: CalendarSearchTerms) -> [UnscheduledTask] {
        tasks.filter { $0.details.matches(terms) }
    }

    /// Again whenever a calendar is renamed, hidden or gets another colour.
    private func read() {
        let logins = withObservationTracking {
            catalog.logins
        } onChange: { [weak self] in
            Task { @MainActor in self?.read() }
        }
        reading?.cancel()
        reading = Task { [weak self, expander, objects] in
            let new = await expander.unscheduled(objects, logins: logins)
            guard let self, !Task.isCancelled, new != tasks else { return }
            tasks = new
        }
    }
}

extension CalendarShell {
    /// Whether to offer them: there are some, and the user wants to see tasks.
    var hasUnscheduledTasks: Bool { display.events.showsTasks && !tasks.tasks.isEmpty }
}

/// A task on its way from the panel to the grid: a local id and nothing of what it says
/// (``MessageDragPayload``).
nonisolated struct CalendarTaskDragPayload: Codable, Hashable, Sendable, Transferable {
    let objectId: Int64

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .ncMailTaskDrag)
    }
}

extension UTType {
    nonisolated static let ncMailTaskDrag = UTType(
        exportedAs: "com.nextcloud.mail.calendar-task-drag", conformingTo: .data)
}

/// The tasks without a date, beside the grid, to drag onto it.
struct UnscheduledTasksPanel: View {
    let shell: CalendarShell
    let close: () -> Void

    var body: some View {
        CalendarSidePanel(title: String(localized: "Unscheduled tasks"), close: close) {
            ForEach(shell.tasks.tasks) { UnscheduledTaskRow(task: $0, shell: shell) }
        } footer: {
            Text("Drag a task onto the calendar to give it a date.")
        }
    }
}

struct UnscheduledTaskRow: View {
    let task: UnscheduledTask
    let shell: CalendarShell

    @State private var isOpen = false
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let labels = CalendarGridLabels(calendar: shell.clock.calendar, locale: locale)
        let item = task.item
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                CalendarEventMarker(item: item)
                VStack(alignment: .leading, spacing: 0) {
                    Text(labels.title(item)).lineLimit(2)
                    Text(task.calendar.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, theme.metrics.spacing.hairline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(DragsTask(task: task))
        .popover(isPresented: $isOpen) {
            CalendarEventSummary(
                item: item, entry: task.entry, calendar: shell.clock.calendar, login: nil, shell: shell,
                isDated: false, links: shell.links(for: task.entry) { openURL($0) })
        }
        .accessibilityLabel(Text("\(labels.title(item)), \(task.calendar.name)"))
        .accessibilityAddTraits(.isButton)
    }

    private func open() {
        if let open = shell.taskPage(of: task.entry, open: { openURL($0) }) { open() } else { isOpen = true }
    }
}

private struct DragsTask: ViewModifier {
    let task: UnscheduledTask

    func body(content: Content) -> some View {
        if task.canMove {
            content.draggable(CalendarTaskDragPayload(objectId: task.id))
        } else {
            content
        }
    }
}

/// The column at the trailing edge of the grid: a heading, a list, a line below.
struct CalendarSidePanel<Content: View, Footer: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @Environment(\.ncTheme) private var theme

    private static var width: CGFloat { 260 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) { MailSymbol.remove.view(size: .small, label: .text("Close")) }
                    .buttonStyle(.borderless)
                    .help("Close")
            }
            .padding(theme.metrics.spacing.standard)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: theme.metrics.spacing.tight, content: content)
                    .padding(theme.metrics.spacing.standard)
            }
            .scrollBounceBehavior(.basedOnSize)
            footer()
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(theme.metrics.spacing.standard)
        }
        .frame(width: Self.width)
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(title))
    }
}
