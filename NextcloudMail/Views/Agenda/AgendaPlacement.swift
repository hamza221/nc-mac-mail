// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// Where the agenda panel goes in a window
/// ([ADR-0201](../../../docs/decisions/0201-the-panel-docks-while-the-message-keeps-its-width.md)).
///
/// A rule about the space that is left rather than about the window's width: the same window has
/// two or three columns, a narrow or a wide list, and a sidebar that may be hidden.
nonisolated enum AgendaPlacement: Hashable, Sendable {
    /// A column of its own. The rest of the window makes room.
    case beside
    /// Over the trailing edge of the message, which keeps its size.
    case over

    static let widths = 260.0...400.0
    static let defaultWidth = 280.0
    /// What the message column needs (`ColumnWidth.detail`).
    static let minimumMessageWidth = 420.0

    /// - Parameter leading: the width of everything before the message: sidebar and list.
    init(windowWidth: Double, leading: Double, panelWidth: Double) {
        self = windowWidth - leading - panelWidth >= Self.minimumMessageWidth ? .beside : .over
    }

    /// The panel's width during a drag of its edge. The part of a narrow window that is left stays
    /// large enough to see what is behind the panel.
    static func width(_ wanted: Double) -> Double {
        min(max(wanted, widths.lowerBound), widths.upperBound)
    }
}
