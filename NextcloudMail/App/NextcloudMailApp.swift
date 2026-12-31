// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import OSLog
import SwiftUI

/// The window everything else lives in.
///
/// Replaces WS-00's placeholder. `.ncTheme` is applied once here with whatever colour
/// `ThemeCache` cached on a previous launch, so the window never paints the stock Nextcloud
/// blue for a frame before recolouring itself — see `Theme/ThemeCache.swift` for why that
/// cache is `UserDefaults` rather than the `meta` table the brief first reached for.
///
/// `MailCommands` is the app's one keyboard-shortcut table, and `KeyboardShortcutsWindow` is
/// what Help ▸ Keyboard Shortcuts opens. Both take the same `TriageContext` the columns use,
/// because a menu item and a toolbar button that act on different state are two bugs waiting.
@main
struct NextcloudMailApp: App {
    @State private var session: AppSession
    /// In-app updates (ADR-0108). App-wide rather than per session: it updates the app, not mail.
    @State private var updater: AppUpdater
    @NSApplicationDelegateAdaptor(SystemAppDelegate.self) private var systemDelegate  // WS-42 exception

    init() {
        let (store, isTemporary) = NextcloudMailApp.openStore()
        _session = State(
            initialValue: AppSession(
                store: store, initialTheme: ThemeCache.cachedTheme(), mirrorIsTemporary: isTemporary)
        )
        // Started once per process, not per window; a test host never updates itself.
        let updater = AppUpdater()
        if !Self.isHostingTests { updater.start() }
        _updater = State(initialValue: updater)
    }

    var body: some Scene {
        // An id, like every other scene here, so SwiftUI keeps the window's frame under a
        // stable "main-AppWindow-1". Without one it keys the frame by the root view's type
        // description, which differed on every launch — a developer's container had 376 such
        // keys — so the window never came back at the size it was left.
        WindowGroup(id: "main") {
            RootSplitView(session: session)
                .environment(session)
                .environment(updater)
                .ncTheme(session.theme)
                .task {
                    // The host of a test run keeps its session inert — see `isHostingTests`.
                    guard !Self.isHostingTests else { return }
                    await session.start()
                }
                .systemIntegration(session: session)  // WS-42 exception
                .mailNotifications(session.notifier)  // WS-41 exception
        }
        // A `mailto:` or `ncmail:` link is `SystemAppDelegate`'s, never a reason for a window.
        // Without this SwiftUI opened a second main window for every link even though the
        // delegate handles the URL, and that window's `RootSplitView` took over the shared
        // navigation and `triage.listStore` — the first window lost its mailbox, and closing
        // the second left every triage command disabled until relaunch. Every other scene
        // declines links the same way, or SwiftUI hands the URL to the next one in line.
        .handlesExternalEvents(matching: [])
        .commands {
            MailCommands(context: session.triage, shell: session.calendar)
            SearchCommands(
                model: session.search, navigation: session.navigation, commands: session.calendar.commands)
            UpdateCommands(updater: updater)
        }
        KeyboardShortcutsWindow()
        ComposerScene(session: session)
        MessageWindowScene(session: session)
        CalendarWindowScene(session: session)
        CalendarIntakeScene(session: session)
        ContactImportScene(session: session)
        #if DEBUG
        CalendarGridPlaygroundScene()
        #endif
        Settings {
            SettingsScene()
                .environment(session)
                .environment(updater)
        }
    }

    /// True when this process hosts a test run rather than a user's app.
    ///
    /// The suites build their own stores and sessions, so the launch that hosts them stays
    /// inert: it never opens the developer's real mirror, never starts engines against it,
    /// and never reads a real Keychain item. The last one is the sharp edge:
    /// `SecItemCopyMatching` answers with a consent dialog whenever the item's ACL does not
    /// match the running binary, and an ad-hoc signature changes on every build (ADR-0054),
    /// so a hosted launch that read passwords would prompt again on every rebuild (ADR-0103).
    ///
    /// The environment variables are the half that is already set when `init` runs; the
    /// class check covers anything that asks after the runner has injected the test bundle.
    static var isHostingTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestSessionIdentifier"] != nil
    }

    /// Falls back to an in-memory mirror rather than refusing to launch, and says so:
    /// `RootSplitView` then offers to delete the unreadable file and download everything
    /// again (`AppSession.mirrorIsTemporary`), which is the recovery
    /// `MailStoreError.unreadable` exists to make possible. A hosted test run opens an
    /// in-memory mirror instead — deliberate, so not `isTemporary` — and never the real one.
    static func openStore() -> (MailStore, isTemporary: Bool) {
        if isHostingTests {
            guard let inert = try? MailStore.inMemory() else {
                fatalError("could not open even an in-memory mirror")
            }
            return (inert, false)
        }
        do {
            return (try MailStore(url: try DevAccount.databaseURL()), false)
        } catch {
            Logger(subsystem: "com.nextcloud.mail.macos", category: "session")
                .fault("could not open the mirror; starting in-memory: \(String(describing: error), privacy: .public)")
            guard let inMemory = try? MailStore.inMemory() else {
                fatalError("could not open even an in-memory mirror")
            }
            return (inMemory, true)
        }
    }
}
