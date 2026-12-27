// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import Observation
import SwiftUI

/// The event an open message's files can be attached to: the one its conversation's invitation is for, or
/// one that was made from the message.
///
/// The files go through the event editor and nowhere else. It uploads them, and asks on saving whether the
/// guests may open them ([ADR-0214](../../../docs/decisions/0214-event-files-are-uploaded-first-and-shared-when-saving.md)).
@MainActor
@Observable
final class MessageEventFiles {
    nonisolated struct Target: Equatable, Sendable {
        let objectId: Int64
        let recurrenceID: ICalRecurrenceID
        let title: String
    }

    /// Nil while there is none, or none that can be changed.
    private(set) var target: Target?
    private(set) var isBusy = false

    func clear() { if target != nil { target = nil } }

    /// - Parameter link: the message's id as a link to it spells it.
    func follow(messageIds: [Int64], link: String?, loginId: Int64, shell: CalendarShell) async {
        let writable = Set(
            shell.catalog.logins.flatMap(\.calendars).filter { $0.loginId == loginId && $0.isWritable }.map(\.id))
        let zone = shell.clock.timeZone
        do {
            for try await objects in shell.store.observeCalendarObjects(
                aboutMessages: messageIds, link: link, loginId: loginId)
            {
                let now = shell.clock.now
                let found = await Task.detached(priority: .userInitiated) { () -> Target? in
                    for object in objects where writable.contains(object.calendarId) && object.status != "CANCELLED" {
                        guard let next = EventLocator.find(.next, in: object, now: now, timeZone: zone) else {
                            continue
                        }
                        return Target(
                            objectId: object.id, recurrenceID: next.recurrenceID,
                            title: object.summary.flatMap { $0.isEmpty ? nil : $0 }
                                ?? String(localized: "Untitled event"))
                    }
                    return nil
                }.value
                guard !Task.isCancelled else { return }
                if found != target { target = found }
            }
        } catch {
            calendarLog.error("event of a message stopped: \(RenderFailure.label(error), privacy: .public)")
        }
    }

    /// Opens the event and uploads copies of the files into it. The user saves it, or does not.
    func attach(_ files: [AttachmentRecord], from message: MessageViewModel, shell: CalendarShell) async {
        guard let target, let center = shell.eventEditor, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        var copies: [URL] = []
        for file in files {
            guard let copy = await message.localCopy(of: file) else { return }
            copies.append(copy)
        }
        center.edit(.existing(objectId: target.objectId, recurrenceID: target.recurrenceID))
        await center.settle()
        // Another event may be open with changes in it, and then the editor asks about those first.
        guard let model = center.session?.model, model.opened?.record.id == target.objectId else { return }
        model.isEditing = true
        model.run { await $0.upload(copies) }
    }
}

/// Keeps a pane's ``MessageEventFiles`` on the message that is open in it.
struct MessageEventFollower: ViewModifier {
    let files: MessageEventFiles
    let message: MessageViewModel

    @Environment(AppSession.self) private var session: AppSession?

    private struct Source: Equatable {
        let messageIds: [Int64]
        let link: String?
        let loginId: Int64
        let logins: [CalendarLogin]
    }

    private var source: Source? {
        guard let shell = session?.calendar, shell.isInMail, shell.eventEditor != nil, let header = message.header,
            let loginId = message.resolvedLoginId, message.attachments.contains(where: { !$0.isInline })
        else { return nil }
        let link = MessageDirectLink.url(messageIdHeader: header.messageIdHeader)?
            .absoluteString.split(separator: "/").last.map(String.init)
        return Source(
            messageIds: [header.messageId] + message.thread.map(\.id).filter { $0 != header.messageId }, link: link,
            loginId: loginId, logins: shell.catalog.logins)
    }

    func body(content: Content) -> some View {
        content.task(id: source) {
            guard let shell = session?.calendar, let source else { return files.clear() }
            files.clear()
            await files.follow(
                messageIds: source.messageIds, link: source.link, loginId: source.loginId, shell: shell)
        }
    }
}

/// "Attach to “Menu tasting”", for all of a message's files or for one.
struct AttachToEventButton: View {
    let files: [AttachmentRecord]
    let event: MessageEventFiles
    let message: MessageViewModel
    /// In a file's own menu the event is known from the button beside it.
    var isShort = false

    @Environment(AppSession.self) private var session: AppSession?

    var body: some View {
        if let session, let target = event.target {
            Button {
                Task { await event.attach(files, from: message, shell: session.calendar) }
            } label: {
                if isShort {
                    Text("Attach to Event")
                } else {
                    Label {
                        Text("Attach to “\(target.title)”").lineLimit(1).truncationMode(.middle)
                    } icon: {
                        MailSymbol.calendar.view(size: .small, label: .decorative)
                    }
                }
            }
            .disabled(event.isBusy || session.status.isOffline)
            .help(
                session.status.isOffline
                    ? String(localized: "Attaching files needs a connection.")
                    : String(localized: "Opens the event with these files attached"))
        }
    }
}
