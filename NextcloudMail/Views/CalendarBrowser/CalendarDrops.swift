// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreTransferable
import Foundation
import NCMailCore
import NCMailStore
import UniformTypeIdentifiers

/// What can be dropped on a calendar from outside, and what it becomes.
extension CalendarChanges {
    /// Everything but a task needs the editor. While there is none, the grid does not light up for it.
    static func dropTypes(hasEditor: Bool) -> [UTType] {
        [.ncMailTaskDrag] + (hasEditor ? [.ncMailMessageDrag, .utf8PlainText, .url] : [])
    }

    func drop(_ providers: [NSItemProvider], at range: CalendarGridRange) async {
        guard let provider = providers.first else { return }
        if let payload = await Self.load(CalendarTaskDragPayload.self, .ncMailTaskDrag, from: provider) {
            guard let task = shell.tasks.tasks.first(where: { $0.id == payload.objectId }) else { return }
            await schedule(task, at: range)
        } else if let payload = await Self.load(MessageDragPayload.self, .ncMailMessageDrag, from: provider) {
            // An event is about one message.
            guard let id = payload.messageIds.first, let seed = await shell.seed(message: id, at: range) else { return }
            shell.editor?.edit(.new(seed))
        } else if let url = await Self.load(URL.self, .url, from: provider) {
            shell.editor?.edit(.new(EventSeed(text: url.absoluteString, at: range)))
        } else if let text = await Self.load(String.self, .utf8PlainText, from: provider) {
            shell.editor?.edit(.new(EventSeed(text: text, at: range)))
        }
    }

    private static func load<Value: Transferable & Sendable>(
        _ type: Value.Type, _ content: UTType, from provider: NSItemProvider
    ) async -> Value? {
        guard provider.hasItemConformingToTypeIdentifier(content.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadTransferable(type: type) { continuation.resume(returning: try? $0.get()) }
        }
    }
}

extension EventSeed {
    nonisolated init(at range: CalendarGridRange) {
        self.init(start: range.start, end: range.end, isAllDay: range.isAllDay)
    }

    /// Text from anywhere: its first line is the title, and all of the rest the notes.
    nonisolated init(text: String, at range: CalendarGridRange) {
        self.init(at: range)
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        title = lines.first.map(String.init) ?? ""
        notes = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }
}

extension CalendarShell {
    /// A new event about a message: its subject, everybody on it but the user, and the message.
    func seed(message id: Int64, at range: CalendarGridRange) async -> EventSeed? {
        guard let message = try? await store.message(id: id),
            let account = try? await store.account(id: message.accountId)
        else { return nil }
        var seed = EventSeed(at: range)
        seed.title = message.subject ?? ""
        seed.messageId = id
        let identity = ServerIdentity(serverURL: account.serverURL, loginName: account.loginName)
        let session = AccountSession.identifier(server: identity.serverURL, loginName: identity.loginName)
        seed.loginId = (try? await store.login(for: identity))?.id
        var known = catalog.logins.first { $0.id == session }?.addresses ?? []
        known.insert(account.emailAddress.lowercased())
        for person in (try? await store.addresses(messageId: id)) ?? [] where person.kind != .replyTo {
            guard known.insert(person.email.lowercased()).inserted else { continue }
            seed.attendees.append(.init(email: person.email, name: person.label))
        }
        return seed
    }
}
