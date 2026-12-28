// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
internal import NCMailNet
internal import NCMailStore

/// A DAV write the handler could not reconcile after a 412. Parked rather than dropped: the
/// row is the conflict the user resolves with **Retry now** or **Discard**.
struct DAVConflict: Error {}

/// A row names something a queued create has not brought a server id for.
enum PlaceholderError: Error {
    /// The create is still queued: the row waits for it, unsent and uncounted.
    case waiting
    /// The create was refused or discarded, so there is nothing left for the row to change.
    case abandoned
}

/// The v2 kinds' requests, their success write-back and their reversal.
///
/// Every request is built from server ids (ADR-0033) and every negative id is a placeholder
/// resolved through `meta` (ADR-0081). One that does not resolve yet throws
/// ``PlaceholderError``: the row waits for its create, and is dropped only when none is left.
extension OperationDrainer {
    // MARK: - Requests

    func sendV2(_ item: CollapsedOperation) async throws -> [LocalEffect] {
        guard let intent = item.payload.intent else { throw MailError.notFound }
        let accountId = try accountId
        switch item.kind {
        // MARK: Tags
        case .setTag, .unsetTag:
            let messageId = try messageRemoteId(item)
            let label = try await resolvedLabel(intent.imapLabel)
            if item.kind == .setTag {
                _ = try await client.put(Endpoint.addMessageTag(messageId: messageId, imapLabel: label))
            } else {
                _ = try await client.delete(Endpoint.removeMessageTag(messageId: messageId, imapLabel: label))
            }
        case .createTag:
            guard let placeholder = intent.placeholder else { throw MailError.notFound }
            let tag = try await client.post(
                Endpoint.createTag,
                body: TagRequest(displayName: intent.name ?? "", color: intent.color ?? "")
            )
            var effects: [RowEffect] = [
                .replaceTagRemoteId(
                    accountId: accountId, from: placeholder, to: Int64(tag.id), imapLabel: tag.imapLabel),
                Self.placeholderMeta("tag", placeholder, Int64(tag.id)),
            ]
            if let label = intent.imapLabel {
                effects.append(.setMeta(key: Self.labelKey(label), value: tag.imapLabel))
            }
            return [LocalEffect(messageIds: [], rows: effects)]
        case .updateTag:
            let id = try await resolved(intent.targetRemoteId, "tag")
            _ = try await client.put(
                Endpoint.updateTag(id: Int(id)),
                body: TagRequest(displayName: intent.name ?? "", color: intent.color ?? "")
            )
        case .deleteTag:
            let id = try await resolved(intent.targetRemoteId, "tag")
            _ = try await client.delete(Endpoint.deleteTag(accountId: Int(try await accountRemoteId()), tagId: Int(id)))

        // MARK: Snooze
        case .snooze:
            _ = try await client.post(
                Endpoint.snoozeMessage(id: try messageRemoteId(item)),
                body: try await snoozeRequest(intent)
            )
        case .unsnooze:
            _ = try await client.post(Endpoint.unsnoozeMessage(id: try messageRemoteId(item)))
        case .snoozeThread:
            _ = try await client.post(
                Endpoint.snoozeThread(messageId: try messageRemoteId(item)),
                body: try await snoozeRequest(intent)
            )
        case .unsnoozeThread:
            _ = try await client.post(Endpoint.unsnoozeThread(messageId: try messageRemoteId(item)))

        // MARK: Mailboxes
        case .createMailbox:
            guard let placeholder = intent.placeholder, let name = intent.name else { throw MailError.notFound }
            let mailbox = try await client.post(
                Endpoint.createMailbox,
                body: CreateMailboxRequest(accountId: Int(try await accountRemoteId()), name: name)
            )
            let write = try MirrorMapping.mailboxWrite(mailbox, accountId: accountId)
            var rows: [RowEffect] = [
                .replaceMailboxRemoteId(accountId: accountId, from: placeholder, to: write.remoteId)
            ]
            // The server answers with the name it was created under. A rename (or move, or
            // subscription change) queued behind this create has already set the local row and
            // will reach the server next; upserting this answer would show the stale name until
            // the next refresh. Only when nothing else is waiting is the answer the freshest truth.
            let edited = try await hasLaterOperations(after: item, targeting: placeholder, kinds: Self.mailboxEditKinds)
            if !edited {
                rows.append(.upsertMailbox(write))
            }
            rows.append(Self.placeholderMeta("mailbox", placeholder, write.remoteId))
            return [LocalEffect(messageIds: [], rows: rows)]
        case .renameMailbox, .moveMailbox:
            _ = try await client.patch(
                Endpoint.patchMailbox(id: Int(try await resolved(intent.targetRemoteId, "mailbox"))),
                body: PatchMailboxRequest(name: intent.name)
            )
        case .setMailboxSubscribed:
            _ = try await client.patch(
                Endpoint.patchMailbox(id: Int(try await resolved(intent.targetRemoteId, "mailbox"))),
                body: PatchMailboxRequest(subscribed: intent.flag)
            )
        case .setMailboxSyncInBackground:
            _ = try await client.patch(
                Endpoint.patchMailbox(id: Int(try await resolved(intent.targetRemoteId, "mailbox"))),
                body: PatchMailboxRequest(syncInBackground: intent.flag)
            )
        case .deleteMailbox:
            _ = try await client.delete(
                Endpoint.deleteMailbox(id: Int(try await resolved(intent.targetRemoteId, "mailbox"))))
        case .clearMailbox:
            _ = try await client.post(
                Endpoint.clearMailbox(id: Int(try await resolved(intent.targetRemoteId, "mailbox"))))
        case .markMailboxRead:
            _ = try await client.post(
                Endpoint.markMailboxRead(id: Int(try await resolved(intent.targetRemoteId, "mailbox"))))

        // MARK: Settings
        case .setPreference:
            guard let key = intent.key else { throw MailError.notFound }
            _ = try await client.put(
                Endpoint.setPreference(key: key),
                body: PreferenceRequest(key: key, value: .string(intent.value ?? ""))
            )
        case .patchAccount:
            let patch = intent.accountPatch ?? AccountPatch()
            let remote = intent.accountPatchRemote ?? [:]
            _ = try await client.patch(
                Endpoint.patchAccount(id: Int(try await accountRemoteId())),
                body: PatchAccountRequest(
                    editorMode: patch.editorMode,
                    order: patch.order,
                    showSubscribedOnly: patch.showSubscribedOnly,
                    draftsMailboxId: try await deferredMailbox(remote["draftsMailboxId"]).map(Int.init),
                    sentMailboxId: try await deferredMailbox(remote["sentMailboxId"]).map(Int.init),
                    trashMailboxId: try await deferredMailbox(remote["trashMailboxId"]).map(Int.init),
                    archiveMailboxId: try await deferredMailbox(remote["archiveMailboxId"]).map(Int.init),
                    snoozeMailboxId: try await deferredMailbox(remote["snoozeMailboxId"]).map(Int.init),
                    junkMailboxId: try await deferredMailbox(remote["junkMailboxId"]).map(Int.init),
                    signatureAboveQuote: patch.signatureAboveQuote,
                    trashRetentionDays: patch.trashRetentionDays,
                    searchBody: patch.searchBody,
                    classificationEnabled: patch.classificationEnabled,
                    imipCreate: patch.imipCreate,
                    saveSentCopy: patch.saveSentCopy
                )
            )
            return sentColumns(of: item)
        case .setSignature:
            _ = try await client.put(
                Endpoint.setAccountSignature(accountId: Int(try await accountRemoteId())),
                body: SignatureRequest(signature: intent.text)
            )
            return sentColumns(of: item) + settledSignature(item, .saved)
        case .createAlias:
            guard let placeholder = intent.placeholder else { throw MailError.notFound }
            let alias = try await client.post(
                Endpoint.createAlias(accountId: Int(try await accountRemoteId())),
                body: AliasRequest(alias: intent.email ?? "", aliasName: intent.name ?? "")
            )
            return [
                LocalEffect(
                    messageIds: [],
                    rows: [
                        .replaceAliasRemoteId(accountId: accountId, from: placeholder, to: Int64(alias.id)),
                        Self.placeholderMeta("alias", placeholder, Int64(alias.id)),
                    ]
                )
            ]
        case .updateAlias:
            let id = try await resolved(intent.targetRemoteId, "alias")
            _ = try await client.put(
                Endpoint.updateAlias(accountId: Int(try await accountRemoteId()), aliasId: Int(id)),
                // The certificate rides along unchanged: the route rewrites every field it
                // has, and a missing one would unlink the alias's certificate.
                body: AliasRequest(
                    alias: intent.email ?? "",
                    aliasName: intent.name ?? "",
                    smimeCertificateId: item.payload.before.rows?.alias?.smimeCertificateRemoteId.map(Int.init)
                )
            )
            return sentColumns(of: item)
        case .deleteAlias:
            let id = try await resolved(intent.targetRemoteId, "alias")
            _ = try await client.delete(
                Endpoint.deleteAlias(accountId: Int(try await accountRemoteId()), aliasId: Int(id)))
        case .setAliasSignature:
            let id = try await resolved(intent.targetRemoteId, "alias")
            _ = try await client.put(
                Endpoint.setAliasSignature(accountId: Int(try await accountRemoteId()), aliasId: Int(id)),
                body: SignatureRequest(signature: intent.text)
            )
            return sentColumns(of: item) + settledSignature(item, .saved)

        // MARK: Text blocks
        case .createTextBlock:
            guard let placeholder = intent.placeholder, let loginId = intent.loginId else { throw MailError.notFound }
            let block = try await client.post(
                Endpoint.createTextBlock,
                body: TextBlockRequest(title: intent.title ?? "", content: intent.content ?? "")
            )
            return [
                LocalEffect(
                    messageIds: [],
                    rows: [
                        .replaceTextBlockRemoteId(loginId: loginId, from: placeholder, to: Int64(block.data.id)),
                        Self.placeholderMeta("textBlock", placeholder, Int64(block.data.id)),
                    ]
                )
            ]
        case .updateTextBlock:
            let id = try await resolved(intent.targetRemoteId, "textBlock")
            _ = try await client.put(
                Endpoint.updateTextBlock(id: Int(id)),
                body: TextBlockRequest(title: intent.title ?? "", content: intent.content ?? "")
            )
        case .deleteTextBlock:
            _ = try await client.delete(
                Endpoint.deleteTextBlock(id: Int(try await resolved(intent.targetRemoteId, "textBlock"))))
        case .shareTextBlock:
            let id = try await resolved(intent.targetRemoteId, "textBlock")
            _ = try await client.post(
                Endpoint.shareTextBlock,
                body: TextBlockShareRequest(
                    textBlockId: Int(id), shareWith: intent.shareWith ?? "", type: intent.type ?? "user")
            )
        case .unshareTextBlock:
            let id = try await resolved(intent.targetRemoteId, "textBlock")
            _ = try await client.delete(
                Endpoint.unshareTextBlock(textBlockId: Int(id), shareWith: intent.shareWith ?? ""))

        // MARK: Quick actions
        case .createQuickAction:
            guard let placeholder = intent.placeholder else { throw MailError.notFound }
            let action = try await client.post(
                Endpoint.createQuickAction,
                body: QuickActionRequest(name: intent.name ?? "", accountId: Int(try await accountRemoteId()))
            )
            return [
                LocalEffect(
                    messageIds: [],
                    rows: [
                        .replaceQuickActionRemoteId(accountId: accountId, from: placeholder, to: Int64(action.data.id)),
                        Self.placeholderMeta("quickAction", placeholder, Int64(action.data.id)),
                    ]
                )
            ]
        case .updateQuickAction:
            let id = try await resolved(intent.targetRemoteId, "quickAction")
            _ = try await client.put(
                Endpoint.renameQuickAction(id: Int(id)),
                body: QuickActionRequest(name: intent.name ?? "", accountId: Int(try await accountRemoteId()))
            )
        case .deleteQuickAction:
            _ = try await client.delete(
                Endpoint.deleteQuickAction(id: Int(try await resolved(intent.targetRemoteId, "quickAction"))))
        case .upsertActionStep:
            let actionId = try await resolved(intent.parentRemoteId, "quickAction")
            let request = ActionStepRequest(
                name: intent.name ?? "",
                order: intent.order ?? 0,
                actionId: Int(actionId),
                tagId: try await optionalResolved(intent.tagRemoteId, "tag").map(Int.init),
                mailboxId: try await optionalResolved(intent.mailboxRemoteId, "mailbox").map(Int.init)
            )
            if let placeholder = intent.placeholder {
                let step = try await client.post(Endpoint.createActionStep, body: request)
                return [
                    LocalEffect(
                        messageIds: [],
                        rows: [
                            .replaceQuickActionStepRemoteId(
                                accountId: accountId, quickActionRemoteId: actionId, from: placeholder,
                                to: Int64(step.data.id)
                            ),
                            Self.placeholderMeta("actionStep", placeholder, Int64(step.data.id)),
                        ]
                    )
                ]
            }
            _ = try await client.put(
                Endpoint.updateActionStep(id: Int(try await resolved(intent.targetRemoteId, "actionStep"))),
                body: request
            )
        case .deleteActionStep:
            _ = try await client.delete(
                Endpoint.deleteActionStep(id: Int(try await resolved(intent.targetRemoteId, "actionStep"))))

        // MARK: Addresses
        case .addInternalAddress:
            _ = try await client.put(
                Endpoint.addInternalAddress(address: intent.email ?? "", type: intent.type ?? "individual"))
        case .removeInternalAddress:
            _ = try await client.delete(
                Endpoint.removeInternalAddress(address: intent.email ?? "", type: intent.type ?? "individual"))
        case .trustDomain:
            guard let domain = intent.email else { throw MailError.notFound }
            if intent.flag ?? true {
                _ = try await client.put(Endpoint.trustSender(email: domain, type: "domain"))
            } else {
                _ = try await client.delete(Endpoint.untrustSender(email: domain, type: "domain"))
            }

        // MARK: Mail actions
        case .sendMDN:
            _ = try await client.post(Endpoint.sendMDN(messageId: try messageRemoteId(item)))
        case .unsubscribe:
            _ = try await client.post(Endpoint.unsubscribe(messageId: try messageRemoteId(item)))
        case .saveToFiles:
            let body = TargetPathRequest(targetPath: intent.targetPath ?? "/")
            if let attachmentId = intent.attachmentId {
                _ = try await client.post(
                    Endpoint.saveAttachmentToFiles(messageId: try messageRemoteId(item), attachmentId: attachmentId),
                    body: body
                )
            } else {
                _ = try await client.post(Endpoint.saveMessageToFiles(messageId: try messageRemoteId(item)), body: body)
            }

        default:
            throw MailError.notFound
        }
        return []
    }

