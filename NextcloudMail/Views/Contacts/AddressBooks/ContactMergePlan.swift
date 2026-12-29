// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// Merging two cards into one: one is kept, with its UID and every line nobody decided about, and the
/// other is deleted. Nothing of either is lost but what the user unticks (ADR-0277):
///
/// - what a card has once and the two disagree on is a choice, ``singles``;
/// - what it can have several of is kept or left out line by line, ``multis``;
/// - groups are combined unless the user says otherwise;
/// - every other line of the other card, whatever it is, comes along: ``extras``.
///
/// Pure: the sheet edits the choices, and ``merged(now:)`` answers the card to save.
nonisolated struct ContactMergePlan: Equatable, Sendable {
    enum Side: Sendable, Equatable { case kept, other }
    enum Pick: Sendable, Hashable { case kept, other, both }

    /// Something the cards disagree on. An empty side means that card does not have it.
    struct SingleChoice: Identifiable, Equatable, Sendable {
        let name: String
        let kept: [DirectoryProperty]
        let other: [DirectoryProperty]
        /// Text that can stand together.
        let canCombine: Bool
        var pick: Pick
        var id: String { name }
    }

    /// One line of either card. `index` is its position in its own card.
    struct MultiValue: Identifiable, Equatable, Sendable {
        let row: VCardRow
        let side: Side
        let index: Int
        var include: Bool
        var id: String { "\(side == .kept ? "k" : "o")\(index)" }
    }

    /// What a card can have once, in the order the sheet lists it.
    static let singleNames =
        ["FN", "N", "ORG", "TITLE", "ROLE", "PHOTO"]
        + ContactField.allCases.filter { $0.rows == nil && $0 != .detailedName }.map(\.rawValue)
    private static let combinable: Set<String> = ["NOTE", "NICKNAME"]
    /// What belongs to the card itself and not to the person.
    private static let bookkeeping: Set<String> = ["VERSION", "PRODID", "REV", "UID", "CATEGORIES"]
    /// Lines that say something about the others in their group and are nothing alone.
    fileprivate static let companions: Set<String> = ["X-ABLABEL", "X-ABADR"]

    /// The kept card, with the label or type of a line that is on both when only the other had one.
    let kept: VCard
    let other: VCard
    var singles: [SingleChoice]
    var multis: [MultiValue]
    var combinesGroups = true
    /// The other card's lines that no choice is about.
    let extras: [DirectoryProperty]

    init(kept original: VCard, other: VCard) {
        self.other = other
        var kept = original
        var theirs: [(row: VCardRow, index: Int)] = []
        for field in VCardField.allCases {
            var mine = kept.rows(field)
            for (row, index) in zip(other.rows(field), Self.lines(field.rawValue, of: other)) where !row.isEmpty {
                // The same on both cards, however it is written, is one line. Two labels are two lines.
                let twin = mine.firstIndex {
                    Self.isSame($0, row) && ($0.label ?? row.label) == (row.label ?? $0.label)
                }
                guard let twin else {
                    if !theirs.contains(where: { Self.isSame($0.row, row) && $0.row.label == row.label }) {
                        theirs.append((row, index))
                    }
                    continue
                }
                mine[twin].label = mine[twin].label ?? row.label
                if mine[twin].types.isEmpty { mine[twin].types = row.types }
            }
            // A label is added behind everything else, so no line changes its place.
            kept.setRows(mine, for: field)
        }
        self.kept = kept

        singles = Self.singleNames.compactMap { name in
            // Only the other card's lines need a decision: what the kept card alone has stays.
            let theirs = Self.lines(name, of: other).map { other.properties[$0] }.filter(Self.saysSomething)
            guard !theirs.isEmpty else { return nil }
            let mine = Self.lines(name, of: original).map { original.properties[$0] }.filter(Self.saysSomething)
            guard mine.isEmpty || !Self.isSame(name, original, other, mine, theirs) else { return nil }
            let canCombine = !mine.isEmpty && Self.combinable.contains(name)
            return SingleChoice(
                name: name, kept: mine, other: theirs, canCombine: canCombine,
                pick: mine.isEmpty ? .other : canCombine ? .both : .kept)
        }

        multis =
            VCardField.allCases.flatMap { field -> [MultiValue] in
                zip(kept.rows(field), Self.lines(field.rawValue, of: kept)).filter { !$0.0.isEmpty }.map {
                    MultiValue(row: $0, side: .kept, index: $1, include: true)
                }
                    + theirs.filter { $0.row.field == field }.map {
                        MultiValue(row: $0.row, side: .other, index: $0.index, include: true)
                    }
            }

        let decided = Set(Self.singleNames.flatMap { Self.lines($0, of: other) })
        extras = other.properties.enumerated().filter { index, line in
            let name = line.name.uppercased()
            if decided.contains(index) || Self.bookkeeping.contains(name) || Self.companions.contains(name)
                || VCardField(rawValue: name) != nil
            {
                return false
            }
            // A contact is one kind of thing.
            if name == "KIND" { return original.property(name) == nil && line.rawValue.lowercased() != "group" }
            // It is there or not, and its value says nothing.
            if name == "X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR" { return original.property(name) == nil }
            return !original.properties(name).contains {
                $0.rawValue == line.rawValue && Set($0.parameters.map(\.written)) == Set(line.parameters.map(\.written))
            }
        }.map(\.element)
    }

    /// The groups the merged card ends up in. Upper and lower case make two, as on the web.
    var resultingGroups: [String] {
        guard combinesGroups else { return kept.categories }
        return kept.categories + other.categories.filter { !kept.categories.contains($0) }
    }

    /// The kept card with the choices applied. Every line nobody changed is the kept card's own, byte for
    /// byte and in its place.
    func merged(now: Date) -> VCard {
        var removed: Set<Int> = []
        var replacements: [Int: [DirectoryProperty]] = [:]
        var appended: [DirectoryProperty] = []
        var importer = GroupImporter(kept: kept, other: other)

        for choice in singles where choice.pick == .other {
            let brought = choice.other.flatMap { importer.bring($0) }
            let indices = Self.lines(choice.name, of: kept)
            if let first = indices.first {
                replacements[first] = brought
                removed.formUnion(indices.dropFirst())
            } else {
                appended += brought
            }
        }
        for line in multis {
            switch (line.side, line.include) {
            case (.kept, false): removed.insert(line.index)
            case (.other, true): appended += importer.bring(other.properties[line.index])
            default: break
            }
        }
        for line in extras { appended += importer.bring(line) }
        removed.formUnion(orphans(of: removed.union(replacements.keys)))

        var card = kept
        card.properties =
            kept.properties.enumerated().flatMap { index, property -> [DirectoryProperty] in
                if let replacement = replacements[index] { return replacement }
                return removed.contains(index) ? [] : [property]
            } + appended
        for choice in singles where choice.pick == .both { combine(choice, in: &card) }
        let groups = resultingGroups
        if groups != card.categories { card.categories = groups }
        card.setProperty("REV", to: ContactDraft.revision(now))
        return card
    }

    private func combine(_ choice: SingleChoice, in card: inout VCard) {
        if choice.name == "NICKNAME" {
            let names = choice.kept.flatMap { $0.decodedComponents(separator: ",") }
            let more = choice.other.flatMap { $0.decodedComponents(separator: ",") }.filter { !names.contains($0) }
            card.setComponents(names + more, separator: ",", for: choice.name)
        } else if let mine = choice.kept.first?.decodedValue() {
            // Only the first line is written; what the kept card has beside it stays beside it.
            let more = choice.other.map { $0.decodedValue() }.filter { text in
                !choice.kept.contains { $0.decodedValue().contains(text) }
            }
            card.setText(([mine] + more).joined(separator: "\n\n"), for: choice.name)
        }
    }

    /// Labels of the kept card whose last line goes.
    private func orphans(of gone: Set<Int>) -> [Int] {
        func group(_ index: Int) -> String? { kept.properties[index].group?.lowercased() }
        func isCompanion(_ index: Int) -> Bool {
            Self.companions.contains(kept.properties[index].name.uppercased())
        }
        let groups = Set(gone.compactMap(group))
        let left = kept.properties.indices.filter { !gone.contains($0) && group($0).map(groups.contains) == true }
        let needed = Set(left.filter { !isCompanion($0) }.compactMap(group))
        return left.filter { isCompanion($0) && group($0).map(needed.contains) == false }
    }

    // MARK: - Comparing

    /// Where a card has a property. An anniversary is up to three lines (ADR-0260).
    static func lines(_ name: String, of card: VCard) -> [Int] {
        guard name == ContactField.anniversary.rawValue else {
            return card.properties.indices.filter { card.properties[$0].isNamed(name) }
        }
        let labels = card.properties.filter {
            $0.isNamed("X-ABLABEL") && ["_$!<Anniversary>!$_", "Anniversary"].contains($0.decodedValue())
        }
        return card.properties.indices.filter { index in
            let line = card.properties[index]
            return line.isNamed(name) || line.isNamed("X-ANNIVERSARY")
                || line.isNamed("X-ABDATE") && line.group != nil
                    && labels.contains { $0.group?.lowercased() == line.group?.lowercased() }
        }
    }

    private static func saysSomething(_ line: DirectoryProperty) -> Bool {
        line.decodedComponents(separator: ";").contains { !$0.allSatisfy(\.isWhitespace) }
            || line.parameter("UID") != nil
    }

    private static func isSame(
        _ name: String, _ kept: VCard, _ other: VCard, _ mine: [DirectoryProperty], _ theirs: [DirectoryProperty]
    ) -> Bool {
        func isSameDay(_ day: KeyPath<VCard, VCardDate?>) -> Bool {
            guard let one = kept[keyPath: day], let two = other[keyPath: day] else { return false }
            return one.isSameDay(as: two)
        }
        switch ContactField(rawValue: name) {
        case .birthday: return isSameDay(\.birthday)
        case .anniversary: return isSameDay(\.anniversary)
        case .deathDate: return isSameDay(\.deathDate)
        case .manager: return kept.manager == other.manager
        case .gender: return kept.gender == other.gender
        default: break
        }
        if name == "PHOTO", let data = kept.photo?.data, data == other.photo?.data { return true }
        func values(_ lines: [DirectoryProperty]) -> [String] {
            lines.map { $0.decodedValue().trimmingCharacters(in: .whitespaces) }
        }
        return values(mine) == values(theirs)
    }

    /// The same address, number or name in another spelling.
    static func isSame(_ one: VCardRow, _ two: VCardRow) -> Bool {
        guard one.field == two.field else { return false }
        func plain(_ row: VCardRow) -> String { row.value.trimmingCharacters(in: .whitespaces) }
        switch one.field {
        case .phone: return digits(plain(one)) == digits(plain(two))
        case .email, .pronouns, .language: return plain(one).lowercased() == plain(two).lowercased()
        case .address:
            func parts(_ row: VCardRow) -> [String] {
                let parts = row.components.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                return Array(parts.prefix((parts.lastIndex { !$0.isEmpty } ?? -1) + 1))
            }
            return parts(one) == parts(two)
        case .location:
            if let one = one.geo, let two = two.geo { return one == two }
            return plain(one) == plain(two)
        // The type is what network it is on, or who somebody is to the contact.
        case .messenger, .social, .related: return plain(one) == plain(two) && one.types == two.types
        // A path has upper and lower case.
        case .url, .cloud: return plain(one) == plain(two)
        }
    }

    /// `+49 (30) 1-2` and `tel:+493012` are one number. One with letters is compared as it is written.
    private static func digits(_ number: String) -> String {
        let number = number.lowercased().hasPrefix("tel:") ? String(number.dropFirst(4)) : number
        guard !number.contains(where: \.isLetter) else { return number }
        return number.filter { $0.isNumber || "+*#,;".contains($0) }
    }
}

