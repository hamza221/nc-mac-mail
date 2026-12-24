// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import UniformTypeIdentifiers

nonisolated extension EventSeed {
    /// The most of a text that is kept, in characters. An event is not the place for a book, and
    /// this runs on whatever the user had selected.
    private static let maximumNotes = 20_000
    private static let maximumTitle = 200
    /// Looking for a date is slower than linear on long text.
    private static let searched = 5_000

    /// - Parameter calendar: where a date in the text is, and what a day is.
    init(_ source: EventText, calendar: Calendar) {
        self.init()
        let text = String((source.text ?? "").prefix(Self.maximumNotes))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let given = source.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let first = given.isEmpty ? lines.first ?? "" : given
        title = String(first.prefix(Self.maximumTitle))
        // A title that says everything is not repeated below it.
        notes = ([text == title ? "" : text] + source.urls).filter { !$0.isEmpty }.joined(separator: "\n")
        if title.isEmpty, let url = source.urls.first { title = String(url.prefix(Self.maximumTitle)) }

        guard let found = Self.date(in: "\(given)\n\(text)", calendar: calendar) else { return }
        isAllDay = found.isAllDay
        start = found.isAllDay ? calendar.startOfDay(for: found.date) : found.date
        if found.isAllDay, let start {
            end = calendar.date(byAdding: .day, value: 1, to: start)
        } else if found.duration > 0 {
            end = found.date.addingTimeInterval(found.duration)
        }
    }

    private static func date(
        in text: String, calendar: Calendar
    ) -> (date: Date, duration: TimeInterval, isAllDay: Bool)? {
        let text = String(text.prefix(searched))
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
            let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let date = match.date
        else { return nil }
        // A day without a time comes back as noon, and does not say so.
        let words = (text as NSString).substring(with: match.range)
        let isNoon = calendar.component(.hour, from: date) == 12 && calendar.component(.minute, from: date) == 0
        let saysTime = words.contains(/(^|[^0-9])12([^0-9]|$)|noon|midi|mittag/.ignoresCase())
        return (date, match.duration, isNoon && match.duration == 0 && !saysTime)
    }
}

nonisolated extension EventText {
    /// Text of a file that is no calendar: its name is the title, and its text the notes.
    init(file: URL) {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        title = file.deletingPathExtension().lastPathComponent
        guard UTType(filenameExtension: file.pathExtension)?.conforms(to: .plainText) == true,
            let handle = try? FileHandle(forReadingFrom: file)
        else { return }
        defer { try? handle.close() }
        // Only the beginning is used, so only that is read.
        guard let data = try? handle.read(upToCount: 100_000) else { return }
        text = String(decoding: data, as: UTF8.self)
    }
}
