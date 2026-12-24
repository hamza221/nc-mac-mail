// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import GRDB

extension MailStore {
    /// Stores what a completed check found, over the last one. A failed check calls nothing,
    /// so a bad connection never makes a feature disappear (ADR-0151).
    public func save(serverSnapshot: ServerSnapshotRecord) async throws {
        try await dbQueue.write { db in try serverSnapshot.upsert(db) }
    }

    /// Notes that a route answered 404, 405 or 501, which hides `feature` until the next check.
    ///
    /// Without a snapshot there is nothing to note: before the first check only plain CalDAV
    /// shows, and that check decides from the version and the apps.
    public func markFeatureRefused(_ feature: String, loginId: Int64) async throws {
        try await dbQueue.write { db in
            guard var snapshot = try ServerSnapshotRecord.fetchOne(db, key: loginId),
                !snapshot.refusedFeatures.contains(feature)
            else { return }
            snapshot.refusedFeatures.append(feature)
            try snapshot.update(db)
        }
    }

    public func serverSnapshot(loginId: Int64) async throws -> ServerSnapshotRecord? {
        try await dbQueue.read { db in try ServerSnapshotRecord.fetchOne(db, key: loginId) }
    }

    /// Nil until the login's first check has completed.
    public func observeServerSnapshot(loginId: Int64) -> StoreObservation<ServerSnapshotRecord?> {
        observation { db in try ServerSnapshotRecord.fetchOne(db, key: loginId) }
    }

    /// Every login's snapshot, for a view that covers several logins at once.
    public func observeServerSnapshots() -> StoreObservation<[ServerSnapshotRecord]> {
        observation { db in try ServerSnapshotRecord.fetchAll(db, sql: "SELECT * FROM serverSnapshot ORDER BY loginId")
        }
    }
}
