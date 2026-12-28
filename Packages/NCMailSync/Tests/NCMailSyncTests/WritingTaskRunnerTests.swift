// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Testing

@testable import NCMailSync

@Suite("Writing task runner (ADR-0255)")
struct WritingTaskRunnerTests {
    static let root = "/ocs/v2.php/taskprocessing"
    static let schedule = RequestMatcher.path("\(root)/schedule")
    static let list = RequestMatcher.path("\(root)/tasks/app/mail")
    /// The recorded task's id.
    static let poll = request("GET", "/task/127")
    static let delete = request("DELETE", "/task/127")
    static let cancel = request("POST", "/tasks/127/cancel")

    static func request(_ method: String, _ path: String) -> RequestMatcher {
        RequestMatcher("\(method) \(path)") { $0.httpMethod == method && $0.url?.path == root + path }
    }

    struct Fixture {
        let store: MailStore
        let loginId: Int64
        let draftId: Int64
        let transport: FakeTransport

        func runner(_ transport: (any MailTransport)? = nil) throws -> WritingTaskRunner {
            WritingTaskRunner(
                store: store, client: try ServerStateTest.client(transport ?? self.transport), loginId: loginId,
                pause: { _ in await Task.yield() })
        }

        func count(_ matcher: RequestMatcher) async -> Int {
            await transport.requests.count { matcher.matches($0) }
        }

        func submit(_ runner: WritingTaskRunner) async throws -> Int64 {
            try await runner.submit(
                WritingCall(action: .rewrite, typeId: "core:text2text:reformulation", input: ["input": "My draft"]),
                source: .init(text: "My draft", range: NSRange(location: 3, length: 8)), draftId: draftId)
        }

        func row(_ id: Int64) async throws -> WritingTaskRecord? { try await store.writingTask(id: id) }

        /// The server takes the task, works on it for one poll, and finishes it.
        func stubSuccess() async throws {
            await transport.stub(WritingTaskRunnerTests.schedule, with: try .fixture("taskprocessing-scheduled.json"))
            await transport.stubSequence(
                WritingTaskRunnerTests.poll,
                [try .fixture("taskprocessing-scheduled.json"), try .fixture("taskprocessing-successful.json")])
            try await stubEnd()
        }

        func stubEnd() async throws {
            await transport.stub(WritingTaskRunnerTests.delete, with: try .fixture("taskprocessing-deleted.json"))
            await transport.stub(WritingTaskRunnerTests.cancel, with: try .fixture("taskprocessing-cancelled.json"))
        }
    }

