// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Times the user offers, as they are written into a message. The time zone is always said: whoever reads
/// it may be in another one.
nonisolated struct FreeTimesText: Equatable, Sendable {
    let times: [DateInterval]
    let when: EventWhen

    var heading: String {
        let city = EventEditorText.city(when.calendar.timeZone.identifier)
        let place = hasOneOffset ? [city, times.first.map { offset($0.start) }].compactMap(\.self) : [city]
        return String(localized: "I am free at these times (\(place.joined(separator: ", "))):")
    }

    /// "Thu, 14 Jan 2027, 10:00 – 11:00", with the offset where the clocks change between two times.
    var lines: [String] {
        times.map { hasOneOffset ? Self.range($0, when: when) : "\(Self.range($0, when: when)) \(offset($0.start))" }
    }

    var html: String {
        let items = lines.map { "<li>\(QuoteBlock.escape($0))</li>" }.joined()
        return "<p>\(QuoteBlock.escape(heading))</p><ul>\(items)</ul><p></p>"
    }

    var plain: String { ([heading] + lines.map { "- \($0)" }).joined(separator: "\n") + "\n" }

    static func range(_ time: DateInterval, when: EventWhen) -> String {
        when.full(time.start, time.end, isAllDay: false)
    }

    private var hasOneOffset: Bool {
        Set(times.map { when.calendar.timeZone.secondsFromGMT(for: $0.start) }).count <= 1
    }

    /// "GMT+1".
    private func offset(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(locale: when.locale, calendar: when.calendar, timeZone: when.calendar.timeZone)
                .timeZone(.localizedGMT(.short)))
    }
}

extension ComposerModel {
    func insert(freeTimes text: FreeTimesText) { insertAtCaret(html: text.html, plain: text.plain) }

    /// The page's name as a link, and in plain text its address behind the name.
    func insert(booking link: BookingLink) {
        let address = link.url.absoluteString
        insertAtCaret(
            html: "<a href=\"\(QuoteBlock.escape(address))\">\(QuoteBlock.escape(link.name))</a>",
            plain: "\(link.name): \(address)")
    }

    private func insertAtCaret(html: String, plain: String) {
        if document.mode == .rich {
            insert(textBlock: EditorTextBlock(title: "", html: html))
        } else if let textView = document.textView {
            // Not as a text block: those go through HTML, which has no line breaks of its own.
            textView.insertText(plain, replacementRange: textView.selectedRange())
        }
    }
}
