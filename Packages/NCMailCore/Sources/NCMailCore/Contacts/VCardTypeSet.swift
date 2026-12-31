// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// A property's TYPE as what it is: a set. `TYPE=WORK,CELL`, `TYPE=cell;TYPE=work` and
/// `TYPE="cell,work"` are one choice.
///
/// `PREF` and `INTERNET` are left out: the first is a flag with its own accessor, the second is
/// on every address and says nothing. Writing a set keeps both on the line.
public struct VCardTypeSet: Sendable, Hashable, CustomStringConvertible {
    /// Uppercase, without repeats, in the order they were written.
    public let values: [String]

    public init(_ values: [String] = []) {
        var seen: Set<String> = []
        self.values = values.flatMap(Self.split).map { $0.uppercased() }
            .filter { !Self.hidden.contains($0) && seen.insert($0).inserted }
    }

    /// `WORK,CELL`, the way web Contacts spells a choice.
    public init(_ list: String) { self.init([list]) }

    public var isEmpty: Bool { values.isEmpty }
    /// `WORK,CELL`: ``init(_:)-(String)`` reads it back.
    public var description: String { values.joined(separator: ",") }

    public func contains(_ type: String) -> Bool { values.contains(type.uppercased()) }

    public static func == (lhs: Self, rhs: Self) -> Bool { Set(lhs.values) == Set(rhs.values) }
    public func hash(into hasher: inout Hasher) { hasher.combine(Set(values)) }

    static let hidden: Set<String> = ["PREF", "INTERNET"]

    /// One written value can hold several types: sabre quotes the whole list.
    static func split(_ value: String) -> [String] {
        value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension VCardTypeSet: ExpressibleByStringLiteral, ExpressibleByArrayLiteral {
    public init(stringLiteral value: String) { self.init(value) }
    public init(arrayLiteral elements: String...) { self.init(elements) }
}

extension DirectoryProperty {
    /// TYPE values as written, quoted lists split, plus vCard 2.1's bare tokens.
    var typeValues: [String] {
        parameterValues("TYPE").flatMap(VCardTypeSet.split) + parameters.filter(\.isBareType).map(\.name)
    }

    public var types: VCardTypeSet { VCardTypeSet(typeValues) }

    /// Both spellings of "preferred": vCard 3.0 `TYPE=PREF` and 4.0 `PREF=n`.
    public var isPreferred: Bool {
        parameter("PREF") != nil || typeValues.contains { $0.caseInsensitiveCompare("PREF") == .orderedSame }
    }

    /// Replaces the types and nothing else on the line. The same set leaves the line as it is.
    public mutating func setTypes(_ types: VCardTypeSet) {
        guard types != self.types else { return }
        let kept = typeValues.filter { VCardTypeSet.hidden.contains($0.uppercased()) }
        replaceTypeValues(types.values + kept)
    }

    mutating func replaceTypeValues(_ values: [String]) {
        var parameters = parameters
        let isType = { (parameter: DirectoryParameter) in
            parameter.isBareType || parameter.name.caseInsensitiveCompare("TYPE") == .orderedSame
        }
        let position = parameters.firstIndex(where: isType) ?? 0
        parameters.removeAll(where: isType)
        if !values.isEmpty { parameters.insert(DirectoryParameter(name: "TYPE", values: values), at: position) }
        self.parameters = parameters
    }
}

extension DirectoryParameter {
    /// vCard 2.1 wrote `TEL;HOME;VOICE:`, a parameter with a name and no value.
    fileprivate var isBareType: Bool { values.isEmpty && !Self.nonTypes.contains(name.uppercased()) }

    private static let nonTypes: Set<String> = ["ENCODING", "CHARSET", "VALUE", "LANGUAGE", "PREF", "TYPE"]
}
