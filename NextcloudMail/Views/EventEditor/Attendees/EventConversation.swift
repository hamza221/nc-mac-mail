// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The Talk conversation of an event: where its link is, and how it gets there.
nonisolated enum EventConversation {
    /// The web client's `generateRoomUrl`, in the spelling that works on every server.
    static func link(token: String, on server: URL) -> URL {
        server.appending(path: "index.php/call").appending(component: token)
    }

    /// The conversation of this server the event has: as a call, or as its place. The description can
    /// mention any number of them.
    static func token(of draft: EventDraft, on server: URL) -> String? {
        (draft.conferences.map(\.rawValue) + [draft.location]).lazy.compactMap { token(in: $0, on: server) }.first
    }

    /// Whether another one would be a second one, as the web client asks.
    static func isIn(_ draft: EventDraft, on server: URL) -> Bool {
        if token(of: draft, on: server) != nil { return true }
        return [draft.location, draft.notes].contains { text in
            text.split(whereSeparator: \.isWhitespace).contains { token(in: String($0), on: server) != nil }
        }
    }

    private static func token(in text: String, on server: URL) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            url.scheme?.lowercased() == server.scheme?.lowercased(),
            url.host()?.lowercased() == server.host()?.lowercased(), url.port == server.port
        else { return nil }
        let parts = url.path().split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "call" else { return nil }
        return String(parts[parts.count - 1])
    }

    /// The web client's two places: always as the event's call, in the place of an earlier one, and then
    /// where people look, which is the location or, when there is one already, the end of the description.
    ///
    /// - Returns: whether it went into the location.
    @discardableResult
    static func add(_ link: URL, to draft: inout EventDraft) -> Bool {
        var line = DirectoryProperty(name: "CONFERENCE", value: link.absoluteString)
        line.set("VALUE", to: ["URI"])
        line.set("LABEL", to: [String(localized: "Nextcloud Talk")])
        line.set("FEATURE", to: ["AUDIO", "VIDEO", "CHAT"])
        draft.conferences = [line]
        if draft.location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.location = link.absoluteString
            return true
        }
        draft.notes = draft.notes.isEmpty ? link.absoluteString : draft.notes + "\n\n" + link.absoluteString
        return false
    }

    /// The user somebody makes an event for, whom the conversation gets as a second moderator.
    static func userId(ofPrincipal path: String?) -> String? {
        path?.split(separator: "/").last.map { String($0).removingPercentEncoding ?? String($0) }
    }
}
