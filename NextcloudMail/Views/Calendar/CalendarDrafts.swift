// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The "Create task" form, as a value (the web's `TaskModal.vue`).
struct TaskDraft: Equatable {
    var title: String
    var note: String
    var start: Date?
    var due: Date?
    /// The web opens with "All day" on.
    var isAllDay = true

    static func initial(subject: String?, preview: String?) -> TaskDraft {
        TaskDraft(title: subject ?? "", note: CalendarPreview.text(preview))
    }

    /// The VTODO, with the properties the web's task model writes: CREATED, SUMMARY,
    /// DESCRIPTION (its "note"), DTSTART/DUE when set, and `X-OC-HIDESUBTASKS:0`.
    func calendar(uid: String = UUID().uuidString, now: Date = Date(), zone: TimeZone = .current) -> ICalendar {
        var todo = ICalTodo(uid: uid, summary: title, timestamp: now).component
        todo.addProperty(ICalEvent.dateTimeProperty("CREATED", utc: now))
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            todo.addProperty(DirectoryProperty(name: "DESCRIPTION", value: CalendarObjects.escape(text)))
        }
        if let start { todo.addProperty(property("DTSTART", start, zone: zone)) }
        if let due { todo.addProperty(property("DUE", due, zone: zone)) }
        todo.addProperty(DirectoryProperty(name: "X-OC-HIDESUBTASKS", value: "0"))
        var calendar = ICalendar()
        calendar.root.components.append(todo)
        return calendar
    }

    private func property(_ name: String, _ date: Date, zone: TimeZone) -> DirectoryProperty {
        isAllDay ? CalendarObjects.dateProperty(name, date, in: zone) : ICalEvent.dateTimeProperty(name, utc: date)
    }
}

/// The web fills its forms with the envelope's `previewText`: the body's opening, one
/// paragraph's worth.
nonisolated enum CalendarPreview {
    static let limit = 255

    static func text(_ body: String?) -> String {
        guard let body else { return "" }
        let flattened = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return flattened.count > limit ? String(flattened.prefix(limit)) + "…" : flattened
    }
}
