// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// Reads xCard (RFC 6351): `<vcards>` with a `<vcard>` for each contact.
///
/// The file comes from anybody. Nothing outside it is ever loaded, and a file with a document
/// type is refused: that is where entities are declared, an address book has no use for them,
/// and they are how a small file becomes a large one.
public enum XCardReader {
    public static func read(
        _ data: Data, maximumBytes: Int = VCardFileContents.maximumBytes
    ) throws(VCardFileError) -> VCardFileContents {
        guard data.count <= maximumBytes else { throw .tooLarge(maximumBytes: maximumBytes) }
        // `XMLParser` does not tell its delegate about every declaration. A document type comes
        // before the root, so the same text inside a note is not one.
        let root = data.range(of: Data("<vcard".utf8))?.lowerBound ?? data.endIndex
        guard data[..<root].range(of: Data("<!DOCTYPE".utf8)) == nil, !hasEndlessTag(data) else { throw .unreadable }
        let delegate = XCardDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), !delegate.isRefused else { throw .unreadable }
        return VCardFileContents(cards: delegate.cards, skippedCount: delegate.skippedCount)
    }

    /// The parser compares each attribute of an element with all the others: two megabytes of them in one
    /// tag took 14 seconds, and 64 would not end. A tag of an xCard has one short attribute at most.
    private static func hasEndlessTag(_ data: Data) -> Bool {
        var length: Int?
        for byte in data {
            switch byte {
            case UInt8(ascii: "<"): length = 0
            case UInt8(ascii: ">"): length = nil
            default:
                guard let known = length else { continue }
                if known == maximumTagLength { return true }
                length = known + 1
            }
        }
        return false
    }

    private static let maximumTagLength = 8 * 1024
}

private final class XCardDelegate: NSObject, XMLParserDelegate {
    private struct Element {
        var name: String
        var attributes: [String: String]
        var text = ""
        var children: [Element] = []
    }

    private static let namespace = "urn:ietf:params:xml:ns:vcard-4.0"
    /// vcard, group, property, parameters, parameter, value: a card is never deeper than this.
    private static let maximumDepth = 8
    /// In one card. Each element costs a hundred times its shortest spelling in memory, and a file full of
    /// them in one card took 5 GB.
    private static let maximumElements = 100_000

    private(set) var cards: [VCard] = []
    private(set) var skippedCount = 0
    private(set) var isRefused = false

    private var hasRoot = false
    /// Open elements from `<vcard>` down; empty between cards.
    private var open: [Element] = []
    private var elementCount = 0
    /// How deep inside an element of another namespace, which is an extension and left out.
    private var foreignDepth = 0

    private func refuse(_ parser: XMLParser) {
        isRefused = true
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        let isOurs = namespaceURI == nil || namespaceURI == "" || namespaceURI == Self.namespace
        if !hasRoot {
            hasRoot = true
            guard isOurs, elementName == "vcards" || elementName == "vcard" else { return refuse(parser) }
        }
        if foreignDepth > 0 || !isOurs {
            foreignDepth += 1
        } else if !open.isEmpty || elementName == "vcard" {
            elementCount = open.isEmpty ? 1 : elementCount + 1
            guard open.count < Self.maximumDepth, elementCount <= Self.maximumElements else { return refuse(parser) }
            open.append(Element(name: elementName, attributes: attributes))
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard foreignDepth == 0, !open.isEmpty else { return }
        open[open.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        self.parser(parser, foundCharacters: String(decoding: block, as: UTF8.self))
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?
    ) {
        if foreignDepth > 0 {
            foreignDepth -= 1
            return
        }
        guard let element = open.popLast() else { return }
        if !open.isEmpty {
            open[open.count - 1].children.append(element)
        } else if let card = Self.card(element) {
            cards.append(card)
        } else {
            skippedCount += 1
        }
    }

    /// For a file in an encoding the check for a document type does not read.
    func parser(
        _ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?
    ) { refuse(parser) }

    // MARK: - From elements to a card

    private static func card(_ element: Element) -> VCard? {
        var properties: [TypedCardProperty] = []
        for child in element.children {
            if child.name == "group" {
                properties += child.children.map { property($0, group: child.attributes["name"]) }
            } else {
                properties.append(property(child, group: nil))
            }
        }
        // An empty `<vcard/>` is no contact.
        return properties.isEmpty ? nil : TypedCardProperty.card(properties)
    }

    private static func property(_ element: Element, group: String?) -> TypedCardProperty {
        var property = TypedCardProperty(group: group, name: element.name, type: "text", values: [])
        for parameter in element.children.first(where: { $0.name == "parameters" })?.children ?? [] {
            property.parameters.append(DirectoryParameter(name: parameter.name, values: parameter.children.map(\.text)))
        }
        let values = element.children.filter { $0.name != "parameters" }
        if values.contains(where: { !valueTypes.contains($0.name) }) {
            property.values = [.structured(components(of: values, in: element.name))]
        } else if element.name == "org" {
            property.values = [.structured(values.map { [$0.text] })]
        } else {
            property.type = values.first?.name ?? "text"
            property.values = values.map { .single($0.text) }
        }
        return property
    }

    /// N and ADR by the names of their components, so that one left out does not move the others.
    private static func components(of values: [Element], in name: String) -> [[String]] {
        guard let order = componentNames[name] else { return values.map { [$0.text] } }
        return order.map { component in
            let texts = values.filter { $0.name == component }.map(\.text)
            return texts.isEmpty ? [""] : texts
        }
    }

    private static let componentNames = [
        "n": ["surname", "given", "additional", "prefix", "suffix"],
        "adr": ["pobox", "ext", "street", "locality", "region", "code", "country"],
    ]

    private static let valueTypes: Set<String> = [
        "text", "uri", "date", "time", "date-time", "date-and-or-time", "timestamp", "boolean", "integer", "float",
        "utc-offset", "language-tag", "unknown",
    ]
}
