// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// Puts the calendar around mail: the agenda panel beside or over the message, and the full
/// calendar on top of everything but the sidebar.
///
/// Mail is never taken out of the window
/// ([ADR-0200](../../../docs/decisions/0200-the-full-calendar-covers-mail.md)). While the calendar
/// shows it is only invisible and out of reach, at its old size, which is what makes going back
/// exact: there is nothing to restore.
struct CalendarOverMail: ViewModifier {
    let shell: CalendarShell
    let navigation: NavigationState
    /// The window's columns, measured by ``SwiftUICore/View/reportsColumn(_:)``.
    let columns: WindowColumns
    var now: Date?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale

    private var isShowingCalendar: Bool { navigation.isShowingCalendar }
    private var isPanelShown: Bool { shell.isAgendaOpen && shell.isInMail }
    private var isRightToLeft: Bool { layoutDirection == .rightToLeft }

    private var placement: AgendaPlacement {
        AgendaPlacement(
            windowWidth: columns.window, leading: columns.leading(of: .message, isRightToLeft: isRightToLeft),
            panelWidth: shell.agendaWidth)
    }

    func body(content: Content) -> some View {
        content
            .padding(.trailing, isPanelShown && placement == .beside ? shell.agendaWidth : 0)
            .overlay(alignment: .trailing) {
                if isPanelShown {
                    AgendaColumn(shell: shell, placement: placement, now: now)
                        .covered(isShowingCalendar)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                }
            }
            // Only the panel that slides over: a message that is laid out again on every frame
            // of an animation stutters.
            .animation(placement == .over ? .default : nil, value: isPanelShown)
            .overlay {
                if isShowingCalendar {
                    CalendarBrowser(shell: shell, view: shell.view, now: now) {
                        navigation.setShowingCalendar(false)
                    }
                    .background(.background)
                    .padding(.leading, columns.leading(of: .list, isRightToLeft: isRightToLeft))
                }
            }
            .toolbar { if isShowingCalendar { CalendarToolbar(shell: shell, view: shell.view) } }
            .modifier(EventEditorSheet(shell: shell, view: shell.view))
            .modifier(BookingSheet(shell: shell, view: shell.view))
            .background(
                CalendarWindowBridge(
                    commands: shell.commands, isMain: true, calendar: isShowingCalendar ? shell.view : nil,
                    title: isShowingCalendar ? shell.view.title(locale: locale) : nil)
            )
            .onGeometryChange(for: CGFloat.self) {
                $0.size.width
            } action: {
                columns.window = $0
            }
            .coordinateSpace(.named(WindowColumns.space))
    }
}

/// Where the columns are in the window. The split view does not say, and it changes when the user
/// drags a divider or hides the sidebar.
@MainActor
@Observable
final class WindowColumns {
    enum Column { case list, message }

    nonisolated static let space = "shell.window"

    var window: CGFloat = 0
    fileprivate(set) var frames: [Column: ClosedRange<CGFloat>] = [:]

    /// The width of everything before a column, in reading order.
    func leading(of column: Column, isRightToLeft: Bool) -> CGFloat {
        guard let frame = frames[column] else { return 0 }
        return isRightToLeft ? window - frame.upperBound : frame.lowerBound
    }
}

extension View {
    /// Reports this column's place to `columns`. One view can be two columns: in the list layout
    /// the opened message is where the list was.
    ///
    /// The view fills the column first: an empty state is only as wide as its text, and its edge is
    /// far from the column's.
    func reportsColumn(_ names: [WindowColumns.Column], to columns: WindowColumns) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let frame = proxy.frame(in: .named(WindowColumns.space))
                return frame.minX...max(frame.minX, frame.maxX)
            } action: { frame in
                for name in names where columns.frames[name] != frame { columns.frames[name] = frame }
            }
    }

    /// Out of sight and out of reach, but still there, at its size and with its state.
    func covered(_ isCovered: Bool) -> some View {
        opacity(isCovered ? 0 : 1)
            .disabled(isCovered)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
    }
}
