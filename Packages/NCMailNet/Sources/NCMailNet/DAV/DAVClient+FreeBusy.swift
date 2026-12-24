// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
public import NCMailCore

extension DAVClient {
    /// Asks the server when `attendees` are busy, by RFC 6638 POST to the login's own outbox.
    ///
    /// `organizer` has to be one of the login's own addresses. Every attendee gets an answer
    /// of their own inside one 200: a person this server does not know comes back as `3.7`,
    /// which means unknown and never free.
    public func freeBusy(
        outbox: URL,
        organizer: String,
        attendees: [String],
        from start: Date,
        to end: Date
    ) async throws -> [FreeBusyAnswer] {
        let stamp = Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted)
        var request = ICalComponent(name: "VFREEBUSY")
        request.setProperty("UID", to: UUID().uuidString)
        request.setProperty("DTSTAMP", to: Date.now.formatted(stamp))
        request.setProperty("DTSTART", to: start.formatted(stamp))
        request.setProperty("DTEND", to: end.formatted(stamp))
        request.setProperty("ORGANIZER", to: "mailto:" + organizer)
        for attendee in attendees {
            request.addProperty(DirectoryProperty(name: "ATTENDEE", value: "mailto:" + attendee))
        }
        let root = ICalComponent(
            name: "VCALENDAR",
            properties: [
                DirectoryProperty(name: "VERSION", value: "2.0"),
                DirectoryProperty(name: "PRODID", value: "-//Nextcloud Mail for macOS//EN"),
                DirectoryProperty(name: "METHOD", value: "REQUEST"),
            ],
            components: [request])
        let (data, _) = try await send(
            method: "POST",
            url: outbox,
            headers: ["Content-Type": "text/calendar; charset=utf-8"],
            body: ICalendar(root: root).serialize()
        )
        return try ScheduleResponseParser.parse(data)
    }
}

/// Parses RFC 6638's `schedule-response`: one `response` per attendee, which is not a
/// multistatus and shares nothing with one.
final class ScheduleResponseParser: NSObject, XMLParserDelegate {
    private var answers: [FreeBusyAnswer] = []
    private var sawRoot = false
    private var text = ""
    private var recipient = ""
    private var status = ""
    private var calendarData: String?

    static func parse(_ data: Data) throws -> [FreeBusyAnswer] {
        let delegate = ScheduleResponseParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse(), delegate.sawRoot else {
            throw DAVError.invalidResponse("schedule-response XML did not parse")
        }
        return delegate.answers
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        text = ""
        if elementName == "schedule-response" { sawRoot = true }
        if elementName == "response" { (recipient, status, calendarData) = ("", "", nil) }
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
        switch elementName {
        case "href": recipient = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "request-status": status = text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "calendar-data": calendarData = text
        case "response":
            answers.append(
                FreeBusyAnswer(
                    address: CalendarAddress.email(fromMailto: recipient) ?? recipient,
                    status: status,
                    calendarData: calendarData))
        default: break
        }
    }
}
