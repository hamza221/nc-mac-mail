// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// Import contacts…, from the menu of a login.
struct ContactImportSheet: View {
    let sessionId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser

    var body: some View {
        ContactImportView(
            model: ContactImportModel(
                logins: ContactImportLogin.all(session.accounts), preferred: sessionId, store: session.store,
                queue: { [engine = session.engine] in engine.loginQueue(sessionId: $0) },
                once: { [browser] in await browser.login($0).updatingOnce($1) }),
            files: [])
    }
}

/// Contact files opened from Finder: the same view in a window of its own.
nonisolated struct ContactFiles: Hashable, Codable, Sendable {
    let urls: [URL]
}

struct ContactImportScene: Scene {
    static let id = "contact-import"

    let session: AppSession

    var body: some Scene {
        WindowGroup(id: Self.id, for: ContactFiles.self) { $files in
            if let files {
                ContactImportWindow(files: files).environment(session).ncTheme(session.theme)
            }
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])
        // The access to the files ends with the launch they were opened in.
        .restorationBehavior(.disabled)
    }
}

/// Waits for the logins: a file can launch the app, and then they come after the window.
struct ContactImportWindow: View {
    let files: ContactFiles

    @Environment(AppSession.self) private var session

    var body: some View {
        let logins = ContactImportLogin.all(session.accounts)
        ContactImportView(
            model: ContactImportModel(
                logins: logins, store: session.store,
                queue: { [engine = session.engine] in engine.loginQueue(sessionId: $0) }),
            files: files.urls
        )
        .id(logins.map(\.id))
        .navigationTitle("Import Contacts")
    }
}

/// The files, where each goes, and what happens to contacts that are there already
/// ([ux-spec.md](../../../../docs/product/ux-spec.md#address-books-import-merge-ws-36)).
struct ContactImportView: View {
    @State private var model: ContactImportModel
    private let initial: [URL]

    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var isChoosing = false
    /// Whose Files are open.
    @State private var filesOf: ContactImportLogin?

    private static let size = CGSize(width: 540, height: 460)
    private static let types =
        [UTType.vCard, .json, .xml] + ["vcf", "vcard", "jcf", "xcf"].compactMap { UTType(filenameExtension: $0) }

    init(model: ContactImportModel, files: [URL]) {
        _model = State(initialValue: model)
        initial = files
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text("Import contacts").font(.headline).accessibilityAddTraits(.isHeader)
            if case .finished(let result) = model.phase { finished(result) } else { files }
            if let failure = model.failure { CalendarFailureLine(text: failure) }
            buttons
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.size.width, height: Self.size.height)
        .task { await model.observe() }
        .task {
            if initial.isEmpty { isChoosing = model.files.isEmpty } else { await model.add(initial) }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: Self.types, allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { Task { await model.add(urls) } }
        }
        .sheet(item: $filesOf) { login in
            FilesPicker(sessionId: login.id, mode: .files(multiple: true)) { choice in
                guard case .files(let entries) = choice else { return }
                Task { await model.add(entries, from: await .resolve(sessionId: login.id, session: session)) }
            }
        }
        .onDisappear { model.stop() }
    }

    private var isImporting: Bool { if case .importing = model.phase { true } else { false } }

    @ViewBuilder
    private var files: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Button("Choose Files…") { isChoosing = true }
            if model.logins.count > 1 {
                Menu("From Nextcloud Files") {
                    ForEach(model.logins) { login in Button(login.title) { filesOf = login } }
                }
                .fixedSize()
            } else if let login = model.logins.first {
                Button("From Nextcloud Files…") { filesOf = login }
            }
            if model.reading > 0 { ProgressView().controlSize(.small).accessibilityLabel(Text("Reading the files")) }
        }
        .disabled(isImporting)
        if model.files.isEmpty {
            ContentUnavailableView {
                Label {
                    Text(model.logins.isEmpty ? "Sign in to import contacts" : "No files yet")
                } icon: {
                    MailSymbol.contacts.view(size: .large, label: .decorative)
                }
            } description: {
                Text("Contacts in vCard (.vcf), jCard (.json) and xCard (.xml) files can be imported.")
            }
        } else {
            ScrollView {
                VStack(spacing: theme.metrics.spacing.standard) {
                    ForEach(model.files) { ContactImportFileCard(file: $0, model: model) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .disabled(isImporting)
        }
    }

    private func finished(_ result: ContactImportModel.Result) -> some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            let isGood = result.failures.isEmpty && !result.wasStopped
            (isGood ? MailSymbol.checkmark : .warning).view(size: .large, label: .decorative)
            Text(verbatim: ContactImportModel.text(result)).multilineTextAlignment(.center)
            ForEach(result.failures, id: \.self) { Text(verbatim: $0).font(.callout).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            switch model.phase {
            case .choosing:
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.total > 0 ? "Import \(model.total)" : "Import") { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canStart)
            case .importing(let done, let total):
                ProgressView(value: Double(done), total: Double(max(total, 1))) {
                    Text("Importing \(done) of \(total)")
                }
                Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction)
            case .finished:
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct ContactImportFileCard: View {
    let file: ContactImportModel.File
    let model: ContactImportModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: file.name).fontWeight(theme.typography.element).lineLimit(1).truncationMode(.middle)
                    if let failure = file.failure {
                        Text(verbatim: failure).font(.callout).foregroundStyle(theme.colors.error.element)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(verbatim: ContactImportModel.summary(file)).font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button {
                    Task { await model.remove(file.id) }
                } label: {
                    MailSymbol.remove.view(size: .small, label: .text("Leave out \(file.name)"))
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Leave this file out"))
            }
            if file.isUsable { choices }
        }
        .padding(theme.metrics.spacing.comfortable)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: theme.metrics.radius.element).strokeBorder(.separator) }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var choices: some View {
        Picker(
            "Import into",
            selection: Binding(
                get: { file.target },
                set: { new in if let new { Task { await model.choose(new, for: file.id) } } })
        ) {
            ForEach(model.logins) { login in
                ForEach(model.targets(of: login), id: \.id) { book in
                    Text(verbatim: title(book.displayName ?? String(localized: "Address book"), login))
                        .tag(book.id.map(ContactImportModel.Target.book))
                }
                Text(verbatim: title(String(localized: "New address book"), login))
                    .tag(Optional(ContactImportModel.Target.new(login: login.id)))
            }
        }
        if case .new = file.target {
            TextField(
                "Name of the new address book",
                text: Binding(
                    get: { file.newBookName }, set: { new in Task { await model.rename(new, for: file.id) } })
            )
            .textFieldStyle(.roundedBorder)
        }
        if file.known > 0 {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: ContactImportModel.known(file.known)).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Picker(
                    "Contacts that are there already",
                    selection: Binding(get: { file.duplicates }, set: { model.choose($0, for: file.id) })
                ) {
                    Text("Update them").tag(ContactImportModel.Duplicates.update)
                    Text("Skip them").tag(ContactImportModel.Duplicates.skip)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func title(_ name: String, _ login: ContactImportLogin) -> String {
        model.logins.count > 1 ? "\(name) · \(login.title)" : name
    }
}