    static func fixture() async throws -> Fixture {
        let store = try MailStore.inMemory()
        let accountId = try await MirrorTest.mirroredAccount(store)
        let loginId = try #require(try await store.ensureLogin(MirrorTest.identity).id)
        let draft = try await store.insert(draft: DraftRecord(accountId: accountId, createdAt: 1, updatedAt: 1))
        return Fixture(
            store: store, loginId: loginId, draftId: try #require(draft.id), transport: FakeTransport())
    }

    @Test("a task is sent once, its result stored, and the server's copy deleted")
    func success() async throws {
        let f = try await Self.fixture()
        try await f.stubSuccess()
        let runner = try f.runner()
        let id = try await f.submit(runner)
        await runner.settle()

        let row = try #require(try await f.row(id))
        #expect(row.state == .ready)
        #expect(row.output == "Hello from the fixture recorder.")
        #expect(row.remoteState == .none)
        #expect(await f.count(Self.schedule) == 1)
        #expect(await f.count(Self.delete) == 1)
        #expect(await f.count(Self.cancel) == 0)
        let body = try #require(await f.transport.requests.first?.httpBody)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["input"] as? [String: String] == ["input": "My draft"])
        #expect(sent["customId"] as? String == row.customId)

        await runner.dismiss(id)
        await runner.settle()
        #expect(try await f.row(id) == nil)
        #expect(await f.count(Self.delete) == 1)
    }

    @Test("offline, nothing is sent and the row says so")
    func offline() async throws {
        let f = try await Self.fixture()
        let runner = try f.runner()
        await runner.apply(conditions: MirrorConditions(isOffline: true))
        let id = try await f.submit(runner)
        await runner.settle()
        #expect(try await f.row(id)?.error == WritingTaskError.offline.rawValue)
        #expect(await f.transport.sendCount == 0)
    }

    @Test(
        "a refused task fails with its reason and leaves nothing to delete",
        arguments: [(429, WritingTaskError.rateLimited), (412, .unavailable), (400, .failed)])
    func refused(status: Int, reason: WritingTaskError) async throws {
        let f = try await Self.fixture()
        await f.transport.stub(
            Self.schedule, with: try .fixture("taskprocessing-type-unavailable.json", status: status))
        let runner = try f.runner()
        let id = try await f.submit(runner)
        await runner.settle()
        let row = try #require(try await f.row(id))
        #expect(row.state == .failed)
        #expect(row.error == reason.rawValue)
        #expect(row.remoteState == .none)
        #expect(await f.transport.sendCount == 1)
    }

    @Test("cancelled on the server is a failure of its own")
    func cancelledOnTheServer() async throws {
        let f = try await Self.fixture()
        await f.transport.stub(Self.schedule, with: try .fixture("taskprocessing-scheduled.json"))
        await f.transport.stub(Self.poll, with: try .fixture("taskprocessing-cancelled.json"))
        try await f.stubEnd()
        let runner = try f.runner()
        let id = try await f.submit(runner)
        await runner.settle()
        #expect(try await f.row(id)?.error == WritingTaskError.cancelled.rawValue)
        #expect(await f.count(Self.delete) == 1)
    }

    @Test("a lost schedule answer is looked up, never sent again")
    func lostAnswer() async throws {
        let f = try await Self.fixture()
        await f.transport.fail(Self.schedule, times: 1, then: .status(500))
        // The recorded list names another custom id: this server never got the task.
        await f.transport.stub(Self.list, with: try .fixture("taskprocessing-by-custom-id.json"))
        let runner = try f.runner()
        let id = try await f.submit(runner)
        await runner.settle()
        #expect(try await f.row(id)?.error == WritingTaskError.offline.rawValue)
        #expect(try await f.row(id)?.remoteState == WritingTaskRecord.RemoteState.none)
        #expect(await f.count(Self.schedule) == 1)

        // Here it did, and the next run picks the task up.
        var row = try #require(try await f.row(id))
        row.customId = "fixture-writing"
        let lost = try #require(try await f.store.insert(writingTask: Self.pending(row)).id)
        try await f.store.setWritingTaskRemote(id: lost, .unconfirmed)
        await f.transport.stub(Self.poll, with: try .fixture("taskprocessing-successful.json"))
        try await f.stubEnd()
        let next = try f.runner()
        await next.start()
        await next.settle()
        #expect(try await f.row(lost)?.state == .ready)
        #expect(await f.count(Self.schedule) == 1)
        #expect(await f.count(Self.delete) == 1)
    }

    static func pending(_ row: WritingTaskRecord) -> WritingTaskRecord {
        var row = row
        row.state = .pending
        row.error = nil
        return row
    }

    @Test("cancelling while the text is being sent still deletes it from the server")
    func dismissedWhileSending() async throws {
        let f = try await Self.fixture()
        try await f.stubSuccess()
        let gate = GatedTransport(inner: f.transport, holding: Self.schedule)
        let runner = try f.runner(gate)
        let id = try await f.submit(runner)
        await gate.waitForHeld()
        await runner.dismiss(id)
        #expect(try await f.row(id)?.sourceText.isEmpty == true)
        #expect(try await f.row(id)?.inputJSON == "{}")
        await gate.open()
        await runner.settle()
        #expect(try await f.row(id) == nil)
        #expect(await f.count(Self.poll) == 0)
        #expect(await f.count(Self.cancel) == 1)
        #expect(await f.count(Self.delete) == 1)
    }

    @Test("a pending task waits out a disconnection and a relaunch")
    func resumes() async throws {
        let f = try await Self.fixture()
        try await f.stubSuccess()
        let row = WritingTaskRecord(
            loginId: f.loginId, draftId: f.draftId, action: "rewrite", typeId: "t", inputJSON: "{}", sourceText: "x",
            customId: "c", createdAt: 1)
        let id = try #require(try await f.store.insert(writingTask: row).id)
        try await f.store.setWritingTaskRemote(id: id, .scheduled, remoteId: 127)

        let runner = try f.runner()
        await runner.apply(conditions: MirrorConditions(isOffline: true))
        await runner.start()
        await runner.settle()
        #expect(try await f.row(id)?.state == .pending)
        #expect(await f.transport.sendCount == 0)

        await runner.apply(conditions: MirrorConditions())
        await runner.settle()
        #expect(try await f.row(id)?.state == .ready)
        #expect(await f.count(Self.schedule) == 0)
    }

    @Test("a task whose draft is gone is cancelled and deleted at the next start")
    func orphan() async throws {
        let f = try await Self.fixture()
        try await f.stubSuccess()
        let row = WritingTaskRecord(
            loginId: f.loginId, draftId: f.draftId, action: "rewrite", typeId: "t", inputJSON: "{}", sourceText: "x",
            customId: "c", createdAt: 1)
        let id = try #require(try await f.store.insert(writingTask: row).id)
        try await f.store.setWritingTaskRemote(id: id, .scheduled, remoteId: 127)
        try await f.store.deleteDraft(id: f.draftId)

        let runner = try f.runner()
        await runner.start()
        await runner.settle()
        #expect(try await f.row(id) == nil)
        #expect(await f.count(Self.delete) == 1)
    }

    @Test("a deletion that fails is repeated at the next start")
    func deletionIsRepeated() async throws {
        let f = try await Self.fixture()
        await f.transport.fail(Self.delete, times: 1, then: try .fixture("taskprocessing-deleted.json"))
        try await f.stubSuccess()
        let runner = try f.runner()
        let id = try await f.submit(runner)
        await runner.settle()
        #expect(try await f.row(id)?.state == .ready)
        #expect(try await f.row(id)?.remoteState == .scheduled)

        let next = try f.runner()
        await next.start()
        await next.settle()
        #expect(try await f.row(id)?.remoteState == WritingTaskRecord.RemoteState.none)
        #expect(try await f.row(id)?.output != nil)
    }

    @Test("Retry sends the same text as a new task")
    func retry() async throws {
        let f = try await Self.fixture()
        try await f.stubSuccess()
        let runner = try f.runner()
        let id = try await f.submit(runner)
        await runner.settle()
        let copy = try #require(try await runner.retry(id))
        await runner.settle()
        #expect(try await f.row(id) == nil)
        let row = try #require(try await f.row(copy))
        #expect(row.state == .ready)
        #expect(row.sourceText == "My draft")
        #expect(row.sourceLocation == 3)
        #expect(await f.count(Self.schedule) == 2)
    }
}
