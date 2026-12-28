// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The properties a card can have several of, each line with a type or a label of its own.
public enum VCardField: String, CaseIterable, Sendable {
    case email = "EMAIL"
    case phone = "TEL"
    case address = "ADR"
    case url = "URL"
    case messenger = "IMPP"
    case social = "X-SOCIALPROFILE"
    case related = "RELATED"
    /// Federated Cloud ID.
    case cloud = "CLOUD"
    /// Coordinates; ``VCardRow/geo`` reads them.
    case location = "GEO"
    case pronouns = "PRONOUNS"
    /// A language tag such as `de` or `fr-ca`.
    case language = "LANG"
}

/// One line of a ``VCardField``, to show and to edit. Read them with ``VCard/rows(_:)``, change,
/// remove, reorder nothing, add, and hand the list to ``VCard/setRows(_:for:)``.
public struct VCardRow: Sendable, Equatable {
    public let field: VCardField
    /// Which line of its field this is on the card it came from; nil for a new one.
    public let source: Int?
    /// The text. For ``VCardField/address`` see ``components``.
    public var value: String
    /// Empty but for an address: PO box, extended, street, city, region, postal code, country,
    /// and whatever a card has beyond those.
    public var components: [String]
    public var types: VCardTypeSet
    /// The custom label. Apple's built-in ones come without their marks: `HomePage`.
    public var label: String?
    public let isPreferred: Bool

    /// A new line. Without types it gets the ones web Contacts starts with.
    public init(_ field: VCardField, value: String = "", components: [String] = [], types: VCardTypeSet? = nil) {
        self.field = field
        self.value = value
        self.components = field == .address ? Self.padded(components) : []
        self.types = types ?? field.defaultTypes
        source = nil
        label = nil
        isPreferred = false
    }

    init(_ field: VCardField, source: Int, property: DirectoryProperty, label: String?) {
        self.field = field
        self.source = source
        self.label = label
        types = property.types
        isPreferred = property.isPreferred
        components = field == .address ? Self.padded(property.decodedComponents(separator: ";")) : []
        switch field {
        case .address: value = ""
        // A pair is split by the character text escapes.
        case .location: value = property.rawValue
        default: value = property.decodedValue()
        }
    }

    public var isEmpty: Bool {
        field == .address ? components.allSatisfy(\.isEmpty) : value.isEmpty
    }

    /// A line has types or a custom label, as in web Contacts. Choosing one drops the other.
    public mutating func choose(_ types: VCardTypeSet) {
        self.types = types
        label = nil
    }

    public mutating func choose(label: String) {
        self.label = label
        types = []
    }

    /// The coordinates of a ``VCardField/location``. Either spelling can be written into
    /// ``value``; the card gets the one its line or its version uses.
    public var geo: VCardGeo? {
        get { field == .location ? VCardGeo(value) : nil }
        set {
            guard newValue != geo else { return }
            value = newValue?.text(asURI: true) ?? ""
        }
    }

    private static func padded(_ components: [String]) -> [String] {
        components + Array(repeating: "", count: max(0, 7 - components.count))
    }

    /// Writes what differs from `before` onto the line.
    fileprivate func write(over before: VCardRow, to property: inout DirectoryProperty, isVersion4: Bool) {
        if value != before.value || components != before.components {
            property.replaceValue(rawValue(like: before, isVersion4: isVersion4))
            // 4.0 expects a URI here, so a name has to say that it is text.
            if field == .related, isVersion4, !ContentLine.hasScheme(value) { property.setParameter("VALUE", "text") }
        }
        property.setTypes(types)
    }

    private func rawValue(like before: VCardRow, isVersion4: Bool) -> String {
        switch field {
        case .address:
            return components.map(ContentLine.escape).joined(separator: ";")
        case .url, .messenger, .social:
            return ContentLine.oneLine(value)
        case .related:
            return ContentLine.hasScheme(value) ? ContentLine.oneLine(value) : ContentLine.escape(value)
        case .location:
            guard let geo = VCardGeo(value) else { return ContentLine.oneLine(value) }
            let asURI = before.isEmpty ? isVersion4 : before.value.lowercased().hasPrefix("geo:")
            return geo.text(asURI: asURI)
        case .email, .phone, .cloud, .pronouns, .language:
            return ContentLine.escape(value)
        }
    }
}

extension VCard {
    public func rows(_ field: VCardField) -> [VCardRow] {
        indices(field.rawValue).enumerated().map { source, index in
            VCardRow(field, source: source, property: properties[index], label: label(at: index))
        }
    }

