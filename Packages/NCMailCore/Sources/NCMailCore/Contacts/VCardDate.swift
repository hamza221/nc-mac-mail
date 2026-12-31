// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// BDAY, ANNIVERSARY and DEATHDATE, which arrive in several shapes: `1984-03-14`, `19840314`,
/// `--0214` and `--02-14` (no year, vCard 4.0), with or without a time part. The raw text is
/// kept; the components are best-effort.
///
/// vCard 3.0 has no way to leave the year out, so Apple's parameter names a placeholder:
/// `BDAY;X-APPLE-OMIT-YEAR=1604:1604-02-14`. That is what the server makes of a 4.0 date
/// (ADR-0260), and ``year`` is nil for it.
public struct VCardDate: Sendable, Equatable {
    public let raw: String
    public private(set) var year: Int?
    public private(set) var month: Int?
    public private(set) var day: Int?

    /// The year that stands for "no year" in vCard 3.0. Apple's choice and sabre's, and a leap
    /// year, so 29 February can be written.
    static let placeholderYear = 1604
    static let omitYear = "X-APPLE-OMIT-YEAR"

    /// A date to write. Nil when it is no day of the calendar; without a year, 29 February is one.
    public init?(year: Int?, month: Int, day: Int) {
        let days = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...12).contains(month), (1...days[month - 1]).contains(day), (1...9999).contains(year ?? 1) else {
            return nil
        }
        if let year, month == 2, day == 29, !(year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) { return nil }
        self.year = year
        self.month = month
        self.day = day
        raw = Self.text(year: year, month: month, day: day, dashes: year != nil)
    }

    init(raw: String) {
        self.raw = raw
        // Drop any time part; BDAY with a time is rare and the date is what the UI shows.
        let date = raw.trimmingCharacters(in: .whitespaces).prefix { $0 != "T" && $0 != " " }
        let digits = date.filter { $0 != "-" }
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return }
        if date.hasPrefix("---") {
            if digits.count == 2 { day = Int(digits) }
        } else if date.hasPrefix("--") {
            if digits.count == 2 || digits.count == 4 { month = Int(digits.prefix(2)) }
            if digits.count == 4 { day = Int(digits.suffix(2)) }
        } else if [4, 6, 8].contains(digits.count) {
            year = Int(digits.prefix(4))
            if digits.count > 4 { month = Int(digits.dropFirst(4).prefix(2)) }
            if digits.count == 8 { day = Int(digits.suffix(2)) }
        }
        if let month, !(1...12).contains(month) { (year, self.month, day) = (nil, nil, nil) }
        if let day, !(1...31).contains(day) { (year, month, self.day) = (nil, nil, nil) }
    }

    init(property: DirectoryProperty) {
        self.init(raw: property.rawValue)
        // The year is only a placeholder when the parameter names it: a client that changed the
        // year and left the parameter meant the year. 1604 is one without the parameter too, as
        // in the server's own birthday calendar.
        guard let year, month != nil else { return }
        if year == Self.placeholderYear || property.parameterValues(Self.omitYear).contains(String(year)) {
            self.year = nil
        }
    }

    /// Whether both name the same day, however each is written.
    public func isSameDay(as other: VCardDate) -> Bool {
        guard month != nil || year != nil || day != nil else { return raw == other.raw }
        return (year, month, day) == (other.year, other.month, other.day)
    }

    /// Writes the date over a line's value, in the way its version can say it, and keeps every
    /// parameter that still holds. The same day leaves the line as it is.
    func write(to property: inout DirectoryProperty, isVersion4: Bool) {
        guard !VCardDate(property: property).isSameDay(as: self), let month, let day else { return }
        var parameters = property.parameters.filter { parameter in
            switch parameter.name.uppercased() {
            case Self.omitYear, "ENCODING", "CHARSET": false
            case "VALUE": ["DATE", "DATE-AND-OR-TIME"].contains(parameter.values.first?.uppercased())
            default: true
            }
        }
        if isVersion4 {
            property.rawValue = Self.text(year: year, month: month, day: day, dashes: false)
        } else {
            let wasBasic = property.rawValue.prefix(8).count { $0.isNumber } == 8
            property.rawValue = Self.text(
                year: year ?? Self.placeholderYear, month: month, day: day, dashes: !wasBasic)
            if year == nil {
                parameters.append(DirectoryParameter(name: Self.omitYear, values: [String(Self.placeholderYear)]))
            }
        }
        property.parameters = parameters
    }

    private static func text(year: Int?, month: Int, day: Int, dashes: Bool) -> String {
        func padded(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        let separator = dashes ? "-" : ""
        return (year.map { padded($0, 4) + separator } ?? "--") + padded(month, 2) + separator + padded(day, 2)
    }
}

extension VCard {
    var isVersion4: Bool { version?.hasPrefix("4") ?? false }

    /// Setting one of these to the day it already is changes nothing; nil removes it. The year
    /// is optional, in both versions.
    public var birthday: VCardDate? {
        get { date("BDAY") }
        set { setDate(newValue, at: indices("BDAY"), name: "BDAY") }
    }

    public var deathDate: VCardDate? {
        get { date("DEATHDATE") }
        set { setDate(newValue, at: indices("DEATHDATE"), name: "DEATHDATE") }
    }

    /// `ANNIVERSARY`, or what the server makes of it in 3.0: an `X-ANNIVERSARY` and Apple's
    /// labelled `X-ABDATE`, both at once. They say one thing, so a change writes all of them.
    public var anniversary: VCardDate? {
        get { anniversaryIndices.first.map { VCardDate(property: properties[$0]) } }
        set { setDate(newValue, at: anniversaryIndices, name: "ANNIVERSARY") }
    }

    private var anniversaryIndices: [Int] {
        properties.indices.filter { index in
            let property = properties[index]
            return property.isNamed("ANNIVERSARY") || property.isNamed("X-ANNIVERSARY")
                || property.isNamed("X-ABDATE") && label(at: index) == "Anniversary"
        }
    }

    private func date(_ name: String) -> VCardDate? { property(name).map(VCardDate.init(property:)) }

    private mutating func setDate(_ date: VCardDate?, at indices: [Int], name: String) {
        guard let date else {
            remove(at: indices)
            return
        }
        guard let first = indices.first else {
            var property = DirectoryProperty(name: name, value: "")
            date.write(to: &property, isVersion4: isVersion4)
            properties.append(property)
            return
        }
        guard !VCardDate(property: properties[first]).isSameDay(as: date) else { return }
        for index in indices { date.write(to: &properties[index], isVersion4: isVersion4) }
    }
}
