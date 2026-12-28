// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailStore

/// Folds queued calendar rows so that one object changes once on the server, and its attendees
/// get one email.
///
/// An object change is one shape whatever its kind: objects to create first, a move, and a body
/// to write, in that order. Folding is adding the later row's parts to the earlier one's, so an
/// edit, a move and another edit are one MOVE and one PUT. The row keeps the first `before` and
/// ETag, because that is what the server still has.
///
/// What a row's earlier attempts may have done is in its ``CalendarProgress``. An edit can always
/// follow them; a second move or a delete of something moved cannot, and waits its turn as a row
/// of its own. A text that was replaced before it was ever sent leaves no trace: it is nobody's
/// business that it existed, and taking it for ours would hide somebody else's equal change.
enum CalendarCollapse {
    static func collapse(_ rows: [CollapsedOperation]) -> [CollapsedOperation] {
        var state = State()
        for var row in rows {
            row.assumeSentBeforeProgressWasKept()
            state.add(row)
        }
        return state.items.compactMap(\.self)
    }

    private struct State {
        var items: [CollapsedOperation?] = []
        /// Which item owns the object that is at this path once everything before was sent.
        var owner: [String: Int] = [:]

        mutating func add(_ row: CollapsedOperation) {
            if row.kind == .calendarDefault, let index = items.lastIndex(where: { $0?.kind == .calendarDefault }),
                let earlier = items[index]
            {
                items[index] = earlier.choosingAnother(by: row)
                return
            }
            guard let dav = row.payload.dav, let href = dav.href else {
                items.append(row)
                return
            }
            switch row.kind {
            case .calendarCollectionDelete:
                deleteCollection(row, href: href)
            case .calendarCollectionUpdate:
                if let index = owner[href], let earlier = items[index], earlier.kind != .calendarCollectionDelete,
                    !earlier.isCleanup
                {
                    items[index] = earlier.changingCalendar(by: row)
                } else {
                    append(row)
                }
            case .calendarDelete:
                if let index = owner[href], let earlier = items[index], let folded = earlier.deleting(by: row) {
                    replace(index, with: folded)
                } else {
                    append(row)
                }
            default:
                if let index = owner[href], let earlier = items[index], let folded = earlier.changingObject(by: row) {
                    replace(index, with: folded)
                } else {
                    append(row)
                }
            }
        }

        private mutating func append(_ item: CollapsedOperation) {
            items.append(item)
            own(item, at: items.count - 1)
        }

        private mutating func replace(_ index: Int, with item: CollapsedOperation) {
            for (href, value) in owner where value == index { owner[href] = nil }
            items[index] = item
            own(item, at: index)
        }

        private mutating func own(_ item: CollapsedOperation, at index: Int) {
            guard let dav = item.payload.dav else { return }
            for href in [dav.currentHref].compactMap(\.self) + (dav.created ?? []).map(\.href) { owner[href] = index }
        }

        /// The calendar goes with everything in it, so what was still to be done inside is
        /// pointless. Those rows are set aside rather than folded: they are deleted with this
        /// one once the server agrees, and count again if the user discards the deletion.
        private mutating func deleteCollection(_ row: CollapsedOperation, href: String) {
            var item = row
            for (index, earlier) in items.enumerated() {
                guard let earlier, let dav = earlier.payload.dav, !dav.hrefs.isEmpty,
                    dav.hrefs.allSatisfy({ $0.hasPrefix(href) })
                else { continue }
                if earlier.kind.makesCalendar,
                    !earlier.progress.isCalendarSent
                {
                    item.sendsNothing = true
                }
                item.supersededIds += earlier.absorbedIds + earlier.supersededIds
                item.hrefs.formUnion(earlier.hrefs)
                items[index] = nil
            }
            append(item)
        }
    }
}

extension CollapsedOperation {
    /// Every row that is done when this is.
    var finishedIds: [Int64] { absorbedIds + supersededIds }

    var isParked: Bool { lastError == DAVWrite.conflictMarker || lastError == CalendarStop.refusedMarker }

    var progress: CalendarProgress { payload.dav?.progress ?? CalendarProgress() }

    var isCleanup: Bool { payload.dav?.isCleanup ?? false }

    /// Version 1.0 queued answers and imports without keeping progress. One it tried may have
    /// arrived.
    fileprivate mutating func assumeSentBeforeProgressWasKept() {
        guard kind == .calendarAnswer, isInFlight || attempts > 0, var dav = payload.dav, dav.progress == nil,
            let href = dav.href, let body = dav.body
        else { return }
        dav.progress = CalendarProgress(bodies: [href: [body]])
        payload.dav = dav
    }

    fileprivate func absorbing(_ row: CollapsedOperation) -> CollapsedOperation {
        var item = self
        item.absorbedIds += row.absorbedIds
        item.hrefs.formUnion(row.hrefs)
        item.attempts = max(attempts, row.attempts)
        item.lastError = row.lastError ?? lastError
        item.nextAttemptAt = row.nextAttemptAt
        item.isInFlight = isInFlight || row.isInFlight
        return item
    }

    /// Only the last choice of a default calendar counts.
    fileprivate func choosingAnother(by row: CollapsedOperation) -> CollapsedOperation {
        var item = absorbing(row)
        if let before = payload.dav?.before, var later = row.payload.dav {
            later.before = before
            item.payload.dav = later
        }
        // After the creation of the calendar it names.
        item.order = row.order
        return item
    }

