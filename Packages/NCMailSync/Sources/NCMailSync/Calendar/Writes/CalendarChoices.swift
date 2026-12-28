// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailCore
internal import NCMailNet
public import NCMailStore

/// What the user chooses about their calendars in Settings, queued like any other change
/// ([ADR-0240](../../../../../../docs/decisions/0240-calendar-choices-wait-in-the-logins-queue.md)).
extension CalendarWriter {
    /// Keeps a setting of the Calendar app on this Mac and queues it for these logins, in one
    /// transaction. The server's copy cannot be read, so `key` is the only one there is to show, and
    /// a **Discard** leaves it alone.
    ///
    /// - Parameters:
    ///   - key: the `meta` key of this Mac's copy, and what it holds.
    ///   - loginIds: those whose server has the Calendar app. Empty: it stays on this Mac.
    public func save(
        _ setting: CalendarSetting, _ value: String, keeping copy: (key: String, value: String),
        loginIds: [Int64]
    ) async throws {
        guard !loginIds.isEmpty else { return try await store.setMetaValue(copy.value, forKey: copy.key) }
        let now = queue.configuration.now()
        let payload = try OperationPayload(intent: OperationIntent(key: setting.rawValue, value: value)).encoded()
        try await store.enqueue(
            loginIds.map {
                PendingOperationRecord(
                    kind: OperationKind.calendarSetting.rawValue, loginId: $0, payloadJSON: payload, createdAt: now,
                    baseSyncedAt: now)
            },
            applying: [LocalEffect(messageIds: [], rows: [.setMeta(key: copy.key, value: copy.value)])])
        await queue.wake(logins: Set(loginIds))
    }

    /// Sends invitations to this calendar from now on. It has to be one of the login's own, and take
    /// events.
    public func setDefaultCalendar(_ calendarId: Int64) async throws {
        guard let calendar = try await store.calendar(id: calendarId) else { throw CalendarWriteError.noSuchCalendar }
        guard calendar.canBeDefault else { throw CalendarWriteError.readOnly }
        guard !calendar.isDefaultSchedule else { return }
        let siblings = try await store.calendars(loginId: calendar.loginId)
        var payload = DAVWritePayload(loginId: calendar.loginId, calendarId: calendarId)
        payload.before.calendar = siblings.first(where: \.isDefaultSchedule)
        try await enqueue(
            .calendarDefault, payload, [.setDefaultCalendar(loginId: calendar.loginId, calendarId: calendarId)])
    }

    /// Switches the calendar with the contacts' birthdays on or off. Off deletes it, which the server
    /// remembers.
    public func setBirthdayCalendar(_ isOn: Bool, loginId: Int64) async throws {
        let own = try await store.calendars(loginId: loginId).filter { $0.delegatorURL == nil }
        if let calendar = own.first(where: \.isBirthdays) {
            if !isOn, let id = calendar.id { try await deleteCalendar(id) }
            return
        }
        guard isOn else { return }
        // Switched off a moment ago, and the server has not heard of it: then it never does.
        let work = OperationCollapse.collapse(try await store.pendingOperations(loginId: loginId))
        if let deletion = work.first(where: {
            $0.kind == .calendarCollectionDelete && $0.attempts == 0 && !$0.isInFlight
                && $0.payload.dav?.before.calendar?.isBirthdays == true
        }), try await queue.discardCalendar(deletion, among: work) {
            return
        }

        let url = try await home(loginId: loginId, siblings: own) + CalendarRecord.birthdaysName + "/"
        // Empty until the server has filled it, with the name and colour it gives it.
        let calendar = try await store.upsert(
            calendar: CalendarRecord(
                loginId: loginId, url: url, displayName: "Contact birthdays", color: "#E9D859", isWritable: false,
                position: (own.map(\.position).max() ?? -1) + 1, fetchedAt: queue.configuration.now()))
        guard let id = calendar.id else { throw CalendarWriteError.noSuchCalendar }
        let path = try Self.path(of: calendar)
        // A deletion on its way has hidden the row.
        try await enqueue(
            .calendarBirthdays,
            DAVWritePayload(
                loginId: loginId, calendarId: id, collectionHref: path, href: path,
                before: DAVWriteSnapshot(existed: false)),
            [.setCalendarRemoved(calendarId: id, false)])
    }
}

extension CalendarRecord {
    /// The last part of its address, which is all that tells it from other calendars.
    static let birthdaysName = "contact_birthdays"

    /// The one the server fills from the login's contacts.
    public var isBirthdays: Bool {
        sharedBy == nil && delegatorURL == nil && url.hasSuffix("/\(Self.birthdaysName)/")
    }

    /// Whether the server takes it as the calendar for invitations (`DefaultCalendarValidator`).
    public var canBeDefault: Bool {
        isWritable && supportsEvents && sharedBy == nil && delegatorURL == nil && sourceURL == nil
    }
}

extension OperationDrainer {
    func sendCalendarSetting(_ item: CollapsedOperation) async throws {
        // A wiring fault and not the operation's: it is retried, and seen after five.
        guard let client = configuration.calendarSettings else { throw MailError.server(status: 503, message: nil) }
        guard let intent = item.payload.intent, let value = intent.value,
            let setting = intent.key.flatMap(CalendarSetting.init(rawValue:))
        else { throw MailError.notFound }
        do {
            _ = try await client.post(.saveCalendarSetting(setting), body: CalendarSettingRequest(value: value))
        } catch MailError.server(let status, _) where status == 400 || status == 422 {
            // An older Calendar app does not know every setting. This Mac's copy does not depend on it.
            OperationLog.queue.info("the Calendar app does not have setting \(setting.rawValue, privacy: .public)")
        }
    }
}
