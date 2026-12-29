// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

/// Renaming a group of 200 in a big address book, with the real window open: how long it takes
/// until everything is queued, and how long the main thread is away meanwhile.
///
/// ```
/// TEST_RUNNER_NCM_CONTACT_GROUPS_TIMING=1 xcodebuild … -only-testing:NextcloudMailTests/ContactGroupsTimingTests
/// ```
@Suite(
    "Contact groups: timing", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_CONTACT_GROUPS_TIMING"] != nil))
@MainActor
struct ContactGroupsTimingTests {
    @Test(arguments: [500, 5_000])
    func renameTwoHundred(people count: Int) async throws {
        let people = (0..<count).map { index in
            ContactGroupsFixture.Person(
                name: "Person\(index) Family\(index % 97)",
                lines: ["EMAIL:p\(index)@example.invalid", "TEL:+1 860 555 \(index)"]
                    + (index.isMultiple(of: 10)
                        ? ["PHOTO;ENCODING=b;TYPE=JPEG:" + String(repeating: "A", count: 20_000)] : []),
                groups: index < 200 ? "Band" : index.isMultiple(of: 3) ? "Friends" : nil)
        }
        let fixture = try await ContactGroupsFixture(people)
        let host = try await fixture.host(.group("Band"))
        defer { host.close() }
        #expect(await waitUntil { fixture.model.members(of: "Band").count == 200 })
        try await host.settle(.seconds(1))

        // Not the continuous clock, which also counts while the Mac sleeps.
        let clock = SuspendingClock()
        var gaps: [Duration] = []
        let heart = Task { @MainActor in
            var last = clock.now
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                gaps.append(clock.now - last)
                last = clock.now
            }
        }
        let revision = fixture.model.revision
        let started = clock.now
        await fixture.browser.renameGroup(
            "Band", to: "Hep Alien", sessionId: fixture.sessionId, navigation: host.session.navigation)
        let queued = clock.now - started
        #expect(await waitUntil { fixture.model.members(of: "Hep Alien").count == 200 })
        let shown = clock.now - started
        try await host.settle(.milliseconds(500))
        heart.cancel()
        let worst = gaps.max() ?? .zero
        let long = gaps.filter { $0 > .milliseconds(100) }.count
        FileHandle.standardError.write(
            Data(
                "  [measured] WS-64 rename of 200 among \(count): queued in \(queued), all shown after \(shown), longest the main actor was away \(worst), \(long) times over 100 ms, list redrawn \(fixture.model.revision - revision) times\n"
                    .utf8))
        #expect(try await fixture.queue.pendingDAVWrites(loginId: fixture.loginId).count == 200)
    }
}
