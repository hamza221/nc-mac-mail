// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailTestSupport
import Synchronization
import Testing

@testable import NCMailSync

/// Both lists and every command against what the server really answered (WS-46's recordings).
@Suite("BookingSync")
struct BookingSyncTests {
    /// Time that only a test moves, and what the actor told the others.
    private actor Around {
        private(set) var calendarWakes = 0
        private(set) var refusals: [ServerFeature] = []
        var snapshot: ServerSnapshot?

        init(_ snapshot: ServerSnapshot?) { self.snapshot = snapshot }

        func wake() { calendarWakes += 1 }
        func refuse(_ feature: ServerFeature) { refusals.append(feature) }
        func set(_ new: ServerSnapshot?) { snapshot = new }
    }

    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
        func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
        var now: Date { time.withLock { $0 } }
    }

    private let base: ContactsHarness
    private let around: Around
    private let clock = Clock()
    private let sync: BookingSync

    private static let appointments: RequestMatcher = .method("GET") && .pathSuffix("/appointment_configs")
    private static let newAppointment: RequestMatcher = .method("POST") && .pathSuffix("/appointment_configs")
    private static let proposals: RequestMatcher = .pathSuffix("/proposal/list")

    private static func snapshot(
        _ version: ServerVersion = ServerVersion(36), apps: Set<String> = ["calendar"], capabilities: String = "{}"
    ) throws -> ServerSnapshot {
        try #require(
            ServerSnapshot(
                serverVersion: version.description, apps: Array(apps), capabilitiesJSON: capabilities,
                refusedFeatures: [], checkedAt: .distantPast))
    }

    init() async throws {
        base = try await ContactsHarness()
        let around = Around(try Self.snapshot())
        self.around = around
        let server = try #require(URL(string: "https://cloud.example.com"))
        sync = BookingSync(
            store: base.store,
            client: MailClient(
                server: server, credentials: BasicCredentials(loginName: "user", appPassword: "secret"),
                transport: base.transport, retryPolicy: .none, clientVersion: "test"),
            server: server, loginId: base.loginId,
            snapshot: { await around.snapshot },
            refused: { error, feature in
                if ServerFeatureCheck.isMissingRoute(error) { await around.refuse(feature) }
            },
            calendarsChanged: { await around.wake() },
            now: { [clock] in clock.now })
    }

    private func row(_ list: BookingList) async throws -> ServerResultRecord? {
        try await base.store.serverResult(kind: list.kind, key: BookingList.key, loginId: base.loginId)
    }

    private func configs() async throws -> BookingAnswer<AppointmentConfig> {
        BookingAnswer(try await row(.appointments))
    }

    private func stored() async throws -> BookingAnswer<MeetingProposal> {
        BookingAnswer(try await row(.proposals))
    }

    private func sent() async throws -> [String: AnyJSON] {
        let body = try #require(await base.transport.requests.last?.httpBody)
        return try #require(try JSONDecoder().decode(AnyJSON.self, from: body).objectValue)
    }

    private func recorded<Value: Decodable>(_ type: Value.Type, _ name: String) throws -> Value {
        try FixtureBytes.decode(type, from: name)
    }

    // MARK: - Reading

    @Test func aListIsARowThatReadsBackAsItCame() async throws {
        #expect(try await configs() == .waiting)
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        await base.transport.stub(Self.proposals, with: try .fixture("proposals-ws46.json"))
        #expect(await sync.refresh(.appointments))
        #expect(await sync.refresh(.proposals))
        let config = try recorded(JSONEnvelope<[AppointmentConfig]>.self, "appointments-ws46.json").data
        #expect(try await configs().items?.map(\.token) == config.map(\.token))
        #expect(try await configs().items?.first?.settings.availability == config.first?.settings.availability)
        #expect(try await configs().items?.first?.totalLength == 2_100)
        // Votes are not in what is sent, and have to be in what is kept.
        let proposals = try recorded([MeetingProposal].self, "proposals-ws46.json")
        #expect(try await stored() == .items(proposals))
        #expect(try await stored().items?.first?.votes.count == 2)
        // The people's voting links are nobody's business here.
        #expect(String(decoding: try FixtureBytes.data("proposals-ws46.json"), as: UTF8.self).contains("token"))
        #expect(try await row(.proposals)?.payloadJSON.contains("token") == false)
    }

    @Test func openingTwiceInTenSecondsAsksOnce() async throws {
        await base.transport.stub(Self.proposals, with: try .fixture("proposals-ws46.json"))
        #expect(await sync.refresh(.proposals))
        #expect(await !sync.refresh(.proposals))
        clock.advance(BookingSync.minimumInterval)
        #expect(await sync.refresh(.proposals))
        #expect(await base.transport.sendCount == 2)
    }

    @Test func atTheLimitTheListStaysAndIsNotAskedForUntilTheWindowEnds() async throws {
        await base.transport.stubSequence(
            Self.proposals,
            [try .fixture("proposals-ws46.json"), .recordedLimit(), try .fixture("proposals-ws46.json")])
        #expect(await sync.refresh(.proposals))
        clock.advance(BookingSync.minimumInterval)
        #expect(await !sync.refresh(.proposals))
        #expect(try await stored().items?.count == 1)
        clock.advance(59)
        #expect(await !sync.refresh(.proposals))
        #expect(await base.transport.sendCount == 2)
        clock.advance(1)
        #expect(await sync.refresh(.proposals))
    }

    @Test func aFailureShowsOnlyWhereThereWasNoList() async throws {
        await base.transport.stubSequence(
            Self.appointments, [.status(500), try .fixture("appointments-ws46.json"), .status(500)])
        #expect(await !sync.refresh(.appointments))
        #expect(try await configs() == .failed)
        clock.advance(60)
        #expect(await sync.refresh(.appointments))
        clock.advance(60)
        #expect(await !sync.refresh(.appointments))
        #expect(try await configs().items?.count == 1)
        #expect(await around.refusals.isEmpty)
    }

    @Test func aMissingRouteHidesTheFeature() async throws {
        await base.transport.stub(Self.proposals, with: .status(404))
        #expect(await !sync.refresh(.proposals))
        #expect(await around.refusals == [.proposals])
    }

    @Test func nothingIsAskedOfAServerWithoutIt() async throws {
        await around.set(try Self.snapshot(apps: ["mail"]))
        #expect(await !sync.refresh(.appointments))
        #expect(await !sync.refresh(.proposals))
        await around.set(try Self.snapshot(ServerVersion(31)))
        #expect(await !sync.refresh(.proposals))
        await around.set(nil)
        #expect(await !sync.refresh(.appointments))
        #expect(await base.transport.sendCount == 0)
        // Appointments are older than proposals.
        await around.set(try Self.snapshot(ServerVersion(31)))
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        #expect(await sync.refresh(.appointments))
    }

    @Test func offlineTheListWaitsForTheConnection() async throws {
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        await sync.apply(conditions: MirrorConditions(isOffline: true))
        #expect(await !sync.refresh(.appointments))
        #expect(await base.transport.sendCount == 0)
        await sync.apply(conditions: MirrorConditions())
        var rows = base.store.observeServerResult(
            kind: BookingList.appointments.kind, key: BookingList.key, loginId: base.loginId
        ).makeAsyncIterator()
        while try await rows.next() ?? nil == nil {}
        #expect(try await configs().items?.count == 1)
    }

    /// The answer to a list may have been written on the server before the change it crosses.
    @Test func aListThatCrossesAChangeIsReadAgain() async throws {
        await base.transport.stubSequence(
            Self.proposals, [.json("[]"), try .fixture("proposals-ws46.json"), .json("[]")])
        await base.transport.stub(.pathSuffix("/destroy"), with: try .fixture("proposal-deleted-ws46.json"))
        #expect(await sync.refresh(.proposals))
        clock.advance(60)
        async let stalled = base.transport.stall(Self.proposals)
        async let refreshed = sync.refresh(.proposals)
        let release = await stalled
        #expect(await sync.run(.deleteProposal(id: 3)).isSuccess)
        release.resume()
        #expect(await refreshed)
        #expect(try await stored() == .items([]))
        #expect(await base.transport.sendCount == 4)
    }

    @Test func nothingIsWrittenAfterTheSignOut() async throws {
        await base.transport.stub(Self.proposals, with: try .fixture("proposals-ws46.json"))
        async let stalled = base.transport.stall(Self.proposals)
        async let refreshed = sync.refresh(.proposals)
        _ = await stalled
        await sync.stop()
        #expect(await !refreshed)
        #expect(try await row(.proposals) == nil)
        #expect(await !sync.refresh(.proposals))
    }

    // MARK: - Appointments

    private func settings() throws -> AppointmentSettings {
        try recorded(JSONEnvelope<AppointmentConfig>.self, "appointment-created-ws46.json").data.settings
    }

    @Test func aNewAppointmentIsInTheListWithoutReadingItAgain() async throws {
        await base.transport.stub(Self.appointments, with: .json(#"{"status":"success","data":[]}"#))
        await base.transport.stub(Self.newAppointment, with: try .fixture("appointment-created-ws46.json"))
        #expect(await sync.refresh(.appointments))
        let settings = try settings()
        #expect(await sync.run(.createAppointment(settings)).isSuccess)
        #expect(try await configs().items?.map(\.settings) == [settings])
        #expect(await base.transport.sendCount == 2)
        // What was recorded is what is sent, field for field.
        let sent = try await sent()
        let answer = try #require(
            try JSONDecoder().decode(AnyJSON.self, from: FixtureBytes.data("appointment-created-ws46.json"))
                .objectValue?["data"]?.objectValue)
        for (key, value) in sent { #expect(answer[key] == value, "\(key)") }
        #expect(Set(answer.keys).subtracting(sent.keys) == ["id", "token", "userId", "totalLength"])
        #expect(await around.calendarWakes == 0)
    }

    @Test func aFirstAppointmentWithoutAListReadsIt() async throws {
        await base.transport.stub(Self.newAppointment, with: try .fixture("appointment-created-ws46.json"))
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        #expect(await sync.run(.createAppointment(try settings())).isSuccess)
        // Never a list of one that pretends to be all.
        #expect(try await configs().items?.first?.settings.name == "WS46 renamed")
    }

    @Test func changingAndDeletingAnAppointment() async throws {
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        await base.transport.stub(.method("PUT"), with: try .fixture("appointment-created-ws46.json"))
        await base.transport.stub(.method("DELETE"), with: try .fixture("appointment-deleted-ws46.json"))
        #expect(await sync.refresh(.appointments))
        #expect(await sync.run(.updateAppointment(id: 2, try settings())).isSuccess)
        #expect(try await configs().items?.map(\.settings.name) == ["WS46 appointment"])
        #expect(await sync.run(.deleteAppointment(id: 2)).isSuccess)
        #expect(try await configs() == .items([]))
        #expect(await base.transport.requests.last?.url?.path().hasSuffix("/appointment_configs/2") == true)
    }

    @Test func aRefusalCarriesTheServersWordsAndChangesNothing() async throws {
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        await base.transport.stub(.method("PUT"), with: try .fixture("appointment-invalid-ws46.json", status: 422))
        #expect(await sync.refresh(.appointments))
        let before = try await row(.appointments)
        let outcome = await sync.run(.updateAppointment(id: 2, try settings()))
        #expect(outcome.serverMessage == "Length must be greater than zero")
        #expect(try await row(.appointments) == before)
    }

    @Test func theLimitOnNewAppointmentsSaysHowLong() async throws {
        await base.transport.stub(Self.newAppointment, with: .recordedLimit())
        guard case .failure(.rateLimited(let retry)) = await sync.run(.createAppointment(try settings())) else {
            Issue.record("expected a limit")
            return
        }
        #expect(retry == .seconds(1_200))
        // The reading has a limit of its own.
        await base.transport.stub(Self.appointments, with: try .fixture("appointments-ws46.json"))
        #expect(await sync.refresh(.appointments))
    }

    @Test func offlineNoCommandIsSent() async throws {
        await sync.apply(conditions: MirrorConditions(isOffline: true))
        guard case .failure(.transport) = await sync.run(.deleteAppointment(id: 1)) else {
            Issue.record("expected no connection")
            return
        }
        #expect(await base.transport.sendCount == 0)
    }

    @Test func somethingDeletedElsewhereLeavesTheListAtOnce() async throws {
        await base.transport.stubSequence(
            Self.appointments,
            [try .fixture("appointments-ws46.json"), .json(#"{"status":"success","data":[]}"#)])
        await base.transport.stub(.method("PUT"), with: .status(404))
        #expect(await sync.refresh(.appointments))
        guard case .failure(.notFound) = await sync.run(.updateAppointment(id: 2, try settings())) else {
            Issue.record("expected not found")
            return
        }
        #expect(try await configs() == .items([]))
    }

    // MARK: - Proposals

    @Test func aProposalIsMadeChangedAndDeletedInTheRow() async throws {
        await base.transport.stub(Self.proposals, with: .json("[]"))
        await base.transport.stub(.pathSuffix("/create"), with: try .fixture("proposal-created-ws46.json"))
        await base.transport.stub(.pathSuffix("/modify"), with: try .fixture("proposal-modified-ws46.json"))
        await base.transport.stub(.pathSuffix("/destroy"), with: try .fixture("proposal-deleted-ws46.json"))
        #expect(await sync.refresh(.proposals))
        let created = try recorded(MeetingProposal.self, "proposal-created-ws46.json")
        #expect(await sync.run(.createProposal(created)).isSuccess)
        #expect(try await stored() == .items([created]))
        let modified = try recorded(MeetingProposal.self, "proposal-modified-ws46.json")
        #expect(await sync.run(.modifyProposal(modified)).isSuccess)
        #expect(try await sent()["proposal"]?.objectValue?["votes"] == nil)
        #expect(try await stored() == .items([modified]))
        #expect(await sync.run(.deleteProposal(id: 3)).isSuccess)
        #expect(try await stored() == .items([]))
        #expect(await base.transport.sendCount == 4)
        // The dates are blocked in the calendar, and freed again.
        #expect(await around.calendarWakes == 3)
    }

    @Test func choosingADateEndsTheProposal() async throws {
        await base.transport.stub(Self.proposals, with: try .fixture("proposals-ws46.json"))
        await base.transport.stubSequence(
            .pathSuffix("/convert"), [.recordedLimit(), try .fixture("proposal-converted-ws46.json")])
        #expect(await sync.refresh(.proposals))
        let command = BookingCommand.convertProposal(id: 3, date: 5, timezone: "Europe/Berlin")
        guard case .failure(.rateLimited(.seconds(60)?)) = await sync.run(command) else {
            Issue.record("expected a limit")
            return
        }
        #expect(try await stored().items?.count == 1)
        #expect(await around.calendarWakes == 0)
        #expect(await sync.run(command).isSuccess)
        let sent = try await sent()
        #expect(sent["proposalId"] == .int(3) && sent["dateId"] == .int(5))
        #expect(
            sent["options"] == .object(["timezone": .string("Europe/Berlin"), "attendancePreset": .bool(true)]))
        #expect(try await stored() == .items([]))
        #expect(await around.calendarWakes == 1)
    }

    /// The dev server has no Talk, so the answer about the room is this test's own.
    @Test func aConversationIsMadeOnceAndIsTheMeetingsPlace() async throws {
        try await prepareConversation()
        await base.transport.stub(
            .pathSuffix("/sharees"),
            with: .json(
                #"{"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":{"exact":{"users":[]}}}}"#))
        await base.transport.stub(.pathSuffix("/participants"), with: .status(403))
        await base.transport.stubSequence(
            .pathSuffix("/convert"),
            [.status(500), .status(500), try .fixture("proposal-converted-ws46.json")])
        let command = Self.convert

        // Without Talk the marker stays what it says.
        #expect(await !sync.run(command).isSuccess)
        #expect(await base.transport.sendCount == 1)

        try await allowTalk()
        #expect(await !sync.run(command).isSuccess)
        #expect(await sync.run(command).isSuccess)
        #expect(
            try await sent()["options"]?.objectValue?["talkRoomUri"]
                == .string("https://cloud.example.com/index.php/call/abc"))
        let rooms = await base.transport.requests.count { $0.url?.path().hasSuffix("/room") == true }
        #expect(rooms == 1)
    }

    /// Whichever request the sign-out falls into, the ones after it are not sent.
    @Test(.timeLimit(.minutes(1)), arguments: ["/room", "/sharees", "/participants"])
    func aCommandEndsWithTheSignOut(stage: String) async throws {
        try await prepareConversation()
        try await allowTalk()
        await base.transport.stub(
            .pathSuffix("/sharees"),
            with: .json(
                #"{"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":{"exact":{"users":[]}}}}"#))
        await base.transport.stub(.pathSuffix("/participants"), with: .status(403))
        await base.transport.stub(.pathSuffix("/convert"), with: try .fixture("proposal-converted-ws46.json"))
        async let stalled = base.transport.stall(.pathSuffix(stage))
        async let outcome = sync.run(Self.convert)
        _ = await stalled
        let sent = await base.transport.sendCount
        await sync.stop()
        // Only a request that was cancelled ever comes back.
        #expect(await !outcome.isSuccess)
        #expect(await base.transport.sendCount == sent)
        #expect(await around.calendarWakes == 0)
        #expect(try await stored().items?.count == 1)
    }

    /// Two answers that arrive together: each takes its own line out of the list the other left.
    @Test func commandsAtTheSameTimeKeepEachOthersChanges() async throws {
        let proposal = try recorded(MeetingProposal.self, "proposal-created-ws46.json")
        let all = (1...12).map { id in
            var copy = proposal
            copy.id = id
            return copy
        }
        try await keep(all)
        await base.transport.stub(.pathSuffix("/destroy"), with: try .fixture("proposal-deleted-ws46.json"))
        await withTaskGroup { group in
            for id in 1...12 { group.addTask { [sync] in _ = await sync.run(.deleteProposal(id: id)) } }
        }
        #expect(try await stored() == .items([]))
    }

    private static let convert = BookingCommand.convertProposal(id: 3, date: 5, timezone: "Europe/Berlin")

    private func keep(_ proposals: [MeetingProposal]) async throws {
        try await base.store.upsert(
            serverResult: ServerResultRecord(
                loginId: base.loginId, kind: BookingList.proposals.kind, key: BookingList.key,
                payloadJSON:
                    #"{"status":"ready","data":\#(String(decoding: try JSONEncoder().encode(proposals), as: UTF8.self))}"#,
                fetchedAt: 0))
    }

    /// A proposal whose meeting is to have a conversation, and the server's answer to making it.
    private func prepareConversation() async throws {
        var proposal = try recorded(MeetingProposal.self, "proposal-created-ws46.json")
        proposal.location = MeetingProposal.talkLocation
        try await keep([proposal])
        await base.transport.stub(
            .pathSuffix("/room"),
            with: .json(
                #"{"ocs":{"meta":{"status":"ok","statuscode":200,"message":"OK"},"data":{"token":"abc","displayName":"T","type":3,"participantType":1,"objectType":"event"}}}"#
            ))
    }

    private func allowTalk() async throws {
        await around.set(
            try Self.snapshot(capabilities: #"{"spreed":{"config":{"conversations":{"can-create":true}}}}"#))
    }
}

extension StubResponse {
    /// As recorded (`proposals-rate-limited-ws46.txt`): no `Retry-After`, no body.
    fileprivate static func recordedLimit() -> StubResponse { .status(429) }
}