    /// Hands a contact row to the contacts sync's handler and maps what it throws.
    func sendDAV(_ item: CollapsedOperation) async throws {
        guard let payload = item.payload.dav else { throw MailError.notFound }
        guard let handler = configuration.dav else {
            // Queued while a handler existed, drained without one: a wiring fault, not the
            // operation's. It retries with backoff and surfaces after five attempts.
            throw MailError.server(status: 503, message: nil)
        }
        do {
            try await handler.send(
                DAVWrite(operationId: item.id, kind: item.kind, payload: payload))
        } catch let error as DAVError {
            throw Self.mailError(for: error)
        }
    }

    static func mailError(for error: DAVError) -> any Error {
        switch error {
        case .unauthorized: MailError.unauthorized
        case .forbidden: MailError.forbidden
        case .notFound: MailError.notFound
        case .preconditionFailed: DAVConflict()
        case .collectionConflict(let status, let message): MailError.server(status: status, message: message)
        case .uidConflict: DAVConflict()
        case .propertyUpdateFailed(let status, _): MailError.server(status: status, message: nil)
        case .server(let status, _, let message): MailError.server(status: status, message: message)
        case .transport(let underlying): MailError.transport(underlying)
        case .invalidResponse: MailError.server(status: 502, message: nil)
        }
    }

