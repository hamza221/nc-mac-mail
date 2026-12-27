// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_BOOKING_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/BookingRenderingTests
/// ```
///
/// The files go to `ncmail-booking` in the sandbox's temporary directory.
@Suite(
    "Booking: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_BOOKING_RENDER"] != nil))
@MainActor
struct BookingRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-booking")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save<Content: View>(
        _ name: String, _ look: ShellHost.Look, size: CGSize, scrolledBy offset: CGFloat = 0,
        typing: String? = nil,
        @ViewBuilder _ content: @escaping () -> Content
    ) async throws {
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, look: look, takesClicks: true
        ) { _ in
            AnyView(
                content().frame(width: size.width, height: size.height, alignment: .top).background(.background))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(900))
        if offset > 0, let scroll = host.views(NSScrollView.self).max(by: { $0.frame.height < $1.frame.height }) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await host.settle(.milliseconds(400))
        }
        if let typing {
            let field = try #require(
                host.views(NSTextField.self).first { $0.placeholderString?.hasPrefix("Add a person") == true })
            #expect(host.window.makeFirstResponder(field))
            (field.currentEditor() as? NSTextView)?.insertText(
                typing, replacementRange: NSRange(location: 0, length: 0))
            try await host.settle(.seconds(1))
        }
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private static let names = ["Sookie St. James", "Michel Gerard", "Luke Danes", "Rory", "Jackson Belleville"]

    /// Five people, four times on two days, and some answers.
    private func proposal(_ fixture: BookingFixture) throws -> MeetingProposal {
        var proposal = try BookingFixture.recordedProposal()
        proposal.title = "Menu tasting"
        proposal.description = "Six courses. Say if you eat no fish.\nhttps://example.invalid/menu"
        proposal.location = "Kitchen, Dragonfly Inn"
        proposal.duration = 60
        proposal.participants = Self.names.enumerated().map { index, name in
            var person = MeetingProposal.Participant(
                name: name, address: "\(name.prefix(4).lowercased())@example.invalid",
                attendance: index == 3 ? .optional : .required, realm: .external)
            person.id = index + 1
            person.status = index < 3 ? .responded : .pending
            return person
        }
        proposal.dates = try ["2027-01-15 11:00", "2027-01-15 15:00", "2027-01-16 10:00", "2027-01-16 13:00"]
            .enumerated().map { index, text in
                var date = MeetingProposal.ProposedDate(date: try fixture.date(text))
                date.id = index + 1
                return date
            }
        let votes: [[String]] = [["Y", "Y", "N", "M"], ["N", "Y", "Y", "Y"], ["Y", "M", "N", "Y"]]
        let json = votes.enumerated().flatMap { person, row in
            row.enumerated().map { #"{"participant":\#(person + 1),"date":\#($0 + 1),"vote":"\#($1)"}"# }
        }
        var fields = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(proposal)) as? [String: Any])
        fields["votes"] = try JSONSerialization.jsonObject(with: Data("[\(json.joined(separator: ","))]".utf8))
        return try JSONDecoder().decode(
            MeetingProposal.self, from: try JSONSerialization.data(withJSONObject: fields))
    }

    private func configs() throws -> [AppointmentConfig] {
        let recorded = try BookingFixture.recordedConfig()
        return ["Kitchen tour", "Wedding talk, with a very long name that has to end somewhere"].enumerated().map {
            var settings = recorded.settings
            settings.name = $1
            settings.targetCalendarUri = "Dragonfly Inn"
            return AppointmentConfig(id: $0 + 1, token: "t\($0)", totalLength: 0, settings: settings)
        }
    }

    @Test func sidebar() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await BookingFixture()
            let size = CGSize(width: 260, height: 760)
            try await save("sidebar-empty\(suffix)", look, size: size) {
                CalendarSidebar(shell: fixture.shell, view: fixture.shell.view)
            }
            try await fixture.set(try configs())
            var answered = try BookingFixture.recordedProposal()
            answered.title = "Supplier meeting"
            answered.id = 4
            try await fixture.set([try proposal(fixture), answered])
            try await save("sidebar\(suffix)", look, size: size) {
                CalendarSidebar(shell: fixture.shell, view: fixture.shell.view)
            }
            guard suffix.isEmpty else { continue }
            let without = try await BookingFixture(hasAddress: false)
            try await save("sidebar-no-address", look, size: size) {
                CalendarSidebar(shell: without.shell, view: without.shell.view)
            }
        }
    }

    @Test func appointments() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await BookingFixture(capabilities: #"{"spreed":{}}"#)
            try await fixture.set(try configs())
            let size = AppointmentFormView.size
            func picture(_ name: String, _ form: AppointmentFormModel, by offset: CGFloat = 0) async throws {
                try await save("appointment-\(name)\(suffix)", look, size: size, scrolledBy: offset) {
                    AppointmentFormView(center: fixture.center, model: form)
                }
            }
            let new = try await fixture.appointment()
            try await picture("new", new)
            new.draft.name = "Kitchen tour"
            new.draft.busyURIs = ["Personal", "Kitchen"]
            new.draft.hours.add(to: .monday)
            if let id = new.draft.hours.stretches(.wednesday).first?.id {
                new.draft.hours.change(id, on: .wednesday) { $0.setEnd(480) }
            }
            new.draft.firstDay = Int(try fixture.date("2027-02-01").timeIntervalSince1970)
            new.draft.lastDay = Int(try fixture.date("2027-03-01").timeIntervalSince1970)
            try await picture("hours", new, by: 480)
            new.question = .discard
            try await picture("discard", new)
            fixture.center.discard()
            let edit = try await fixture.appointment(.existing(try configs()[0]))
            fixture.refusal = .rateLimited(retryAfter: .seconds(1_200))
            edit.draft.notes = "We walk through the kitchen and the cellar.\nWear shoes that may get wet."
            await edit.save()
            try await picture("limit-reached", edit)
            fixture.refusal = nil
            edit.question = .delete
            try await picture("delete", edit)
            edit.question = nil
            await edit.save()
            try await picture("saved", edit)
        }
        let fixture = try await BookingFixture()
        fixture.isOffline = true
        let form = try await fixture.appointment(.existing(try configs()[0]))
        try await save("appointment-offline", .init(), size: AppointmentFormView.size) {
            AppointmentFormView(center: fixture.center, model: form)
        }
    }

    @Test func proposals() async throws {
        for (suffix, look) in Self.looks {
            let fixture = try await BookingFixture()
            try await fixture.mirror.add(
                "a",
                ["SUMMARY:Supplier meeting", "DTSTART:20270115T080000Z", "DTEND:20270115T093000Z"], to: fixture.home)
            func form(_ name: String, _ model: ProposalFormModel) async throws {
                try await save("proposal-\(name)\(suffix)", look, size: ProposalSheet.formSize) {
                    ProposalSheet(center: fixture.center, model: model)
                }
            }
            func answers(_ name: String, _ model: ProposalFormModel) async throws {
                try await save("proposal-\(name)\(suffix)", look, size: ProposalSheet.answersSize) {
                    ProposalSheet(center: fixture.center, model: model)
                }
            }
            let new = try await fixture.proposal()
            try await form("new", new)
            let proposal = try proposal(fixture)
            try await fixture.set([proposal])
            let edit = try await fixture.proposal(proposal)
            edit.addTime(try fixture.date("2027-01-13 10:00"))
            edit.draft.title = "Menu tasting, second try"
            // Sookie has other things, Michel nothing, nobody knows Luke, Rory said maybe once, and Jackson is
            // still being asked about.
            try await fixture.busy(
                "sook@example.invalid",
                [
                    ("2027-01-15 10:30", "2027-01-15 11:45", .busy),
                    ("2027-01-12 08:00", "2027-01-12 18:00", .unavailable),
                    ("2027-01-14 14:00", "2027-01-14 15:30", .busy),
                ], for: edit)
            try await fixture.busy("mich@example.invalid", [], for: edit)
            try await fixture.busy("luke@example.invalid", nil, for: edit)
            try await fixture.busy(
                "rory@example.invalid", [("2027-01-14 14:30", "2027-01-14 16:00", .tentative)], for: edit)
            try await form("form", edit)
            try await fixture.busy("jack@example.invalid", nil, for: edit)
            try await save("proposal-times\(suffix)", look, size: ProposalSheet.formSize, scrolledBy: 420) {
                ProposalSheet(center: fixture.center, model: edit)
            }
            fixture.center.discard()
            let search = try await fixture.proposal()
            try await fixture.answer(
                .principalSearch, "so",
                [
                    FoundPrincipal(userId: "sol", name: "Sol Weisz", email: "sol@example.invalid"),
                    FoundPrincipal(userId: "soren", name: "Soren Lind", email: nil),
                ])
            try await save("proposal-search\(suffix)", look, size: ProposalSheet.formSize, typing: "so") {
                ProposalSheet(center: fixture.center, model: search)
            }

            let reading = try await fixture.proposal(proposal, page: .answers)
            try await answers("answers", reading)
            reading.question = .meeting(proposal.dates[1])
            try await answers("meeting", reading)
            reading.question = .delete
            try await answers("delete", reading)
            guard suffix.isEmpty else { continue }
            reading.question = nil
            fixture.isOffline = true
            try await answers("answers-offline", reading)
            reading.edit()
            try await form("form-offline", reading)
        }
    }

    @Test func inTheWindow() async throws {
        for (suffix, look) in Self.looks {
            let mirror = try await ShellMirror.seed()
            let host = try ShellHost(mirror, look: look)
            defer { host.close() }
            let shell = host.session.calendar
            var services = BookingServices(shell: shell)
            services.refresh = { _, _ in true }
            let center = BookingCenter(services: services) { $0 === shell.view }
            shell.booking = center
            let login = try #require(try await mirror.store.logins().first?.id)
            try await mirror.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: login, serverVersion: "36.0.0", apps: ["calendar"], checkedAt: 0))
            #expect(await waitUntil { center.offersAnything })
            shell.view.show(.week)
            host.session.navigation.setShowingCalendar(true)
            try await host.settle(.seconds(1))
            try #require(try host.image().representation(using: .png, properties: [:]))
                .write(to: folder.appending(path: "window\(suffix).png"))
        }
    }
}