    fileprivate func changingCalendar(by row: CollapsedOperation) -> CollapsedOperation {
        var item = absorbing(row)
        if let later = row.payload.dav?.calendarChange {
            item.payload.dav?.calendarChange = (payload.dav?.calendarChange ?? CalendarChange()).merging(later)
        }
        return item
    }

    /// Nil when the later row has to stay on its own.
    fileprivate func changingObject(by row: CollapsedOperation) -> CollapsedOperation? {
        guard kind.isCalendarObject, kind != .calendarDelete, !isCleanup, var mine = payload.dav,
            let later = row.payload.dav
        else { return nil }
        let half = mine.created?.firstIndex { $0.href == later.href }
        // A split's second object needs its own answer policy, not the first object's.
        if half != nil, row.kind == .calendarAnswer { return nil }
        if row.kind == .calendarMove {
            // What was created or moved may be there under the name it had.
            let isNew = half != nil || !mine.before.existed
            guard isNew ? !progress.mayHaveSent(later.href) : !progress.isMoved else { return nil }
        }
        var item = absorbing(row)

        if let body = later.body {
            if let half { mine.created?[half].body = body } else { mine.body = body }
        }
        if let created = later.created { mine.created = (mine.created ?? []) + created }
        if let destination = later.destinationHref, let calendarId = later.destinationCalendarId {
            // After whatever the later row had to wait for, such as the calendar being created.
            item.order = row.order
            if let half {
                mine.created?[half].href = destination
                mine.created?[half].calendarId = calendarId
            } else if !mine.before.existed {
                mine.href = destination
                mine.calendarId = calendarId
            } else if destination == mine.href {
                mine.destinationHref = nil
                mine.destinationCalendarId = nil
            } else {
                mine.destinationHref = destination
                mine.destinationCalendarId = calendarId
            }
        }
        if row.kind == .calendarAnswer {
            if later.attendee != mine.attendee { mine.joining = nil }
            mine.attendee = later.attendee
            mine.joining = later.joining ?? mine.joining
            mine.scheduleReply = later.scheduleReply
        }
        item.setChange(mine)
        return item
    }

    /// Nil when the deletion has to stay on its own.
    fileprivate func deleting(by row: CollapsedOperation) -> CollapsedOperation? {
        guard kind.isCalendarObject, kind != .calendarDelete, !isCleanup, var mine = payload.dav,
            let later = row.payload.dav
        else { return nil }
        var item = absorbing(row)
        if let half = mine.created?.firstIndex(where: { $0.href == later.href }) {
            guard !progress.mayHaveSent(later.href) else { return nil }
            mine.created?.remove(at: half)
            item.setChange(mine)
            return item
        }
        guard mine.created?.isEmpty ?? true, !progress.isMoved else { return nil }
        item.kind = .calendarDelete
        item.sendsNothing = !mine.before.existed && !progress.mayHaveSent(mine.href)
        mine.destinationHref = nil
        mine.destinationCalendarId = nil
        mine.body = nil
        mine.conflict = nil
        mine.transfer = later.transfer ?? mine.transfer
        mine.isOnlyIfUnchanged = later.isOnlyIfUnchanged
        item.payload.dav = mine
        return item
    }

    private mutating func setChange(_ dav: DAVWritePayload) {
        payload.dav = dav
        let creates = !(dav.created?.isEmpty ?? true)
        if !dav.before.existed {
            kind = kind == .calendarAnswer ? .calendarAnswer : .calendarCreate
        } else if creates {
            kind = .calendarSplit
        } else if dav.destinationHref != nil {
            kind = .calendarMove
        } else if kind != .calendarAnswer {
            kind = .calendarUpdate
        }
        sendsNothing = dav.before.existed && !creates && dav.destinationHref == nil && dav.body == nil
    }
}

extension DAVWritePayload {
    /// Where the object is once this was sent.
    var currentHref: String? { destinationHref ?? href }
    var currentCalendarId: Int64? { destinationCalendarId ?? calendarId }
}

extension CollapsedOperation {
    /// Whether this has to wait for `earlier`: they are about one object, or one of them is
    /// about the calendar the other is in. A new name for a calendar is in nobody's way.
    func mustFollow(_ earlier: CollapsedOperation) -> Bool {
        // It names the calendar by its row, and nothing else about that one is in its way.
        if kind == .calendarDefault {
            return earlier.kind.makesCalendar && earlier.payload.dav?.calendarId == payload.dav?.calendarId
        }
        if hrefs.isDisjoint(with: earlier.hrefs) {
            guard earlier.kind.changesWhatIsThere || kind.changesWhatIsThere else { return false }
            return hrefs.contains { mine in
                earlier.hrefs.contains { theirs in
                    (theirs.hasSuffix("/") && mine.hasPrefix(theirs)) || (mine.hasSuffix("/") && theirs.hasPrefix(mine))
                }
            }
        }
        return true
    }
}

extension OperationKind {
    var makesCalendar: Bool {
        self == .calendarCollectionCreate || self == .calendarSubscribe || self == .calendarBirthdays
    }

    fileprivate var changesWhatIsThere: Bool { makesCalendar || self == .calendarCollectionDelete }
}