    /// Ten years: "until the user says so", in a column that has to hold a time.
    var parkedUntil: Int64 { configuration.now() + 10 * 365 * 24 * 3600 }

    /// Keeps a conflicted DAV row: visible at once, never retried on its own. `retryAll`
    /// clears the wait and the marker; `discard` reverts through the handler.
    func park(_ item: CollapsedOperation) async {
        try? await store.reschedule(
            ids: item.absorbedIds,
            attempts: max(item.attempts, configuration.visibleAfterAttempts),
            nextAttemptAt: parkedUntil,
            lastError: DAVWrite.conflictMarker
        )
        OperationLog.queue.error(
            "operation \(item.id, privacy: .public) \(item.kind.rawValue, privacy: .public) parked: conflict")
    }

    /// **Discard** for a DAV row: the handler owns the contact rows, so it puts them back.
    func revertDAV(_ item: CollapsedOperation) async {
        guard item.kind.isDAV, let handler = configuration.dav, let payload = item.payload.dav else { return }
        await handler.revert(
            DAVWrite(operationId: item.id, kind: item.kind, payload: payload))
    }

    // MARK: - Account and alias columns (ADR-0130)

    private func settingsChange(of item: CollapsedOperation) -> SettingsChange? {
        (try? item.payload.encoded()).flatMap { SettingsChange(kind: item.kind.rawValue, payloadJSON: $0) }
    }

