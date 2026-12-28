// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailSync

/// What a room has to be. The web client's `roomFilter.ts`, with the kind of room beside it.
nonisolated struct RoomFilter: Hashable, Sendable {
    var text = ""
    var building: String?
    var floor: String?
    var type: String?
    var seats = 0
    var features: Set<String> = []
    /// Those that are booked, and those nobody knows about, are left out.
    var isFree = false

    var isActive: Bool { self != RoomFilter() }

    func matches(_ room: BookableRoom, _ attendance: Attendance) -> Bool {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty,
            ![room.name, room.building, room.address, room.number].contains(where: {
                $0?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            })
        {
            return false
        }
        return (building == nil || room.building == building) && (floor == nil || room.floor == floor)
            && (type == nil || room.type == type) && (seats <= 0 || (room.seats ?? 0) >= seats)
            && features.isSubset(of: room.features) && (!isFree || attendance == .free)
    }

    // MARK: - What there is to choose from

    /// Of all rooms and not of those that match, so that choosing a building does not empty the others.
    static func buildings(_ rooms: [BookableRoom]) -> [String] { values(rooms.map(\.building)) }
    static func floors(_ rooms: [BookableRoom]) -> [String] { values(rooms.map(\.floor)) }
    static func types(_ rooms: [BookableRoom]) -> [String] { values(rooms.map(\.type)) }
    static func features(_ rooms: [BookableRoom]) -> [String] { values(rooms.flatMap(\.features)) }

    private static func values(_ all: [String?]) -> [String] {
        Set(all.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Groups

    struct Group: Identifiable, Hashable, Sendable {
        /// Nil: rooms that do not say, and resources.
        let building: String?
        let rooms: [BookableRoom]
        let freeCount: Int
        var id: String { building ?? "" }
    }

    /// By building, those without one last. In a building the chosen come first, then the free ones.
    ///
    /// - Parameter pinned: rooms of the event, which stay whatever the filter says: they could not be taken
    ///   off otherwise.
    func groups(
        _ rooms: [BookableRoom], pinned: Set<String>, attendance: (BookableRoom) -> Attendance
    ) -> [Group] {
        let shown = rooms.compactMap { room -> (room: BookableRoom, attendance: Attendance)? in
            let attendance = attendance(room)
            return pinned.contains(room.email.lowercased()) || matches(room, attendance) ? (room, attendance) : nil
        }
        func rank(_ entry: (room: BookableRoom, attendance: Attendance)) -> Int {
            if pinned.contains(entry.room.email.lowercased()) { return 0 }
            switch entry.attendance {
            case .free: return 1
            case .unknown, .asking: return 2
            case .tentative, .busy, .away: return 3
            }
        }
        return Dictionary(grouping: shown) { $0.room.building ?? "" }.map { building, entries in
            Group(
                building: building.isEmpty ? nil : building,
                rooms: entries.sorted {
                    let (first, second) = (rank($0), rank($1))
                    return first == second
                        ? $0.room.name.localizedStandardCompare($1.room.name) == .orderedAscending : first < second
                }.map(\.room),
                freeCount: entries.count { $0.attendance == .free })
        }
        .sorted { first, second in
            guard let one = first.building, let other = second.building else { return second.building == nil }
            return one.localizedStandardCompare(other) == .orderedAscending
        }
    }

    /// Up to three free rooms with a seat for everybody, the smallest first: a hall is not for two.
    static func suggestions(
        _ rooms: [BookableRoom], people: Int, attendance: (BookableRoom) -> Attendance
    ) -> [BookableRoom] {
        Array(
            rooms.filter { $0.isRoom && ($0.seats ?? 0) >= people && attendance($0) == .free }
                .sorted { ($0.seats ?? 0, $0.name) < ($1.seats ?? 0, $1.name) }.prefix(3))
    }

    // MARK: - Words

    /// Words the server's own room backends made up are shown as they are.
    static func title(ofType type: String) -> String {
        switch type {
        case "meeting-room": String(localized: "Meeting room")
        case "lecture-hall": String(localized: "Lecture hall")
        case "seminar-room": String(localized: "Seminar room")
        case "other": String(localized: "Other")
        default: type
        }
    }

    static func title(ofFeature feature: String) -> String {
        switch feature.uppercased() {
        case "PROJECTOR": String(localized: "Projector")
        case "WHITEBOARD": String(localized: "Whiteboard")
        case "WHEELCHAIR-ACCESSIBLE": String(localized: "Wheelchair accessible")
        case "AV-EQUIPMENT": String(localized: "Audio-visual equipment")
        case "PHONE": String(localized: "Phone")
        case "VIDEO-CONFERENCING": String(localized: "Video conferencing")
        case "TV": String(localized: "TV")
        default: feature
        }
    }
}

extension BookableRoom {
    /// "6 seats · Floor 2 · Projector".
    nonisolated var summary: String {
        var parts: [String] = []
        if let seats { parts.append(seats == 1 ? String(localized: "1 seat") : String(localized: "\(seats) seats")) }
        if let type { parts.append(RoomFilter.title(ofType: type)) }
        if let number, !number.isEmpty { parts.append(String(localized: "Room \(number)")) }
        if let floor, !floor.isEmpty { parts.append(String(localized: "Floor \(floor)")) }
        parts += features.map(RoomFilter.title(ofFeature:))
        return parts.joined(separator: " · ")
    }
}
