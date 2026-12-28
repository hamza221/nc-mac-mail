// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The field that people are typed into, with those it finds under it.
///
/// The list is part of the form and not a popover: the quick editor is one already.
struct AttendeeField: View {
    let services: any PeopleServices
    /// Nil while there is nobody to look with.
    let login: PeopleSource?
    /// Who is there already, lowercased, and is not found again.
    let invited: Set<String>
    /// Takes a group with its members after it. False when none of them can be invited.
    let onAdd: ([EventInvitee]) -> Bool

    @State private var finder: AttendeeFinder
    @Binding private var text: String
    /// Chosen with the arrow keys. It may be gone from the list since.
    @State private var chosen: AttendeeSuggestion.ID?
    @State private var isAddingTeam = false
    @State private var problem: String?
    @FocusState private var isFocused: Bool
    @Environment(\.ncTheme) private var theme

    init(
        text: Binding<String>, services: any PeopleServices, login: PeopleSource?, invited: Set<String>,
        onAdd: @escaping ([EventInvitee]) -> Bool
    ) {
        _text = text
        self.services = services
        self.login = login
        self.invited = invited
        self.onAdd = onAdd
        _finder = State(initialValue: AttendeeFinder(services: services))
    }

    init(model: EventEditorModel) {
        self.init(
            text: Bindable(model).attendeeText, services: model.services, login: model.group?.people,
            invited: model.invited
        ) {
            model.invite($0)
            return true
        }
    }

    private struct Search: Hashable {
        var text: String
        var loginId: Int64?
        var invited: Set<String>
    }

    private var choices: [AttendeeSuggestion] { text.isEmpty ? [] : finder.suggestions }

    /// What Return adds.
    private var highlighted: AttendeeSuggestion.ID? {
        let possible = choices.filter(\.canBeChosen)
        return (possible.first { $0.id == chosen } ?? possible.first)?.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            HStack(spacing: theme.metrics.spacing.tight) {
                TextField("Add people", text: $text, prompt: Text("Add a person, team or address"))
                    .labelsHidden()
                    .accessibilityLabel(Text("Add people"))
                    .focused($isFocused)
                    .onSubmit(accept)
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.escape) {
                        guard !text.isEmpty else { return .ignored }
                        text = ""
                        return .handled
                    }
                    .accessibilityHint(Text("Type a name, then choose with the arrow keys and Return."))
                if isAddingTeam { ProgressView().controlSize(.small) }
            }
            if !choices.isEmpty { list }
            if let problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: Search(text: text, loginId: login?.loginId, invited: invited)) {
            guard !text.isEmpty, let login else { return finder.clear() }
            problem = nil
            await finder.find(text, in: login, invited: invited)
        }
        .onChange(of: choices.map(\.id)) { _, ids in
            if !ids.isEmpty {
                let count = choices.count { $0.canBeChosen }
                AccessibilityNotification.Announcement(
                    count == 1 ? String(localized: "1 suggestion") : String(localized: "\(count) suggestions")
                ).post()
            }
        }
    }

    private var list: some View {
        let highlighted = highlighted
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(choices) { choice in
                Button {
                    choose(choice)
                } label: {
                    AttendeeSuggestionRow(suggestion: choice)
                        .padding(.horizontal, theme.metrics.spacing.tight)
                        .padding(.vertical, theme.metrics.spacing.hairline)
                        .background(
                            choice.id == highlighted
                                ? AnyShapeStyle(theme.colors.primarySurface) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: theme.metrics.radius.small)
                        )
                        .background { if choice.id == highlighted { ScrollIntoView() } }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(!choice.canBeChosen)
                .accessibilityAddTraits(choice.id == highlighted ? .isSelected : [])
            }
        }
        .padding(theme.metrics.spacing.hairline)
        .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.small))
        .background(ScrollIntoView())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("People found"))
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let ids = choices.filter(\.canBeChosen).map(\.id)
        guard let index = highlighted.flatMap(ids.firstIndex) else { return .ignored }
        chosen = ids[(index + step + ids.count) % ids.count]
        return .handled
    }

    private func accept() {
        if let choice = choices.first(where: { $0.id == highlighted }) {
            choose(choice)
        } else {
            // Typed or pasted, and entered before anything was found.
            let typed = AddressParser.parseList(text)
            guard !typed.isEmpty, typed.allSatisfy({ AttendeeSuggestions.isAddress($0.email) }) else { return }
            add(typed.map { EventInvitee(email: $0.email, name: $0.label) })
        }
    }

    private func choose(_ choice: AttendeeSuggestion) {
        switch choice.choice {
        case .person(let person): add([person])
        case .group(let name, let members):
            add([EventInvitee(email: EventInvitee.address(ofContactGroup: name), name: name, kind: .group)] + members)
        case .team(let id, let name): addTeam(id, name)
        case .unreachable: break
        }
    }

    private func add(_ people: [EventInvitee]) {
        let isAdded = onAdd(people)
        text = ""
        // For the next one, after a click in the list too.
        isFocused = true
        guard let first = people.first else { return }
        if isAdded {
            AccessibilityNotification.Announcement(String(localized: "\(first.name ?? first.email) added")).post()
        } else {
            problem = nobody(in: first.name ?? first.email)
        }
    }

    private func nobody(in name: String) -> String {
        String(localized: "Nobody in “\(name)” can be invited by email.")
    }

    private func addTeam(_ id: String, _ name: String) {
        guard let login, !isAddingTeam else { return }
        isAddingTeam = true
        text = ""
        Task {
            defer { isAddingTeam = false }
            guard let guests = await finder.members(ofTeam: id, in: login) else {
                problem =
                    services.isOffline()
                    ? String(localized: "Adding a team needs a connection.")
                    : nobody(in: name)
                return
            }
            // The web client's address of a team; the server writes it into its members' lines.
            let address =
                guests.compactMap(\.team).first.map { $0.replacing(/^mailto:/.ignoresCase(), with: "") }
                ?? "circle+\(id)@\(login.server?.host() ?? "")"
            let members = guests.map { EventInvitee(email: $0.email, name: $0.name, group: "mailto:" + address) }
            add([EventInvitee(email: address, name: name, kind: .group)] + members)
        }
    }
}

private struct AttendeeSuggestionRow: View {
    let suggestion: AttendeeSuggestion

    @Environment(\.ncTheme) private var theme

    var body: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            switch suggestion.choice {
            case .person, .unreachable:
                NCAvatar(displayName: suggestion.name, size: .small, label: .decorative)
            case .group: MailSymbol.group.view(size: .medium, label: .decorative)
            case .team: MailSymbol.team.view(size: .medium, label: .decorative)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: suggestion.name).lineLimit(1).truncationMode(.middle)
                if let detail = suggestion.detail {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(suggestion.canBeChosen ? 1 : 2).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
