// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// The attachment row (§5.10): one chip per file, Quick Look on click, Download and Save to
/// Files in each chip's menu, and Save all to Files / Download zip for more than one.
///
/// The view holds no bytes and makes no request: preview and download go through the view
/// model to the mirror or `MessageExporter`, Save to Files through the queue.
struct MessageAttachmentsView<EventButton: View>: View {
    let attachments: [AttachmentRecord]
    let preview: (AttachmentRecord) -> Void
    let download: (AttachmentRecord) -> Void
    /// Attachment ids to save to Files, after the picker.
    let saveToFiles: ([String?]) -> Void
    let downloadZip: () -> Void
    /// The button for these files, short in a menu. It draws nothing while no event is known.
    @ViewBuilder let attachToEvent: ([AttachmentRecord], _ isShort: Bool) -> EventButton

    @Environment(\.ncTheme) private var theme
    @State private var showsAll = false

    /// Past this many, the rest collapse behind "View n more attachments".
    private static var collapsedCount: Int { 6 }

    private var visible: [AttachmentRecord] {
        showsAll ? attachments : Array(attachments.prefix(Self.collapsedCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            ScrollView(.horizontal) {
                HStack(spacing: theme.metrics.spacing.standard) {
                    ForEach(visible, id: \.attachmentId) { attachment in
                        chip(for: attachment)
                    }
                    overflow
                }
                .padding(.horizontal, theme.metrics.spacing.loose)
                .padding(.vertical, theme.metrics.spacing.standard)
            }
            Group {
                if attachments.count > 1 {
                    HStack(spacing: theme.metrics.spacing.standard) {
                        Button {
                            saveToFiles(attachments.map(\.attachmentId))
                        } label: {
                            Label {
                                Text("Save all to Files")
                            } icon: {
                                MailSymbol.saveToFiles.view(size: .small, label: .decorative)
                            }
                        }
                        Button(action: downloadZip) {
                            Label {
                                Text("Download Zip")
                            } icon: {
                                MailSymbol.download.view(size: .small, label: .decorative)
                            }
                        }
                        attachToEvent(attachments, false)
                    }
                } else {
                    attachToEvent(attachments, false)
                }
            }
            .buttonStyle(.tertiary)
            .padding(.horizontal, theme.metrics.spacing.loose)
            .padding(.bottom, theme.metrics.spacing.standard)
        }
    }

    @ViewBuilder
    private var overflow: some View {
        let hidden = attachments.count - Self.collapsedCount
        if hidden > 0 {
            Button(showsAll ? "View fewer attachments" : "View \(hidden) more attachments") { showsAll.toggle() }
                .buttonStyle(.tertiary)
        }
    }

    private func chip(for attachment: AttachmentRecord) -> some View {
        Button {
            preview(attachment)
        } label: {
            NCChip(label(for: attachment)) {
                MailSymbol.attachment.view(size: .small, label: .decorative)
            }
        }
        .buttonStyle(.plain)
        .help(Self.name(of: attachment))
        .accessibilityLabel(Text("Preview \(Self.name(of: attachment))"))
        .accessibilityValue(Text(verbatim: Self.spokenDetails(of: attachment, among: attachments)))
        .contextMenu {
            Button("Preview") { preview(attachment) }
            Button("Download") { download(attachment) }
            Button("Save to Files") { saveToFiles([attachment.attachmentId]) }
            attachToEvent([attachment], true)
        }
    }

    /// An attached message has no file name of its own; the web calls it "Embedded message".
    static func name(of attachment: AttachmentRecord) -> String {
        if let name = attachment.fileName, !name.isEmpty { return name }
        if attachment.mime?.lowercased() == "message/rfc822" { return String(localized: "Embedded message") }
        return String(localized: "Attachment")
    }

    /// Kind and size, and the place in the row when another file has the same name: what
    /// tells two attachments apart once the name does not.
    static func spokenDetails(of attachment: AttachmentRecord, among attachments: [AttachmentRecord]) -> String {
        let name = Self.name(of: attachment)
        var parts = [kind(of: attachment), attachment.size?.formatted(.byteCount(style: .file))].compactMap(\.self)
        if attachments.count(where: { Self.name(of: $0) == name }) > 1,
            let index = attachments.firstIndex(where: { $0.attachmentId == attachment.attachmentId })
        {
            parts.append(String(localized: "attachment \(index + 1) of \(attachments.count)"))
        }
        return parts.joined(separator: ", ")
    }

    /// "PDF document". The file name decides when the type is missing or is the generic one
    /// many mail clients put on everything. Nil when neither says anything.
    private static func kind(of attachment: AttachmentRecord) -> String? {
        if let mime = attachment.mime, mime.lowercased() != "application/octet-stream",
            let kind = UTType(mimeType: mime)?.localizedDescription
        {
            return kind
        }
        guard let name = attachment.fileName, let dot = name.lastIndex(of: ".") else { return nil }
        return UTType(filenameExtension: String(name[name.index(after: dot)...]))?.localizedDescription
    }

    private func label(for attachment: AttachmentRecord) -> String {
        let name = Self.name(of: attachment)
        guard let size = attachment.size else { return name }
        return "\(name) \(size.formatted(.byteCount(style: .file)))"
    }
}
