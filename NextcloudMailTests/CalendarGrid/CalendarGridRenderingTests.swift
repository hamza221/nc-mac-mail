// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NextcloudUI
import QuartzCore
import SwiftUI
import Testing

@testable import NextcloudMail

/// Pictures and numbers for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_GRID_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/CalendarGridRenderingTests
/// ```
///
/// The files go to `ncmail-grid` in the sandbox's temporary directory; the timings to
/// `timings.txt` beside them.
@Suite(
    "Calendar grid: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_GRID_RENDER"] != nil))
@MainActor
struct CalendarGridRenderingTests {
    private let grid: GridFixture
    private let year: [CalendarGridItem]
    private let now: Date
    private let folder: URL

    init() throws {
        grid = try GridFixture()
        now = try grid.date("2027-01-14 10:40")
        year = CalendarGridSampleYear(yearOf: now, calendar: grid.calendar).items
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-grid")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private struct Look {
        let name: String
        var appearance = NSAppearance.Name.aqua
        var isRightToLeft = false
        var isIncreasedContrast = false
        var locale = Locale(identifier: "en_GB")
    }

    @Test func screenshots() throws {
        let looks = [
            Look(name: "light"), Look(name: "dark", appearance: .darkAqua),
            Look(name: "contrast", appearance: .accessibilityHighContrastAqua, isIncreasedContrast: true),
            Look(name: "contrast-dark", appearance: .accessibilityHighContrastDarkAqua, isIncreasedContrast: true),
            Look(name: "rtl", isRightToLeft: true, locale: Locale(identifier: "ar")),
        ]
        for look in looks {
            for mode in CalendarGridMode.allCases {
                let size = mode == .compactDay ? CGSize(width: 260, height: 700) : CGSize(width: 1_200, height: 800)
                try save("\(mode.rawValue)-\(look.name)", look, mode, items(for: mode), size: size)
            }
        }
        let light = Look(name: "light")
        try save("week-styles", light, .week, styles(), size: CGSize(width: 1_200, height: 800))
        try save(
            "week-styles-contrast",
            Look(name: "", appearance: .accessibilityHighContrastAqua, isIncreasedContrast: true), .week, styles(),
            size: CGSize(width: 1_200, height: 800))
        try save("month-styles", light, .month, styles(), size: CGSize(width: 1_200, height: 800))
        try save(
            "week-spring-forward", light, .week, [try grid.item("Night shift", "2027-03-28 01:30", "2027-03-28 03:30")],
            size: CGSize(width: 900, height: 1_060),
            date: try grid.date("2027-03-28"))
        try save(
            "month-no-weekends", light, .month, year, size: CGSize(width: 1_000, height: 700), showsWeekends: false)
        try save("list-empty", light, .list, [], size: CGSize(width: 800, height: 500))
        try legend()
        try dragging()
    }

    private func items(for mode: CalendarGridMode) throws -> [CalendarGridItem] {
        guard mode == .compactDay else { return year }
        var proposed = try grid.item("Menu tasting", "2027-01-14 11:00", "2027-01-14 12:00")
        proposed.answer = .proposed
        proposed.hasAttendees = true
        return year + [proposed]
    }

    /// One event of every style, all visible at once.
    private func styles() throws -> [CalendarGridItem] {
        let changes: [(String, (inout CalendarGridItem) -> Void)] = [
            ("Busy", { _ in }), ("Free", { $0.isFree = true }), ("Tentative", { $0.isTentative = true }),
            ("Invited", { $0.answer = .needsAction }), ("Proposed", { $0.answer = .proposed }),
            ("Declined", { $0.answer = .declined }), ("All declined", { $0.answer = .allDeclined }),
            ("Cancelled", { $0.isCancelled = true }), ("Attendees", { $0.hasAttendees = true }),
            ("Task", { $0.kind = .task(isCompleted: false) }), ("Done task", { $0.kind = .task(isCompleted: true) }),
        ]
        return try changes.enumerated().flatMap { index, change in
            try [("2027-01-14", false), ("2027-01-15", false), ("2027-01-16", true)].map { day, isAllDay in
                let hour = 9 + index
                var item = try grid.item(
                    change.0, isAllDay ? day : "\(day) \(hour):00", isAllDay ? "2027-01-17" : "\(day) \(hour):50",
                    allDay: isAllDay)
                item.id = "\(day)-\(change.0)"
                if day == "2027-01-15" { item.color = NCRGB(red8: 230, green8: 200, blue8: 60) }
                change.1(&item)
                return item
            }
        }
    }

