// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore

/// The local development server a Debug build signs into with no Login Flow (ADR-0110).
///
/// `make dev` passes `NCMAIL_DEV_SERVER`, `NCMAIL_DEV_USER` and `NCMAIL_DEV_PASSWORD` as build
/// settings, and `NextcloudMail/System/Info.plist` bakes them into the bundle. Every other build
/// leaves them empty, and a Release build never reads them at all, so this is nil there.
///
/// A dev build runs this one account on its own mirror and never touches the Keychain: the
/// bundle identifier is the release one, so sharing either would mix the dev server into an
/// installed copy's mail, and an ad-hoc signature that changes on every build would ask for
/// Keychain consent after each rebuild (ADR-0054).
enum DevAccount {
    /// Nil unless this is a Debug build made with a dev server, and never while hosting tests:
    /// the suites build their own stores and sessions (`NextcloudMailApp.isHostingTests`).
    static let credentials: Credentials? = {
        #if DEBUG
        guard !NextcloudMailApp.isHostingTests,
            let info = Bundle.main.infoDictionary,
            let raw = info["NCMailDevServer"] as? String, !raw.isEmpty,
            let user = info["NCMailDevUser"] as? String, !user.isEmpty,
            let password = info["NCMailDevPassword"] as? String, !password.isEmpty,
            let server = try? ServerURL.normalize(raw)
        else { return nil }
        return Credentials(server: server, loginName: user, appPassword: password)
        #else
        return nil
        #endif
    }()

    /// The mirror this launch opens: `mirror-dev.sqlite` beside the real one in a dev build.
    static func databaseURL() throws -> URL {
        let url = try MailStore.defaultDatabaseURL()
        guard credentials != nil else { return url }
        return url.deletingLastPathComponent().appending(path: "mirror-dev.sqlite", directoryHint: .notDirectory)
    }

    /// The accounts this launch runs: the dev account alone in a dev build, else the Keychain's.
    static func accounts(keychain: () async -> [AccountSession]) async -> [AccountSession] {
        guard let credentials else { return await keychain() }
        return [AccountSession(server: credentials.server, credentials: credentials)]
    }
}
