// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

/// The calendar list's sections: by login, then the user's own, shared, delegated by each person,
/// and subscriptions.
nonisolated struct CalendarListSections: Equatable, Sendable {
    struct Section: Identifiable, Equatable, Sendable {
        struct ID: Hashable, Sendable {
            let login: String
            let group: CalendarInfo.Group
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
            for calendar in login.calendars {
                if let index = groups.firstIndex(where: { $0.id.group == calendar.group }) {
                    groups[index].calendars.append(calendar)
                } else {
                    groups.append(
                        Section(
                            id: Section.ID(login: login.id, group: calendar.group), login: names[login.id],
                            calendars: [calendar]))
                }
            }
            // Stable, so that several delegators keep the server's order.
            sections += groups.enumerated().sorted {
                (Self.rank($0.element.id.group), $0.offset) < (Self.rank($1.element.id.group), $1.offset)
            }.map(\.element)
        }
    }

    private static func rank(_ group: CalendarInfo.Group) -> Int {
        switch group {
        case .own: 0
        case .shared: 1
        case .delegated: 2
        case .subscription: 3
        }
    }

    /// What to call each login: its name, with the server where two have the same one.
    private static func names(of logins: [CalendarLogin]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: logins.map { ($0.id, name(of: $0, among: logins)) })
    }

    /// The same names by `login` row, for an event that only knows its calendar.
    static func titles(of logins: [CalendarLogin]) -> [Int64: String] {
        logins.reduce(into: [:]) { titles, login in
            guard let row = login.calendars.first?.loginId else { return }
            titles[row] = name(of: login, among: logins)
        }
    }

    private static func name(of login: CalendarLogin, among logins: [CalendarLogin]) -> String {
        logins.count { $0.loginName == login.loginName } > 1 ? "\(login.loginName)@\(login.host)" : login.loginName
    }
}
