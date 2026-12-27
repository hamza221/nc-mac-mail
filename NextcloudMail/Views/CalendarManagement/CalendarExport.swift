// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore

/// A calendar as one `.ics` file, made from the mirror
/// ([ADR-0232](../../../docs/decisions/0232-a-calendar-is-exported-from-the-mirror.md)).
nonisolated struct CalendarExport: Sendable {
    let data: Data
    /// Objects that could not be read, and are not in the file.
    let unreadable: Int

    /// Time zones once each. Everything else is as the server has it, in its order.
    init(_ objects: [CalendarObjectRecord], name: String, color: String?) {
        var file = ICalendar()
        file.root.addProperty(DirectoryProperty(name: "X-WR-CALNAME", value: CalendarObjects.escape(name)))
        if let color { file.root.addProperty(DirectoryProperty(name: "X-APPLE-CALENDAR-COLOR", value: color)) }
        var zones: [ICalComponent] = []
        var known: Set<String> = []
        var entries: [ICalComponent] = []
        var unreadable = 0
        for object in objects {
            guard let calendar = try? ICalendar.parse(object.ics) else {
                unreadable += 1
                continue
            }
            for part in calendar.root.components {
                guard part.name.uppercased() == "VTIMEZONE" else {
                    entries.append(part)
                    continue
                }
                // As the server's own export does: the first of a name is taken for all.
                if known.insert(part.property("TZID")?.rawValue ?? "").inserted { zones.append(part) }
            }
        }
        file.root.components = zones + entries
        data = file.serialize()
        self.unreadable = unreadable
    }

    /// The name without what a file name cannot hold.
    static func fileName(_ calendar: String) -> String {
        let name = calendar.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return (name.isEmpty ? String(localized: "Calendar") : name) + ".ics"
    }
}

extension CalendarManagementCenter {
    /// Asks where to, and writes the calendar there. Works offline.
    func export(_ calendar: CalendarInfo) async {
        guard let store = shell?.store, let record = try? await store.calendar(id: calendar.id) else { return }
        guard record.lastSyncAt != nil else {
            failure = Failure(
                title: String(localized: "“\(calendar.name)” cannot be exported yet"),
                message: String(localized: "Its events are still being downloaded. Try again in a moment."))
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = CalendarExport.fileName(calendar.name)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await export(calendar, color: record.color, to: url)
    }

    func export(_ calendar: CalendarInfo, color: String?, to url: URL) async {
        do {
            guard let store = shell?.store else { return }
            let objects = try await store.calendarObjects(calendarId: calendar.id)
            let name = calendar.name
            let unreadable = try await Task.detached(priority: .userInitiated) {
                let file = CalendarExport(objects, name: name, color: color)
                try file.data.write(to: url, options: .atomic)
                return file.unreadable
            }.value
            guard unreadable > 0 else { return }
            failure = Failure(
                title: String(localized: "“\(calendar.name)” was exported, but not all of it"),
                message: unreadable == 1
                    ? String(localized: "1 event could not be read and is not in the file.")
                    : String(localized: "\(unreadable) events could not be read and are not in the file."))
        } catch {
            Self.logger.error("exporting failed: \(String(describing: error), privacy: .private)")
            failure = Failure(
                title: String(localized: "“\(calendar.name)” could not be exported"),
                message: String(localized: "The file could not be written."))
        }
    }

    /// Asks for calendar files. Each gets an import window of its own, and so a calendar of its own.
    static func chooseFiles() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.calendarEvent]
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Import")
        return panel.runModal() == .OK ? panel.urls : []
    }
}