    private func save(
        _ name: String, _ look: Look, _ mode: CalendarGridMode, _ items: [CalendarGridItem], size: CGSize,
        date: Date? = nil, showsWeekends: Bool = true
    ) throws {
        let host = GridHost(
            mode: mode, date: date ?? now, items: items,
            configuration: CalendarGridConfiguration(
                calendar: grid.calendar, showsWeekends: showsWeekends, showsWeekNumbers: true),
            now: now, size: size, locale: look.locale, isRightToLeft: look.isRightToLeft, appearance: look.appearance,
            isIncreasedContrast: look.isIncreasedContrast)
        defer { host.close() }
        host.settle(0.3)
        try #require(host.image()).write(to: folder.appending(path: "\(name).png"))
    }

    private func legend() throws {
        for (name, appearance) in [
            ("light", NSAppearance.Name.aqua), ("dark", .darkAqua), ("contrast", .accessibilityHighContrastAqua),
        ] {
            let view = NSHostingView(
                rootView: CalendarGridLegend().fixedSize().padding().background(.background).ncTheme(.nextcloud)
                    .environment(\._colorSchemeContrast, name == "contrast" ? .increased : .standard))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.borderless],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: appearance)
            window.contentView = view
            defer { window.close() }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: folder.appending(path: "legend-\(name).png"))
        }
    }

    private func dragging() throws {
        let host = GridHost(
            mode: .week, date: now, items: try styles(),
            configuration: CalendarGridConfiguration(calendar: grid.calendar), now: now,
            size: CGSize(width: 1_200, height: 1_160))
        defer { host.close() }
        let day = (1_200 - CalendarGridMetrics.hourGutter) / 7
        let x = CalendarGridMetrics.hourGutter + day * 3.3
        host.press(CGPoint(x: x, y: 670), dragTo: CGPoint(x: x - day * 2, y: 400))
        try #require(host.image()).write(to: folder.appending(path: "week-moving.png"))
        host.key(GridHost.Key.escape)
        host.mouse(.leftMouseUp, CGPoint(x: x, y: 400))
        host.press(CGPoint(x: x - day * 3, y: 400), dragTo: CGPoint(x: x - day * 3, y: 620))
        try #require(host.image()).write(to: folder.appending(path: "week-creating.png"))
        host.mouse(.leftMouseUp, CGPoint(x: x - day * 3, y: 620))
    }

    /// What one frame costs the main thread. The window is not on a display, so this measures
    /// layout, view updates and the commit, not what the window server composites.
    @Test func timings() throws {
        var lines: [String] = []
        let clock = ContinuousClock()
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
        }
        func report(_ name: String, _ samples: [Double]) {
            let sorted = samples.sorted()
            func at(_ part: Double) -> String {
                sorted[Int(Double(sorted.count - 1) * part)].formatted(.number.precision(.fractionLength(2)))
            }
            lines.append("\(name): median \(at(0.5)) ms, p95 \(at(0.95)) ms, max \(at(1)) ms, n \(sorted.count)")
        }

        let busy = CalendarGridSampleYear(yearOf: now, calendar: grid.calendar, eventsPerDay: 30).items
        let week = grid.dates.week(containing: now)
        lines.append(
            "busy week: \(busy.count { $0.start < week[6].end && $0.end > week[0].start }) events of \(busy.count) in the year"
        )
        report(
            "layout of the week, all the year's events passed in",
            (0..<50).map { _ in milliseconds(clock.measure { _ = grid.placements(busy, week) }) })
        let weeks = grid.dates.monthWeeks(containing: now)
        report(
            "layout of the month",
            (0..<20).map { _ in
                milliseconds(
                    clock.measure { for week in weeks { _ = DayRowLayout(items: busy, days: week, maximumLanes: 5) } })
            })

        for mode in CalendarGridMode.allCases {
            let interval = grid.dates.interval(for: mode, containing: now)
            let items = busy.filter { $0.start < interval.end && $0.end > interval.start }
            let samples = (0..<5).map { _ in
                var host: GridHost?
                let elapsed = clock.measure {
                    host = GridHost(
                        mode: mode, date: now, items: items,
                        configuration: CalendarGridConfiguration(calendar: grid.calendar), now: now,
                        size: CGSize(width: mode == .compactDay ? 260 : 1_200, height: 800))
                }
                host?.close()
                // The host waits 50 ms for SwiftUI to settle.
                return milliseconds(elapsed) - 50
            }
            report("open \(mode.rawValue), \(items.count) events", samples)
        }

        for density in [CalendarGridConfiguration.Density.thirtyMinutes, .fiveMinutes] {
            let host = GridHost(
                mode: .week, date: now, items: busy,
                configuration: CalendarGridConfiguration(calendar: grid.calendar, density: density), now: now,
                size: CGSize(width: 1_200, height: 800))
            defer { host.close() }
            let scroller = try #require(Self.scrollView(in: host.view))
            let bottom = (scroller.documentView?.frame.height ?? 0) - scroller.contentView.bounds.height
            try #require(bottom > 0)
            var frames: [Double] = []
            for step in 0..<240 {
                let part = CGFloat(step % 120) / 119
                let y = bottom * (step < 120 ? part : 1 - part)
                frames.append(
                    milliseconds(
                        clock.measure {
                            scroller.contentView.scroll(to: NSPoint(x: 0, y: y))
                            scroller.reflectScrolledClipView(scroller.contentView)
                            host.view.layoutSubtreeIfNeeded()
                            host.window.displayIfNeeded()
                            CATransaction.flush()
                        }))
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
            }
            report("scroll frame, busy week, \(density.minutes) min rows", frames)

            var drags: [Double] = []
            let x = CalendarGridMetrics.hourGutter + 500
            host.mouse(.leftMouseDown, CGPoint(x: x, y: 400))
            for step in 0..<100 {
                let point = CGPoint(x: x + CGFloat(step) * 3, y: 400 + CGFloat(step))
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: .leftMouseDragged, location: NSPoint(x: point.x, y: 800 - point.y), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                drags.append(
                    milliseconds(
                        clock.measure {
                            host.window.sendEvent(event)
                            host.view.layoutSubtreeIfNeeded()
                            host.window.displayIfNeeded()
                            CATransaction.flush()
                        }))
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
            }
            host.mouse(.leftMouseUp, CGPoint(x: x, y: 400))
            report("drag step, busy week, \(density.minutes) min rows", drags)

            var selections: [Double] = []
            for item in busy.filter({ week[0].start <= $0.start && $0.end < week[6].end }).prefix(60) {
                selections.append(
                    milliseconds(
                        clock.measure {
                            host.model.selection = .item(item.id)
                            host.view.layoutSubtreeIfNeeded()
                            host.window.displayIfNeeded()
                            CATransaction.flush()
                        }))
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
            }
            report("selection change, busy week, \(density.minutes) min rows", selections)
        }
        try lines.joined(separator: "\n").write(
            to: folder.appending(path: "timings.txt"), atomically: true, encoding: .utf8)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first
    }
}
