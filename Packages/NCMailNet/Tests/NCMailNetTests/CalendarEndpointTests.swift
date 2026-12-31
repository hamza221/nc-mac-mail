// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailTestSupport
import Testing

@testable import NCMailNet

@Suite("Calendar app, server and Talk endpoints")
struct CalendarEndpointTests {
    private let transport = FakeTransport()
    private let recorder = DelayRecorder()
    private let client: MailClient

    init() {
        client = MailClient.testing(transport: transport, recorder: recorder)
    }

    private func sentJSON() async throws -> [String: AnyJSON] {
        let body = try #require(await transport.requests.last?.httpBody)
        return try #require(try JSONDecoder().decode(AnyJSON.self, from: body).objectValue)
    }

    private func sentPath() async -> String? { await transport.requests.last?.url?.path() }

    // MARK: - Server snapshot

    @Test func snapshotJoinsBothAnswers() async throws {
        await transport.stub(.pathSuffix("/capabilities"), with: try .fixture("server-capabilities-ws46.json"))
        await transport.stub(.pathSuffix("/navigation/apps"), with: try .fixture("server-apps-ws46.json"))
        let snapshot = try await client.serverSnapshot()
        #expect(snapshot.version >= ServerVersion(36))
        #expect(snapshot.apps.contains("calendar"))
        #expect(snapshot.refused.isEmpty)
        // The recorded server: Nextcloud 36 with Calendar and Teams, without Talk, Tasks and Deck, and on its own.
        let missing: Set<ServerFeature> = [.talk, .talkRoomCreation, .openInTasks, .openInDeck, .localTeam]
        for feature in ServerFeature.allCases {
            #expect(feature.isAvailable(on: snapshot) == !missing.contains(feature))
        }
    }

    /// Half an answer is no answer: with nothing returned, the caller keeps what it had.
    @Test(arguments: ["/capabilities", "/navigation/apps"])
    func aFailedHalfFailsTheSnapshot(_ failing: String) async throws {
        await transport.stub(.pathSuffix(failing), with: .status(403))
        await transport.stub(.pathSuffix("/capabilities"), with: try .fixture("server-capabilities-ws46.json"))
        await transport.stub(.pathSuffix("/navigation/apps"), with: try .fixture("server-apps-ws46.json"))
        await #expect(throws: MailError.self) { _ = try await client.serverSnapshot() }
    }

    // MARK: - Appointments

    private let settings = AppointmentSettings(
        name: "Office hours",
        targetCalendarUri: "personal",
        availability: AppointmentAvailability(
            timezoneId: "Europe/Berlin", slots: [.monday: [.init(start: 100, end: 200)]]),
        length: 1800,
        increment: 900
    )

    @Test func appointmentList() async throws {
        await transport.stub(.any, with: try .fixture("appointments-ws46.json"))
        let config = try #require(try await client.get(.appointmentConfigs).data.first)
        #expect(await sentPath() == "/index.php/apps/calendar/v1/appointment_configs")
        #expect(config.id > 0)
        #expect(!config.token.isEmpty)
        #expect(config.settings.location == nil)
        #expect(config.settings.dailyMax == nil)
        #expect(config.settings.visibility == .private)
        #expect(config.settings.availability?.slots[.monday]?.count == 1)
        #expect(config.settings.availability?.slots[.sunday]?.isEmpty == true)
        #expect(config.totalLength == config.settings.length + config.settings.preparationDuration)
    }

    @Test func appointmentCreateSendsAWholeWeek() async throws {
        await transport.stub(.any, with: try .fixture("appointment-created-ws46.json"))
        let created = try await client.post(.createAppointmentConfig, body: settings)
        #expect(created.data.settings.dailyMax == 4)
        let sent = try await sentJSON()
        let slots = try #require(sent["availability"]?.objectValue?["slots"]?.objectValue)
        #expect(Set(slots.keys) == ["MO", "TU", "WE", "TH", "FR", "SA", "SU"])
        #expect(slots["TU"] == .array([]))
        #expect(sent["description"] == .string(""))
        #expect(sent["dailyMax"] == .null)
    }

    @Test func appointmentUpdateAndDelete() async throws {
        await transport.stub(.method("PUT"), with: try .fixture("appointment-updated-ws46.json"))
        await transport.stub(.method("DELETE"), with: try .fixture("appointment-deleted-ws46.json"))
        let updated = try await client.put(.updateAppointmentConfig(id: 7), body: settings)
        #expect(updated.data.settings.name == "WS46 renamed")
        _ = try await client.delete(.deleteAppointmentConfig(id: 7))
        #expect(await sentPath() == "/index.php/apps/calendar/v1/appointment_configs/7")
    }

