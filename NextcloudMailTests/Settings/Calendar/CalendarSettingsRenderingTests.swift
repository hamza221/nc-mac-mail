// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_CALENDAR_SETTINGS_RENDER=1 xcodebuild … test \
///   -only-testing:NextcloudMailTests/CalendarSettingsRenderingTests
/// ```
///
/// The files go to `ncmail-calendar-settings` in the sandbox's temporary directory.
@Suite(
    "Calendar settings: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_CALENDAR_SETTINGS_RENDER"] != nil))
@MainActor
struct CalendarSettingsRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-calendar-settings")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ name: String, _ host: ShellHost) throws {
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    @Test func page() async throws {
        for (suffix, look) in Self.looks {
            let host = try await CalendarSettingsHostedTests.host(look: look)
            try save("page\(suffix)", host)
            host.session.calendar.change { $0.timeZone = TimeZone(identifier: "America/New_York") }
            host.session.calendar.change { $0.attachmentsFolder = "/Work/Dragonfly/Calendar attachments" }
            host.session.status.isOffline = true
            try await host.settle(.milliseconds(500))
            try save("page-changed-offline\(suffix)", host)
            host.close()
        }
    }

    @Test func servers() async throws {
        let old = try await CalendarSettingsHostedTests.host(version: "28.0.14", apps: [])
        try save("page-old-server", old)
        old.close()
        let empty = try await CalendarSettingsHostedTests.host(
            calendars: false, size: CGSize(width: 780, height: 560))
        try save("page-no-calendars", empty)
        empty.close()
    }

    /// What the choices do to the calendar beside the page.
    @Test func beside() async throws {
        let host = try await CalendarSettingsHostedTests.host(beside: .week)
        defer { host.close() }
        try save("beside-before", host)
        host.session.calendar.change {
            $0.display.showsWeekends = false
            $0.display.showsWeekNumbers = true
            $0.display.density = .fifteenMinutes
            $0.timeZone = TimeZone(identifier: "America/New_York")
        }
        try await host.settle(.seconds(1))
        try save("beside-after", host)
    }
}
