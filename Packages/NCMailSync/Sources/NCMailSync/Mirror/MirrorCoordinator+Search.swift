// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
internal import NCMailNet
public import NCMailStore

extension MirrorCoordinator {
    /// How many pages of hits one search may fetch. Newest first, so what is cut off is the
    /// oldest, and the backfill brings it later.
    private static let searchPageLimit = 3

    /// Asks the server for messages of one mailbox that stage 1 has not reached yet, and
    /// writes them to the mirror. The live search query then shows them.
    ///
    /// Does nothing for another account's mailbox, offline, for a query the server cannot
    /// answer cheaply (``SearchQuery/serverFilter``), or once the mailbox is enumerated. The
    /// last one also keeps old hits out of the new-mail notifications, which start with
    /// `envelopesComplete` (ADR-0098).
    ///
    /// `envelopeCursor` is not touched: the hits are scattered over the mailbox, so stage 1
    /// still has to read everything between them (ADR-0030). Like ``prioritise(messageId:)``
    /// it runs while the backfill is paused, because the user asked for it.
    ///
    /// Best effort. A failure is logged and the local results stay as they are.
    public func searchServer(_ query: SearchQuery, mailboxId: Int64) async {
        guard
            !conditions.isOffline,
            let filter = query.serverFilter,
            let mailbox = try? await store.mailbox(id: mailboxId),
            mailbox.accountId == accountId, mailbox.isSelectable, !mailbox.envelopesComplete
        else { return }

        do {
            var cursor: Int64?
            var found = 0
            for _ in 0..<Self.searchPageLimit {
                let page = try await client.get(
                    .messages(
                        mailboxId: Int(mailbox.remoteId),
                        cursor: cursor.map(Int.init),
                        limit: configuration.envelopePageSize,
                        filter: filter
                    )
                )
                try Task.checkCancellation()
                let syncedAt = configuration.now()
                found += try await store.insertMissing(
                    envelopes: try page.map {
                        try MirrorMapping.envelopeWrite(
                            $0, accountId: accountId, mailboxId: mailbox.id, syncedAt: syncedAt)
                    }
                )
                guard page.count >= configuration.envelopePageSize,
                    let next = SyncScheduler.nextCursor(after: page, sortOrder: sortOrder), next != cursor
                else { break }
                cursor = next
            }
            MirrorLog.mirror.info(
                "mailbox \(mailboxId, privacy: .public) server search: \(found, privacy: .public) new envelopes"
            )
            if found > 0 { await publishProgress() }
        } catch {
            guard !Task.isCancelled else { return }
            MirrorLog.mirror.info(
                """
                mailbox \(mailboxId, privacy: .public) server search failed: \
                \(describe(error), privacy: .public)
                """
            )
        }
    }
}
