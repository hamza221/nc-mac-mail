// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// An event to read, whatever it comes from: the mirror, a task, or the open message's invitation.
struct EventFacts {
    var item: CalendarGridItem
    var title: String
    var when: String
    /// The event's own clock, where it is not the user's.
    var there: String?
    var repetition: String?
    /// What the drawing says with a shape.
    var states: [String] = []
    var location: String?
    var calendar: String?
    var notes: String?
    var organizer: CalendarEvent.Person?
    var people: [CalendarEvent.Person] = []
    var reminders: [String] = []
    var attachments: [String] = []
    var categories: [String] = []
    /// Why not every date is shown.
    var limit: String?

    /// Something the editor does not open: a task, or an event that is in no calendar.
    init(item: CalendarGridItem, entry: CalendarEventEntry?, login: String?, text: EventEditorText) {
        let labels = CalendarGridLabels(calendar: text.calendar, locale: text.locale)
        self.item = item
        title = labels.title(item)
        when = labels.spoken(item.range)
        if entry?.event.isRecurring == true { repetition = String(localized: "Repeats") }
        states = Self.states(item, labels)
        location = item.location
        calendar = item.calendarName.map { name in login.map { "\(name) · \($0)" } ?? name }
        notes = entry?.event.details.description
        organizer = entry?.event.details.organizer
        people = entry?.event.details.attendees ?? []
        limit = entry?.limit.map { CalendarSeriesNotice(id: 0, title: labels.title(item), limit: $0).text }
    }

    @MainActor
    init(_ model: EventEditorModel, text: EventEditorText) {
        let labels = CalendarGridLabels(calendar: text.calendar, locale: text.locale)
        let draft = model.draft
        item = model.gridItem
        title = labels.title(item)
        when = text.whenHere(draft.times, zones: model.zones)
        there = text.whenThere(draft.times)
        if model.isRecurring {
            repetition = model.isOverride
                ? String(localized: "One changed date of a series") : text.repetition.summary(draft.repetition)
        }
        states = Self.states(item, labels)
        if draft.visibility == "PRIVATE" { states.append(String(localized: "Private")) }
        if draft.visibility == "CONFIDENTIAL" { states.append(String(localized: "Shared with time and date only")) }
        location = draft.location.isEmpty ? nil : draft.location
        if let choice = model.calendar {
            calendar =
                model.groups.count > 1
                ? "\(choice.info.name) · \(model.group?.title ?? "")" : choice.info.name
        }
        notes = draft.notes.isEmpty ? nil : draft.notes
        organizer = draft.organizerPerson
        people = draft.people
        reminders = draft.reminders.map { text.reminder.when($0, isAllDay: draft.times.isAllDay) }
        attachments = draft.attachments.map { $0.name ?? String(localized: "Attachment") }
        categories = draft.categories
        if draft.repetition.options.frequency == .other {
            limit = CalendarSeriesNotice(id: 0, title: title, limit: .unsupportedRule).text
        }
    }

    /// The people are listed by name below.
    private static func states(_ item: CalendarGridItem, _ labels: CalendarGridLabels) -> [String] {
        var item = item
        item.hasAttendees = false
        return labels.states(item)
    }
}

extension EventEditorModel {
    /// How the grid draws the event as it is being edited.
    var gridItem: CalendarGridItem {
        let interval = draft.times.interval(in: zones, displayZone: services.clock.timeZone)
        let title = draft.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        let own = ownAttendee?.answer
        return CalendarGridItem(
            id: Self.gridPrefix + id.uuidString,
            title: isNew && title.isEmpty ? String(localized: "New event") : title,
            start: interval.start, end: interval.end, isAllDay: draft.times.isAllDay,
            color: draft.color.flatMap(CSSColorNames.color) ?? calendar?.info.color ?? NCRGB(red: 0.5, green: 0.5, blue: 0.5),
            answer: isNew ? .proposed : own == .needsAction ? .needsAction : own == .declined ? .declined : .settled,
            isTentative: draft.status == "TENTATIVE" || own == .tentative, isFree: draft.transparency == "TRANSPARENT",
            isCancelled: isCancelled, hasAttendees: !draft.attendees.isEmpty,
            location: draft.location.isEmpty ? nil : draft.location, calendarName: calendar?.info.name, canMove: false,
            canChangeAllDay: false)
    }

    /// The start of the grid item of an event that is only in the editor.
    static let gridPrefix = "editor/"
}

struct EventViewer: View {
    let facts: EventFacts
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    private static let noteLines = 12

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                CalendarEventMarker(item: facts.item)
                Text(verbatim: facts.title)
                    .font(.headline)
                    .strikethrough(facts.item.isStruckThrough)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(verbatim: facts.when)
                if let there = facts.there { Text(verbatim: there).foregroundStyle(.secondary) }
                if let repetition = facts.repetition { Text(verbatim: repetition).foregroundStyle(.secondary) }
                ForEach(facts.states, id: \.self) { Text(verbatim: $0).foregroundStyle(.secondary) }
            }
            if let location = facts.location { row(String(localized: "Where"), linked(location)) }
            if let calendar = facts.calendar { row(String(localized: "Calendar"), Text(verbatim: calendar)) }
            if !facts.people.isEmpty {
                EventFieldRow(title: String(localized: "People")) {
                    EventPeopleList(organizer: facts.organizer, people: facts.people, text: text)
                }
            }
            if let notes = facts.notes { linked(notes).lineLimit(Self.noteLines).textSelection(.enabled) }
            list(String(localized: "Reminders"), facts.reminders)
            list(String(localized: "Attachments"), facts.attachments)
            list(String(localized: "Categories"), facts.categories)
            if let limit = facts.limit {
                Text(verbatim: limit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func linked(_ text: String) -> Text { Text(EventEditorText.linked(text)) }

    @ViewBuilder
    private func list(_ title: String, _ values: [String]) -> some View {
        if !values.isEmpty { row(title, Text(verbatim: values.joined(separator: "\n"))) }
    }

    private func row(_ title: String, _ value: Text) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
            value.textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}