nonisolated extension DirectoryParameter {
    fileprivate var written: String { "\(name.uppercased())=\(values.joined(separator: ","))" }
}

/// Copies lines from the other card with their label, renaming the group when the kept card already uses
/// it, so two labels never collide.
nonisolated private struct GroupImporter {
    let other: VCard
    var used: Set<String>
    var renamed: [String: String] = [:]

    init(kept: VCard, other: VCard) {
        self.other = other
        used = Set(kept.properties.compactMap { $0.group?.lowercased() })
    }

    mutating func bring(_ property: DirectoryProperty) -> [DirectoryProperty] {
        guard let group = property.group else { return [property] }
        let key = group.lowercased()
        var lines = [property]
        let target: String
        if let existing = renamed[key] {
            target = existing
        } else {
            target = used.contains(key) ? freshGroup() : group
            renamed[key] = target
            used.insert(target.lowercased())
            // The label comes once, with the first line of its group.
            lines += other.properties.filter {
                $0.group?.lowercased() == key && ContactMergePlan.companions.contains($0.name.uppercased())
            }
        }
        return lines.map { line in
            guard line.group != target else { return line }
            var copy = line
            copy.group = target
            return copy
        }
    }

    private func freshGroup() -> String {
        var number = 1
        while used.contains("item\(number)") { number += 1 }
        return "item\(number)"
    }
}
