// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// A drag in progress.
struct CalendarGridDrag: Equatable {
    enum Action: Equatable {
        case create
        case move(CalendarGridItem)
        case resize(CalendarGridItem, CalendarGridItemEdge)
    }

    let action: Action
    let origin: CalendarGridSlot
    var current: CalendarGridSlot

    var item: CalendarGridItem? {
        switch action {
        case .create: nil
        case .move(let item), .resize(let item, _): item
        }
    }

    func range(_ editor: CalendarGridEditor) -> CalendarGridRange {
        switch action {
        case .create: editor.created(from: origin, to: current)
        case .move(let item): editor.moved(item, from: origin, to: current)
        case .resize(let item, let edge): editor.resized(item, edge: edge, from: origin, to: current)
        }
    }
}

/// What the pointer and keyboard are doing, for one grid.
///
/// Its own object rather than view state, because the drag and the key that cancels it arrive in
/// different closures, and because only the small views that draw a drag observe it: the events
/// themselves are not laid out again while one of them moves.
@Observable
final class CalendarGridInteraction {
    /// Pointer travel, in points, before a press becomes a drag.
    static let dragThreshold: CGFloat = 4

    private(set) var drag: CalendarGridDrag? {
        didSet { if draggedItemID != drag?.item?.id { draggedItemID = drag?.item?.id } }
    }
    /// Where a drop from outside would land.
    private(set) var dropRange: CalendarGridRange?
    /// The event being moved or resized. Kept apart from ``drag`` because every event asks for it
    /// and it changes twice per drag, not at every step.
    private(set) var draggedItemID: CalendarGridItem.ID?
    /// The end of an event under the pointer, for the resize pointer.
    private(set) var hoveredEnd: Edge?
    /// The event under the pointer, for its tooltip.
    private(set) var hoveredItem: CalendarGridItem?
    /// Which way the time axis should scroll: the pointer is dragging near an end of it.
    var autoscroll: CGFloat = 0

    @ObservationIgnored private var press: (point: CGPoint, hit: CalendarGridHit)?
    @ObservationIgnored private var isCancelled = false
    @ObservationIgnored private var lastClick: (time: Date, hit: CalendarGridHit)?
    /// The last pointer position of the drag, so scrolling under a still pointer moves it too.
    @ObservationIgnored private var lastPoint: CGPoint?

    /// The caller's side, set by ``CalendarGridView`` at each update. Events reach it through this
    /// object instead of holding a closure, which would make them all unequal at every update.
    @ObservationIgnored var send: (CalendarGridIntent) -> Void = { _ in }
    @ObservationIgnored var select: (CalendarGridSelection?) -> Void = { _ in }

    enum Click: Equatable {
        case single(CalendarGridHit)
        case double(CalendarGridHit)
    }

    enum Outcome: Equatable {
        case none
        case click(Click)
        case drag(CalendarGridDrag)
    }

    var isDragging: Bool { drag != nil }

    /// The pointer went down or moved with the button held. Points are from the leading edge.
    func pointerMoved(to point: CGPoint, from start: CGPoint, on surface: some CalendarGridSurface) {
        guard !isCancelled else { return }
        if press == nil { press = (start, surface.hit(at: start)) }
        guard let press else { return }
        lastPoint = point
        if drag == nil {
            guard hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold,
                let origin = surface.nearestSlot(to: start)
            else { return }
            switch press.hit {
            case .nothing: return
            case .item(let item, let edge):
                guard item.canMove else { return }
                drag = CalendarGridDrag(
                    action: edge.map { .resize(item, $0) } ?? .move(item), origin: origin, current: origin)
            case .slot: drag = CalendarGridDrag(action: .create, origin: origin, current: origin)
            }
        }
        follow(point, on: surface)
    }

    /// The surface scrolled under the pointer.
    func surfaceScrolled(_ surface: some CalendarGridSurface) {
        guard let lastPoint, drag != nil else { return }
        follow(lastPoint, on: surface)
    }

    private func follow(_ point: CGPoint, on surface: some CalendarGridSurface) {
        guard let slot = surface.nearestSlot(to: point), drag?.current != slot else { return }
        drag?.current = slot
    }

    func pointerReleased(at time: Date) -> Outcome {
        defer {
            press = nil
            drag = nil
            lastPoint = nil
            isCancelled = false
            autoscroll = 0
        }
        guard !isCancelled, let press else { return .none }
        if let drag { return .drag(drag) }
        if let lastClick, lastClick.hit.isSameTarget(as: press.hit),
            time.timeIntervalSince(lastClick.time) <= NSEvent.doubleClickInterval
        {
            self.lastClick = nil
            return .click(.double(press.hit))
        }
        lastClick = (time, press.hit)
        return .click(.single(press.hit))
    }

    /// Ends the drag without an outcome; the rest of the gesture is ignored until the button is up.
    /// - Returns: Whether there was one.
    func cancelDrag() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        lastPoint = nil
        isCancelled = true
        autoscroll = 0
        return true
    }

    func hover(_ hit: CalendarGridHit?) {
        let item: CalendarGridItem? = if case .item(let item, _) = hit { item } else { nil }
        if hoveredItem?.id != item?.id { hoveredItem = item }
        var end: Edge?
        if case .item(let item, let edge?) = hit {
            // An event on the axis has a top and a bottom, a bar two sides.
            end =
                TimeGridLayout.isOnTimeAxis(item)
                ? (edge == .start ? .top : .bottom) : (edge == .start ? .leading : .trailing)
        }
        if hoveredEnd != end { hoveredEnd = end }
    }

    func dropHovers(over range: CalendarGridRange?) {
        if dropRange != range { dropRange = range }
    }
}

extension CalendarGridHit {
    /// Two clicks make a double-click when they mean the same thing, not when they are on the
    /// same pixel: slots carry the exact minute under the pointer.
    nonisolated func isSameTarget(as other: Self) -> Bool {
        switch (self, other) {
        case (.item(let first, _), .item(let second, _)): first.id == second.id
        case (.slot(let first), .slot(let second)):
            first.day == second.day && abs((first.minute ?? -1) - (second.minute ?? -1)) < 15
        default: false
        }
    }
}