    /// What the server just accepted, written back: a server read that began earlier may have
    /// left the old value.
    private func sentColumns(of item: CollapsedOperation) -> [LocalEffect] {
        guard let account = try? accountId else { return [] }
        return settingsChange(of: item)?.columnEffect(accountId: account)
            .map { [LocalEffect(messageIds: [], rows: [$0])] } ?? []
    }

    /// The durable outcome `MailStore.observeSignatureSave` reports.
    func settledSignature(_ item: CollapsedOperation, _ outcome: SignatureSaveOutcome) -> [LocalEffect] {
        let alias = item.payload.intent?.targetRemoteId
        // An unreadable alias row names no signature to report on.
        guard item.kind == .setSignature || alias != nil, let account = try? accountId else { return [] }
        return [
            LocalEffect(
                messageIds: [],
                rows: [.settleSignature(accountId: account, aliasRemoteId: alias, outcome)])
        ]
    }

    /// Why the server will never take this signature, or nil when a retry may still work.
    ///
    /// The wording is the queue's own. A server's answer can quote what it was sent, and this
    /// is kept in the mirror and shown.
    func signatureRefusal(_ error: MailError, for item: CollapsedOperation) -> String? {
        guard item.kind.isSignature else { return nil }
        switch error {
        case .notFound:
            return item.kind == .setSignature
                ? "The account does not exist on the server." : "The alias does not exist on the server."
        case .forbidden:
            return "The server does not allow changing this signature."
        case .server(413, _):
            return "The signature is too large for the server."
        case .server(let status, _) where [400, 409, 412, 422].contains(status):
            return "The server refused the signature (error \(status))."
        case .server(500, _) where item.attempts + 1 >= configuration.visibleAfterAttempts:
            // The Mail app answers a signature its database cannot store with a 500, every
            // time. A passing fault gets the retries everything else gets first.
            return "The server could not store the signature (error 500)."
        default:
            return nil
        }
    }

