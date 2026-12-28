// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import SwiftUI

/// What a new calendar window opens on. The id makes every request a window of its own.
nonisolated struct CalendarWindowRequest: Codable, Hashable, Sendable {
    var id = UUID()
    var day: CivilDay
    var mode: CalendarGridMode?

    private enum CodingKeys: String, CodingKey { case id, day, mode }

    init(day: CivilDay, mode: CalendarGridMode?) {
        self.day = day
        self.mode = mode
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        day = try container.decode(CivilDay.self, forKey: .day)
        mode = try container.decodeIfPresent(String.self, forKey: .mode).flatMap(CalendarGridMode.init(rawValue:))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(day, forKey: .day)
        try container.encodeIfPresent(mode?.rawValue, forKey: .mode)
    }
}

/// File ▸ New Calendar Window: the full calendar without mail under it.
struct CalendarWindowScene: Scene {
    static let id = "calendar"

    let session: AppSession

    var body: some Scene {
        WindowGroup(String(localized: "Calendar"), id: Self.id, for: CalendarWindowRequest.self) { $request in
            CalendarWindow(shell: session.calendar, request: request)
                .environment(session)
                .ncTheme(session.theme)
        }
        .defaultSize(width: 1_000, height: 720)
        // Links are `SystemAppDelegate`'s; see the main `WindowGroup` in `NextcloudMailApp`.
        .handlesExternalEvents(matching: [])
    }
}

/// One calendar window, with its own day and view.
struct CalendarWindow: View {
    let shell: CalendarShell
    var now: Date?

    @State private var view: CalendarViewState
    /// The view it was left in. Set means that this window comes back from an earlier launch,
    /// and then the day it once opened on is old news.
    @SceneStorage("calendar.window.view") private var savedMode: String?
    @Environment(\.locale) private var locale

    init(shell: CalendarShell, request: CalendarWindowRequest?, now: Date? = nil) {
        self.shell = shell
        self.now = now
        let view = CalendarViewState(clock: shell.clock, mode: request?.mode ?? shell.view.mode)
        if let day = request?.day { view.show(day) }
        _view = State(initialValue: view)
    }

    var body: some View {
        NavigationSplitView {
            CalendarSidebar(shell: shell, view: view)
                .navigationSplitViewColumnWidth(
                    min: ColumnWidth.sidebar.min, ideal: ColumnWidth.sidebar.ideal, max: ColumnWidth.sidebar.max)
        } detail: {
            CalendarBrowser(shell: shell, view: view, now: now)
                .navigationTitle(view.title(locale: locale))
                .toolbar { CalendarToolbar(shell: shell, view: view) }
        }
        .background(CalendarWindowBridge(commands: shell.commands, isMain: false, calendar: view))
        .modifier(EventEditorSheet(shell: shell, view: view))
        .modifier(BookingSheet(shell: shell, view: view))
        .onAppear(perform: restore)
        .onChange(of: shell.editor != nil, initial: true) { view.newEvent = shell.eventEditor?.newEvent(in: view) }
        .onDisappear {
            shell.eventEditor?.windowClosed(view)
            shell.booking?.windowClosed(view)
        }
        .onChange(of: view.mode) { _, mode in savedMode = mode.rawValue }
    }

    private func restore() {
        if let mode = savedMode.flatMap(CalendarGridMode.init(rawValue:)) {
            view.show(mode)
            view.showToday()
        }
        savedMode = view.mode.rawValue
    }
}
