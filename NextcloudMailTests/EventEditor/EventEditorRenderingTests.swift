// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_EDITOR_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/EventEditorRenderingTests
/// ```
///
/// The files go to `ncmail-editor` in the sandbox's temporary directory.
@Suite(
    "Event editor: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_EDITOR_RENDER"] != nil))
@MainActor
struct EventEditorRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    private static let people = [
        "ORGANIZER;CN=Lorelai:mailto:lorelai@example.invalid",
        "ATTENDEE;CN=Sookie St. James;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid",
        "ATTENDEE;CN=Michel Gerard;PARTSTAT=NEEDS-ACTION:mailto:michel@example.invalid",
    ]
    private static let invitation = [
        "ORGANIZER;CN=Sookie St. James:mailto:sookie@example.invalid",
        "ATTENDEE;CN=Sookie St. James;PARTSTAT=ACCEPTED:mailto:sookie@example.invalid",
        "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:lorelai@example.invalid",
    ]
    private static let time = [
        "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T113000",
    ]
    private static let details = [
        "LOCATION:Library, Dragonfly Inn",
        "DESCRIPTION:Bring the price list from last year.\\nhttps://example.invalid/list",
        "CATEGORIES:Kitchen,Suppliers",
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-editor")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The editor by itself, as large as it wants to be.
    private func save<Content: View>(
        _ name: String, _ look: ShellHost.Look, size: CGSize, @ViewBuilder _ content: @escaping () -> Content
    ) async throws {
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, look: look, takesClicks: true
        ) { _ in
            AnyView(
                content().frame(width: size.width, height: size.height, alignment: .top).background(.background))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(900))
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private func quick(
        _ name: String, _ look: ShellHost.Look, _ center: EventEditorCenter, _ model: EventEditorModel
    )
        async throws
    {
        try await save(name, look, size: CGSize(width: QuickEventEditor.popoverWidth, height: 620)) {
            QuickEventEditor(center: center, model: model)
        }
    }

    private func full(
        _ name: String, _ look: ShellHost.Look, _ center: EventEditorCenter, _ model: EventEditorModel
    )
        async throws
    {
        model.isEditing = true
        try await save(name, look, size: FullEventEditor.size) { FullEventEditor(center: center, model: model) }
    }

    @Test func states() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await EventEditorFixture()
            let center = fixture.center
            var seed = EventSeed()
            seed.title = "Menu tasting"
            let new = try await fixture.new(seed)
            try await quick("quick-new\(suffix)", look, center, new)
            new.draft.repetition.setFrequency(.weekly, times: new.draft.times)
            try await full("full-new\(suffix)", look, center, new)

            let own = try await fixture.mirror.add(
                "own",
                Self.time + Self.details + Self.people + [
                    "SUMMARY:Supplier meeting", "RRULE:FREQ=WEEKLY;BYDAY=TH", "COLOR:tomato", "CLASS:PRIVATE",
                    "BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT15M", "END:VALARM",
                ], to: fixture.inn)
            let reading = try await fixture.open(own)
            try await quick("quick-read\(suffix)", look, center, reading)
            reading.draft.title = "Supplier meeting, moved"
            reading.isEditing = true
            try await quick("quick-edit\(suffix)", look, center, reading)
            // The first date is asked nothing about scope.
            let later = try await fixture.open(own, at: "20270121T090000Z")
            later.isEditing = true
            later.draft.title = "Supplier meeting, moved"
            later.saveOrAsk()
            try await quick("quick-scope\(suffix)", look, center, later)
            _ = reading.mayClose()
            try await quick("quick-discard\(suffix)", look, center, reading)
            reading.goOn()
            try await full("full-series\(suffix)", look, center, reading)

            let invited = try await fixture.mirror.add(
                "invited", Self.time + Self.details + Self.invitation + ["SUMMARY:Wine list"], to: fixture.inn)
            let guest = try await fixture.open(invited)
            try await quick("quick-invited\(suffix)", look, center, guest)
            try await full("full-invited\(suffix)", look, center, guest)

            let cancelled = try await fixture.mirror.add(
                "cancelled", Self.time + ["SUMMARY:Cancelled delivery", "STATUS:CANCELLED"], to: fixture.home)
            try await quick("quick-cancelled\(suffix)", look, center, try await fixture.open(cancelled))
        }
    }

    @Test func conflict() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await EventEditorFixture()
            let id = try await fixture.mirror.add(
                "a", Self.time + ["SUMMARY:Tasting", "LOCATION:Kitchen"], to: fixture.home)
            let model = try await fixture.open(id)
            model.isEditing = true
            // Only two new times need a decision; the rest is joined.
            let noon = try EventEditorFixture.reading("2027-01-14 12:00")
            model.changeTimes { $0.setStart(noon) }
            _ = try await fixture.mirror.add(
                "a", ["DTSTART:20270114T130000Z", "DTEND:20270114T140000Z", "SUMMARY:Tasting", "LOCATION:Library"],
                to: fixture.home)
            await model.save(model.scopes.first ?? .occurrence)
            #expect(model.conflict != nil)
            try await quick("quick-conflict\(suffix)", look, fixture.center, model)
        }
    }

    @Test func inTheWindow() async throws {
        for (suffix, look) in Self.looks {
            let mirror = try await ShellMirror.seed()
            let host = try ShellHost(mirror, look: look)
            defer { host.close() }
            let shell = host.session.calendar
            #expect(await waitUntil { shell.catalog.hasCalendars })
            host.session.navigation.select(.mailbox(mirror.inboxId))
            var seed = EventSeed()
            seed.title = "Menu tasting"
            shell.editor?.edit(.new(seed))
            #expect(await waitUntil { shell.eventEditor?.session != nil })
            try await host.settle(.seconds(1))
            try #require(try host.image().representation(using: .png, properties: [:]))
                .write(to: folder.appending(path: "panel-new\(suffix).png"))
        }
    }
}
