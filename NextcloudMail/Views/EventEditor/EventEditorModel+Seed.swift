// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync

extension EventEditorModel {
    /// The web client's length of a new event. It has no setting for it.
    private static let defaultLength: TimeInterval = 3_600

    /// An event from a seed, with the editor's defaults for what the seed leaves open.
    ///
    /// - Parameter day: the day on screen, for a seed without a time.
    /// - Returns: nil when the seed's object holds no event.
    static func new(_ seed: EventSeed, day: CivilDay, services: EventEditorServices) async throws -> EventEditorModel? {
        var groups = try await services.calendars()
        if let first = groups.firstIndex(where: { $0.loginId == seed.loginId }) {
            groups.insert(groups.remove(at: first), at: 0)
        }
        let calendar = calendar(for: seed, in: groups)

        if let ics = seed.ics {
            guard let object = try? ICalendar.parse(ics) else { return nil }
            return EventEditorModel(
                new: object, updates: true, calendarId: calendar?.id, groups: groups, services: services)
        }

        var draft = EventDraft(times: times(for: seed, day: day, services: services))
        draft.title = seed.title
        draft.location = seed.location
        draft.notes = seed.notes
        draft.status = "CONFIRMED"
        draft.transparency = calendar?.isTransparent == true ? "TRANSPARENT" : "OPAQUE"
        if let seconds = draft.times.isAllDay ? calendar?.allDayReminder : calendar?.reminder {
            draft.reminders = [EventAlarm(id: 0, seconds: seconds, isDefault: true)]
        }
        let own = groups.first { group in group.calendars.contains { $0.id == calendar?.id } }?.addresses ?? []
        var seen = own
        draft.attendees = seed.attendees.filter { seen.insert($0.email.lowercased()).inserted }.map(attendee)

        var link: URL?
        var message: MessageRecord?
        if let id = seed.messageId {
            message = try await services.store.message(id: id)
            link = MessageDirectLink.url(messageIdHeader: message?.messageId)
        }
        let model = EventEditorModel(
            draft: draft, messageLink: link, calendarId: calendar?.id, groups: groups, services: services)
        if seed.usesThreadSummary, let message {
            // Whichever calendar it goes to, the login that has the message knows its thread.
            let group = groups.first { $0.loginId == seed.loginId } ?? model.group
            if let group { model.askForSummary(of: message, in: group) }
        }
        return model
    }

    /// The seed's calendar, the one invitations go to, or the first that takes events.
    private static func calendar(for seed: EventSeed, in groups: [EventCalendarGroup]) -> EventCalendarChoice? {
        let all = groups.flatMap(\.calendars).filter(\.isWritable)
        if let id = seed.calendarId, let wanted = all.first(where: { $0.id == id }) { return wanted }
        let first = groups.lazy.map { $0.calendars.filter(\.isWritable) }.first { !$0.isEmpty } ?? []
        return first.first(where: \.isDefault) ?? first.first
    }

    private static func times(for seed: EventSeed, day: CivilDay, services: EventEditorServices) -> ICalEventTimes {
        let zone = services.clock.timeZone
        let start = seed.start ?? nextFullHour(on: day, services: services)
        if seed.isAllDay {
            // The seed's end is the midnight after the last day.
            let last = max(start, (seed.end ?? start).addingTimeInterval(-1))
            return ICalEventTimes(
                start: ICalDateTime.reading(of: start, in: zone), end: ICalDateTime.reading(of: last, in: zone),
                isAllDay: true, zone: .init(zone))
        }
        let end = max(start, seed.end ?? start.addingTimeInterval(defaultLength))
        return ICalEventTimes(
            start: ICalDateTime.reading(of: start, in: zone), end: ICalDateTime.reading(of: end, in: zone),
            isAllDay: false, zone: .init(zone))
    }

    /// The hour that begins next, on `day`. Late in the evening that is the last one of another day,
    /// and midnight of today.
    private static func nextFullHour(on day: CivilDay, services: EventEditorServices) -> Date {
        let calendar = services.clock.calendar
        let now = services.now()
        let next = calendar.dateInterval(of: .hour, for: now)?.end ?? now
        guard day != services.clock.day(of: now) else { return next }
        let hour = calendar.component(.hour, from: now)
        return calendar.date(
            bySettingHour: min(hour + 1, 23), minute: 0, second: 0, of: day.start(in: calendar.timeZone))
            ?? day.start(in: calendar.timeZone)
    }

    /// The web client's line for somebody who is invited.
    private static func attendee(_ person: EventSeed.Person) -> DirectoryProperty {
        var parameters: [DirectoryParameter] = []
        func add(_ name: String, _ value: String) {
            parameters.append(DirectoryParameter(name: name, values: [value]))
        }
        if let name = person.name, !name.isEmpty { add("CN", name) }
        add("CUTYPE", "INDIVIDUAL")
        add("PARTSTAT", "NEEDS-ACTION")
        add("ROLE", "REQ-PARTICIPANT")
        add("RSVP", "TRUE")
        return DirectoryProperty(name: "ATTENDEE", parameters: parameters, value: "mailto:" + person.email)
    }

    // MARK: - A title from the thread

    /// Asks for the thread's `eventData` and follows its row. The web client offers it only where the
    /// server has a language model. Offline, an answer from before is still used.
    private func askForSummary(of message: MessageRecord, in group: EventCalendarGroup) {
        guard let results = services.results(group.sessionId) else { return }
        let kind = ServerResultKind.eventData
        let key = ServerResultKind.messageKey(message.id)
        let store = services.store
        setWaitingForSummary(!services.isOffline())
        observe { [weak self] in
            // Not known yet counts as yes (ADR-0079).
            let login = try await store.logins().first { $0.id == group.loginId }
            guard login?.llmSummariesAvailable != false else {
                self?.setWaitingForSummary(false)
                return
            }
            await results.request(kind: kind, key: key)
            for try await row in store.observeServerResult(kind: kind.rawValue, key: key, loginId: group.loginId) {
                guard let self else { return }
                guard let row, let payload = try? ServerResultPayload(payloadJSON: row.payloadJSON) else { continue }
                if case .ready(let data) = payload, let suggestion = MeetingSuggestion(data) {
                    suggest(
                        title: suggestion.summary,
                        notes: suggestion.description.map {
                            $0 + "\n\n" + String(localized: "This description was generated by AI.")
                        })
                }
                setWaitingForSummary(false)
            }
        }
    }
}
