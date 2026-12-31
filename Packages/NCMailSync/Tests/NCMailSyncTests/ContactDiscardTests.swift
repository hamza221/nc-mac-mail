// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Testing

@testable import NCMailSync

/// **Discard** while a request is out (WS-69): every order of changes of one contact, with something added
/// meanwhile, for each thing that then waits, and for each way the request can end.
@Suite("Discarding contact writes while one is being sent")
struct ContactDiscardTests {
    private typealias Harness = ContactWriteHarness

    enum Step: CaseIterable { case edit, moveToWork, moveBack, unstar, delete }

    /// What becomes of the request that is out.
    enum Answer: CaseIterable { case arrives, isLost, isRefused }

    /// The contact as somebody sees it.
    private struct Seen: Equatable {
        var href: String
        var note: String
        var isFavorite: Bool
    }

    private static func note(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("NOTE:") }.map(String.init) ?? ""
    }

    private func seen(_ f: ContactWriteHarness) async throws -> [Seen] {
        var all: [Seen] = []
        for book in [f.personal, f.work] {
            all += try await f.store.contacts(addressBookId: book)
                .map { Seen(href: $0.href, note: Self.note($0.vcard), isFavorite: $0.isFavorite) }
        }
        return all
    }

    private func take(_ step: Step, _ index: Int, in f: ContactWriteHarness, _ id: Int64) async throws {
        guard let contact = try await f.store.contact(id: id) else { return }
        switch step {
        case .edit: try await f.edit(id, note: "edit \(index)")
        case .moveToWork: try await f.contacts.move([id], to: f.work)
        case .moveBack: try await f.contacts.move([id], to: f.personal)
        case .unstar:
            try await f.queue.perform(
                .contactFavorite(
                    ContactWriteHandler.favoritePayload(loginId: f.loginId, contact: contact, favorite: false)),
                loginId: f.loginId)
        case .delete: try await f.delete(id)
        }
    }

    private func check(
        _ before: [Step], then after: Step?, discarding target: Int, _ answer: Answer
    ) async throws -> Bool {
        let name: Comment = "\(before), then \(after.map { "\($0)" } ?? "nothing"), discarding \(target), \(answer)"
        let f = try await Harness()
        let id = try await f.seed()
        let original = try await seen(f)
        for (index, step) in before.enumerated() { try await take(step, index, in: f, id) }
        // There and back again is nothing to send.
        let isSomething = try await OperationCollapse.collapse(f.rows()).contains { item in
            item.kind != .contactMove || item.payload.dav?.destinationHref != item.payload.dav?.href
        }
        guard isSomething else { return false }

        let methods = ["PUT", "MOVE", "DELETE", "PROPPATCH"]
        for method in methods {
            switch answer {
            case .arrives: break
            case .isLost: await f.server.loseAnswer(to: method)
            case .isRefused: await f.server.refuse(method, with: 500)
            }
        }
        async let reached: Void = f.server.hold("write")
        await f.server.waitUntilHolding()
        async let drained: Void = f.drainer.drain()
        await reached
        if let after { try await take(after, 9, in: f, id) }

        let rows = try await f.rows()
        let work = OperationCollapse.collapse(rows)
        let hasTarget = target < work.count
        if hasTarget {
            let item = work[target]
            let out = Set(rows.filter { $0.state == .inFlight }.compactMap(\.id))
            #expect(!out.isEmpty, name)
            let shown = try await seen(f)
            await f.drainer.discard(operationId: item.id)
            let now = try await seen(f)
            if out.isDisjoint(with: item.absorbedIds) {
                // Only that one is taken back.
                let left = Set(try await f.rows().compactMap(\.id))
                #expect(left.isDisjoint(with: item.absorbedIds), name)
                #expect(now.count == 1, name)
                switch item.kind {
                case .contactPut: #expect(now.first?.note == original.first?.note, name)
                case .contactMove: #expect(now.first?.href == original.first?.href, name)
                case .contactFavorite: #expect(now.first?.isFavorite == true, name)
                default: break
                }
            } else {
                // The server may be doing it this moment.
                #expect(now == shown, name)
            }
        }
        let promised = try await seen(f)
        await f.server.release()
        await drained
        for method in methods { await f.server.accept(method) }
        for _ in 0..<8 {
            f.clock.advance(by: 100_000)
            await f.drainer.drain()
        }

        #expect(try await f.problems().isEmpty, name)
        #expect(try await f.rows().isEmpty, name)
        #expect(try await seen(f) == promised, name)
        let held = await f.server.cards.map {
            Seen(href: $0.key, note: Self.note($0.value.text), isFavorite: $0.value.isFavorite)
        }
        #expect(held == promised, name)
        _ = try await f.sync.runPass()
        #expect(try await seen(f) == promised, name)
        return hasTarget
    }

    @Test(arguments: Answer.allCases)
    func whatIsOnTheScreenAfterADiscardIsWhatTheServerGets(_ answer: Answer) async throws {
        let one = Step.allCases.map { [$0] }
        let two = Step.allCases.flatMap { first in Step.allCases.map { [first, $0] } }
        var checked = 0
        for before in one + two where !before.dropLast().contains(.delete) && before.first != .moveBack {
            for after in [nil] + Step.allCases.map(Optional.some) where before.last != .delete || after == nil {
                var target = 0
                while try await check(before, then: after, discarding: target, answer) {
                    target += 1
                    checked += 1
                }
            }
        }
        #expect(checked > 100)
    }
}
