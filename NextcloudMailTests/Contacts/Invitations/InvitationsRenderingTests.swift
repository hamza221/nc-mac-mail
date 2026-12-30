// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailNet
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_INVITATIONS_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/InvitationsRenderingTests
/// ```
///
/// The files go to `ncmail-invitations` in the sandbox's temporary directory.
@Suite(
    "External invitations: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_INVITATIONS_RENDER"] != nil))
@MainActor
struct InvitationsRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-invitations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save(_ host: ShellHost, _ name: String) throws {
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private func save(
        _ name: String, _ look: ShellHost.Look, size: CGSize, pressing button: String? = nil, _ content: some View
    ) async throws {
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, look: look, takesClicks: true
        ) { _ in
            AnyView(content.frame(width: size.width, height: size.height, alignment: .top).background(.background))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(600))
        if let button {
            try host.pressButton(button)
            try await host.settle(.milliseconds(800))
        }
        try save(host, name)
    }

    @Test func window() async throws {
        for (suffix, look) in Self.looks {
            let f = try await InvitationsFixture()
            try await f.keepOpen()
            let host = try ShellHost(f.mirror, look: look)
            defer { host.close() }
            host.session.navigation.select(.contacts(sessionId: f.sessionId, scope: .invitations))
            try await host.settle(.milliseconds(1_000))
            let model = InvitationsModels.model(f.sessionId, session: host.session)
            try save(host, "window-none-selected\(suffix)")
            model.selection = "a"
            try await host.settle(.milliseconds(600))
            try save(host, "window-sent\(suffix)")
            model.selection = "b"
            model.accepted = .init(server: "stars.example.org", contactUID: nil)
            try await host.settle(.milliseconds(600))
            try save(host, "window-link-only-accepted\(suffix)")
            try await f.addContact(uid: "ws68-card", name: "Lane Kim")
            model.accepted = .init(server: "stars.example.org", contactUID: "ws68-card")
            try await host.settle(.milliseconds(800))
            try save(host, "window-contact-arrived\(suffix)")
            try await f.keep(#"{"status":"ready","data":[]}"#)
            model.accepted = nil
            try await host.settle(.milliseconds(600))
            try save(host, "window-gone\(suffix)")
        }
    }

    @Test func detail() async throws {
        let size = CGSize(width: 460, height: 380)
        for (suffix, look) in Self.looks {
            let f = try await InvitationsFixture()
            await f.load()
            let sent = try #require(f.model.invitations.first { $0.email != nil })
            try await save("copied\(suffix)", look, size: size, pressing: "Copy link", detail(f, sent))
            await f.server.answer("PATCH resend", "invitation-no-address-ws68.json", status: 422)
            try await save("refused\(suffix)", look, size: size, pressing: "Resend email", detail(f, sent))
        }
    }

    private func detail(_ f: InvitationsFixture, _ invitation: OpenInvitation) -> InvitationDetail {
        InvitationDetail(
            model: f.model, invitation: invitation, pasteboard: NSPasteboard(name: NSPasteboard.Name("ws68-render")))
    }

    @Test func sheets() async throws {
        let size = CGSize(width: 440, height: 440)
        for (suffix, look) in Self.looks {
            let f = try await InvitationsFixture()
            await f.load()
            let linkOnly = try #require(f.model.invitations.first { $0.email == nil })
            try await save("invite\(suffix)", look, size: size, InviteSheet(model: f.model, invitation: nil))
            try await save("send\(suffix)", look, size: size, InviteSheet(model: f.model, invitation: linkOnly))
            try await save(
                "email-preview\(suffix)", look, size: size, pressing: "Email preview",
                InvitationEmailPreview(model: f.model, address: "lane@example.org", message: "Shall we share?"))
            await f.server.answer("POST invitations", "invitation-address-required-ws68.json", status: 400)
            try await save(
                "invite-refused\(suffix)", look, size: size, pressing: "Create invitation",
                InviteSheet(model: f.model, invitation: nil))

            try await save("accept\(suffix)", look, size: size, AcceptInvitationSheet(model: f.model))
            try await save(
                "accept-malformed\(suffix)", look, size: size, pressing: "Continue",
                AcceptInvitationSheet(model: f.model, pasted: "https://cloud.example.org/"))
            let code = "\(InvitationServer.firstToken)@stars.example.org"
            try await save(
                "accept-confirm\(suffix)", look, size: size, pressing: "Continue",
                AcceptInvitationSheet(model: f.model, pasted: code))
            await f.server.answer("PATCH accept", "invitation-unknown-ws68.json", status: 400)
            try await save(
                "accept-refused\(suffix)", look, size: size, pressing: "Accept",
                AcceptInvitationSheet(
                    model: f.model, pasted: code, invitation: InvitationReference(pasted: code)))
        }
    }
}
