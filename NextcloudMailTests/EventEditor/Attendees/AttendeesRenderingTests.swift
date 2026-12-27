// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_ATTENDEES_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/AttendeesRenderingTests
/// ```
///
/// The files go to `ncmail-attendees` in the sandbox's temporary directory.
@Suite(
    "Attendees: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_ATTENDEES_RENDER"] != nil))
@MainActor
struct AttendeesRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]
    private static let talk = #"{"spreed":{"config":{"conversations":{"can-create":true}}},"circles":{}}"#
    private static let rooms = [
        BookableRoom(
            name: "Library", email: "library@example.invalid", type: "meeting-room", seats: 8,
            building: "Dragonfly Inn",
            address: "Library, Dragonfly Inn", floor: "1", number: "1.2", features: ["PROJECTOR", "WHITEBOARD"]),
        BookableRoom(name: "Attic", email: "attic@example.invalid", seats: 3, building: "Dragonfly Inn", floor: "3"),
        BookableRoom(
            name: "Town hall", email: "hall@example.invalid", type: "lecture-hall", seats: 80, building: "Town square"),
        BookableRoom(name: "Delivery van", email: "van@example.invalid", isRoom: false),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-attendees")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save<Content: View>(
        _ name: String, _ look: ShellHost.Look, size: CGSize, typing: String? = nil,
        @ViewBuilder _ content: @escaping () -> Content
    ) async throws {
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, look: look, takesClicks: true
        ) { _ in
            AnyView(content().frame(width: size.width, height: size.height, alignment: .top).background(.background))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(900))
        if let typing {
            let field = try #require(
                host.views(NSTextField.self).first {
                    $0.isEditable && $0.placeholderString?.hasPrefix("Add a person") == true
                })
            #expect(host.window.makeFirstResponder(field))
            (field.currentEditor() as? NSTextView)?.insertText(
                typing, replacementRange: NSRange(location: 0, length: 0))
            try await host.settle(.seconds(1))
        }
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private func quick(
        _ name: String, _ look: ShellHost.Look, _ fixture: AttendeeFixture, _ model: EventEditorModel,
        height: CGFloat = 760, typing: String? = nil
    ) async throws {
        try await save(
            name, look, size: CGSize(width: QuickEventEditor.popoverWidth, height: height), typing: typing
        ) { QuickEventEditor(center: fixture.editor.center, model: model) }
    }

    /// The people of the full editor by themselves, because the sheet scrolls.
    private func sections(
        _ name: String, _ look: ShellHost.Look, _ fixture: AttendeeFixture, _ model: EventEditorModel,
        height: CGFloat = 760
    ) async throws {
        model.isEditing = true
        let text = fixture.text
        try await save(name, look, size: CGSize(width: FullEventEditor.size.width, height: height)) {
            Form { EventPeopleSections(model: model, text: text) }.formStyle(.grouped)
        }
    }

    private func party(_ fixture: AttendeeFixture) async throws -> EventEditorModel {
        try await fixture.server("34.0.0", capabilities: Self.talk)
        try await fixture.contact("Sookie St. James", [AttendeeFixture.sookie, "sookie@home.invalid"])
        try await fixture.contact("Sonia Alvarez", ["sonia@example.invalid"])
        try await fixture.contact(
            "Social committee", [], members: ["Sookie St. James", "Sonia Alvarez"], isGroup: true)
        try await fixture.answer(
            .principalSearch, "so",
            [
                FoundPrincipal(userId: "sol", name: "Sol Weisz", email: "sol@example.invalid"),
                FoundPrincipal(userId: "soren", name: "Soren Lind", email: nil),
            ])
        let id = try await fixture.editor.mirror.add(
            "party",
            [
                "DTSTART;TZID=Europe/Berlin:20270114T100000", "DTEND;TZID=Europe/Berlin:20270114T113000",
                "SUMMARY:Menu tasting", "ORGANIZER;CN=Lorelai Gilmore:mailto:\(AttendeeFixture.me)",
                "ATTENDEE;CN=Sookie St. James;PARTSTAT=ACCEPTED:mailto:\(AttendeeFixture.sookie)",
                "ATTENDEE;CN=Luke Danes;ROLE=OPT-PARTICIPANT;PARTSTAT=NEEDS-ACTION;SCHEDULE-STATUS=1.2:mailto:\(AttendeeFixture.luke)",
                "ATTENDEE;CN=Michel Gerard;PARTSTAT=TENTATIVE:mailto:michel@example.invalid",
                "ATTENDEE;PARTSTAT=NEEDS-ACTION;SCHEDULE-STATUS=5.1:mailto:nobody@elsewhere.invalid",
                "ATTENDEE;CN=Kitchen crew;CUTYPE=GROUP:mailto:Kitchen+crew@group",
                "ATTENDEE;CN=Manny;PARTSTAT=DECLINED;MEMBER=\"mailto:Kitchen+crew@group\":mailto:manny@example.invalid",
                "ATTENDEE;CN=Library;CUTYPE=ROOM;PARTSTAT=ACCEPTED:mailto:library@example.invalid",
            ], to: fixture.inn)
        let model = try await fixture.editor.open(id)
        model.isEditing = true
        for free in [AttendeeFixture.me, AttendeeFixture.luke, "manny@example.invalid"] {
            try await fixture.busy(free, [("2027-01-13 12:00", "2027-01-13 14:00", .busy)], for: model)
        }
        try await fixture.busy(
            AttendeeFixture.sookie,
            [
                ("2027-01-14 09:30", "2027-01-14 12:15", .busy), ("2027-01-15 09:00", "2027-01-15 10:30", .tentative),
                ("2027-01-12 08:00", "2027-01-12 18:00", .unavailable),
            ], for: model)
        for unknown in ["michel@example.invalid", "nobody@elsewhere.invalid"] {
            try await fixture.busy(unknown, nil, for: model)
        }
        try await fixture.answer(
            .personDetails, AttendeeFixture.luke,
            PersonDetails(
                userId: "luke", name: "Luke Danes", timeZone: "America/New_York",
                absence: PersonAbsence(
                    firstDay: "2027-01-11", lastDay: "2027-01-20", message: "Fishing")))
        try await fixture.answer(.rooms, SchedulingKey.all, Self.rooms)
        for (room, isTaken) in [("library", false), ("attic", true), ("hall", false)] {
            try await fixture.busy(
                "\(room)@example.invalid", isTaken ? [("2027-01-14 10:00", "2027-01-14 11:00", .busy)] : [], for: model)
        }
        return model
    }

    @Test func people() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await AttendeeFixture()
            let model = try await party(fixture)
            try await quick("quick\(suffix)", look, fixture, model)
            try await quick("search\(suffix)", look, fixture, try await fixture.new(), typing: "so")
            try await sections("full\(suffix)", look, fixture, model, height: 1_150)
            let text = fixture.text
            let now = model.services.now()
            try await save("find-time\(suffix)", look, size: FindTimeSheet.size) {
                FindTimeSheet(model: model, text: text, now: now)
            }
            let times = AttendeeTimes(services: model.services)
            let query = try #require(
                model.timesQuery(for: Self.rooms.map(\.email), around: model.time))
            let task = Task { await times.follow(query, ownTime: nil, wantsDetails: false) }
            defer { task.cancel() }
            #expect(await waitUntil { times.answered.count >= 3 })
            try await save("rooms\(suffix)", look, size: RoomPicker.size) {
                RoomPicker(model: model, rooms: Self.rooms, times: times, text: text)
            }
        }
    }

    @Test func otherStates() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await AttendeeFixture()
            try await fixture.server("34.0.0", capabilities: Self.talk)
            try await fixture.answer(
                .talkConversations, SchedulingKey.all,
                [
                    TalkConversation(token: "a", name: "Kitchen", isPublic: false),
                    TalkConversation(token: "b", name: "Town meeting", isPublic: true),
                ])
            let model = try await fixture.new([.init(email: AttendeeFixture.sookie, name: "Sookie")])
            let group = try #require(model.group)
            let server = try #require(group.server)
            try await save("talk\(suffix)", look, size: TalkPicker.size) {
                TalkPicker(model: model, group: group, server: server)
            }
            // The day, where a week would be slivers, and nobody who answered yet.
            for (name, busy) in [(AttendeeFixture.sookie, true), (AttendeeFixture.me, false)] {
                try await fixture.busy(name, busy ? [("2027-01-14 09:30", "2027-01-14 10:15", .busy)] : [], for: model)
            }
            for index in 0..<5 {
                model.invite([EventInvitee(email: "guest\(index)@example.invalid", name: "Guest \(index)")])
            }
            let text = fixture.text
            let now = model.services.now()
            try await save("find-day\(suffix)", look, size: FindTimeSheet.size) {
                FindTimeSheet(model: model, text: text, now: now)
            }
            // A calendar of somebody whose address nobody knows.
            let desk = try await fixture.editor.mirror.calendar("Front desk", position: 5) {
                $0.delegatorURL = "https://cloud0.example.invalid/remote.php/dav/principals/users/michel/"
                $0.ownerName = "Michel Gerard"
            }
            try await fixture.editor.settleCatalog()
            try await quick("no-address\(suffix)", look, fixture, try await fixture.new(calendar: desk), height: 620)
        }
    }
}
