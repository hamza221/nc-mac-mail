// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The sidebar's way to the charts. Nothing until some contact has a manager, as in the web client.
struct OrgChartSidebarRow: View {
    let login: ContactsLoginModel

    var body: some View {
        if !OrgChartModel.model(login).chart.isEmpty {
            NCNavigationItem(String(localized: "Organization chart"), icon: MailSymbol.orgChart.symbol)
                .accessibilityElement(children: .combine)
                .tag(SidebarSelection.contacts(sessionId: login.sessionId, scope: .organizationChart))
        }
    }
}

/// Every chart of a login, one at a time ([ux-spec.md](../../../../docs/product/ux-spec.md#teams-shared-items-and-the-organisation-chart-ws-37)).
struct OrgChartView: View {
    let login: ContactsLoginModel

    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.ncTheme) private var theme
    @State private var chosen: Int64?

    var body: some View {
        let chart = OrgChartModel.model(login).chart
        // The chosen one can go while it is on screen.
        let shown = chart.charts.first { $0.id == chosen } ?? chart.charts.first
        VStack(alignment: .leading, spacing: 0) {
            if let shown {
                if chart.charts.count > 1 {
                    Picker(
                        "Chart", selection: Binding(get: { shown.id }, set: { chosen = $0 })
                    ) {
                        ForEach(chart.charts) { Text(verbatim: $0.title).tag($0.id) }
                    }
                    .padding(theme.metrics.spacing.standard)
                    Divider()
                }
                OrgChartRows(chart: chart, root: shown.id, highlighted: browser.selection.first) {
                    browser.reveal($0)
                }
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No organization chart")
                    } icon: {
                        MailSymbol.orgChart.view(size: .large, label: .decorative)
                    }
                } description: {
                    Text("It appears once a contact has a manager.")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .navigationTitle("Organization chart")
    }
}

/// The chart a card sits in.
struct OrgChartSheet: View {
    let chart: OrgChart
    let highlighted: Int64
    let reveal: (Int64) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Organization chart").font(.headline)
            OrgChartRows(chart: chart, root: highlighted, highlighted: highlighted, reveal: reveal)
                .frame(minHeight: 280)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(minWidth: 420)
    }
}

/// One chart, one indented level per reporting step.
struct OrgChartRows: View {
    let chart: OrgChart
    /// Anybody on it.
    let root: Int64
    let highlighted: Int64?
    let reveal: (Int64) -> Void

    @Environment(\.ncTheme) private var theme

    /// Further in, names have no room.
    private static let deepestIndent = 6

    var body: some View {
        List(chart.rows(containing: root)) { row in
            let id = row.person.id
            Button {
                reveal(id)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    NCListItem(row.person.name, subtitle: row.person.subtitle) {
                        NCAvatar(displayName: row.person.name, size: .small, label: .decorative)
                    }
                    .fontWeight(id == highlighted ? .semibold : .regular)
                    if let counts = Self.counts(id, in: chart) {
                        Text(verbatim: counts).font(.caption).foregroundStyle(.secondary)
                            .padding(.leading, theme.metrics.avatar.small + theme.metrics.spacing.standard)
                            .padding(.bottom, theme.metrics.spacing.tight)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, theme.metrics.spacing.loose * CGFloat(min(row.depth, Self.deepestIndent)))
            .accessibilityElement(children: .combine)
            .accessibilityValue(
                chart.managerOf[id].flatMap { chart.people[$0] }.map { Text("Reports to \($0.name)") }
                    ?? Text(verbatim: ""))
        }
    }

    /// "Manages 2 · Oversees 5", or nothing for somebody without reports.
    static func counts(_ id: Int64, in chart: OrgChart) -> String? {
        let direct = chart.directReports(of: id).count
        guard direct > 0 else { return nil }
        return String(localized: "Manages \(direct) · Oversees \(chart.totalReports[id] ?? direct)")
    }
}
