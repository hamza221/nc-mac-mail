// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The web client's pages a native screen hands the user to, for work only the web client
/// can do. Nextcloud Mail's routes live under `/index.php/apps/mail/` (ADR-0002).
enum MailWebPage {
    /// The start page. An OAuth account flagged for re-authentication gets the web
    /// client's "Reconnect your mail account" dialog there.
    case home
    /// `page#setup`: the account form, which knows the admin's OIDC providers (ADR-0124).
    case setup

    func url(server: URL) -> URL {
        switch self {
        case .home: server.appending(path: "index.php/apps/mail/")
        case .setup: server.appending(path: "index.php/apps/mail/setup")
        }
    }
}
