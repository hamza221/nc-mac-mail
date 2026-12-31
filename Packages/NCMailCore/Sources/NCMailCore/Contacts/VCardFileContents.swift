// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The cards of a jCard or xCard file. A card that cannot be understood is counted, not guessed
/// at, and does not cost the others (ADR-0156).
public struct VCardFileContents: Sendable, Equatable {
    public let cards: [VCard]
    public let skippedCount: Int

    /// Far more than an address book with pictures, far less than what stops the app.
    public static let maximumBytes = 64 * 1024 * 1024
    /// Each becomes a request of its own. This many take a server some hours, and a file of the size above can
    /// have two million (ADR-0290).
    public static let maximumCards = 50_000
}

/// Why a file as a whole gives nothing.
public enum VCardFileError: Error, Sendable, Equatable {
    case tooLarge(maximumBytes: Int)
    case tooManyCards(maximum: Int)
    /// Not the format, damaged, or with declarations no address book needs.
    case unreadable
}

/// One property as jCard and xCard both describe it: a name, a value type and decoded values.
/// Turning it into a content line, with the escapes and `VALUE` that line needs, is the same work.
struct TypedCardProperty {
    var group: String?
    var name: String
    var parameters: [DirectoryParameter] = []
    /// `text`, `uri`, `date-and-or-time`, … `unknown` means the value is already vCard text.
    var type: String
    var values: [Value]

    enum Value {
        case single(String)
        /// N, ADR, ORG, GENDER: components, each of which can be a list.
        case structured([[String]])
    }

    /// Nil when a name is none: a colon or a line break in one would write other properties.
    func contentLine() -> DirectoryProperty? {
        let name = name.uppercased()
        guard Self.isToken(name), !["BEGIN", "END"].contains(name), parameters.allSatisfy({ Self.isToken($0.name) }),
            group.map(Self.isToken) ?? true
        else { return nil }
        let texts = values.map { value in
            switch value {
            case .single(let text): written(text, in: name)
            case .structured(let components):
                components.map { $0.map(ContentLine.escape).joined(separator: ",") }.joined(separator: ";")
            }
        }
        // `VALUE` is said by the type, and TYPE and the like are written in capitals.
        var parameters = parameters.filter { $0.name.caseInsensitiveCompare("VALUE") != .orderedSame }
            .map { DirectoryParameter(name: $0.name.uppercased(), values: $0.values) }
        if let valueType = valueParameter(for: name) {
            parameters.append(DirectoryParameter(name: "VALUE", values: [valueType]))
        }
        return DirectoryProperty(group: group, name: name, parameters: parameters, value: texts.joined(separator: ","))
    }

    private func written(_ text: String, in name: String) -> String {
        switch type {
        // sabre calls GEO text, and splits its URI at the comma.
        case "text":
            Self.uris.contains(name) && ContentLine.hasScheme(text)
                ? ContentLine.oneLine(text) : ContentLine.escape(text)
        case "date", "date-time", "date-and-or-time", "timestamp", "time": ContentLine.oneLine(Self.basicDate(text))
        case "utc-offset": ContentLine.oneLine(text.replacingOccurrences(of: ":", with: ""))
        default: ContentLine.oneLine(text)
        }
    }

    /// jCard writes `2010-06-21T14:00:00`, vCard 4.0 `20100621T140000`. `1985-04` and `---14`
    /// are the same in both.
    static func basicDate(_ text: String) -> String {
        let parts = text.split(separator: "T", maxSplits: 1, omittingEmptySubsequences: false)
        guard let date = parts.first else { return text }
        var result = String(date)
        if date.hasPrefix("--"), !date.hasPrefix("---") {
            result = "--" + date.dropFirst(2).filter { $0 != "-" }
        } else if date.count(where: { $0 == "-" }) == 2 {
            result = date.filter { $0 != "-" }
        }
        return parts.count == 2 ? result + "T" + parts[1].filter { $0 != ":" } : result
    }

    /// The `VALUE` a line needs because its value is not of the kind its name promises.
    private func valueParameter(for name: String) -> String? {
        switch type {
        case "unknown":
            return nil
        case "text":
            if Self.dates.contains(name) { return "text" }
            guard Self.uris.contains(name), name != "UID" else { return nil }
            let isURI = values.contains {
                if case .single(let text) = $0 { ContentLine.hasScheme(text) } else { false }
            }
            return isURI ? nil : "text"
        case "uri":
            return Self.uris.contains(name) ? nil : "uri"
        case "date", "date-time", "date-and-or-time":
            return Self.dates.contains(name) ? nil : type
        case "timestamp":
            return name == "REV" ? nil : type
        case "language-tag":
            return name == "LANG" ? nil : type
        default:
            return type
        }
    }

    private static let uris: Set<String> = [
        "SOURCE", "PHOTO", "IMPP", "GEO", "LOGO", "MEMBER", "RELATED", "SOUND", "UID", "URL", "FBURL", "CALADRURI",
        "CALURI", "KEY",
    ]
    private static let dates: Set<String> = ["BDAY", "ANNIVERSARY", "DEATHDATE"]

    private static func isToken(_ text: String) -> Bool {
        !text.isEmpty
            && text.utf8.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                    UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
                    true
                default: false
                }
            }
    }

    /// A card of such properties, or nil when one of them cannot be written.
    static func card(_ properties: [TypedCardProperty]) -> VCard? {
        var card = VCard(version: "4.0")
        for property in properties {
            guard let line = property.contentLine() else { return nil }
            if line.isNamed("VERSION") {
                card.properties[0] = line
            } else {
                card.properties.append(line)
            }
        }
        return card
    }
}
