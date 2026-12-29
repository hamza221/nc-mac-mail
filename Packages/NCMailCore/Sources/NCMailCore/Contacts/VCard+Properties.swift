// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

// The properties a card has once, as values that write back. A setter changes the line it is
// named after and no other; giving it the value it has changes nothing at all, so the line stays
// byte for byte what the server sent (ADR-0075). Nil or an empty text removes the property.

extension VCard {
    public var phoneticFirstName: String? {
        get { text("X-PHONETIC-FIRST-NAME") }
        set { setText(newValue, for: "X-PHONETIC-FIRST-NAME") }
    }

    public var phoneticLastName: String? {
        get { text("X-PHONETIC-LAST-NAME") }
        set { setText(newValue, for: "X-PHONETIC-LAST-NAME") }
    }

    public var birthplace: String? {
        get { text("BIRTHPLACE") }
        set { setText(newValue, for: "BIRTHPLACE") }
    }

    public var deathplace: String? {
        get { text("DEATHPLACE") }
        set { setText(newValue, for: "DEATHPLACE") }
    }

    /// An IANA name such as `Europe/Berlin`; an offset in cards from elsewhere.
    public var timeZone: String? {
        get { text("TZ") }
        set { setText(newValue, for: "TZ") }
    }

    /// What the contact is to the user: one of ``ContactChoice/relationships``, or as written.
    public var relationship: String? {
        get { text("RELATIONSHIP") }
        set { setText(newValue, for: "RELATIONSHIP") }
    }

    public var gender: VCardGender? {
        get {
            guard let parts = property("GENDER")?.decodedComponents(separator: ";") else { return nil }
            let gender = VCardGender(code: parts.first ?? "", identity: parts.dropFirst().joined(separator: ";"))
            return gender.isEmpty ? nil : gender
        }
        set {
            guard newValue != gender else { return }
            guard let newValue, !newValue.isEmpty else { return remove(at: indices("GENDER")) }
            editFirst("GENDER") { property in
                property.replaceValue(newValue.rawValue)
                // A TYPE here is the fault `VCardRepair` knows: the code in the wrong place.
                property.replaceTypeValues([])
            }
        }
    }

    /// The line manager, a contact of the same address book.
    public var manager: VCardManager? {
        get {
            guard let property = property("X-MANAGERSNAME") else { return nil }
            let uid = property.parameterValues("UID").first.flatMap { $0.isEmpty ? nil : $0 }
            let manager = VCardManager(name: property.decodedValue(), uid: uid)
            return manager.name.isEmpty && uid == nil ? nil : manager
        }
        set {
            guard newValue != manager else { return }
            guard let newValue else { return remove(at: indices("X-MANAGERSNAME")) }
            editFirst("X-MANAGERSNAME") { property in
                property.replaceValue(ContentLine.escape(newValue.name))
                property.setParameter("UID", newValue.uid)
            }
        }
    }

    /// Keeps the contact out of the server's birthday calendar. The server only asks whether the
    /// property is there, so a value of `false` excludes as well.
    public var isExcludedFromBirthdayCalendar: Bool {
        get { property(Self.excludeFromBirthdays) != nil }
        set {
            guard newValue != isExcludedFromBirthdayCalendar else { return }
            if newValue {
                properties.append(DirectoryProperty(name: Self.excludeFromBirthdays, value: "true"))
            } else {
                remove(at: indices(Self.excludeFromBirthdays))
            }
        }
    }

    private static let excludeFromBirthdays = "X-NC-EXCLUDE-FROM-BIRTHDAY-CALENDAR"

    /// The contact groups. Written as one line, as web Contacts does; several collapse into it.
    public var categories: [String] {
        get { properties("CATEGORIES").flatMap { $0.decodedComponents(separator: ",") }.filter { !$0.isEmpty } }
        set {
            var seen: Set<String> = []
            let names = newValue.filter { !$0.isEmpty && seen.insert($0).inserted }
            guard names != categories else { return }
            let indices = indices("CATEGORIES")
            guard !names.isEmpty else { return remove(at: indices) }
            editFirst("CATEGORIES") { $0.replaceValue(names.map(ContentLine.escape).joined(separator: ",")) }
            remove(at: Array(indices.dropFirst()))
        }
    }

    /// Any text property that a card has once, such as `TITLE` or `NOTE`.
    public mutating func setText(_ text: String?, for name: String) {
        guard let text, !text.isEmpty else { return remove(at: indices(name)) }
        guard text != property(name)?.decodedValue() else { return }
        editFirst(name) { $0.replaceValue(ContentLine.escape(text)) }
    }