    // MARK: - Reversal

    /// The row effects that put a v2 kind's settings rows back to `before.rows`.
    func rowReversal(of item: CollapsedOperation) -> [RowEffect] {
        // Only a mail account's kinds have rows to put back; a login's go through `revertDAV`.
        guard let before = item.payload.before.rows, let intent = item.payload.intent, let account = try? accountId
        else { return [] }
        switch item.kind {
        case .setTag, .unsetTag:
            guard let label = intent.imapLabel, let tags = before.messageTags else { return [] }
            return tags.keys.sorted().map { messageId in
                .setMessageTag(
                    messageIds: [messageId], accountId: account, imapLabel: label,
                    present: tags[messageId]?.contains(label) ?? false
                )
            }
        case .createTag:
            return intent.placeholder.map { [.deleteTag(accountId: account, remoteId: $0)] } ?? []
        case .updateTag, .deleteTag:
            return before.tag.map {
                [
                    .upsertTag(
                        accountId: account, remoteId: $0.remoteId, imapLabel: $0.imapLabel, displayName: $0.displayName,
                        color: $0.color)
                ]
            } ?? []
        case .snooze, .unsnooze, .snoozeThread, .unsnoozeThread:
            let until = before.snoozeUntil ?? [:]
            return item.payload.before.messageIds.map { .setSnooze(messageIds: [$0], until: until[$0]) }
        case .createMailbox:
            return intent.placeholder.map { [.deleteMailbox(accountId: account, remoteId: $0)] } ?? []
        case .renameMailbox, .moveMailbox, .deleteMailbox, .setMailboxSubscribed, .setMailboxSyncInBackground:
            return before.mailbox.map { [.upsertMailbox(MailboxWrite(record: $0))] } ?? []
        case .setPreference:
            guard let loginId = intent.loginId, let key = before.preferenceKey else { return [] }
            return [
                .setPreference(
                    loginId: loginId, key: key, value: before.preferenceValue, fetchedAt: configuration.now())
            ]
        case .patchAccount, .setSignature, .updateAlias, .setAliasSignature:
            return settingsChange(of: item)?.columnReversal(accountId: account, before: before).map { [$0] } ?? []
        case .createAlias:
            return intent.placeholder.map { [.deleteAlias(accountId: account, remoteId: $0)] } ?? []
        case .deleteAlias:
            return before.alias.map { [.upsertAlias($0)] } ?? []
        case .createTextBlock:
            guard let loginId = intent.loginId, let placeholder = intent.placeholder else { return [] }
            return [.deleteTextBlock(loginId: loginId, remoteId: placeholder)]
        case .updateTextBlock, .deleteTextBlock:
            return before.textBlock.map { [.upsertTextBlock($0)] } ?? []
        case .shareTextBlock, .unshareTextBlock:
            guard let loginId = intent.loginId, let block = intent.targetRemoteId, let shareWith = intent.shareWith
            else { return [] }
            return [
                .setTextBlockShare(
                    loginId: loginId, textBlockRemoteId: block, shareWith: shareWith, type: intent.type ?? "user",
                    displayName: before.shareDisplayName, present: before.present ?? false
                )
            ]
        case .createQuickAction:
            return intent.placeholder.map { [.deleteQuickAction(accountId: account, remoteId: $0)] } ?? []
        case .updateQuickAction, .deleteQuickAction:
            return before.quickAction.map { [.upsertQuickAction($0)] } ?? []
        case .upsertActionStep, .deleteActionStep:
            guard let parent = intent.parentRemoteId else { return [] }
            if let step = before.quickActionStep {
                return [.upsertQuickActionStep(accountId: account, quickActionRemoteId: parent, step: step)]
            }
            guard let placeholder = intent.placeholder else { return [] }
            return [.deleteQuickActionStep(accountId: account, quickActionRemoteId: parent, stepRemoteId: placeholder)]
        case .addInternalAddress, .removeInternalAddress:
            guard let loginId = intent.loginId, let address = intent.email else { return [] }
            return [
                .setInternalAddress(
                    loginId: loginId, address: address, type: intent.type ?? "individual",
                    present: before.present ?? false)
            ]
        case .trustDomain:
            guard let loginId = intent.loginId, let domain = intent.email else { return [] }
            return [
                .setTrustedSender(loginId: loginId, email: domain, type: "domain", present: before.present ?? false)
            ]
        default:
            return []
        }
    }

