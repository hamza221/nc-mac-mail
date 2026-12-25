// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI

// MARK: - Quote and signature

/// Read-only HTML the message carries, through the message web view and its rewriter, so it is
/// drawn with exactly the protections a message body gets. A signature has not been through
/// the server's sanitiser, so for it the rewriter and the rule list are the first layers, not
/// the second (ADR-0131).
private struct ComposerHTMLPreview<Fallback: View>: View {
    let html: String
    let services: MessageViewServices?
    /// Shown until the document is ready, and when there is no server to draw it for.
    @ViewBuilder let fallback: Fallback

    @State private var rendered: RenderedMessage?

    var body: some View {
        Group {
            if let rendered, let services {
                MessageBodyWebView(
                    rendered: rendered,
                    assetContext: .none,
                    store: services.store,
                    client: services.client,
                    server: services.server,
                    onLinkActivated: { _ in },
                    onBlocked: { _ in },
                    zoom: nil
                )
            } else {
                fallback
            }
        }
        .task(id: html) { await render() }
    }

    private func render() async {
        guard let server = services?.server else {
            rendered = nil
            return
        }
        let html = html
        let fontSize = MessageDocument.preferredBaseFontSize
        rendered = await Task.detached(priority: .userInitiated) {
            ComposerPreview.render(html, server: server, baseFontSize: fontSize)
        }.value
    }
}

nonisolated enum ComposerPreview {
    /// Remote images stay blocked: the composer is no place to decide to load a tracker.
    static func render(_ html: String, server: URL, baseFontSize: Double) -> RenderedMessage {
        let policy = MessageRenderPolicy(server: server, messageRemoteId: 0, showsRemoteImages: false)
        return MessageHTMLRewriter(policy: policy).render(fragment: html, baseFontSize: baseFontSize)
    }
}

/// The original being answered, read-only next to the editor (ADR-0065): the server's
/// sanitised HTML, or the "> " text in plain mode.
struct QuotePreview: View {
    let model: ComposerModel

    @Environment(\.ncTheme) private var theme
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            HStack {
                Button(expanded ? "Hide quoted text" : "Show quoted text") { expanded.toggle() }
                    .buttonStyle(.borderless)
                Spacer()
                Button("Edit quoted text") { model.editQuotedText() }
                    .buttonStyle(.borderless)
                    .help("Moves the quoted text into the editor. Formatting the editor cannot represent is lost.")
            }
            if expanded { content }
        }
        .padding(.horizontal, theme.metrics.spacing.standard)
        .padding(.vertical, theme.metrics.spacing.tight)
    }

    @ViewBuilder
    private var content: some View {
        if model.document.mode == .rich, let html = model.quoteHTML {
            ComposerHTMLPreview(html: html, services: model.session.messageServices(model.accountId)) { text }
                .frame(minHeight: 120, idealHeight: 220, maxHeight: 320)
        } else {
            text.frame(minHeight: 80, idealHeight: 160, maxHeight: 240)
        }
    }

    private var text: some View {
        ScrollView {
            Text(verbatim: model.quotePlain ?? "")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Signature

/// The signature as it will be sent, read-only (it changes with From, §6.4): formatted, with
/// its embedded images, in rich mode; text under its "-- " in plain mode.
struct SignaturePreview: View {
    let model: ComposerModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        content
            .padding(.horizontal, theme.metrics.spacing.loose)
            .padding(.vertical, theme.metrics.spacing.tight)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Signature"))
    }

    @ViewBuilder
    private var content: some View {
        let plain = model.plainSignature ?? ""
        if model.document.mode == .rich, let signature = model.signature {
            ComposerHTMLPreview(
                html: SignatureText.html(signature), services: model.session.messageServices(model.accountId)
            ) {
                ScrollView { text(plain) }
            }
            .frame(minHeight: 60, idealHeight: 100, maxHeight: 160)
        } else {
            text(SignatureText.plain(plain))
        }
    }

    private func text(_ string: String) -> some View {
        Text(verbatim: string)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

// MARK: - Attachments

/// The attachments strip (§6.7): one chip per `draftAttachment` row — name, size or
/// "uploads when sent", a cloud badge for Files, an envelope for a forwarded message —
/// and a collapsible "{count} attachments (total size)" header once it wraps.
struct AttachmentStrip: View {
    let model: ComposerModel

    @Environment(\.ncTheme) private var theme
    @State private var collapsed = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if model.attachments.count > 3 {
                Button {
                    collapsed.toggle()
                } label: {
                    Text(summary).font(.caption)
                }
                .buttonStyle(.borderless)
            }
            if !collapsed {
                FlowLayout(spacing: theme.metrics.spacing.tight) {
                    ForEach(Array(model.attachments.enumerated()), id: \.element.id) { index, item in
                        let chip = DraftAttachmentChip(at: index, in: model.attachments)
                        NCChip(chip.text, onRemove: { model.removeAttachment(item) }) {
                            symbol(for: item).view(size: .small, label: .decorative)
                        }
                        .help(item.fileName)
                        .chipAccessibility(chip.spoken, removeLabel: chip.removeLabel) {
                            model.removeAttachment(item)
                        }
                    }
                }
            }
        }
        .padding(theme.metrics.spacing.standard)
    }

    private var summary: String {
        let total = model.attachments.compactMap(\.size).reduce(0, +)
        return String(
            localized:
                "\(model.attachments.count) attachments (\(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)))"
        )
    }

    private func symbol(for item: ComposerModel.AttachmentItem) -> MailSymbol {
        if item.isCloud { return .cloudFile }
        if item.isMessage { return .forwardedMessage }
        return .attachment
    }
}

/// How one attachment is drawn and spoken. The icon is the only thing on screen that tells a
/// file in Files or a forwarded message from an upload, so the spoken form says which it is.
struct DraftAttachmentChip: Equatable {
    let text: String
    let spoken: String
    let removeLabel: String

    init(at index: Int, in items: [ComposerModel.AttachmentItem]) {
        let item = items[index]
        let size = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        text = [item.fileName, size].compactMap(\.self).joined(separator: " · ")

        // The position only when nothing else tells two of them apart.
        let hasTwin = items.contains {
            $0.id != item.id && $0.fileName == item.fileName && $0.size == item.size
                && Self.kindText($0) == Self.kindText(item)
        }
        let position = hasTwin ? String(localized: "\(index + 1) of \(items.count)") : nil
        let spoken = [item.fileName, Self.kindText(item), size, position].compactMap(\.self).joined(separator: ", ")
        self.spoken = spoken
        removeLabel = String(localized: "Remove \(spoken)")
    }

    private static func kindText(_ item: ComposerModel.AttachmentItem) -> String {
        if item.isCloud { return String(localized: "From Files") }
        if item.isMessage { return String(localized: "Forwarded message") }
        return String(localized: "Attachment")
    }
}

extension View {
    /// Replaces what `NCChip` says of itself. It speaks only its text and names its remove
    /// action after it, with no way to pass either, so two chips that look alike sound alike
    /// (library-feedback.md).
    func chipAccessibility(_ label: String, removeLabel: String, onRemove: @escaping () -> Void) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityAction(named: Text(verbatim: removeLabel), onRemove)
    }
}