    /// A property made of parts, such as `N` and `ORG` (`;`) or `NICKNAME` (`,`): the other way round of
    /// ``DirectoryProperty/decodedComponents(separator:)``. A part that stays keeps its text, so a comma
    /// that another client wrote bare in one of them is still bare. Only empty parts remove the property.
    public mutating func setComponents(_ components: [String], separator: Character, for name: String) {
        func trimmed(_ parts: [String]) -> [String] {
            Array(parts.prefix((parts.lastIndex { !$0.isEmpty } ?? -1) + 1))
        }
        let written = property(name).map { ContentLine.splitUnescaped($0.rawValue, on: separator) } ?? []
        let before = written.map(ContentLine.unescape)
        guard trimmed(components) != trimmed(before) else { return }
        guard !trimmed(components).isEmpty else { return remove(at: indices(name)) }
        let parts = components.enumerated().map { index, part in
            index < before.count && before[index] == part ? written[index] : ContentLine.escape(part)
        }
        editFirst(name) { $0.replaceValue(parts.joined(separator: String(separator))) }
    }

    // MARK: - Helpers

    private func text(_ name: String) -> String? {
        property(name).map { $0.decodedValue() }.flatMap { $0.isEmpty ? nil : $0 }
    }

    func indices(_ name: String) -> [Int] { properties.indices.filter { properties[$0].isNamed(name) } }

    private mutating func editFirst(_ name: String, _ edit: (inout DirectoryProperty) -> Void) {
        if let index = properties.firstIndex(where: { $0.isNamed(name) }) {
            edit(&properties[index])
        } else {
            var property = DirectoryProperty(name: name, value: "")
            edit(&property)
            properties.append(property)
        }
    }
}

extension DirectoryProperty {
    /// A new value on the same line. What described the old one goes with it: its encoding, and
    /// `VALUE` when the new value is not of that kind.
    mutating func replaceValue(_ rawValue: String) {
        self.rawValue = rawValue
        parameters.removeAll { parameter in
            switch parameter.name.uppercased() {
            case "ENCODING", "CHARSET": true
            case "VALUE": parameter.values.first?.uppercased() != "URI" || !ContentLine.hasScheme(rawValue)
            default: false
            }
        }
    }

    /// Sets or, with nil, removes one parameter, where it stands if it is there.
    mutating func setParameter(_ name: String, _ value: String?) {
        let index = parameters.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        switch (index, value) {
        case (let index?, let value?): parameters[index].values = [value]
        case (let index?, nil): parameters.remove(at: index)
        case (nil, let value?): parameters.append(DirectoryParameter(name: name, values: [value]))
        case (nil, nil): break
        }
    }
}

/// `GENDER:F;Lady`: a code, and the words the person uses.
public struct VCardGender: Sendable, Equatable {
    /// `F`, `M`, `O`, `N` or `U` (``ContactChoice/genders``), or whatever the card has there.
    public var code: String
    public var identity: String

    public init(code: String, identity: String = "") {
        self.code = code.trimmingCharacters(in: .whitespaces).uppercased()
        self.identity = identity
    }

    public var isEmpty: Bool { code.isEmpty && identity.isEmpty }

    var rawValue: String {
        ContentLine.escape(code) + (identity.isEmpty ? "" : ";" + ContentLine.escape(identity))
    }
}

/// `X-MANAGERSNAME;UID=…:Name`. A card from elsewhere may have only the name.
public struct VCardManager: Sendable, Equatable {
    public var name: String
    public var uid: String?

    public init(name: String, uid: String?) {
        self.name = name
        self.uid = uid
    }
}

/// `GEO`, a pair in vCard 3.0 (`52.52;13.405`) and a URI in 4.0 (`geo:52.52,13.405`). The server
/// gives a 4.0 card's URI out in 3.0 unchanged, so a 3.0 card can have either.
public struct VCardGeo: Sendable, Equatable {
    public let latitude: Double
    public let longitude: Double

    /// Nil outside the globe.
    public init?(latitude: Double, longitude: Double) {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Either spelling, and a pair with a comma, which people type and some clients write.
    public init?(_ text: String) {
        var text = ContentLine.unescape(text).trimmingCharacters(in: .whitespaces)
        var separators: Set<Character> = [";", ","]
        if text.lowercased().hasPrefix("geo:") {
            // geo:52.52,13.405,34;u=10?z=12: altitude and what follows is not ours.
            text = String(text.dropFirst(4).prefix { $0 != ";" && $0 != "?" })
            separators = [","]
        }
        let parts = text.split(whereSeparator: separators.contains).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 2, let latitude = Double(parts[0]), let longitude = Double(parts[1]) else { return nil }
        self.init(latitude: latitude, longitude: longitude)
    }

    public func text(asURI: Bool) -> String {
        asURI
            ? "geo:\(Self.format(latitude)),\(Self.format(longitude))"
            : "\(Self.format(latitude));\(Self.format(longitude))"
    }

    /// Six decimals are 11 cm. Never an exponent, never the user's decimal comma.
    private static func format(_ value: Double) -> String {
        var text = String(format: "%.6f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text == "-0" ? "0" : text
    }
}
