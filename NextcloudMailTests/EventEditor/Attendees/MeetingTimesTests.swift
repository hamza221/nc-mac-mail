// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Attendees: free times")
struct MeetingTimesTests {
    private let grid: GridFixture
    private static let two = ["a@x.invalid", "b@x.invalid"]

    init() throws { grid = try GridFixture() }

    private func time(_ start: String, _ end: String) throws -> DateInterval {
        DateInterval(start: try grid.date(start), end: try grid.date(end))
    }

    private func times(_ all: [String: [(String, String, BusyTimes.Kind)]]) throws -> MeetingTimes {
        MeetingTimes(
            busy: try all.mapValues { periods in
                BusyTimes(
                    periods: try periods.map {
                        BusyTimes.Period(start: try grid.date($0.0), end: try grid.date($0.1), kind: $0.2)
                    })
            })
    }

    private func suggest(
        _ times: MeetingTimes, _ time: DateInterval, isAllDay: Bool = false, now: String = "2027-01-01 00:00",
        limit: Int = 9
    ) throws -> [String] {
        let found = times.suggestions(
            for: time, isAllDay: isAllDay, of: Self.two, within: try self.time("2027-01-11 00:00", "2027-01-27 00:00"),
            now: try grid.date(now), calendar: grid.calendar, limit: limit)
        let format = Date.ISO8601FormatStyle(timeZone: grid.calendar.timeZone).month().day().dateTimeSeparator(.space)
            .time(includingFractionalSeconds: false)
        return found.map { String($0.start.formatted(format).prefix(11)) }
    }

    @Test func whoCanCome() throws {
        let all = try times([
            "a@x.invalid": [
                ("2027-01-14 09:00", "2027-01-14 10:00", .busy), ("2027-01-14 12:00", "2027-01-14 13:00", .tentative),
                ("2027-01-14 12:30", "2027-01-14 15:00", .unavailable),
            ]
        ])
        func attendance(_ start: String, _ end: String) throws -> Attendance? {
            all.attendance(of: "A@x.invalid", at: try time("2027-01-14 " + start, "2027-01-14 " + end))
        }
        // Touching is not overlapping.
        #expect(try attendance("10:00", "11:00") == .free)
        #expect(try attendance("09:59", "10:30") == .busy)
        #expect(try attendance("12:00", "12:30") == .tentative)
        #expect(try attendance("12:15", "13:00") == .away)
        #expect(try attendance("09:30", "09:30") == .busy)
        #expect(try attendance("10:00", "10:00") == .free)
        // Not known is no answer at all.
        #expect(all.attendance(of: "b@x.invalid", at: try time("2027-01-14 10:00", "2027-01-14 11:00")) == nil)
    }

    @Test func theEventItselfIsNotInItsOwnWay() throws {
        var all = try times(["a@x.invalid": [("2027-01-14 10:00", "2027-01-14 11:00", .busy)]])
        let now = try time("2027-01-14 10:00", "2027-01-14 11:00")
        #expect(all.attendance(of: "a@x.invalid", at: now) == .busy)
        all.ownTimes = [now]
        #expect(all.attendance(of: "a@x.invalid", at: now) == .free)
        // Something longer is another event as well.
        all.ownTimes = [try time("2027-01-14 10:00", "2027-01-14 10:30")]
        #expect(all.attendance(of: "a@x.invalid", at: now) == .busy)
        // The server makes one stretch of times that touch or overlap.
        all.ownTimes = [
            try time("2027-01-14 10:00", "2027-01-14 10:30"), try time("2027-01-14 10:15", "2027-01-14 10:45"),
            try time("2027-01-14 10:45", "2027-01-14 11:00"),
        ]
        #expect(all.attendance(of: "a@x.invalid", at: now) == .free)
        // With a gap between them it cannot be only those.
        all.ownTimes.remove(at: 1)
        #expect(all.attendance(of: "a@x.invalid", at: now) == .busy)
    }

