// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import CoreSpotlight
import OSLog

/// AppKit's doors into the app that SwiftUI's `App` has no API for, all posting a
/// ``SystemLink`` to ``SystemEvents``:
///
/// - URLs, calendar files and contact files the app is asked to open — registered in `System/Info.plist`. Implementing `application(_:open:)` alone does not stop SwiftUI
///   opening a second main window for each URL; the main `WindowGroup`'s
///   `.handlesExternalEvents(matching: [])` does.
/// - A Spotlight result (`CSSearchableItemActionType`).
/// - The Services menu (``SystemServicesProvider``).
final class SystemAppDelegate: NSObject, NSApplicationDelegate {
    /// Whether nothing would be lost by quitting now. If something would, it is asked about in its
    /// window, and the closure quits after all.
    @MainActor static var mayQuit: (_ quit: @escaping @MainActor () -> Void) -> Bool = { _ in true }

    private let services = SystemServicesProvider()
    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "system")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = services
        NSUpdateDynamicServices()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.mayQuit { NSApp.terminate(nil) } ? .terminateNow : .terminateCancel
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for link in Self.links(for: urls) { SystemEvents.shared.post(link) }
    }

    /// Contact files opened together are reviewed together.
    static func links(for urls: [URL]) -> [SystemLink] {
        var links: [SystemLink] = []
        var contacts: [URL] = []
        for url in urls {
            if case .contactFiles(let files)? = SystemLink(url: url) {
                contacts += files
            } else if let link = SystemLink(url: url) {
                links.append(link)
            } else {
                // The scheme only: the rest of an unknown link may be anything.
                logger.info("ignored a URL with scheme \(url.scheme ?? "none", privacy: .public)")
            }
        }
        return contacts.isEmpty ? links : links + [.contactFiles(contacts)]
    }

    func application(
        _ application: NSApplication,
        continue userActivity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        guard let link = Self.link(for: userActivity) else { return false }
        SystemEvents.shared.post(link)
        return true
    }

    /// A Spotlight continuation, or a web-style activity carrying an `ncmail:` URL.
    static func link(for activity: NSUserActivity) -> SystemLink? {
        if activity.activityType == CSSearchableItemActionType,
            let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        {
            return SpotlightIdentifier.link(for: identifier)
        }
        return activity.webpageURL.flatMap(SystemLink.init(url:))
    }
}

/// The Services menu (`NSServices` in `System/Info.plist`): the selected text becomes the body of a
/// new message, or it, or a file selected in Finder, becomes an event.
final class SystemServicesProvider: NSObject {
    private let post: @MainActor (SystemLink) -> Void
    /// macOS lists the service whether or not there is an editor, so then it says so.
    private let canCreateEvents: @MainActor () -> Bool

    init(
        post: @escaping @MainActor (SystemLink) -> Void = { SystemEvents.shared.post($0) },
        canCreateEvents: @escaping @MainActor () -> Bool = { SystemIntegration.shared.canCreateEvents }
    ) {
        self.post = post
        self.canCreateEvents = canCreateEvents
    }

    @objc func newEventWithSelection(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let calendars = (files as? [URL] ?? []).compactMap(SystemLink.init(url:)).filter {
            if case .contactFiles = $0 { false } else { true }
        }
        if !calendars.isEmpty { return calendars.forEach(post) }
        guard canCreateEvents() else {
            error.pointee = String(localized: "Nextcloud Mail cannot create events yet.") as NSString
            return
        }
        if let file = (files as? [URL])?.first { return post(.newEvent(EventText(file: file))) }
        guard let text = pasteboard.string(forType: .string),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            error.pointee = String(localized: "There is no text to make an event from.") as NSString
            return
        }
        post(.newEvent(EventText(text: text)))
    }

    @objc func newMessageWithSelection(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let text = pasteboard.string(forType: .string), !text.isEmpty,
            let link = SystemLink.compose(body: text)
        else {
            error.pointee = String(localized: "There is no text to put in a message.") as NSString
            return
        }
        post(link)
    }
}
