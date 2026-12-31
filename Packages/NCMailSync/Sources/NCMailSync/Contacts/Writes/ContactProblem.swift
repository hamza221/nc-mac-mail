// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import NCMailNet
public import NCMailStore

/// A change of a contact, an address book or its shares that waits for the user, because sending it
/// again by itself would end the same way.
///
/// **Retry now** (``OperationDrainer/retryAll()``) sends it once more, and
/// ``OperationDrainer/discard(operationId:)`` with ``id`` takes it back.
public struct ContactProblem: Sendable, Equatable, Identifiable {
    /// Stored in `pendingOperation.lastError`, so a raw value is never changed.
    public enum Reason: String, Codable, Sendable, CaseIterable {
        /// The address book has a card with this UID already.
        case duplicate
        /// It changed on the server while it was being sent, twice.
        case changedAgain = "conflict"
        /// Only for the last step of a move to another login or of a merge: the copy is saved, and the
        /// original was not deleted because somebody has changed it since. A retry finds the same.
        /// Discarding keeps both.
        case changedSinceCopied
        /// The server will not do it: a share that is not allowed, a book that is read-only now.
        case refused
    }

    /// The oldest row of the change.
    public var id: Int64
    public var reason: Reason
    public var kind: OperationKind
    public var contactId: Int64?
    /// The book the change was made in, and for a move the one it goes to.
    public var addressBookId: Int64?
    /// Whose share it is about, as ``AddressBookShareRecord/principal``.
    public var sharee: String?

    /// The problems among a login's queue rows: `store.observePendingOperations(loginId:)` in.
    public static func all(in rows: [PendingOperationRecord]) -> [ContactProblem] {
        guard rows.contains(where: { $0.lastError != nil }) else { return [] }
        return OperationCollapse.collapse(rows).compactMap { item in
            guard item.kind.isDAV, !item.kind.isCalendar, let dav = item.payload.dav,
                let reason = item.lastError.flatMap(Reason.init(rawValue:))
            else { return nil }
            return ContactProblem(
                id: item.id, reason: reason, kind: item.kind, contactId: dav.contactId,
                addressBookId: dav.destinationAddressBookId ?? dav.addressBookId, sharee: dav.sharee)
        }
    }
}

/// What parks a contact write.
struct ContactStop: Error, Equatable {
    var reason: ContactProblem.Reason
}

extension ContactStop {
    /// Nil for what a retry may fix, and for what is dropped quietly.
    init?(_ error: DAVError, for kind: OperationKind) {
        switch kind {
        case .contactFavorite, .contactSocialAvatar, .contactSocialSetting: return nil
        default: break
        }
        switch error {
        case .uidConflict:
            self.init(reason: .duplicate)
        // How servers before 33 say it (read in `CardDavBackend`).
        case .server(400, _, let message) where message?.contains("uid already exists") == true:
            self.init(reason: .duplicate)
        case .preconditionFailed:
            self.init(reason: .changedAgain)
        case .forbidden:
            self.init(reason: .refused)
        // The address book it goes into is gone. An edit is not dropped for that: after a merge it is
        // the only card with what came from the other one.
        case .collectionConflict(409, _) where kind.isContactCard, .notFound where kind == .contactPut:
            self.init(reason: .refused)
        default:
            return nil
        }
    }
}