    @Test func suggestionsAreWhenEverybodyIsFree() throws {
        let all = try times([
            "a@x.invalid": [("2027-01-14 09:30", "2027-01-14 11:10", .busy)],
            "b@x.invalid": [
                ("2027-01-14 11:30", "2027-01-14 12:00", .tentative),
                ("2027-01-15 00:00", "2027-01-16 00:00", .unavailable),
            ],
        ])
        // Thursday: 11:15 is too short before 11:30. Friday b is away, and nobody meets on the weekend.
        #expect(
            try suggest(all, try time("2027-01-14 10:00", "2027-01-14 11:00")) == [
                "01-14 12:00", "01-18 10:00", "01-19 10:00", "01-20 10:00", "01-21 10:00",
            ])
        #expect(try suggest(all, try time("2027-01-14 10:00", "2027-01-14 11:00"), limit: 1) == ["01-14 12:00"])
        // The time it has, when that suits everybody.
        #expect(try suggest(all, try time("2027-01-14 13:00", "2027-01-14 14:00")).first == "01-14 13:00")
        // Nothing that is over, and nothing without anybody who is known.
        #expect(
            try suggest(all, try time("2027-01-14 10:00", "2027-01-14 11:00"), now: "2027-01-19 12:00") == [
                "01-20 10:00", "01-21 10:00",
            ])
        #expect(try suggest(MeetingTimes(), try time("2027-01-14 10:00", "2027-01-14 11:00")).isEmpty)
    }

    @Test func nobodyIsAskedToMeetAtNight() throws {
        let all = try times([
            "a@x.invalid": [
                ("2027-01-14 18:00", "2027-01-14 19:30", .busy), ("2027-01-15 00:00", "2027-01-15 05:00", .busy),
            ]
        ])
        // 19:30 would end at 20:30, and 5:00 is no time to begin.
        #expect(
            try suggest(all, try time("2027-01-14 18:30", "2027-01-14 19:30"), limit: 2) == [
                "01-15 18:30", "01-18 18:30",
            ])
        // Unless the event is one at night.
        #expect(
            try suggest(all, try time("2027-01-14 18:30", "2027-01-14 21:30"), limit: 1) == ["01-15 18:30"])
    }

    @Test func aWeekendForWhatIsOnAWeekend() throws {
        let all = try times(["a@x.invalid": [("2027-01-16 10:00", "2027-01-16 11:00", .busy)]])
        #expect(
            try suggest(all, try time("2027-01-16 10:00", "2027-01-16 11:00"), limit: 2) == [
                "01-16 11:00", "01-17 10:00",
            ])
    }

    @Test func daysForAnEventOfDays() throws {
        let all = try times(["a@x.invalid": [("2027-01-14 10:00", "2027-01-14 11:00", .busy)]])
        #expect(
            try suggest(all, try time("2027-01-14 00:00", "2027-01-15 00:00"), isAllDay: true, limit: 2) == [
                "01-15 00:00", "01-18 00:00",
            ])
        // Over midnight there is no other time of day to try.
        #expect(try suggest(all, try time("2027-01-14 22:00", "2027-01-16 08:00")).isEmpty)
    }

    @Test func theClocksChangeAndTheMeetingDoesNot() throws {
        let grid = try GridFixture()
        let all = MeetingTimes(busy: ["a@x.invalid": BusyTimes(periods: [])])
        let found = all.suggestions(
            for: DateInterval(start: try grid.date("2027-03-26 10:00"), end: try grid.date("2027-03-26 11:00")),
            isAllDay: false, of: ["a@x.invalid"],
            within: DateInterval(start: try grid.date("2027-03-22"), end: try grid.date("2027-04-06")),
            now: try grid.date("2027-03-01"), calendar: grid.calendar, limit: 3)
        #expect(
            found.map(\.start) == [
                try grid.date("2027-03-26 10:00"), try grid.date("2027-03-29 10:00"), try grid.date("2027-03-30 10:00"),
            ])
    }

    @Test func daysAwayAreDays() throws {
        let away = PersonAbsence(firstDay: "2027-01-10", lastDay: "2027-01-14")
        #expect(away.covers(try time("2027-01-14 23:00", "2027-01-15 01:00"), calendar: grid.calendar))
        #expect(!away.covers(try time("2027-01-15 00:00", "2027-01-15 01:00"), calendar: grid.calendar))
        #expect(!away.covers(try time("2027-01-09 10:00", "2027-01-10 00:00"), calendar: grid.calendar))
        #expect(
            !PersonAbsence(firstDay: "", lastDay: "?").covers(
                try time("2027-01-14 1:00", "2027-01-14 2:00"), calendar: grid.calendar))
    }
}

