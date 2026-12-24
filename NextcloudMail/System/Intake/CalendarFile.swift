// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// A calendar file, read and split into what can be imported.
///
/// The file can come from anywhere, so its size and shape are checked before anything is built
/// from it.
nonisolated struct CalendarFile: Sendable {
    enum Failure: Error, Equatable {
        case unreadable
        case tooLarge
        case notACalendar
        case tooManyEvents
        case empty
    }

    /// One event or task, with every changed date of its series.
    struct Item: Identifiable, Sendable {
        /// Its place in the file.
        let id: Int
        let uid: String
        let object: ICalendar
        let isTask: Bool
        let title: String
        let start: Date?
        let end: Date?
        let isAllDay: Bool
        let isRecurring: Bool
        /// The people besides the user it would be sent to.
        let hasGuests: Bool
    }

    static let maximumSize = 10_000_000
    static let maximumItems = 5_000
    /// A `VALARM` is on the third level. Nothing real goes beyond, and a file that nests a hundred
    /// thousand components would overflow the stack when it is taken apart.
    private static let maximumDepth = 8

    let items: [Item]

    static func read(_ url: URL, timeZone: TimeZone, own: Set<String> = []) throws(Failure) -> CalendarFile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw .unreadable }
        defer { try? handle.close() }
        // One byte more than allowed answers whether it is too large, whatever its size claims.
        guard let data = try? handle.read(upToCount: maximumSize + 1) else { throw .unreadable }
        return try CalendarFile(data, timeZone: timeZone, own: own)
    }

    init(_ data: Data, timeZone: TimeZone, own: Set<String> = []) throws(Failure) {
        guard data.count <= Self.maximumSize else { throw .tooLarge }
        guard Self.depth(of: data) <= Self.maximumDepth, let calendar = try? ICalendar.parse(data) else {
            throw .notACalendar
        }
        let parts = CalendarObjects.split(calendar)
            .filter { $0.object.root.components.contains { ["VEVENT", "VTODO"].contains($0.name.uppercased()) } }
        guard !parts.isEmpty else { throw .empty }
        guard parts.count <= Self.maximumItems else { throw .tooManyEvents }
        items = parts.enumerated().map { index, part in
            Self.item(index, uid: part.uid, object: part.object, timeZone: timeZone, own: own)
        }
    }

    private static func item(
        _ index: Int, uid: String, object: ICalendar, timeZone: TimeZone, own: Set<String>
    ) -> Item {
        let parts = object.root.components.filter { ["VEVENT", "VTODO"].contains($0.name.uppercased()) }
        let main = parts.first { $0.property("RECURRENCE-ID") == nil } ?? parts[0]
        let event = ICalEvent(component: main)
        let isTask = main.name.uppercased() == "VTODO"
        func date(_ time: ICalDateTime?) -> Date? { time.flatMap { object.date(of: $0, displayZone: timeZone) } }
        let due = ICalTodo(component: main).due
        let title = (event.summary ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        return Item(
            id: index, uid: uid, object: object, isTask: isTask,
            title: title.allSatisfy(\.isWhitespace)
                ? (isTask ? String(localized: "Untitled task") : String(localized: "Untitled event")) : title,
            start: date(event.start ?? (isTask ? due : nil)), end: date(event.end),
            isAllDay: (event.start ?? due)?.isDateOnly ?? false,
            isRecurring: main.property("RRULE") != nil || main.property("RDATE") != nil || parts.count > 1,
            hasGuests: parts.contains { part in
                ICalEvent(component: part).attendees.contains { !($0.email.map(own.contains) ?? false) }
            })
    }

    /// How deep components are nested, without building any. It reads names as the parser does: a
    /// line can be folded anywhere, and a name can have a group before it and parameters after it.
    private static func depth(of data: Data) -> Int {
        var depth = 0
        var deepest = 0
        var name: [UInt8] = []
        var isInName = true
        var isAfterBreak = false
        func endLine() {
            if name.elementsEqual("BEGIN".utf8) {
                depth += 1
                deepest = max(deepest, depth)
            } else if name.elementsEqual("END".utf8) {
                depth -= 1
            }
            name.removeAll(keepingCapacity: true)
            isInName = true
        }
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                    isAfterBreak = true
                    continue
                case UInt8(ascii: " ") where isAfterBreak, UInt8(ascii: "\t") where isAfterBreak:
                    isAfterBreak = false
                    continue
                default: break
                }
                if isAfterBreak { endLine() }
                isAfterBreak = false
                guard isInName else { continue }
                switch byte {
                case UInt8(ascii: ":"), UInt8(ascii: ";"): isInName = false
                case UInt8(ascii: "."): name.removeAll(keepingCapacity: true)
                // Longer than either word is as good as any other name.
                default: if name.count < 8 { name.append(byte >= 0x61 && byte <= 0x7A ? byte - 0x20 : byte) }
                }
            }
        }
        endLine()
        return deepest
    }
}

nonisolated extension CalendarFile.Failure {
    var message: String {
        switch self {
        case .unreadable: String(localized: "The file could not be opened.")
        case .tooLarge: String(localized: "This file is larger than 10 MB. Import it in the web calendar instead.")
        case .notACalendar: String(localized: "This is not a calendar file this app can read.")
        case .tooManyEvents: String(localized: "This file has more than 5,000 events. Split it and try again.")
        case .empty: String(localized: "There are no events in this file.")
        }
    }
}
