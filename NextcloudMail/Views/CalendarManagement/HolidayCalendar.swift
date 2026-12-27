// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// One of the public holiday calendars the web client offers.
///
/// `holiday_calendars.json` is `src/resources/holiday_calendars.json` of nextcloud/calendar at `c5844405a`,
/// unchanged and under the same licence as this app
/// ([ADR-0233](../../../docs/decisions/0233-holiday-calendars-are-the-web-apps-list.md)). The calendars
/// themselves are Thunderbird's, and only the server ever fetches them.
nonisolated struct HolidayCalendar: Decodable, Identifiable, Hashable, Sendable {
    /// Also a language or a region, where a country has several.
    let country: String
    let filename: String
    /// The years it covers.
    let datespan: String

    var id: String { filename }
    var source: URL? { URL(string: "https://www.thunderbird.net/media/caldata/" + filename) }
    var calendarName: String { String(localized: "Holidays in \(country)") }

    static func bundled(in bundle: Bundle = .main) -> [HolidayCalendar] {
        guard let url = bundle.url(forResource: "holiday_calendars", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return [] }
        return (try? JSONDecoder().decode([HolidayCalendar].self, from: data)) ?? []
    }

    func matches(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || country.localizedStandardContains(text)
    }
}
