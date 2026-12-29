// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// The contact editor's working copy: what a card says as editable values, laid over the card it came from.
///
/// ``card(now:)`` hands to `VCard` only what differs from ``base``, and `VCard` rewrites only the lines that
/// differ (ADR-0075, ADR-0261). So another CardDAV client's data survives an edit here, and so does a line
/// this app reads differently than it would write it.
nonisolated struct ContactDraft: Sendable {
    /// One line of a field the card can have several of. The id keeps a row's view while its text changes.
    struct Row: Identifiable, Sendable {
        let id = UUID()
        var row: VCardRow

        init(_ row: VCardRow) { self.row = row }
        init(_ field: VCardField, value: String = "", components: [String] = [], types: VCardTypeSet? = nil) {
            row = VCardRow(field, value: value, components: components, types: types)
        }
    }

    /// What happens to PHOTO on save.
    enum PhotoChange: Sendable {
        case unchanged
        case removed
        /// Image bytes and their subtype (`jpeg`, `png`).
        case set(Data, subtype: String)
    }

    /// Why Save waits.
    enum Problem: Hashable, Sendable {
        case notAnEmail
        case notAWebsite
        case notALocation
        case noName

        var message: String {
            switch self {
            case .notAnEmail: String(localized: "This is not an email address.")
            case .notAWebsite: String(localized: "This is not a web address. Example: https://example.com")
            case .notALocation: String(localized: "Write latitude and longitude. Example: 52.52, 13.405")
            case .noName: String(localized: "A contact needs a name, an organization or an email address.")
            }
        }
    }

    let base: VCard
    /// Not on the server, and not saved either.
    let isNew: Bool
    var formattedName: String
    var prefix: String
    var given: String
    var additional: String
    var family: String
    var suffix: String
    var nickname: String
    var organization: String
    var department: String
    var birthday: VCardDate?
    var anniversary: VCardDate?
    var deathDate: VCardDate?
    var gender: VCardGender?
    var manager: VCardManager?
    var isExcludedFromBirthdayCalendar: Bool
    var categories: [String]
    var rows: [Row]
    var photo: PhotoChange = .unchanged
    /// The single fields the editor shows. One without a value on the card is there once it was added.
    private(set) var shown: Set<ContactField>
    private var texts: [String: String]
    private let baseRows: [VCardField: [VCardRow]]

    /// Properties that are one text and nothing else.
    private static let textNames =
        ["TITLE"]
        + [
            ContactField.phoneticFirstName, .phoneticLastName, .birthplace, .deathplace, .note, .relationship,
            .timeZone,
        ]
        .map(\.rawValue)

    init(card: VCard) { self.init(card: card, isNew: false) }

    private init(card: VCard, isNew: Bool) {
        base = card
        self.isNew = isNew
        let name = card.name
        formattedName = card.formattedName ?? ""
        prefix = name?.prefixes ?? ""
        given = name?.given ?? ""
        additional = name?.additional ?? ""
        family = name?.family ?? ""
        suffix = name?.suffixes ?? ""
        nickname = card.nicknames.joined(separator: ", ")
        let units = Self.units(card)
        organization = units.first ?? ""
        department = units.dropFirst().joined(separator: ";")
        birthday = card.birthday
        anniversary = card.anniversary
        deathDate = card.deathDate
        gender = card.gender
        manager = card.manager
        isExcludedFromBirthdayCalendar = card.isExcludedFromBirthdayCalendar
        categories = card.categories
        texts = Dictionary(uniqueKeysWithValues: Self.textNames.map { ($0, Self.text($0, of: card)) })
        let baseRows = Dictionary(uniqueKeysWithValues: VCardField.allCases.map { ($0, card.rows($0)) })
        self.baseRows = baseRows
        rows = VCardField.allCases.flatMap { baseRows[$0] ?? [] }.map(Row.init)
        shown = []
        shown = Set(ContactField.allCases.filter { $0.rows == nil && hasValue($0) })
    }

    /// A new person's card, with the group the list was showing when New contact was pressed. It starts with
    /// the web's fields.
    static func new(uid: String, categories: [String] = []) -> ContactDraft {
        var card = VCard()
        card.setText(uid, for: "UID")
        var draft = ContactDraft(card: card, isNew: true)
        draft.categories = categories
        for field in ContactField.starting { draft.add(field) }
        return draft
    }

    // MARK: - Reading

    var title: String {
        get { texts["TITLE"] ?? "" }
        set { texts["TITLE"] = newValue }
    }

    /// The text of a single text field.
    subscript(field: ContactField) -> String {
        get { texts[field.rawValue] ?? "" }
        set { texts[field.rawValue] = newValue }
    }

    func rows(_ field: VCardField) -> [Row] { rows.filter { $0.row.field == field } }

    /// The name to save where none was typed: the parts of the detailed one, else what else there is to call
    /// the contact, in the order the server itself does it.
    var effectiveFormattedName: String {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let candidates =
            [formattedName, composedName, organization, nickname]
            + (rows(.email) + rows(.phone)).map(\.row.value)
        return candidates.map(trim).first { !$0.isEmpty } ?? ""
    }

    /// The detailed name in one line.
    var composedName: String {
        [prefix, given, additional, family, suffix].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Whether saving would write anything.
    var hasChanges: Bool {
        if case .unchanged = photo { return isNew ? !effectiveFormattedName.isEmpty : edited != base }
        return true
    }

    /// Everything Save waits for. A value the user did not touch is never in it: it was good enough for
    /// whoever wrote it, and it may not be the user's to correct.
    var problems: Set<Problem> {
        var problems = Set(rows.compactMap(problem))
        if effectiveFormattedName.isEmpty, !isNew, !ContactDraft(card: base).effectiveFormattedName.isEmpty {
            problems.insert(.noName)
        }
        return problems
    }

    func problem(_ row: Row) -> Problem? {
        let row = row.row
        guard !row.isEmpty, isTouched(row) else { return nil }
        let value = row.value.trimmingCharacters(in: .whitespaces)
        switch row.field {
        case .email: return value.isEmpty || ContactLinks.isEmail(value) ? nil : .notAnEmail
        case .url: return value.isEmpty || ContactLinks.website(value) != nil ? nil : .notAWebsite
        case .location: return value.isEmpty || Self.isLocation(row) ? nil : .notALocation
        case .phone, .address, .messenger, .social, .related, .cloud, .pronouns, .language: return nil
        }
    }

    /// Two numbers and no more: with a decimal comma there are four, and the first two are another place.
    private static func isLocation(_ row: VCardRow) -> Bool {
        row.geo != nil && row.value.split { ",;".contains($0) }.count == 2
    }

    /// The row as the card has it; nil for one the user added.
    func original(of row: VCardRow) -> VCardRow? {
        row.source.flatMap { source in baseRows[row.field]?.first { $0.source == source } }
    }

    private func isTouched(_ row: VCardRow) -> Bool { original(of: row)?.value != row.value }

    private func hasValue(_ field: ContactField) -> Bool {
        switch field {
        case .birthday: birthday != nil
        case .anniversary: anniversary != nil
        case .deathDate: deathDate != nil
        case .gender: gender != nil
        case .manager: manager != nil
        case .detailedName: !composedName.isEmpty
        case .nickname: !nickname.isEmpty
        default: !self[field].isEmpty
        }
    }

    // MARK: - Fields

    /// Shows a field: a new line where a card can have several, else the one there is.
    ///
    /// - Returns: the new line, or nil for a field there is once.
    @discardableResult
    mutating func add(_ field: ContactField, today: Date = .now) -> Row? {
        if let kind = field.rows {
            let row = Row(kind)
            rows.append(row)
            return row
        }
        guard shown.insert(field).inserted else { return nil }
        // The web starts with today as well. A date picker has no way to show no date.
        switch field {
        case .birthday: birthday = ContactDay.vcard(today, in: .current)
        case .anniversary: anniversary = ContactDay.vcard(today, in: .current)
        case .deathDate: deathDate = ContactDay.vcard(today, in: .current)
        default: break
        }
        return nil
    }

    /// Takes a single field off the card.
    mutating func remove(_ field: ContactField) {
        shown.remove(field)
        switch field {
        case .birthday: birthday = nil
        case .anniversary: anniversary = nil
        case .deathDate: deathDate = nil
        case .gender: gender = nil
        case .manager: manager = nil
        case .detailedName: (prefix, given, additional, family, suffix) = ("", "", "", "", "")
        case .nickname: nickname = ""
        default: self[field] = ""
        }
    }

    // MARK: - Writing back

    /// The card to save. REV is stamped `now`, as web Contacts does on every save.
    func card(now: Date) -> VCard {
        var card = edited
        switch photo {
        case .unchanged: break
        case .removed: card.setText(nil, for: "PHOTO")
        case .set(let data, let subtype): Self.setPhoto(data, subtype: subtype, on: &card)
        }
        card.setText(Self.revision(now), for: "REV")
        return card
    }

    /// ``base`` with every value that differs, but for the picture and `REV`.
    private var edited: VCard {
        var card = base
        for name in Self.textNames {
            let text = texts[name] ?? ""
            if text != Self.text(name, of: base) { card.setText(text, for: name) }
        }
        if birthday != base.birthday { card.birthday = birthday }
        if anniversary != base.anniversary { card.anniversary = anniversary }
        if deathDate != base.deathDate { card.deathDate = deathDate }
        if gender != base.gender { card.gender = gender }
        if manager != base.manager { card.manager = manager }
        if categories != base.categories { card.categories = categories }
        card.isExcludedFromBirthdayCalendar = isExcludedFromBirthdayCalendar
        for field in VCardField.allCases { card.setRows(rows(field).map { cleaned($0.row) }, for: field) }
        if nickname != base.nicknames.joined(separator: ", ") {
            let names = nickname.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            card.setComponents(names.filter { !$0.isEmpty }, separator: ",", for: "NICKNAME")
        }
        writeOrganization(to: &card)
        writeName(to: &card)
        return card
    }

    private func writeOrganization(to card: inout VCard) {
        let units = Self.units(base)
        let isSame = department == units.dropFirst().joined(separator: ";")
        guard organization != units.first ?? "" || !isSame else { return }
        let departments = isSame ? Array(units.dropFirst()) : department.components(separatedBy: ";")
        card.setComponents([organization] + departments, separator: ";", for: "ORG")
    }

    private func writeName(to card: inout VCard) {
        let before = isNew ? nil : ContactDraft(card: base)
        // A name nobody typed is only written when what it is made of changed: a card without one is
        // repaired when the user says so, not on the side.
        if isNew || formattedName != before?.formattedName
            || before?.formattedName.isEmpty == true && effectiveFormattedName != before?.effectiveFormattedName
        {
            card.setText(effectiveFormattedName, for: "FN")
        }
        var parts = [family, given, additional, prefix, suffix]
        if isNew, parts.allSatisfy(\.isEmpty), !formattedName.isEmpty {
            // vCard 3.0 asks for the parts, and lists sort by them.
            parts = Self.nameParts(formattedName)
        }
        guard parts != [before?.family, before?.given, before?.additional, before?.prefix, before?.suffix] else {
            return
        }
        let further = base.property("N")?.decodedComponents(separator: ";").dropFirst(parts.count) ?? []
        card.setComponents(parts + further, separator: ";", for: "N")
    }

    /// What was typed on a line, ready to be written; a line nobody touched as it is.
    private func cleaned(_ row: VCardRow) -> VCardRow {
        guard isTouched(row), row.field != .address else { return row }
        var row = row
        row.value = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if row.field == .url, ContactLinks.web(row.value) == nil, ContactLinks.website(row.value) != nil {
            row.value = "https://" + row.value
        }
        return row
    }

    private static func setPhoto(_ data: Data, subtype: String, on card: inout VCard) {
        let encoded = data.base64EncodedString()
        if card.version?.hasPrefix("4") == true {
            card.setProperty("PHOTO", to: "data:image/\(subtype);base64,\(encoded)")
        } else {
            card.setProperty(
                "PHOTO", to: encoded,
                parameters: [
                    DirectoryParameter(name: "ENCODING", values: ["b"]),
                    DirectoryParameter(name: "TYPE", values: [subtype.uppercased()]),
                ])
        }
    }

    // MARK: - Helpers

    private static func text(_ name: String, of card: VCard) -> String { card.property(name)?.decodedValue() ?? "" }

    private static func units(_ card: VCard) -> [String] {
        card.property("ORG")?.decodedComponents(separator: ";") ?? []
    }

    /// A name in one line as the five parts of `N`: the last word is the family name.
    static func nameParts(_ name: String) -> [String] {
        var words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        let family = words.count > 1 ? words.removeLast() : ""
        return [family, words.joined(separator: " "), "", "", ""]
    }

    /// `20261004T120000Z`: valid REV in both 3.0 and 4.0.
    static func revision(_ date: Date) -> String {
        let parts = ContactDay.calendar(in: .gmt).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return String(format: "%04d", parts.year ?? 0) + two(parts.month) + two(parts.day) + "T"
            + two(parts.hour) + two(parts.minute) + two(parts.second) + "Z"
    }
}

/// Between a card's day and the `Date` a picker wants. The picker works in GMT, so that no time zone moves a
/// birthday.
nonisolated enum ContactDay {
    static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// Midnight in GMT; nil without a month and a day. Without a year it is one of a leap year.
    static func date(_ day: VCardDate) -> Date? {
        guard let month = day.month, let number = day.day else { return nil }
        return calendar(in: .gmt).date(from: DateComponents(year: day.year ?? 2_000, month: month, day: number))
    }

    static func vcard(_ date: Date, in zone: TimeZone = .gmt) -> VCardDate? {
        let parts = calendar(in: zone).dateComponents([.year, .month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return nil }
        return VCardDate(year: parts.year, month: month, day: day)
    }

    static func days(in month: Int, year: Int? = nil) -> Int {
        calendar(in: .gmt).date(from: DateComponents(year: year ?? 2_000, month: month))
            .flatMap { calendar(in: .gmt).range(of: .day, in: .month, for: $0)?.count } ?? 31
    }

    /// The day with another year, month or day. A month too short for the day takes its last one.
    static func change(_ day: VCardDate, year: Int?, month: Int? = nil, number: Int? = nil) -> VCardDate? {
        guard let month = month ?? day.month, let number = number ?? day.day else { return nil }
        return VCardDate(year: year, month: month, day: min(number, days(in: month, year: year)))
    }
}
