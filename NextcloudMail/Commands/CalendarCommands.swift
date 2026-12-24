// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NextcloudUI
import Observation

/// What the keys do while a calendar is in front: the web client's letters.
nonisolated enum CalendarCommand: String, CaseIterable, Identifiable, Sendable {
    case newEvent
    case today
    case previous
    case next
    case day
    case week
    case month
    case year
    case list
    case yearList

    var id: String { "calendar.\(rawValue)" }

    @MainActor var shortcut: NCKeyboardShortcut? {
        let key: Character? =
            switch self {
            case .newEvent: "c"
            case .today: "t"
            case .previous: "k"
            case .next: "j"
            case .day: "d"
            case .week: "w"
            case .month: "m"
            case .year: "y"
            case .list: "l"
            case .yearList: nil
            }
        return key.map { NCKeyboardShortcut($0, modifiers: []) }
    }

    /// View ▸ Calendar, and Mail on the way back.
    @MainActor static let toggleShortcut = NCKeyboardShortcut("c", modifiers: [.command, .option])

    /// The view this command shows, for the ones that do.
    var mode: CalendarGridMode? {
        switch self {
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        case .list: .list
        case .yearList: .yearList
        case .newEvent, .today, .previous, .next: nil
        }
    }

    /// - Parameter current: the view on screen, which decides how far Next goes. Nil in the list
    ///   of shortcuts, which speaks of all of them.
    @MainActor func title(in current: CalendarGridMode?) -> String {
        switch self {
        case .newEvent: String(localized: "New Event")
        case .today: String(localized: "Today")
        case .previous:
            switch current {
            case nil: String(localized: "Previous day, week, month or year")
            case .day, .compactDay: String(localized: "Previous Day")
            case .week: String(localized: "Previous Week")
            case .month, .list: String(localized: "Previous Month")
            case .year, .yearList: String(localized: "Previous Year")
            }
        case .next:
            switch current {
            case nil: String(localized: "Next day, week, month or year")
            case .day, .compactDay: String(localized: "Next Day")
            case .week: String(localized: "Next Week")
            case .month, .list: String(localized: "Next Month")
            case .year, .yearList: String(localized: "Next Year")
            }
        case .day, .week, .month, .year, .list, .yearList: mode?.title ?? ""
        }
    }

    @MainActor func isEnabled(in view: CalendarViewState) -> Bool {
        self != .newEvent || view.newEvent != nil
    }

    @MainActor func perform(in view: CalendarViewState) {
        switch self {
        case .newEvent: view.newEvent?()
        case .today: view.showToday()
        case .previous: view.step(by: -1)
        case .next: view.step(by: 1)
        case .day, .week, .month, .year, .list, .yearList:
            if let mode { view.show(mode) }
        }
    }
}

/// Which calendar the menu bar speaks to: the one in the key window, or none.
///
/// The menu bar cannot see into a window, and a focused value would only be read again when a
/// menu opens (see ``refreshMenus()``), so the windows say it here.
@MainActor
@Observable
final class CalendarCommandCenter {
    /// The calendar in the key window; nil when that shows mail or anything else.
    private(set) var calendar: CalendarViewState?
    /// Whether the main window is key, which is where View ▸ Calendar acts.
    private(set) var isMainWindowKey = false

    private var keyWindow: UUID?

    /// - Parameters:
    ///   - window: one id per window, for as long as it lives.
    ///   - calendar: what it shows, when that is a calendar.
    func windowChanged(_ window: UUID, isKey: Bool, isMain: Bool, calendar shown: CalendarViewState?) {
        if isKey {
            keyWindow = window
        } else if keyWindow == window {
            keyWindow = nil
        } else {
            // A window behind the key one has nothing to say.
            return
        }
        let new = isKey ? shown : nil
        let isMainKey = isKey && isMain
        guard new !== calendar || isMainKey != isMainWindowKey else { return }
        calendar = new
        isMainWindowKey = isMainKey
        refreshMenus()
    }

    /// Lets SwiftUI rebuild the menu items now.
    ///
    /// It does that only when a menu is about to open. Until then a key finds the items of the
    /// last time: after opening the calendar, `K` found an item that was still disabled
    /// (measured on macOS 26, [ADR-0202](../../docs/decisions/0202-a-key-follows-what-the-window-shows.md)).
    /// On the next turn of the run loop, because the items read the state that is changing now.
    func refreshMenus() {
        DispatchQueue.main.async {
            for case let menu? in NSApp?.mainMenu?.items.map(\.submenu) ?? [] {
                menu.delegate?.menuNeedsUpdate?(menu)
            }
        }
    }
}
