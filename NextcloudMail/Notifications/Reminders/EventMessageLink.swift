// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The message an event was made from (ADR-0148): `ncmail://open/<Message-ID>`, or the web's
/// `…/apps/mail/open/<Message-ID>` where other people read the event as well.
///
/// It only ever opens a message this Mac already has, so a made-up one leads nowhere.
nonisolated enum EventMessageLink {
    /// `ncmail://open/…` as the web Mail app's page for the same message.
    static func web(for link: String, server: URL) -> URL? {
        guard case .openMessageId(let header)? = URL(string: link).flatMap(SystemLink.init(url:)) else { return nil }
        // The same spelling as in `ncmail:`, so that a slash in the id stays in it.
        let id = SystemLink.openMessageId(header).url?.path(percentEncoded: true) ?? ""
        return URL(string: server.appending(path: "index.php/apps/mail/open").absoluteString + id)
    }

    /// The `Message-ID` header, brackets included.
    static func messageId(in component: ICalComponent, ownHosts: Set<String>) -> String? {
        for name in ["URL", "ATTACH", "DESCRIPTION"] {
            for property in component.properties(name) {
                let text = property.decodedValue().prefix(20_000)
                for word in text.split(whereSeparator: { $0.isWhitespace || "<>\"'".contains($0) })
                where word.contains("/open/") {
                    if let header = messageId(String(word), ownHosts: ownHosts) { return header }
                }
            }
        }
        return nil
    }

    private static func messageId(_ link: String, ownHosts: Set<String>) -> String? {
        guard let url = URL(string: link) else { return nil }
        if case .openMessageId(let header) = SystemLink(url: url) { return header }
        guard url.scheme?.lowercased().hasPrefix("http") == true,
            url.host(percentEncoded: false).map({ ownHosts.contains($0.lowercased()) }) == true
        else { return nil }
        let parts = url.path(percentEncoded: true).split(separator: "/")
        guard parts.suffix(4).dropLast().elementsEqual(["apps", "mail", "open"]) else { return nil }
        return parts.last.flatMap { String($0).removingPercentEncoding }
    }
}