    /// Makes the card's lines of one field what `rows` says, given rows this card handed out: a
    /// row that is gone or was emptied removes its line, a changed one is written where it
    /// stands, a new one goes to the end. Every other line, and every unchanged row, stays byte
    /// for byte. A row's group lines go and come with it.
    public mutating func setRows(_ rows: [VCardRow], for field: VCardField) {
        let before = self.rows(field)
        let indices = indices(field.rawValue)
        let kept = Dictionary(
            rows.compactMap { row in row.source.map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
        // Collected, and removed at the end, so that an index stays true until then.
        var removed: Set<Int> = []
        for (old, index) in zip(before, indices) {
            guard let new = old.source.flatMap({ kept[$0] }) else {
                removeLine(at: index, into: &removed)
                continue
            }
            guard new != old else { continue }
            guard !new.isEmpty else {
                removeLine(at: index, into: &removed)
                continue
            }
            new.write(over: old, to: &properties[index], isVersion4: isVersion4)
            setLabel(new.label, at: index, removed: &removed)
        }
        for row in rows where row.source == nil && !row.isEmpty {
            var property = DirectoryProperty(name: field.rawValue, value: "")
            row.write(over: VCardRow(field, types: []), to: &property, isVersion4: isVersion4)
            properties.append(property)
            setLabel(row.label, at: properties.count - 1, removed: &removed)
        }
        drop(removed)
    }

    public var locations: [VCardGeo] { rows(.location).compactMap(\.geo) }
    public var cloudIDs: [String] { rows(.cloud).map(\.value).filter { !$0.isEmpty } }
    public var pronouns: [String] { rows(.pronouns).map(\.value).filter { !$0.isEmpty } }
    public var languages: [String] { rows(.language).map(\.value).filter { !$0.isEmpty } }

    // MARK: - Labels

    /// The custom label of one line: the `X-ABLABEL` in the same group. Groups match without
    /// case, because the server writes them in capitals when it converts a card.
    func label(at index: Int) -> String? {
        guard let line = labelLine(of: properties[index].group) else { return nil }
        var label = properties[line].decodedValue()
        if label.hasPrefix("_$!<"), label.hasSuffix(">!$_") { label = String(label.dropFirst(4).dropLast(4)) }
        return label.isEmpty ? nil : label
    }

    private func labelLine(of group: String?) -> Int? {
        guard let group else { return nil }
        return properties.firstIndex { $0.isNamed("X-ABLABEL") && $0.isInGroup(group) }
    }

    /// Lines that say something about the others in their group and are nothing alone.
    private static let companions: Set<String> = ["X-ABLABEL", "X-ABADR"]

    /// The companions of the line at `index`, or nil when another line needs them too.
    private func ownCompanions(of index: Int, removed: Set<Int>) -> [Int]? {
        guard let group = properties[index].group else { return [] }
        let others = properties.indices.filter {
            $0 != index && !removed.contains($0) && properties[$0].isInGroup(group)
        }
        let isCompanion = { Self.companions.contains(properties[$0].name.uppercased()) }
        return others.allSatisfy(isCompanion) ? others : nil
    }

    private mutating func setLabel(_ label: String?, at index: Int, removed: inout Set<Int>) {
        let label = label.flatMap { $0.isEmpty ? nil : $0 }
        guard label != self.label(at: index) else { return }
        let companions = ownCompanions(of: index, removed: removed)
        guard let label else {
            guard let companions else {
                // Another line has this label as well and keeps it.
                properties[index].group = nil
                return
            }
            let labels = companions.filter { properties[$0].isNamed("X-ABLABEL") }
            removed.formUnion(labels)
            if labels.count == companions.count { properties[index].group = nil }
            return
        }
        if let line = companions?.first(where: { properties[$0].isNamed("X-ABLABEL") }) {
            properties[line].replaceValue(ContentLine.escape(label))
            return
        }
        let group = companions == nil ? nil : properties[index].group
        let name = group ?? newGroup()
        if group == nil { properties[index].group = name }
        properties.append(DirectoryProperty(group: name, name: "X-ABLABEL", value: ContentLine.escape(label)))
    }

    /// `nextcloud1`, `nextcloud2`, …, as web Contacts names them.
    private func newGroup() -> String {
        let taken = Set(properties.compactMap { $0.group?.lowercased() })
        var number = 1
        while taken.contains("nextcloud\(number)") { number += 1 }
        return "nextcloud\(number)"
    }

    // MARK: - Removing

    private func removeLine(at index: Int, into removed: inout Set<Int>) {
        removed.insert(index)
        removed.formUnion(ownCompanions(of: index, removed: removed) ?? [])
    }

    /// Removes lines with the label and the like that belonged to them alone.
    mutating func remove(at indices: [Int]) {
        var removed: Set<Int> = []
        for index in indices { removeLine(at: index, into: &removed) }
        drop(removed)
    }

    private mutating func drop(_ removed: Set<Int>) {
        for index in removed.sorted(by: >) { properties.remove(at: index) }
    }
}

extension DirectoryProperty {
    fileprivate func isInGroup(_ group: String) -> Bool {
        self.group?.caseInsensitiveCompare(group) == .orderedSame
    }
}
