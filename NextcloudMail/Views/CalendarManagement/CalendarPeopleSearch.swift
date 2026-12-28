// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import Observation
import SwiftUI

/// Finds people on the server while somebody types. The answer comes from the row the command writes.
@MainActor
@Observable
final class CalendarPeopleSearch {
    enum Phase: Equatable { case idle, asking, answered, failed }

    var term = ""
    private(set) var phase = Phase.idle
    private var found: [CalendarSharee] = []

    @ObservationIgnored private let sessionId: String
    @ObservationIgnored private let loginId: Int64
    @ObservationIgnored private let center: CalendarManagementCenter
    /// Lets a word be typed before it is asked for; the web waits as well.
    @ObservationIgnored private let pause: Duration

    init(sessionId: String, loginId: Int64, center: CalendarManagementCenter, pause: Duration = .milliseconds(300)) {
        self.sessionId = sessionId
        self.loginId = loginId
        self.center = center
        self.pause = pause
    }

    /// - Parameter hidden: principals that have it already.
    func results(except hidden: Set<String>, onlyUsers: Bool = false) -> [CalendarSharee] {
        found.filter { !hidden.contains($0.principal) && (!onlyUsers || $0.url != nil) }
    }

    func clear() {
        term = ""
        found = []
        phase = .idle
    }

    /// For `.task(id: term)`, which cancels it at the next letter.
    func search() async {
        let text = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return clear() }
        try? await Task.sleep(for: pause)
        guard !Task.isCancelled else { return }
        phase = .asking
        // What was found an hour ago, until the answer is there.
        await read(text)
        let outcome = await center.run(.findSharees(text), sessionId: sessionId)
        guard !Task.isCancelled else { return }
        await read(text)
        phase = outcome.isSuccess ? .answered : .failed
    }

    private func read(_ text: String) async {
        let row = try? await center.shell?.store.serverResult(
            kind: CalendarManagementRow.sharees, key: text, loginId: loginId)
        guard !Task.isCancelled else { return }
        found = row?.answer(as: [CalendarSharee].self) ?? []
    }
}

/// The field, what it found, and what to do with each.
struct CalendarPeopleField<Actions: View>: View {
    @Bindable var search: CalendarPeopleSearch
    let prompt: String
    let results: [CalendarSharee]
    @ViewBuilder let actions: (CalendarSharee) -> Actions

    @Environment(\.ncTheme) private var theme

    private static var listHeight: CGFloat { 132 }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            HStack {
                TextField(prompt, text: $search.term, prompt: Text(prompt)).textFieldStyle(.roundedBorder)
                    .labelsHidden().accessibilityLabel(Text(verbatim: prompt))
                if search.phase == .asking { ProgressView().controlSize(.small) }
            }
            if !results.isEmpty {
                ScrollView {
                    VStack(spacing: theme.metrics.spacing.tight) {
                        ForEach(results) { person in
                            CalendarPersonRow(name: person.name, detail: person.email, kind: person.kind) {
                                actions(person)
                            }
                        }
                    }
                }
                .frame(maxHeight: Self.listHeight)
                .fixedSize(horizontal: false, vertical: results.count < 4)
            } else if let note {
                Text(note).font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: search.term) { await search.search() }
    }

    private var note: String? {
        switch search.phase {
        case .idle, .asking: nil
        case .answered: String(localized: "Nobody found. Somebody on another server is found by their whole address.")
        case .failed: String(localized: "The search did not work. Check your connection and try again.")
        }
    }
}

/// Somebody or a group, with something to do on the trailing side.
struct CalendarPersonRow<Actions: View>: View {
    let name: String
    let detail: String?
    let kind: CalendarShare.Kind?
    @ViewBuilder let actions: () -> Actions

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            icon
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                if let subtitle { Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: theme.metrics.spacing.standard)
            actions()
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch kind {
        case .group: avatar.hidden().overlay { MailSymbol.group.view(label: .decorative) }
        case .team: avatar.hidden().overlay { MailSymbol.team.view(label: .decorative) }
        case .user, .remoteUser, nil: avatar
        }
    }

    private var avatar: some View { NCAvatar(displayName: name, size: .small, label: .decorative) }

    private var subtitle: String? {
        switch kind {
        case .group: String(localized: "Group")
        case .team: String(localized: "Team")
        case .remoteUser: detail.map { String(localized: "On another server · \($0)") }
        case .user, nil: detail
        }
    }
}
