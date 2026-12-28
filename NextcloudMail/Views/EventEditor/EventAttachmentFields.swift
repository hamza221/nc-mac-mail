// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The files of an event. They are links into Nextcloud; one from this Mac is uploaded first.
struct EventAttachmentFields: View {
    let model: EventEditorModel

    @State private var isChoosingFiles = false
    @State private var isChoosingLocalFiles = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            EventAttachmentList(
                files: model.draft.attachments, server: model.group?.server,
                remove: model.canEdit ? { file in model.draft.attachments.removeAll { $0 == file } } : nil)
            if model.canEdit {
                Menu("Add Attachment") {
                    Button("From Files…") { isChoosingFiles = true }
                    Button("From This Mac…") { isChoosingLocalFiles = true }
                }
                .fixedSize()
                .disabled(!model.canAttach || model.isBusy)
                if !model.canAttach {
                    Text("Attaching files needs a connection.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $isChoosingFiles) {
            if let sessionId = model.group?.sessionId {
                FilesPicker(sessionId: sessionId, mode: .files(multiple: true)) { choice in
                    if case .files(let entries) = choice { model.attach(entries) }
                }
            }
        }
        .fileImporter(isPresented: $isChoosingLocalFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) {
            result in
            if case .success(let urls) = result { model.run { await $0.upload(urls) } }
        }
    }
}

/// The files of an event, to open.
struct EventAttachmentList: View {
    let files: [ICalAttachment]
    /// The one the event is on. The web client writes links from its root.
    let server: URL?
    /// Nil where they are only read.
    var remove: ((ICalAttachment) -> Void)?

    /// A link to another server, to be agreed to.
    @State private var foreign: URL?
    @Environment(\.ncTheme) private var theme
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            ForEach(Array(files.enumerated()), id: \.offset) { _, file in row(file) }
            if let foreign {
                VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                    Text("This opens \(foreign.host() ?? ""), which is not your Nextcloud.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open") {
                            openURL(foreign)
                            self.foreign = nil
                        }
                        Button("Cancel") { self.foreign = nil }
                    }
                }
                .font(.caption)
            }
        }
    }

    private func row(_ file: ICalAttachment) -> some View {
        let name = file.name ?? String(localized: "Attachment")
        return HStack(spacing: theme.metrics.spacing.tight) {
            (file.type?.hasPrefix("image/") == true ? MailSymbol.imageFile : .file).view(
                size: .small, label: .decorative)
            if let url = url(of: file) {
                Button(name) { open(url) }.buttonStyle(.link).lineLimit(1).truncationMode(.middle).help(
                    url.absoluteString)
            } else {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let remove {
                Button {
                    remove(file)
                } label: {
                    MailSymbol.remove.view(size: .small, label: .text("Remove \(name)"))
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private func url(of file: ICalAttachment) -> URL? {
        guard let link = file.link, let url = URL(string: link, relativeTo: server)?.absoluteURL,
            EventEditorText.mayOpen(url)
        else { return nil }
        return url
    }

    private func open(_ url: URL) {
        if url.host() == server?.host() { openURL(url) } else { foreign = url }
    }
}