    // MARK: - Ids

    private func messageRemoteId(_ item: CollapsedOperation) throws -> Int {
        guard let remoteId = item.payload.remoteId else { throw MailError.notFound }
        return Int(remoteId)
    }

    private func accountRemoteId() async throws -> Int64 {
        guard let account = try await store.account(id: try accountId) else { throw MailError.notFound }
        return account.remoteId
    }

    private func snoozeRequest(_ intent: OperationIntent) async throws -> SnoozeRequest {
        guard let until = intent.until, let mailbox = intent.mailboxRemoteId else { throw MailError.notFound }
        let destination = try await deferredMailbox(mailbox) ?? mailbox
        return SnoozeRequest(unixTimestamp: Int(until), destMailboxId: Int(destination))
    }

    /// A mailbox server id through the placeholder map. A placeholder whose create has not
    /// drained yet is a retry-later failure, not a drop: the operation waits for the create
    /// and a negative id never reaches the server.
    private func deferredMailbox(_ id: Int64?) async throws -> Int64? {
        guard let id else { return nil }
        guard id < 0 else { return id }
        guard
            let text = try await store.metaValue(forKey: MailStore.placeholderKey("mailbox", id)),
            let real = Int64(text)
        else { throw OperationError.noSuchMailbox }
        return real
    }

