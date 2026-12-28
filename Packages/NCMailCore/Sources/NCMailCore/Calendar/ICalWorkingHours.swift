// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

extension ICalendar {
    /// The weekly hours of a `VAVAILABILITY` (RFC 7953), as far as the personal settings page writes them: one
    /// `AVAILABLE` for each stretch, repeated weekly on some days. Nil without any.
    public var workingHours: AppointmentAvailability? {
        var zone: String?
        var slots: [AppointmentAvailability.Weekday: [AppointmentAvailability.Slot]] = [:]
        for available in root.components("VAVAILABILITY").flatMap({ $0.components("AVAILABLE") }) {
            guard let from = available.property("DTSTART").map(ICalDateTime.init), let start = from.date,
                let end = available.property("DTEND").map(ICalDateTime.init)?.date, start < end,
                let rule = available.property("RRULE").flatMap({ ICalRecurrenceRule($0.rawValue) }),
                rule.frequency == .weekly
            else { continue }
            let id = from.timeZoneID ?? "UTC"
            // The page has one time zone for all of them. A week cannot be in two.
            guard zone == nil || zone == id else { continue }
            zone = id
            let slot = AppointmentAvailability.Slot(
                start: Int(start.timeIntervalSince1970), end: Int(end.timeIntervalSince1970))
            for day in rule.days {
                guard let day = AppointmentAvailability.Weekday(rawValue: day.weekday.code) else { continue }
                slots[day, default: []].append(slot)
            }
        }
        return zone.map { AppointmentAvailability(timezoneId: $0, slots: slots) }
    }
}
