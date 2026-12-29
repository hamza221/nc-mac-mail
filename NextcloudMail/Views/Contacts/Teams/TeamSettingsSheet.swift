// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailSync
import NextcloudUI
import SwiftUI

/// Everything about a team that its administrators choose: picture, name, description, web Contacts'
/// options and the passwords of shared files. Nothing is sent before Save.
struct TeamSettingsSheet: View {
    let team: TeamSummary
    let teams: TeamsModel
    let sessionId: String
    /// What the team has now.
    let picture: TeamPicture?
    let hasPictures: Bool

    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var draft: TeamSettingsDraft
    @State private var isAskingAboutFederation = false
    @State private var isWorking = false
    @State private var isLoadingPicture = false
    @State private var failure: String?
    @State private var sheet: PictureSheet?

    private enum PictureSheet: Identifiable {
        case files
        case crop(CGImage)
        var id: String {
            switch self {
            case .files: "files"
            case .crop: "crop"
            }
        }
    }

    init(team: TeamSummary, teams: TeamsModel, sessionId: String, picture: TeamPicture?, hasPictures: Bool) {
        self.team = team
        self.teams = teams
        self.sessionId = sessionId
        self.picture = picture
        self.hasPictures = hasPictures
        _draft = State(initialValue: TeamSettingsDraft(team))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Team settings").font(.headline)
            Form {
                if hasPictures { Section { pictureRow } }
                Section {
                    TextField("Name", text: $draft.name)
                    if draft.isNameTooShort {
                        Text(verbatim: TeamName.hint).font(.callout).foregroundStyle(.secondary)
                    }
                    TextField("Description", text: $draft.description, axis: .vertical)
                        .lineLimit(2...6)
                }
                ForEach(TeamSummary.optionGroups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.options, id: \.0.rawValue) { option, label in
                            Toggle(label, isOn: binding(option))
                        }
                    }
                }
                Section("Shared files") {
                    Toggle(
                        "Enforce password protection on files shared to this team", isOn: $draft.enforcesPassword)
                    if draft.enforcesPassword {
                        Toggle("Use one password for all shares to this team", isOn: $draft.usesOnePassword)
                        if draft.usesOnePassword {
                            SecureField("Password", text: $draft.password)
                            if draft.hasPassword {
                                Text("Leave empty to keep the current password.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            if let failure { TeamFailureText(text: failure) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.primary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isWorking || isLoadingPicture || !draft.isValid)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 520, height: 620)
        .interactiveDismissDisabled(isWorking)
        .confirmationDialog(
            "Allow federated members?", isPresented: $isAskingAboutFederation, titleVisibility: .visible
        ) {
            Button("Enable federation") { draft.config.insert(.federated) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enabling this will prevent \(team.name) from being a member of other teams.")
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .files:
                FilesPicker(sessionId: sessionId, mode: .files(filter: .images, multiple: false)) { choice in
                    if case .files(let entries) = choice, let entry = entries.first { load(entry) }
                }
            case .crop(let image):
                ContactPhotoCropSheet(image: image) { jpeg in
                    if let jpeg { draft.picture = .set(jpeg) }
                    self.sheet = nil
                }
            }
        }
    }

    // MARK: - Picture

    private var pictureRow: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            TeamAvatar(name: team.name, picture: shownPicture)
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                HStack(spacing: theme.metrics.spacing.tight) {
                    Button("Upload…") { if let data = ContactPhotoTools.chooseImage() { crop(data) } }
                    Button("Choose from Files…") { sheet = .files }
                    if isLoadingPicture { ProgressView().controlSize(.small) }
                }
                if shownPicture != nil {
                    Button("Remove") { draft.picture = picture == nil ? .unchanged : .remove }
                }
            }
            .disabled(isWorking || isLoadingPicture)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Team picture"))
    }

    private var shownPicture: Data? {
        switch draft.picture {
        case .unchanged: picture?.data
        case .set(let data): data
        case .remove: nil
        }
    }

    private func crop(_ data: Data) {
        guard let image = ContactPhotoTools.cgImage(data) else {
            failure = String(localized: "This file is not a picture.")
            return
        }
        failure = nil
        sheet = .crop(image)
    }

    /// The Files engine keeps a copy on this Mac, as it does for a picture in a message.
    private func load(_ entry: FilesEntry) {
        if let refusal = FilesActions.refusal(for: entry) {
            failure = refusal.message
            return
        }
        isLoadingPicture = true
        failure = nil
        Task {
            defer { isLoadingPicture = false }
            guard let context = await FilesContext.resolve(sessionId: sessionId, session: session),
                let sync = context.sync
            else { return failure = FilesActionError.unavailable.message }
            var data: Data?
            let refusal = await FilesActions.insertImage(
                entry, sync: sync, store: session.store, loginId: context.loginId,
                insert: { data = try? Data(contentsOf: $0) })
            if let data { crop(data) } else { failure = (refusal ?? .failed("unreadable")).message }
        }
    }

    // MARK: - Options

    private func binding(_ option: TeamConfig) -> Binding<Bool> {
        Binding(
            get: { draft.config.contains(option) },
            set: { isOn in
                if isOn, option == .federated, !team.config.contains(.federated) {
                    isAskingAboutFederation = true
                } else if isOn {
                    draft.config.insert(option)
                } else {
                    draft.config.remove(option)
                }
            })
    }

    private func save() {
        guard draft.isValid, !isWorking else { return }
        let commands = draft.commands(for: team)
        guard !commands.isEmpty else { return dismiss() }
        isWorking = true
        failure = nil
        Task {
            for command in commands {
                if let message = await teams.perform(command) {
                    failure = message
                    isWorking = false
                    return
                }
            }
            isWorking = false
            dismiss()
        }
    }
}

/// What the server accepts as a team's name.
nonisolated enum TeamName {
    static let minimumLength = 3
    static var hint: String { String(localized: "A name needs at least \(minimumLength) characters.") }

    static func isTooShort(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).count < minimumLength
    }
}

/// What the settings sheet holds, and the edits that Save makes of it.
nonisolated struct TeamSettingsDraft: Equatable {
    enum PictureChange: Equatable {
        case unchanged
        case set(Data)
        case remove
    }

    var name: String
    var description: String
    var config: TeamConfig
    var enforcesPassword: Bool
    var usesOnePassword: Bool
    var password = ""
    var picture = PictureChange.unchanged
    let hasPassword: Bool

    init(_ team: TeamSummary) {
        name = team.name
        description = team.description
        config = team.config
        enforcesPassword = team.enforcesPassword
        usesOnePassword = team.usesOnePassword
        hasPassword = team.hasPassword
    }

    var isNameTooShort: Bool { TeamName.isTooShort(name) }

    var isValid: Bool {
        !isNameTooShort && (!enforcesPassword || !usesOnePassword || hasPassword || !password.isEmpty)
    }

    /// Only what changed, name first. A password is set before it is switched on, so that no share is left
    /// with an empty one in between.
    func commands(for team: TeamSummary) -> [TeamCommand] {
        let id = team.remoteId
        var commands: [TeamCommand] = []
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != team.name { commands.append(.rename(teamId: id, name: name)) }
        if description != team.description { commands.append(.setDescription(teamId: id, description: description)) }
        if config != team.config { commands.append(.setConfig(teamId: id, config: config.rawValue)) }

        let onePassword = enforcesPassword && usesOnePassword
        if enforcesPassword != team.enforcesPassword {
            commands.append(.setSetting(teamId: id, .enforcePassword, value: String(enforcesPassword)))
        }
        if onePassword, !password.isEmpty {
            commands.append(.setSetting(teamId: id, .password, value: password))
        }
        if onePassword != team.usesOnePassword {
            commands.append(.setSetting(teamId: id, .onePassword, value: String(onePassword)))
        }

        switch picture {
        case .unchanged: break
        case .set(let jpeg): commands.append(.setPicture(teamId: id, jpeg: jpeg))
        case .remove: commands.append(.removePicture(teamId: id))
        }
        return commands
    }
}