    /// A server id, through the placeholder map when it is negative (ADR-0081).
    private func resolved(_ id: Int64?, _ family: String) async throws -> Int64 {
        guard let id else { throw MailError.notFound }
        guard id < 0 else { return id }
        let text = try await createdValue(forKey: MailStore.placeholderKey(family, id), createdBy: family) {
            $0.placeholder == id
        }
        guard let real = Int64(text) else { throw PlaceholderError.abandoned }
        return real
    }

    /// What a create recorded under `key`.
    ///
    /// The queue is read before `meta`: a create that drains in between has written its answer
    /// in the transaction that removed its row, so it is found by one or the other.
    private func createdValue(
        forKey key: String, createdBy family: String, where isCreate: (OperationIntent) -> Bool
    ) async throws -> String {
        let creates = try await store.pendingOperations(kind: Self.createKinds[family]?.rawValue ?? "")
        if let value = try await store.metaValue(forKey: key) { return value }
        let isQueued = creates.contains { OperationPayload.decode($0.payloadJSON).intent.map(isCreate) ?? false }
        throw isQueued ? PlaceholderError.waiting : PlaceholderError.abandoned
    }

    private static let createKinds: [String: OperationKind] = [
        "tag": .createTag, "mailbox": .createMailbox, "alias": .createAlias, "textBlock": .createTextBlock,
        "quickAction": .createQuickAction, "actionStep": .upsertActionStep,
    ]

    private func optionalResolved(_ id: Int64?, _ family: String) async throws -> Int64? {
        guard let id else { return nil }
        return try await resolved(id, family)
    }

    /// An offline-created tag's label, swapped for the server's once the create drained.
    private func resolvedLabel(_ label: String?) async throws -> String {
        guard let label else { throw MailError.notFound }
        guard label.hasPrefix(MutationQueue.placeholderLabelPrefix) else { return label }
        return try await createdValue(forKey: Self.labelKey(label), createdBy: "tag") { $0.imapLabel == label }
    }

    static let mailboxEditKinds: Set<OperationKind> = [
        .renameMailbox, .moveMailbox, .setMailboxSubscribed, .setMailboxSyncInBackground, .deleteMailbox,
    ]

    /// Whether a row queued after `item` (and not folded into it) names `placeholder` as its
    /// target, so a create's write-back must not overwrite the local effect that row applied.
    func hasLaterOperations(
        after item: CollapsedOperation, targeting placeholder: Int64, kinds: Set<OperationKind>
    ) async throws -> Bool {
        let absorbed = Set(item.absorbedIds)
        return try await store.pendingOperations(accountId: try accountId).contains { row in
            guard let id = row.id, id > item.id, !absorbed.contains(id),
                let kind = OperationKind(rawValue: row.kind), kinds.contains(kind)
            else { return false }
            return OperationPayload.decode(row.payloadJSON).intent?.targetRemoteId == placeholder
        }
    }

    static func labelKey(_ label: String) -> String {
        "queue.placeholder.tagLabel.\(label)"
    }

    static func placeholderMeta(_ family: String, _ placeholder: Int64, _ real: Int64) -> RowEffect {
        .setMeta(key: MailStore.placeholderKey(family, placeholder), value: String(real))
    }
}
