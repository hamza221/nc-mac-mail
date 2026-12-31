// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// Folds the queued rows of each contact.
///
/// What a card says and where it is do not depend on each other, so a card has at most one edit, one
/// favourite and one move waiting, whatever order they were made in. Folding never loses an address:
/// a move that takes the place of several lists the stops in between
/// (``DAVWritePayload/via``), because an answer may have been lost and the card may be at any of them.
///
/// The rows in the database keep what they were queued with. Whoever settles a fold therefore gives
/// the rows left behind their new address (``ContactAddress``).
enum ContactCollapse {
    static func collapse(_ rows: [CollapsedOperation]) -> [CollapsedOperation] {
        var state = State()
        for row in rows { state.add(row) }
        return state.cards.flatMap { $0.done + $0.live }
    }

    private struct State {
        var cards: [Card] = []
        /// Which card is at this path once everything before was sent.
        var owner: [String: Int] = [:]
        /// Where a card has been moved to, by its row.
        var moved: [Int64: ContactAddress] = [:]

        mutating func add(_ queued: CollapsedOperation) {
            var row = queued
            if let dav = row.payload.dav, dav.isStale(after: moved), let address = dav.contactId.flatMap({ moved[$0] })
            {
                row.payload.dav?.address = address
                row.hrefs.insert(address.href)
            }
            guard let href = row.payload.dav?.href else { return cards.append(Card(live: [row])) }
            let index: Int
            if let known = owner[href] {
                index = known
            } else {
                index = cards.count
                cards.append(Card())
                owner[href] = index
            }
            switch row.kind {
            case .contactDelete:
                cards[index].delete(row)
            case .contactMove:
                // Another card may have taken the place this one came from. Then it has to leave
                // before that one arrives, so its two moves stay two.
                let start = cards[index].move?.payload.dav?.href
                cards[index].move(row, canFold: start.map { (owner[$0] ?? index) == index } ?? false)
                owner[href] = nil
                if let destination = row.payload.dav?.destination {
                    owner[destination.href] = index
                    if let id = row.payload.dav?.contactId { moved[id] = destination }
                }
            default:
                cards[index].change(row)
            }
        }
    }

    private struct Card {
        /// Ends with a deletion. What follows is another card under the same name.
        var done: [CollapsedOperation] = []
        var live: [CollapsedOperation] = []

        var move: CollapsedOperation? { live.last { $0.kind == .contactMove && !$0.isCleanup } }

        mutating func change(_ row: CollapsedOperation) {
            guard
                let index = live.lastIndex(where: { $0.kind == row.kind && !$0.isCleanup }),
                let address = live[index].payload.dav?.address,
                OperationCollapse.merge(row, into: &live[index])
            else { return live.append(row) }
            // A move may be waiting between the two. The earlier one is sent before it.
            live[index].payload.dav?.address = address
        }

        mutating func move(_ row: CollapsedOperation, canFold: Bool) {
            guard canFold, let later = row.payload.dav,
                let index = live.lastIndex(where: { $0.kind == .contactMove && !$0.isCleanup }),
                var mine = live[index].payload.dav, let stop = mine.destination, let destination = later.destination
            else { return live.append(row) }
            mine.destination = destination
            mine.via = ((mine.via ?? []) + [stop.href]).filter { $0 != destination.href }
            var item = live[index].absorbing(row)
            item.payload.dav = mine
            // Somewhere else may be what the refusal of the first one needed.
            item.lastError = row.lastError
            // After whatever the later one has to wait for, such as the book being created.
            item.order = row.order
            live[index] = item
            for next in live.indices where next > index {
                live[next].order = max(live[next].order, item.order)
                if live[next].payload.dav?.href == stop.href { live[next].payload.dav?.address = destination }
            }
        }

