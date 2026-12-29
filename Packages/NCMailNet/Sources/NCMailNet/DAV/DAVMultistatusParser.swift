// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// Parses a `207 Multi-Status` body with Foundation's `XMLParser` — streaming,
/// namespace-aware, and no new dependency (definition of done).
///
/// The grammar it understands is RFC 4918's: `multistatus > response >
/// (href, status | propstat > (prop, status))`, plus RFC 6578's top-level
/// `sync-token`. Properties keep whatever shape they had: text, `href`
/// children, or the tree of named child elements.
final class DAVMultistatusParser: NSObject, XMLParserDelegate {
    private var stack: [DAVQualifiedName] = []

    private var responses: [DAVResource] = []
    private var topSyncToken: String?

    // Current response
    private var responseHref: String?
    private var responseStatus: Int?
    private var propstats: [DAVPropstat] = []

    // Current propstat
    private var propstatStatus: Int?
    private var propstatProperties: [DAVQualifiedName: DAVPropertyValue] = [:]

    // Current property inside prop
    private var propertyName: DAVQualifiedName?
    private var propertyText = ""
    private var propertyHrefs: [String] = []
    private var propertyElements: [DAVElement] = []
    /// Elements inside the property that have not closed yet, outermost first.
    private var openElements: [DAVElement] = []

    // Plain text accumulators for href/status/sync-token
    private var textBuffer = ""

    private var parseError: (any Error)?

    static func parse(_ data: Data) throws -> DAVMultistatus {
        let delegate = DAVMultistatusParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse(), delegate.parseError == nil else {
            throw DAVError.invalidResponse("multistatus XML did not parse")
        }
        return DAVMultistatus(responses: delegate.responses, syncToken: delegate.topSyncToken)
    }

    // MARK: - XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        let name = DAVQualifiedName(namespaceURI ?? "", elementName)
        stack.append(name)
        textBuffer = ""

        let depth = stack.count
        if isDAV(name, "response"), depth == 2 {
            responseHref = nil
            responseStatus = nil
            propstats = []
        } else if isDAV(name, "propstat"), depth == 3 {
            propstatStatus = nil
            propstatProperties = [:]
        } else if propertyName != nil {
            openElements.append(DAVElement(name, attributes: attributes))
        } else if isInsideProp() {
            // A property element directly inside prop.
            propertyName = name
            propertyText = ""
            propertyHrefs = []
            propertyElements = []
            openElements = []
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if propertyName == nil {
            textBuffer += string
        } else if openElements.isEmpty {
            propertyText += string
        } else {
            openElements[openElements.count - 1].text += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        let name = DAVQualifiedName(namespaceURI ?? "", elementName)
        let depth = stack.count
        defer { stack.removeLast() }

        if let currentProperty = propertyName {
            if let element = openElements.popLast() {
                if !openElements.isEmpty {
                    openElements[openElements.count - 1].children.append(element)
                } else if isDAV(name, "href") {
                    propertyHrefs.append(element.trimmedText)
                } else {
                    propertyElements.append(element)
                }
            } else {
                propstatProperties[currentProperty] = resolvedPropertyValue()
                propertyName = nil
            }
            return
        }

        if isDAV(name, "href"), depth == 3 {
            responseHref = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if isDAV(name, "status") {
            let status = DAVMultistatusParser.statusCode(textBuffer)
            if depth == 3 {
                responseStatus = status
            } else if depth == 4 {
                propstatStatus = status
            }
        } else if isDAV(name, "propstat"), depth == 3 {
            propstats.append(DAVPropstat(status: propstatStatus ?? 0, properties: propstatProperties))
        } else if isDAV(name, "response"), depth == 2 {
            responses.append(
                DAVResource(href: responseHref ?? "", status: responseStatus, propstats: propstats))
        } else if isDAV(name, "sync-token"), depth == 2 {
            topSyncToken = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred error: any Error) {
        parseError = error
    }

    // MARK: - Helpers

    private func isDAV(_ name: DAVQualifiedName, _ local: String) -> Bool {
        name.namespace == DAVQualifiedName.dav && name.name == local
    }

    /// True when the element now opening sits directly inside a `prop`.
    private func isInsideProp() -> Bool {
        stack.count >= 2 && isDAV(stack[stack.count - 2], "prop")
    }

    private func resolvedPropertyValue() -> DAVPropertyValue {
        if !propertyHrefs.isEmpty { return .hrefs(propertyHrefs) }
        if !propertyElements.isEmpty { return .elements(propertyElements) }
        // Text kept exactly as parsed: address-data is a whole vCard whose
        // trailing line ending matters. All-whitespace means empty.
        if propertyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        return .text(propertyText)
    }

    /// `HTTP/1.1 507 Insufficient Storage` → 507.
    static func statusCode(_ line: String) -> Int {
        let parts = line.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard parts.count >= 2, let code = Int(parts[1]) else { return 0 }
        return code
    }
}

/// Parses sabre's `d:error` body: the exception class and its message, which
/// are the only diagnostics the server gives for a 4xx on a DAV route — and
/// the `no-uid-conflict` precondition's href (RFC 4791 §5.3.2.1 for calendars,
/// RFC 6352 §6.3.2.1 for address books), which names the object that already
/// holds the UID.
final class DAVErrorBodyParser: NSObject, XMLParserDelegate {
    struct Parsed: Equatable {
        var exception: String?
        var message: String?
        var uidConflictHref: String?
    }

    private var stack: [DAVQualifiedName] = []
    private var text = ""
    private var parsed = Parsed()

    static func parse(_ data: Data) -> Parsed {
        guard !data.isEmpty else { return Parsed() }
        let delegate = DAVErrorBodyParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        _ = parser.parse()
        return delegate.parsed
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        stack.append(DAVQualifiedName(namespaceURI ?? "", elementName))
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        defer { stack.removeLast() }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if namespaceURI == DAVQualifiedName.dav, elementName == "href",
            let condition = stack.dropLast().last, condition.name == "no-uid-conflict",
            condition.namespace == DAVQualifiedName.caldav || condition.namespace == DAVQualifiedName.carddav
        {
            parsed.uidConflictHref = value
        }
        guard namespaceURI == DAVQualifiedName.sabre else { return }
        if elementName == "exception" { parsed.exception = value }
        if elementName == "message" { parsed.message = value }
    }
}
