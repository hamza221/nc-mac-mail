// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The calendar list's sections: by login, then the user's own, shared, Deck boards, task lists,
/// delegated by each person, and subscriptions.
nonisolated struct CalendarListSections: Equatable, Sendable {
    /// ``CalendarInfo/Group`` with two kinds of the user's own calendars set apart, as on the web.
    enum Group: Hashable, Sendable {
        case own
        case shared
        case deck
        case tasks
        case delegated(String)
        case subscription

        init(_ calendar: CalendarInfo) {
            self =
                switch calendar.group {
                case .shared: .shared
                case .delegated(let name): .delegated(name)
                case .subscription: .subscription
                case .own where calendar.isDeck: .deck
                case .own where calendar.takesTasks && !calendar.takesEvents: .tasks
                case .own: .own
                }
        }

        /// A delegated calendar's place is in the delegator's own list (ADR-0230).
        var canReorder: Bool { if case .delegated = self { false } else { true } }
    }

    struct Section: Identifiable, Equatable, Sendable {
        struct ID: Hashable, Sendable {
            let login: String
            let group: Group
        }

        let id: ID
        /// Nil with one login, whose name would say nothing.
        let login: String?
        /// In the server's order.
        var calendars: [CalendarInfo]
    }

    var sections: [Section] = []

    init(_ logins: [CalendarLogin]) {
        let names = logins.count > 1 ? Self.names(of: logins) : [:]
        for login in logins {
            var groups: [Section] = []
            // Always there once the calendars are known: a new one is made from its heading.
            if login.rowId != nil {
                groups.append(
                    Section(id: Section.ID(login: login.id, group: .own), login: names[login.id], calendars: []))
            }
            for calendar in login.calendars {
                let group = Group(calendar)
                if let index = groups.firstIndex(where: { $0.id.group == group }) {
                    groups[index].calendars.append(calendar)
                } else {
                    groups.append(
                        Section(
                            id: Section.ID(login: login.id, group: group), login: names[login.id],
                            calendars: [calendar]))
                }
            }
            // Stable, so that several delegators keep the server's order.
            sections += groups.enumerated().sorted {
                (Self.rank($0.element.id.group), $0.offset) < (Self.rank($1.element.id.group), $1.offset)
            }.map(\.element)
        }
    }

    private static func rank(_ group: Group) -> Int {
        switch group {
        case .own: 0
        case .shared: 1
        case .deck: 2
        case .tasks: 3
        case .delegated: 4
        case .subscription: 5
        }
    }

    /// The order of a login's calendars after moving some of one section, for
    /// `CalendarWriter.reorder(calendarIds:)`: the sections one after the other, as they are on screen.
    func order(moving offsets: IndexSet, to destination: Int, in id: Section.ID) -> [CalendarInfo.ID] {
        sections.filter { $0.id.login == id.login && $0.id.group.canReorder }.flatMap { section in
            guard section.id == id else { return section.calendars.map(\.id) }
            let all = section.calendars.map(\.id)
            let moved = offsets.filter(all.indices.contains)
            var rest = all
            for index in moved.reversed() { rest.remove(at: index) }
            let place = destination - moved.count { $0 < destination }
            rest.insert(contentsOf: moved.map { all[$0] }, at: min(max(place, 0), rest.count))
            return rest
        }
    }

    /// What to call each login: its name, with the server where two have the same one.
    private static func names(of logins: [CalendarLogin]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: logins.map { ($0.id, name(of: $0, among: logins)) })
    }

    /// The same names by `login` row, for an event that only knows its calendar.
    static func titles(of logins: [CalendarLogin]) -> [Int64: String] {
        logins.reduce(into: [:]) { titles, login in
            guard let row = login.rowId ?? login.calendars.first?.loginId else { return }
            titles[row] = name(of: login, among: logins)
        }
    }

    private static func name(of login: CalendarLogin, among logins: [CalendarLogin]) -> String {
        logins.count { $0.loginName == login.loginName } > 1 ? "\(login.loginName)@\(login.host)" : login.loginName
    }
}