        /// Everything queued before is pointless, but a **Discard** has to reach the state before the
        /// first of it.
        mutating func delete(_ row: CollapsedOperation) {
            let start = live.lastIndex(where: \.isCleanup).map { $0 + 1 } ?? 0
            let earlier = live[start...]
            var item = row
            if let first = earlier.first?.payload.dav, var dav = row.payload.dav {
                let copy = earlier.lazy.compactMap { $0.payload.dav?.transfer }.first
                if var copy, dav.transfer == nil {
                    // The copy from another login is not wanted any more, and neither is the original.
                    // This deletion waits for nothing.
                    copy.isCopied = true
                    dav.transfer = copy
                }
                if let moved = earlier.last(where: { $0.kind == .contactMove })?.payload.dav,
                    let origin = moved.address
                {
                    dav.address = origin
                    dav.via = ((moved.via ?? []) + [moved.destinationHref].compactMap(\.self))
                        .filter { $0 != origin.href }
                }
                let favorite = earlier.lazy.compactMap { $0.payload.dav?.before.isFavorite }.first
                let wasFavorite = favorite ?? dav.before.isFavorite
                dav.before = first.before
                dav.before.isFavorite = wasFavorite
                // The precondition the server can still check.
                dav.etag = first.etag ?? dav.etag
                item.payload.dav = dav
                item.absorbedIds = (earlier.flatMap(\.absorbedIds) + row.absorbedIds).sorted()
                item.attempts = max(row.attempts, earlier.map(\.attempts).max() ?? 0)
                item.isInFlight = row.isInFlight || earlier.contains(where: \.isInFlight)
                item.hrefs = earlier.reduce(row.hrefs) { $0.union($1.hrefs) }
            }
            done += live[..<start] + [item]
            live = []
        }
    }
}

/// Where a card is.
struct ContactAddress: Equatable, Sendable {
    var href: String
    var addressBookId: Int64?
}

extension DAVWritePayload {
    /// Where the write finds the card.
    var address: ContactAddress? {
        get { href.map { ContactAddress(href: $0, addressBookId: addressBookId) } }
        set {
            href = newValue?.href
            addressBookId = newValue?.addressBookId
            if collectionHref != nil {
                collectionHref = newValue.map { String($0.href[...($0.href.lastIndex(of: "/") ?? $0.href.startIndex)]) }
            }
        }
    }

    /// Whether this was made from a card as it was before it was moved, in the instant in which the
    /// move was queued: ``MutationQueue/prepared(_:for:)`` gives a write the address of its time.
    fileprivate func isStale(after moved: [Int64: ContactAddress]) -> Bool {
        guard before.existed, let contactId, let address = moved[contactId] else { return false }
        return address.href != href
    }

    /// Where a `contactMove` puts it.
    var destination: ContactAddress? {
        get { destinationHref.map { ContactAddress(href: $0, addressBookId: destinationAddressBookId) } }
        set {
            destinationHref = newValue?.href
            destinationAddressBookId = newValue?.addressBookId
        }
    }
}

extension CollapsedOperation {
    /// Whether an answer may have been lost, so that the server has done some of it.
    var mayHaveArrived: Bool { !isParked && (attempts > 0 || isInFlight) }

    /// Whether this deletes a card that was merged into the one `other` writes or deletes, and `other`
    /// has what came from it. Not a question of which is earlier: a fold can end up behind.
    func waits(forMerge other: CollapsedOperation) -> Bool {
        guard kind == .contactDelete, let kept = payload.dav?.mergedInto, let mine = absorbedIds.last else {
            return false
        }
        return (other.kind == .contactPut || other.kind == .contactDelete) && !other.isCleanup
            && other.payload.dav?.contactId == kept && other.id < mine
    }

    /// Whether this contact or address book write cannot go while `earlier` waits.
    func mustWait(for earlier: CollapsedOperation) -> Bool {
        if kind.isContactCard, earlier.kind.isContactCard { return !hrefs.isDisjoint(with: earlier.hrefs) }
        guard let book = earlier.payload.dav?.href else { return false }
        if earlier.kind == .addressBookCreate { return hrefs.contains { $0.hasPrefix(book) } }
        guard kind == .addressBookDelete, let mine = payload.dav?.href, let dav = earlier.payload.dav else {
            return false
        }
        switch earlier.kind {
        case .contactMove:
            // The card has to be out before its book goes. One on its way in only has to be if it still
            // can: a refused one would keep the book for ever.
            return book.hasPrefix(mine) || (!earlier.isParked && dav.destinationHref?.hasPrefix(mine) == true)
        case .contactDelete:
            // It waits for the copy in another login or for the card it was merged into, and until then
            // this is the only one.
            return book.hasPrefix(mine)
                && (dav.transfer?.isCopied == false || (dav.mergedInto != nil && !earlier.isParked))
        default:
            return false
        }
    }
}
