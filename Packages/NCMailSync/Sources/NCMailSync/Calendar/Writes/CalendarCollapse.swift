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
/// A row that may have reached the server is folded only where the result is still right if it
/// did. An edit can always follow; a second move or a delete of something moved cannot, and
/// waits its turn as a row of its own.
enum CalendarCollapse {
    static func collapse(_ rows: [CollapsedOperation]) -> [CollapsedOperation] {
        var state = State()
        for row in rows { state.add(row) }
        return state.items.compactMap(\.self)
    }

    private struct State {
        var items: [CollapsedOperation?] = []
        /// Which item owns the object that is at this path once everything before was sent.
        var owner: [String: Int] = [:]

        mutating func add(_ row: CollapsedOperation) {
            guard let dav = row.payload.dav, let href = dav.href else {
                items.append(row)
                return
            }
            switch row.kind {
            case .calendarCollectionDelete:
                deleteCollection(row, href: href)
            case .calendarCollectionUpdate:
                if let index = owner[href], let earlier = items[index], earlier.kind != .calendarCollectionDelete {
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
                if earlier.kind == .calendarCollectionCreate || earlier.kind == .calendarSubscribe,
                    !earlier.mayHaveBeenSent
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

    /// Whether the server could have seen this, successfully or not. A claim that was never
    /// answered counts, because the app may have quit in between.
    var mayHaveBeenSent: Bool { isInFlight || attempts > 0 || lastError != nil }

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

    fileprivate func changingCalendar(by row: CollapsedOperation) -> CollapsedOperation {
        var item = absorbing(row)
        if let later = row.payload.dav?.calendarChange {
            item.payload.dav?.calendarChange = (payload.dav?.calendarChange ?? CalendarChange()).merging(later)
        }
        return item
    }

    /// Nil when the later row has to stay on its own.
    fileprivate func changingObject(by row: CollapsedOperation) -> CollapsedOperation? {
        guard kind.isCalendarObject, kind != .calendarDelete, var mine = payload.dav, let later = row.payload.dav,
            row.kind != .calendarMove || !mayHaveBeenSent
        else { return nil }
        var item = absorbing(row)
        let half = mine.created?.firstIndex { $0.href == later.href }

        if let body = later.body {
            if let half {
                mine.created?[half].body = body
            } else {
                if let previous = mine.body { item.earlierBodies.append(previous) }
                mine.body = body
            }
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
        mine.attendee = later.attendee ?? mine.attendee
        item.setChange(mine)
        return item
    }

    /// Nil when the deletion has to stay on its own.
    fileprivate func deleting(by row: CollapsedOperation) -> CollapsedOperation? {
        guard kind.isCalendarObject, kind != .calendarDelete, var mine = payload.dav, let later = row.payload.dav
        else { return nil }
        var item = absorbing(row)
        if let half = mine.created?.firstIndex(where: { $0.href == later.href }) {
            guard !mayHaveBeenSent else { return nil }
            mine.created?.remove(at: half)
            item.setChange(mine)
            return item
        }
        guard mine.created?.isEmpty ?? true, mine.destinationHref == nil || !mayHaveBeenSent else { return nil }
        item.kind = .calendarDelete
        item.sendsNothing = !mine.before.existed && !mayHaveBeenSent
        mine.destinationHref = nil
        mine.destinationCalendarId = nil
        mine.body = nil
        mine.conflict = nil
        mine.transfer = later.transfer ?? mine.transfer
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
    fileprivate var changesWhatIsThere: Bool {
        self == .calendarCollectionCreate || self == .calendarSubscribe || self == .calendarCollectionDelete
    }
}