@Suite("Attendees: rooms")
struct RoomFilterTests {
    private let rooms = [
        BookableRoom(
            name: "Library", email: "library@x.invalid", type: "meeting-room", seats: 8, building: "Inn",
            address: "1 Main St", floor: "1", number: "1.2", features: ["PROJECTOR", "WHITEBOARD"]),
        BookableRoom(name: "Attic", email: "attic@x.invalid", seats: 2, building: "Inn", floor: "10"),
        BookableRoom(
            name: "Hall", email: "hall@x.invalid", type: "lecture-hall", seats: 80, building: "Annex", floor: "2"),
        BookableRoom(name: "Van", email: "van@x.invalid", isRoom: false),
    ]

    private func names(_ filter: RoomFilter, pinned: Set<String> = [], _ attendance: Attendance = .free) -> [String] {
        filter.groups(rooms, pinned: pinned) { _ in attendance }.flatMap(\.rooms).map(\.name)
    }

    @Test func everyFilter() {
        #expect(names(RoomFilter()) == ["Hall", "Attic", "Library", "Van"])
        #expect(names(RoomFilter(text: "main st")) == ["Library"])
        #expect(names(RoomFilter(text: "1.2")) == ["Library"])
        #expect(names(RoomFilter(building: "Inn")) == ["Attic", "Library"])
        #expect(names(RoomFilter(floor: "2")) == ["Hall"])
        #expect(names(RoomFilter(type: "lecture-hall")) == ["Hall"])
        #expect(names(RoomFilter(seats: 8)) == ["Hall", "Library"])
        #expect(names(RoomFilter(features: ["PROJECTOR", "WHITEBOARD"])) == ["Library"])
        #expect(names(RoomFilter(features: ["PROJECTOR", "TV"])).isEmpty)
        // Not known is not free.
        #expect(names(RoomFilter(isFree: true), .unknown).isEmpty)
        // One that is on the event can always be taken off.
        #expect(names(RoomFilter(text: "nothing"), pinned: ["attic@x.invalid"]) == ["Attic"])
        #expect(RoomFilter.floors(rooms) == ["1", "2", "10"])
        #expect(RoomFilter.features(rooms) == ["PROJECTOR", "WHITEBOARD"])
    }

    @Test func freeOnesFirstAndCounted() {
        let groups = RoomFilter().groups(rooms, pinned: []) { $0.name == "Attic" ? .busy : .free }
        #expect(groups.map(\.building) == ["Annex", "Inn", nil])
        #expect(groups[1].rooms.map(\.name) == ["Library", "Attic"])
        #expect(groups[1].freeCount == 1)
    }

    @Test func theSmallestFreeRoomThatFits() {
        #expect(RoomFilter.suggestions(rooms, people: 3) { _ in .free }.map(\.name) == ["Library", "Hall"])
        #expect(
            RoomFilter.suggestions(rooms, people: 1) { $0.name == "Attic" ? .busy : .free }.first?.name == "Library")
        #expect(RoomFilter.suggestions(rooms, people: 1) { _ in .unknown }.isEmpty)
    }

    @Test func aRoomsOwnAnswerComesBeforeTheForecast() {
        func state(_ parameters: String, _ attendance: Attendance) -> RoomState {
            var line = DirectoryProperty(name: "ATTENDEE", value: "mailto:hall@x.invalid")
            line.set("CUTYPE", to: ["ROOM"])
            for pair in parameters.split(separator: ";") {
                let parts = pair.split(separator: "=").map(String.init)
                line.set(parts[0], to: [parts[1]])
            }
            return RoomState(EventGuest(line, at: 0)) { attendance }
        }
        // Its own reservation makes it look busy.
        #expect(state("PARTSTAT=ACCEPTED", .busy) == .booked)
        #expect(state("PARTSTAT=DECLINED", .free) == .refused)
        #expect(state("PARTSTAT=NEEDS-ACTION", .free) == .stillFree)
        #expect(state("PARTSTAT=NEEDS-ACTION", .busy) == .taken)
        #expect(state("PARTSTAT=NEEDS-ACTION", .unknown) == .notKnown)
        #expect(state("SCHEDULE-STATUS=5.1", .free) == .undelivered)
    }
}
