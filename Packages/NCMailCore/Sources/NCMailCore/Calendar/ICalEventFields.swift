// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// What an event editor sets, each on its own line. A value that is already there is not written
/// again, so its line keeps the spelling and the parameters another client gave it.
extension ICalComponent {
    /// The unescaped text of a property, nil when it is missing or empty.
    public func text(_ name: String) -> String? {
        property(name)?.decodedValue().nonEmpty
    }

    /// Nil or empty removes the property. New text drops parameters such as `ALTREP`, and the copies
    /// other clients keep of the old one: they would go on showing it.
    public mutating func setText(_ name: String, to text: String?) {
        guard text?.nonEmpty != self.text(name) else { return }
        for copy in Self.copies[name.uppercased()] ?? [] { removeProperties(copy) }
        if let text = text?.nonEmpty {
            setProperty(name, to: ContentLine.escape(text))
        } else {
            removeProperties(name)
        }
    }

    private static let copies = ["DESCRIPTION": ["X-ALT-DESC"], "LOCATION": ["X-APPLE-STRUCTURED-LOCATION"]]

    /// A property with a fixed set of values, such as `STATUS`, in capitals.
    public func keyword(_ name: String) -> String? { property(name)?.rawValue.uppercased().nonEmpty }

    public mutating func setKeyword(_ name: String, to value: String?) {
        guard value?.uppercased() != keyword(name) else { return }
        if let value { setProperty(name, to: value) } else { removeProperties(name) }
    }

    /// The categories of every `CATEGORIES` line, without repetitions. New ones get a line of their
    /// own, and only a line that loses one is written again.
    public var categories: [String] {
        get {
            var seen: Set<String> = []
            return properties("CATEGORIES").flatMap(Self.names).filter { seen.insert($0).inserted }
        }
        set {
            let old = categories
            guard newValue != old else { return }
            for index in properties.indices.reversed() where properties[index].isNamed("CATEGORIES") {
                let names = Self.names(properties[index])
                let kept = names.filter(newValue.contains)
                if kept.isEmpty {
                    properties.remove(at: index)
                } else if kept.count < names.count {
                    properties[index].rawValue = Self.list(kept)
                }
            }
            let added = newValue.filter { !old.contains($0) }
            if !added.isEmpty { addProperty(DirectoryProperty(name: "CATEGORIES", value: Self.list(added))) }
        }
    }

    private static func names(_ property: DirectoryProperty) -> [String] {
        property.decodedComponents(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func list(_ names: [String]) -> String {
        names.map(ContentLine.escape).joined(separator: ",")
    }

    /// Replaces the lines of a property that can be there several times. Those that stay keep their
    /// place and their text.
    public mutating func setLines(_ name: String, to lines: [DirectoryProperty]) {
        let old = properties(name)
        guard lines != old else { return }
        let kept = lines.filter(old.contains)
        if lines.starts(with: kept), old.filter(kept.contains) == kept {
            let place = properties.lastIndex { $0.isNamed(name) }.map { $0 + 1 } ?? properties.endIndex
            properties.insert(contentsOf: lines.dropFirst(kept.count), at: place)
            properties.removeAll { $0.isNamed(name) && !lines.contains($0) }
        } else {
            // In another order: written as they come, where the first one was.
            let place = properties.firstIndex { $0.isNamed(name) } ?? properties.endIndex
            removeProperties(name)
            properties.insert(contentsOf: lines, at: place)
        }
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}

/// An `ATTACH` line. Nextcloud writes a link to the file with its name and id as parameters.
public struct ICalAttachment: Sendable, Equatable {
    public var property: DirectoryProperty

    public init(property: DirectoryProperty) {
        self.property = property
    }

    /// A file in Nextcloud, with the web client's parameters.
    ///
    /// - Parameters:
    ///   - path: from the root of the user's files, which is what the web client calls its name.
    ///   - link: the file's page.
    public init(path: String, link: String, type: String?, fileId: Int64, hasPreview: Bool) {
        var parameters: [DirectoryParameter] = []
        func add(_ name: String, _ value: String) {
            parameters.append(DirectoryParameter(name: name, values: [value]))
        }
        if let type { add("FMTTYPE", type) }
        add("FILENAME", path)
        add("X-NC-FILE-ID", String(fileId))
        add("X-NC-HAS-PREVIEW", String(hasPreview))
        property = DirectoryProperty(name: "ATTACH", parameters: parameters, value: link)
    }

    private func parameter(_ name: String) -> String? { property.parameter(name)?.values.joined(separator: ",") }

    /// Nil when the file itself is in the line, as Outlook and Apple do it.
    public var link: String? {
        let isInline = property.parameter("ENCODING") != nil || parameter("VALUE")?.uppercased() == "BINARY"
        return isInline ? nil : property.rawValue
    }

    /// The path of a file in Nextcloud, or whatever name another client gave.
    public var path: String? { parameter("FILENAME") ?? parameter("X-FILENAME") ?? parameter("X-APPLE-FILENAME") }

    /// The last part of the path or, without one, of the link.
    public var name: String? { (path ?? link)?.split(separator: "/").last.map(String.init) }

    public var type: String? { parameter("FMTTYPE") }
    public var fileId: Int64? { parameter("X-NC-FILE-ID").flatMap { Int64($0) } }

    /// Whether other people can open the link: the web client notes how the file is shared.
    public var isShared: Bool { !(parameter("X-NC-SHARED-TYPES") ?? "").isEmpty }

    /// Points at a public link instead of the file's page, which only its owner can open.
    public mutating func share(link: String) {
        property.rawValue = link
        // 3 is a link share (`IShare::TYPE_LINK`).
        property.parameters.append(DirectoryParameter(name: "X-NC-SHARED-TYPES", values: ["3"]))
    }
}

extension ICalComponent {
    public var attachments: [ICalAttachment] {
        get { properties("ATTACH").map(ICalAttachment.init(property:)) }
        set { setLines("ATTACH", to: newValue.map(\.property)) }
    }
}

extension ICalendar {
    /// A new event that says what `component` says, once: the web client's Duplicate. Everything
    /// about the series, the identity and the answers is left behind.
    ///
    /// - Parameter component: `component(at:)` of the occurrence that is copied.
    public func duplicate(
        of component: ICalComponent, uid: String = UUID().uuidString.lowercased(), timestamp: Date = Date()
    ) -> ICalendar {
        var copy = component
        for name in ["RECURRENCE-ID", "RRULE", "EXRULE", "RDATE", "EXDATE", "RELATED-TO", "LAST-MODIFIED"] {
            copy.removeProperties(name)
        }
        let now = ICalEvent.utcTimestamp(timestamp)
        copy.setProperty("UID", to: ContentLine.escape(uid))
        copy.setProperty("DTSTAMP", to: now)
        copy.setProperty("CREATED", to: now)
        copy.setProperty("SEQUENCE", to: "0")
        copy.resetAnswers(requestingReply: true)
        var result = ICalendar()
        result.root.components = timezones + [copy]
        return result
    }
}

extension ICalRecurrenceID {
    /// Seconds since 1970 of the slot, a day or a floating time read as if in UTC: how the web
    /// client's links name an occurrence.
    public var unixTime: Int? { stamp }
}