// MARK: - Send later

/// "Custom date": now + 1 h by default, five-minute steps, nothing before today (§6.8).
struct CustomSendLaterSheet: View {
    let onChoose: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var date = SendLaterPreset.customDefault(from: Date())

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.loose) {
            Text("Send later").font(.headline)
            DatePicker(
                "Send at", selection: $date, in: Calendar.current.startOfDay(for: Date())...,
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.graphical)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Send later") {
                    onChoose(roundedToFiveMinutes(date))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(date <= Date())
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(minWidth: 360)
    }

    private func roundedToFiveMinutes(_ date: Date) -> Date {
        let seconds = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (seconds / 300).rounded(.up) * 300)
    }
}

// MARK: - Text blocks

/// "… ▸ Text blocks" (§6.8): own and shared blocks, select → Insert.
struct TextBlocksSheet: View {
    let model: ComposerModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var blocks: [TextBlockRecord] = []
    @State private var selection: Int64?
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Text blocks").font(.headline)
            if loaded && blocks.isEmpty {
                Text("No text blocks available. Create them in Mail settings.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(blocks, id: \.id, selection: $selection) { block in
                    VStack(alignment: .leading) {
                        Text(verbatim: block.title)
                        Text(verbatim: ComposerModel.plainText(fromHTML: block.content))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if block.isShared, let owner = block.ownerId {
                            Text("Shared by \(owner)").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .tag(block.id)
                }
                .frame(minHeight: 200)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Insert") {
                    if let block = blocks.first(where: { $0.id == selection }) {
                        model.insert(textBlock: EditorTextBlock(title: block.title, html: block.content))
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(minWidth: 420, minHeight: 320)
        .task {
            blocks = await model.textBlocks?.allBlocks() ?? []
            loaded = true
        }
    }
}

// MARK: - Smart picker

/// "… ▸ Smart picker": search every provider, pick a result, its link goes in at the caret.
/// The search is the server-result engine's; this sheet re-reads the rows it writes.
struct SmartPickerSheet: View {
    let model: ComposerModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @State private var term = ""
    @State private var links: [SmartPickerLink] = []
    @State private var selection: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Smart picker").font(.headline)
            TextField("Search", text: $term)
                .textFieldStyle(.roundedBorder)
            List(links, id: \.url, selection: $selection) { link in
                VStack(alignment: .leading) {
                    Text(verbatim: link.title)
                    Text(verbatim: link.url.absoluteString).font(.caption).foregroundStyle(.secondary)
                }
                .tag(link.url)
            }
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Insert") {
                    if let link = links.first(where: { $0.url == selection }) { model.insert(link: link) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(minWidth: 460, minHeight: 360)
        .task(id: term) { await search() }
    }

    /// Asks once, then re-reads while the provider searches land (they arrive one row per
    /// provider over a second or two).
    private func search() async {
        guard let provider = model.smartPicker else { return }
        let trimmed = term.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            links = []
            return
        }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        links = await provider.smartPickerLinks(matching: trimmed)
        for _ in 0..<10 {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            links = await provider.storedLinks(term: trimmed)
        }
    }
}