    @Test func anInvalidAppointmentIsAServerError() async throws {
        await transport.stub(.any, with: try .fixture("appointment-invalid-ws46.json", status: 422))
        await #expect {
            _ = try await client.put(.updateAppointmentConfig(id: 7), body: settings)
        } throws: {
            // The Calendar app's own words, which are no object as the Mail app's are.
            guard case MailError.server(status: 422, let message) = $0 else { return false }
            return message == "Length must be greater than zero"
        }
    }

    // MARK: - Settings and publishing

    @Test func savingASetting() async throws {
        await transport.stub(.any, with: try .fixture("calendar-setting-saved-ws46.json"))
        _ = try await client.post(.saveCalendarSetting(.showWeekNumbers), body: CalendarSettingRequest(value: "yes"))
        #expect(await sentPath() == "/index.php/apps/calendar/v1/config/showWeekNr")
        #expect(try await sentJSON() == ["value": .string("yes")])
    }

    @Test func emailingAPublicLink() async throws {
        await transport.stub(.any, with: try .fixture("calendar-link-sent-ws46.json"))
        _ = try await client.post(
            .emailPublicCalendarLink, body: PublicCalendarLinkRequest(recipient: "user@example.com", token: "abc"))
        #expect(try await sentJSON() == ["recipient": .string("user@example.com"), "token": .string("abc")])
    }

    // MARK: - Proposals

    @Test func proposalList() async throws {
        await transport.stub(.any, with: try .fixture("proposals-ws46.json"))
        let proposal = try #require(try await client.post(.proposals).first)
        #expect(await sentPath() == "/ocs/v2.php/calendar/proposal/list")
        #expect(proposal.participants.first?.status == .responded)
        #expect(proposal.participants.first?.realm == .internal)
        // Every vote points at a date and a participant of the same proposal.
        #expect(proposal.votes.count == proposal.dates.count)
        #expect(Set(proposal.votes.map(\.date)) == Set(proposal.dates.compactMap(\.id)))
        #expect(proposal.votes.allSatisfy { $0.participant == proposal.participants.first?.id && $0.vote == .yes })
        #expect(proposal.dates.first?.date == Date(timeIntervalSince1970: 1_799_917_200))
    }

    @Test func proposalCreate() async throws {
        await transport.stub(.any, with: try .fixture("proposal-created-ws46.json"))
        let draft = MeetingProposal(
            title: "Planning",
            duration: 30,
            participants: [.init(name: "A", address: "a@example.com", attendance: .optional, realm: .external)],
            dates: [.init(date: Date(timeIntervalSince1970: 1_799_917_200))]
        )
        let created = try await client.post(.createProposal, body: ProposalRequest(draft))
        #expect(created.id != nil)
        #expect(created.votes.isEmpty)
        let sent = try #require(try await sentJSON()["proposal"]?.objectValue)
        #expect(sent["id"] == nil)
        guard case .array(let participants) = sent["participants"], case .array(let dates) = sent["dates"] else {
            Issue.record("participants and dates must be arrays")
            return
        }
        // The server fails on a participant without any one of these three.
        #expect(participants.first?.objectValue?["attendance"] == .string("O"))
        #expect(participants.first?.objectValue?["status"] == .string("P"))
        #expect(participants.first?.objectValue?["realm"] == .string("E"))
        #expect(dates.first?.objectValue?["date"] == .string("2027-01-14T09:00:00Z"))
    }

    /// Ids and the uuid go back as they came; the votes stay with the participants.
    @Test func proposalModifyKeepsIdentities() async throws {
        await transport.stub(.any, with: try .fixture("proposal-modified-ws46.json"))
        let proposal = try FixtureBytes.decode(MeetingProposal.self, from: "proposal-modified-ws46.json")
        let modified = try await client.post(.modifyProposal, body: ProposalRequest(proposal))
        #expect(modified == proposal)
        let sent = try #require(try await sentJSON()["proposal"]?.objectValue)
        #expect(sent["id"] == proposal.id.map(AnyJSON.int))
        #expect(sent["uuid"] == proposal.uuid.map(AnyJSON.string))
        #expect(sent["votes"] == nil)
        guard case .array(let dates) = sent["dates"] else {
            Issue.record("dates must be an array")
            return
        }
        #expect(dates.map { $0.objectValue?["id"] } == proposal.dates.map { $0.id.map(AnyJSON.int) })
    }

    @Test func proposalDeleteAndConvert() async throws {
        await transport.stub(.pathSuffix("/destroy"), with: try .fixture("proposal-deleted-ws46.json"))
        await transport.stubSequence(
            .pathSuffix("/convert"),
            [
                try .fixture("proposal-converted-ws46.json"),
                try .fixture("proposal-convert-missing-date-ws46.json", status: 404),
            ])
        _ = try await client.post(.deleteProposal, body: DeleteProposalRequest(id: 4))
        #expect(try await sentJSON() == ["id": .int(4)])
        let convert = ConvertProposalRequest(
            proposalId: 4, dateId: 9, timezone: "Europe/Berlin", attendancePreset: true)
        _ = try await client.post(.convertProposal, body: convert)
        #expect(
            try await sentJSON()["options"]
                == .object(["timezone": .string("Europe/Berlin"), "attendancePreset": .bool(true)]))
        await #expect {
            _ = try await client.post(.convertProposal, body: convert)
        } throws: {
            guard case MailError.notFound = $0 else { return false }
            return true
        }
    }

    // MARK: - Rate limits (ADR-0175)

    private func retryTime(_ call: () async throws -> Void) async throws -> Duration? {
        do {
            try await call()
        } catch MailError.rateLimited(let retryAfter) {
            return retryAfter
        }
        Issue.record("expected a rate limit")
        return nil
    }

    /// The recorded 429 has no `Retry-After`, so the time comes from the route. It surfaces at
    /// once even on a call that is otherwise retried.
    @Test func aLimitWithoutAHeaderAnswersTheWindowAtOnce() async throws {
        let limited = try NCMailTestSupport.StubResponse.recordedHeaders("proposals-rate-limited-ws46.txt")
        #expect(limited.status == 429)
        #expect(limited.headers["Retry-After"] == nil)
        await transport.stub(.any, with: limited)
        #expect(try await retryTime { _ = try await client.post(.proposals) } == .seconds(60))
        #expect(
            try await retryTime { _ = try await client.post(.createAppointmentConfig, body: settings) }
                == .seconds(1200))
        #expect(await transport.sendCount == 2)
        #expect(await recorder.delays.isEmpty)
    }

    @Test func aRealRetryAfterWinsOverTheWindow() async throws {
        await transport.stub(.any, with: .retryAfter(17))
        #expect(try await retryTime { _ = try await client.post(.proposals) } == .seconds(17))
        #expect(await transport.sendCount == 1)
        #expect(await recorder.delays.isEmpty)
    }

    @Test func aRouteWithoutAWindowStillWaitsAndRetries() async throws {
        await transport.stub(.any, with: .status(429))
        #expect(try await retryTime { _ = try await client.get(.appointmentConfigs) } == nil)
        #expect(await transport.sendCount == 4)
        #expect(await recorder.delays == RetryPolicy.standard.delays)
    }

    // MARK: - Talk

    // The development server has no Talk. What it answers is recorded; the bodies of a server
    // that has it are not, so only the requests are tested.

    @Test func aServerWithoutTalkIsNotFound() async throws {
        await transport.stub(.any, with: try .recordedHeaders("talk-missing-ws46.txt"))
        await #expect {
            _ = try await client.get(.talkRooms)
        } throws: {
            guard case MailError.notFound = $0 else { return false }
            return true
        }
        let request = try #require(await transport.requests.last)
        #expect(request.url?.path() == "/ocs/v2.php/apps/spreed/api/v4/room")
        #expect(request.url?.query() == "noStatusUpdate=1")
    }

    @Test func talkRequestsFollowTheDocumentedShape() async throws {
        await transport.stub(.any, with: try .recordedHeaders("talk-missing-ws46.txt"))
        _ = try? await client.post(
            .createTalkRoom, body: CreateTalkRoomRequest(roomName: "Planning", isPublic: true, objectId: "event-1"))
        #expect(
            try await sentJSON() == [
                "roomType": .int(3), "roomName": .string("Planning"), "description": .string(""),
                "objectType": .string("event"), "objectId": .string("event-1"),
            ])
        _ = try? await client.post(
            .addTalkParticipant(token: "a/b"), body: AddTalkParticipantRequest("alice", source: .users))
        #expect(
            await transport.requests.last?.url?.absoluteString
                == "https://cloud.example.com/ocs/v2.php/apps/spreed/api/v4/room/a%2Fb/participants")
        #expect(try await sentJSON() == ["newParticipant": .string("alice"), "source": .string("users")])
    }
}
