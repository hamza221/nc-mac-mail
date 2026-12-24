// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailNet
import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Signature text (§6.6)")
@MainActor
struct SignatureTextTests {
    @Test(arguments: [
        "Jane <jane@acme.example>", "<jane@acme.example>", "I <3 mail", "a < b > c", "<b@acme.example>", "<name>", "",
    ])
    func textIsNotMarkup(signature: String) {
        #expect(!SignatureText.isHTML(signature))
    }

    @Test(arguments: [
        "<p>Jane</p>", "Jane<br>Acme", "Jane<BR/>Acme", #"<a href="https://x.example">x</a>"#, "<h4>J</h4>",
    ])
    func realTagsAreMarkup(signature: String) {
        #expect(SignatureText.isHTML(signature))
    }

    @Test func anAddressInATextSignatureSurvivesBothParts() {
        let signature = "Jane <jane@acme.example>\nAcme"
        #expect(SignatureText.html(signature) == "Jane &lt;jane@acme.example&gt;<br>Acme")
        #expect(SignatureText.plain(signature) == "-- \nJane <jane@acme.example>\nAcme")
    }

    @Test(arguments: [
        "", " \n", "<p></p>", "<p>&nbsp;</p>", "<p><br></p>", "&nbsp;", "<div><p> </p></div>", "\u{200B}",
    ])
    func blank(signature: String) {
        #expect(SignatureText.isBlank(signature))
        #expect(SignatureText.visible(signature) == nil)
    }

    @Test(arguments: ["J", "<p>J</p>", #"<p><img src="data:image/png;base64,AA=="></p>"#, "<jane@acme.example>"])
    func notBlank(signature: String) {
        #expect(!SignatureText.isBlank(signature))
    }

    @Test(arguments: ["Jane", "-- \nJane", "--\nJane", "--\u{A0}\nJane", "\n-- \nJane"])
    func plainHasOneDelimiter(signature: String) {
        #expect(SignatureText.plain(signature) == "-- \nJane")
    }

    @Test func aWebDelimiterWithANonBreakingSpaceIsNotDoubled() {
        let text = ComposerModel.plainText(fromHTML: "<p>--&nbsp;</p><p>Jane</p>")
        #expect(SignatureText.plain(text) == "-- \nJane")
    }

    @Test func richHasNoDelimiter() {
        #expect(SignatureText.html("<p>Jane</p>") == "<p>Jane</p>")
    }

    @Test(arguments: [
        (
            "<table><tbody><tr><td>Jane Doe</td><td>Acme GmbH</td></tr><tr><td>Tel</td><td>+49 1</td></tr></tbody></table>",
            "Jane Doe Acme GmbH\nTel +49 1"
        ),
        ("<table><tr><td><p>Jane</p></td><td><p>Acme</p></td></tr></table>", "Jane\nAcme"),
        (
            "<p>Regards</p><div><table>\n  <tr>\n    <td>Jane</td>\n    <td><b>Acme</b> GmbH</td>\n  </tr>\n</table></div><p>Bye</p>",
            "Regards\nJane Acme GmbH\nBye"
        ),
        (
            "<table><tr><td><img src=\"data:image/png;base64,AA==\"></td><td>&nbsp;</td><td>Jane</td></tr></table>",
            "Jane"
        ),
        (
            "<table><tr><td><table><tr><td>Jane</td><td>CEO</td></tr></table></td><td>Acme</td></tr></table>",
            "Jane CEO\nAcme"
        ),
        ("<table><tr><td>Jane<br>CEO</td><td>Tom &amp; Co</td></tr></table>", "Jane\nCEO Tom & Co"),
    ])
    func tablesKeepCellsAndRowsApart(html: String, expected: String) {
        #expect(ComposerModel.plainText(fromHTML: html) == expected)
    }

    /// Whatever the importer does with tables, it is never given one.
    @Test func noTableMarkupReachesTheImporter() {
        let flat = TableText.flattened("<TABLE><thead><tr><th>A</th><td>B</td></tr></thead></TABLE>")
        #expect(flat.range(of: "<t", options: .caseInsensitive) == nil)
    }

    @Test func thePreviewShowsFormattingAndEmbeddedImagesButNoRemoteOnes() throws {
        let signature = """
            <p style="color:red"><b>Jane</b><img src="data:image/png;base64,AA==">\
            <img src="https://tracker.example/p.gif" onerror="x()"></p><script>alert(1)</script>
            """
        let document = ComposerPreview.render(
            SignatureText.html(signature), server: try #require(URL(string: "https://cloud.example.com")),
            baseFontSize: 13
        ).document
        #expect(document.contains(#"<p style="color:red"><b>Jane</b><img src="data:image/png;base64,AA==">"#))
        #expect(!document.contains("tracker.example"))
        #expect(!document.contains("onerror"))
        #expect(!document.contains("alert(1)"))
    }
}

@Suite("Taking a composed body apart (ADR-0131)")
struct ComposedHTMLTests {
    let editor = "<p>Hi</p>"
    let signature = #"<table><tbody><tr><td>Jane</td></tr></tbody></table><div class="x">Acme</div>"#
    let quote = """
        <p>&quot;Al&quot; al@x.example – 1 May</p><blockquote type="cite"><div class="signature">Al</div>\
        <img src="https://x.example/a.png"></blockquote>
        """
    let forward = "<p>-------- Forwarded message --------<br>From: Al</p><div><table><tr><td>O</td></tr></table></div>"

    @Test func everyOrderThisAppWrites() {
        let s = ComposedHTML.signatureBlock(signature)
        for body in [quote, forward] {
            // Marked, and unmarked with a delimiter as the first release wrote it.
            for (s, q) in [
                (s, ComposedHTML.quoteBlock(body)), (ComposedHTML.signatureBlock("<p>-- </p>" + signature), body),
            ] {
                let above = ComposedHTML(splitting: editor + s + q)
                #expect(above.editor == editor && above.signature == signature && above.quote == body)
                #expect(above.signatureAboveQuote && !above.replyBelowQuote)

                let below = ComposedHTML(splitting: editor + q + s)
                #expect(below.editor == editor && below.signature == signature && below.quote == body)
                #expect(!below.signatureAboveQuote && !below.replyBelowQuote)

                let bottom = ComposedHTML(splitting: q + editor + s)
                #expect(bottom.editor == editor && bottom.signature == signature && bottom.quote == body)
                #expect(bottom.replyBelowQuote)
            }
        }
    }

    @Test func aSignatureInsideTheQuoteIsNotOurs() {
        let parts = ComposedHTML(splitting: editor + ComposedHTML.quoteBlock(quote))
        #expect(parts.signature == nil)
        #expect(parts.editor == editor)
        #expect(parts.quote == quote)
    }

    @Test func anEmptyBlockIsNotAMissingOne() {
        #expect(ComposedHTML(splitting: editor + #"<div class="signature"></div>"#).signature == "")
        #expect(ComposedHTML(splitting: editor).signature == nil)
    }

    @Test func textOnBothSidesOfAQuoteStaysInOrder() {
        let html = editor + ComposedHTML.quoteBlock(quote) + "<p>Below</p>"
        #expect(ComposedHTML(splitting: html).editor == html)
        #expect(ComposedHTML(splitting: html).quote == nil)
    }

    @Test func textUnderTheSignatureIsKept() {
        let block = ComposedHTML.signatureBlock("Jane")
        #expect(ComposedHTML(splitting: block + editor).editor == editor)
        let mixed = ComposedHTML(splitting: editor + block + "<p>PS</p>" + ComposedHTML.quoteBlock(quote))
        #expect(mixed.editor == editor)
        #expect(mixed.quote == "<p>PS</p>" + ComposedHTML.quoteBlock(quote))
        #expect(mixed.signatureAboveQuote)
    }

    @Test func unclosedParagraphsAndVoidTagsDoNotHideTheBlock() {
        let parts = ComposedHTML(splitting: #"<p>Hi<br>there<p>you<div class="signature big">Jane</div>"#)
        #expect(parts.signature == "Jane")
        #expect(parts.editor == "<p>Hi<br>there<p>you")
    }
}

/// Signature and quote through the real composer: what is drawn, sent, saved and restored.
@Suite("Composer signature and quote")
@MainActor
struct ComposerSignatureTests {
    let store: MailStore
    let identity: ServerIdentity
    let janeHTML = "<table><tbody><tr><td>Jane</td><td>Acme</td></tr></tbody></table>"

    init() throws {
        store = try MailStore.inMemory()
        identity = ServerIdentity(serverURL: try #require(URL(string: "https://cloud.example.com")), loginName: "me")
    }

    private struct Fixture {
        var accountId: Int64
        var messageId: Int64
    }

    /// Jane (alias Sales) and a second account Other, and one message to Jane.
    private func fixture(
        signature: String? = nil, above: Bool = false, mode: String? = nil, otherMode: String? = nil,
        otherAbove: Bool = false, html: String? = nil, plain: String = "Tom & <Al>\r\nLine 2", bottom: Bool = false
    ) async throws -> Fixture {
        let accounts = try await store.upsert(accounts: [
            AccountWrite(
                identity: identity, remoteId: 1, name: "Jane", emailAddress: "jane@example.com",
                signature: signature ?? janeHTML, editorMode: mode, signatureAboveQuote: above),
            AccountWrite(
                identity: identity, remoteId: 2, name: "Other", emailAddress: "other@example.com",
                signature: "<p>OTHER</p>", editorMode: otherMode, signatureAboveQuote: otherAbove),
        ])
        let account = try #require(accounts.first { $0.remoteId == 1 })
        try await store.replaceAliases(
            [
                AliasRecord(
                    accountId: account.id, remoteId: 7, email: "sales@example.com", name: "Sales",
                    signature: "<p>SALES</p>", rawJSON: "{}")
            ], accountId: account.id)
        let mailbox = try #require(
            try await store.upsert(
                mailboxes: [MailboxWrite(accountId: account.id, remoteId: 5, name: "INBOX", displayName: "Inbox")],
                accountId: account.id
            ).first)
        let messageId = try #require(
            try await store.upsert(envelopes: [
                EnvelopeWrite(
                    remoteId: 42, mailboxId: mailbox.id, accountId: account.id, sentAt: 1_790_000_000,
                    syncedAt: 1_790_000_000, uid: 300, messageId: "<abc@example.com>", subject: "Numbers",
                    previewText: "Numbers", flags: MessageFlags(), fromEmail: "al@example.com", fromLabel: "Al",
                    addresses: [
                        EnvelopeAddress(kind: .from, email: "al@example.com", label: "Al"),
                        EnvelopeAddress(kind: .to, email: "jane@example.com"),
                    ])
            ]).first)
        try await store.upsert(
            body: MessageBodyWrite(
                fetchedAt: 1_790_000_000, hasHtmlBody: html != nil, html: html, plainBody: plain, attachments: []),
            for: messageId)
        let loginId = try #require(try await store.ensureLogin(identity).id)
        if bottom {
            try await store.setPreference(key: "reply-mode", value: "bottom", loginId: loginId, fetchedAt: 1)
        }
        return Fixture(accountId: account.id, messageId: messageId)
    }

    private func composer(_ request: ComposeRequest, restoring draftId: Int64? = nil) async -> ComposerModel {
        let session = ComposerServices(store: store, engine: AccountEngine(store: store, status: AppStatus()))
        let model = ComposerModel(request: request, session: session)
        await model.load(restoringDraftId: draftId)
        #expect(model.phase == .editing)
        return model
    }

    private func pick(_ email: String, in model: ComposerModel) throws {
        model.select(try #require(model.identities.first { $0.email == email }))
    }

    private func type(_ html: String, in model: ComposerModel) {
        model.document.setHTML(html)
    }

    /// Writes the row the way a closing window leaves it, then opens a new composer on it.
    private func relaunch(_ model: ComposerModel) async throws -> ComposerModel {
        await model.writeNow()
        let id = try #require(model.draftId)
        return await composer(model.request, restoring: id)
    }

    private func positions(_ needles: [String], in text: String) throws -> [String.Index] {
        try needles.map { needle in
            #expect(text.components(separatedBy: needle).count == 2, "\(needle) should appear once")
            return try #require(text.range(of: needle)).lowerBound
        }
    }

    // MARK: - Quote

    @Test func aRichReplyToPlainTextQuotesItInTheHTML() async throws {
        let fixture = try await fixture()
        let model = await composer(.reply(messageId: fixture.messageId, mode: .sender))
        defer { model.discard() }
        let body = model.composedBody()
        #expect(
            body.html?.contains(#"<blockquote type="cite">Tom &amp; &lt;Al&gt;<br>Line 2</blockquote>"#) == true)
        #expect(body.plain.contains("> Tom & <Al>\n> Line 2"))
    }

    @Test func aRichForwardOfPlainTextCarriesItInTheHTML() async throws {
        let fixture = try await fixture()
        let model = await composer(.forward(messageIds: [fixture.messageId], asAttachment: false))
        defer { model.discard() }
        #expect(model.composedBody().html?.contains("<div>Tom &amp; &lt;Al&gt;<br>Line 2</div>") == true)
    }

    // MARK: - Order

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)], ["richtext", "plaintext"])
    func drawnAndSentInTheSameOrder(placement: (above: Bool, bottom: Bool), mode: String) async throws {
        let fixture = try await fixture(
            signature: "<p>JANE</p>", above: placement.above, mode: mode, html: "<p>QUOTED</p>", plain: "QUOTED",
            bottom: placement.bottom)
        let model = await composer(.reply(messageId: fixture.messageId, mode: .sender))
        defer { model.discard() }
        if mode == "richtext" { type("<p>WRITTEN</p>", in: model) } else { model.document.setPlainText("WRITTEN") }

        let expected: [BodyBlock] =
            placement.bottom
            ? [.quote, .editor, .signature]
            : placement.above ? [.editor, .signature, .quote] : [.editor, .quote, .signature]
        #expect(model.blockOrder == expected)

        let text = [BodyBlock.editor: "WRITTEN", .signature: "JANE", .quote: "QUOTED"]
        let needles = expected.compactMap { text[$0] }
        let body = model.composedBody()
        let plain = try positions(needles, in: body.plain)
        #expect(plain == plain.sorted())
        #expect(body.plain.contains("-- \nJANE"))
        #expect((body.html == nil) == (mode == "plaintext"))
        if let html = body.html {
            let rich = try positions(needles, in: html)
            #expect(rich == rich.sorted())
            #expect(!html.contains("-- "))
        }
    }

    // MARK: - Blank signatures

    @Test(arguments: ["richtext", "plaintext"])
    func aBlankSignatureIsNone(mode: String) async throws {
        let fixture = try await fixture(signature: "<p></p>", mode: mode)
        let model = await composer(.new(accountId: fixture.accountId, mailto: nil))
        defer { model.discard() }
        #expect(model.signature == nil)
        #expect(model.blockOrder == [.editor])
        #expect(!model.composedBody().plain.contains("--"))
        #expect(model.composedBody().html?.contains("signature") != true)

        try pick("sales@example.com", in: model)
        #expect(model.signature == "<p>SALES</p>")
        try pick("jane@example.com", in: model)
        #expect(model.signature == nil)
    }

    // MARK: - From

    @Test func anotherAccountBringsItsPlacementAndWritingMode() async throws {
        let fixture = try await fixture(above: true, mode: "plaintext", otherMode: "richtext", otherAbove: false)
        let model = await composer(.reply(messageId: fixture.messageId, mode: .sender))
        defer { model.discard() }
        #expect(model.document.mode == .plain)
        #expect(model.blockOrder == [.editor, .signature, .quote])

        try pick("sales@example.com", in: model)
        #expect(model.document.mode == .plain)
        #expect(model.blockOrder == [.editor, .signature, .quote])

        try pick("other@example.com", in: model)
        #expect(model.document.mode == .rich)
        #expect(model.blockOrder == [.editor, .quote, .signature])
        #expect(model.signature == "<p>OTHER</p>")
        #expect(model.composedBody().html?.contains("Line 2") == true)

        // Back on the plain account the message stays rich: nothing is stripped unasked.
        try pick("jane@example.com", in: model)
        #expect(model.document.mode == .rich)
    }

    // MARK: - Restoring

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aRestoredReplyIsTheSameMessage(placement: (above: Bool, bottom: Bool)) async throws {
        let quoted = #"<table><tr><td>A</td><td>B</td></tr></table><img src="https://x.example/i.png">"#
        let fixture = try await fixture(above: placement.above, html: quoted, bottom: placement.bottom)
        let model = await composer(.reply(messageId: fixture.messageId, mode: .sender))
        defer { model.discard() }
        type("<p>Hello <strong>you</strong></p>", in: model)
        let before = model.composedBody()

        let restored = try await relaunch(model)
        defer { restored.discard() }
        let after = restored.composedBody()
        #expect(after.html == before.html)
        #expect(after.plain == before.plain)
        #expect(after.editor == "<p>Hello <strong>you</strong></p>")
        #expect(restored.signature == janeHTML)
        #expect(restored.quoteHTML?.contains(quoted) == true)
        #expect(restored.blockOrder == model.blockOrder)

        try pick("sales@example.com", in: restored)
        let html = try #require(restored.composedBody().html)
        #expect(html.contains(#"<div class="signature"><p>SALES</p></div>"#))
        #expect(!html.contains(janeHTML))
        #expect(html.contains(quoted))
    }

    @Test func aRestoredPlainReplyKeepsItsPiecesApart() async throws {
        let fixture = try await fixture(mode: "plaintext")
        let model = await composer(.reply(messageId: fixture.messageId, mode: .sender))
        defer { model.discard() }
        model.document.setPlainText("Two  spaces\n\tand a tab")
        let restored = try await relaunch(model)
        defer { restored.discard() }
        #expect(restored.document.mode == .plain)
        #expect(restored.document.plainText() == "Two  spaces\n\tand a tab")
        #expect(restored.composedBody().plain == model.composedBody().plain)

        try pick("sales@example.com", in: restored)
        #expect(restored.composedBody().plain.hasSuffix("-- \nSALES"))
        #expect(!restored.composedBody().plain.contains("Jane"))
    }

    @Test func aRestoredComposerWithoutASignatureGetsTheNewIdentitys() async throws {
        let fixture = try await fixture(signature: "")
        let model = await composer(.new(accountId: fixture.accountId, mailto: nil))
        defer { model.discard() }
        model.subject = "Lunch"
        let restored = try await relaunch(model)
        defer { restored.discard() }
        #expect(restored.signature == nil)
        try pick("sales@example.com", in: restored)
        #expect(restored.signature == "<p>SALES</p>")
    }

    @Test func openingARestoredDraftDoesNotRewriteIt() async throws {
        let fixture = try await fixture()
        let model = await composer(.reply(messageId: fixture.messageId, mode: .sender))
        defer { model.discard() }
        type("<p>Hello</p>", in: model)
        await model.writeNow()
        let id = try #require(model.draftId)
        let row = try #require(try await store.draft(id: id))

        let restored = await composer(model.request, restoring: id)
        defer { restored.discard() }
        // A text view attaching to the storage, and a field writing back what it shows.
        let all = NSRange(location: 0, length: restored.document.storage.length)
        restored.document.storage.edited(.editedAttributes, range: all, changeInLength: 0)
        restored.subject = restored.subject
        try await Task.sleep(for: .milliseconds(600))
        await restored.writeNow()
        #expect(try await store.draft(id: id) == row)
        // Quitting still asks about it.
        #expect(restored.hasUnsavedChanges)

        type("<p>Hello again</p>", in: restored)
        await restored.writeNow()
        #expect(try await store.draft(id: id)?.editorBody == "<p>Hello again</p>")
    }

    // MARK: - Rows from the first release

    private func legacyRow(_ fixture: Fixture, html: String?, plain: String = "") async throws -> Int64 {
        let row = try await store.insert(
            draft: DraftRecord(
                accountId: fixture.accountId, subject: "Old", bodyPlain: plain, bodyHtml: html, editorBody: html,
                isHtml: html != nil, createdAt: 1, updatedAt: 1))
        return try #require(row.id)
    }

    @Test func aFirstReleaseDraftIsTakenApart() async throws {
        let fixture = try await fixture()
        let quote = """
            <p>&quot;Al&quot; al@example.com – 1 May</p><blockquote type="cite"><table><tr><td>A</td></tr></table>\
            </blockquote>
            """
        let old = #"<p>Hello</p>\#(quote)<div class="signature"><p>-- </p>\#(janeHTML)</div>"#
        let model = await composer(
            .new(accountId: fixture.accountId, mailto: nil), restoring: try await legacyRow(fixture, html: old))
        defer { model.discard() }
        #expect(model.document.html() == "<p>Hello</p>")
        #expect(model.signature == janeHTML)
        #expect(model.quoteHTML == quote)
        #expect(model.blockOrder == [.editor, .quote, .signature])

        try pick("sales@example.com", in: model)
        let html = try #require(model.composedBody().html)
        #expect(html.contains("SALES"))
        #expect(!html.contains("Acme"))
    }

    /// Already flattened by an earlier relaunch: the signature is ordinary text by now.
    @Test func aFlattenedFirstReleaseDraftKeepsItsTextAndGetsNoSecondSignature() async throws {
        let fixture = try await fixture()
        let old = "<p>Hello</p><p>-- </p><p>JaneAcme</p>"
        let model = await composer(
            .new(accountId: fixture.accountId, mailto: nil), restoring: try await legacyRow(fixture, html: old))
        defer { model.discard() }
        try pick("sales@example.com", in: model)
        #expect(model.composedBody().html == old)

        // And it still knows after another round trip.
        let again = try await relaunch(model)
        defer { again.discard() }
        try pick("jane@example.com", in: again)
        #expect(again.composedBody().html == old)
    }

    @Test func aFirstReleasePlainDraftKeepsItsText() async throws {
        let fixture = try await fixture()
        let text = "Hello\n\n-- \nJane\n\n> Quoted"
        let model = await composer(
            .new(accountId: fixture.accountId, mailto: nil),
            restoring: try await legacyRow(fixture, html: nil, plain: text))
        defer { model.discard() }
        #expect(model.document.mode == .plain)
        #expect(model.composedBody().plain == text)
        try pick("sales@example.com", in: model)
        #expect(model.composedBody().plain == text)
    }

    // MARK: - Reopened bodies

    private func outbox(_ fixture: Fixture, html: String) async throws -> ComposerModel {
        try await store.replaceOutbox(
            [
                OutboxMessageRecord(
                    accountId: fixture.accountId, remoteId: 77, subject: "Later", bodyHtml: html, isHtml: true,
                    recipientsJSON: #"[{"kind":"to","email":"bob@example.com","label":null}]"#, syncedAt: 1)
            ], accountId: fixture.accountId)
        let id = try #require(try await store.outboxMessages().first?.id)
        return await composer(.outbox(outboxId: id))
    }

    @Test func anOutboxEditReplacesTheSignatureExactly() async throws {
        let fixture = try await fixture(above: false)
        let quote = "Al wrote<blockquote><table><tr><td>A</td></tr></table></blockquote>"
        let sent =
            "<p>Hello</p>" + ComposedHTML.signatureBlock(janeHTML) + ComposedHTML.quoteBlock(quote)
        let model = try await outbox(fixture, html: sent)
        defer { model.discard() }
        #expect(model.composedBody().html == sent)

        try pick("sales@example.com", in: model)
        #expect(
            model.composedBody().html
                == "<p>Hello</p>" + ComposedHTML.signatureBlock("<p>SALES</p>") + ComposedHTML.quoteBlock(quote))

        let restored = try await relaunch(model)
        defer { restored.discard() }
        #expect(restored.composedBody().html == model.composedBody().html)
        try pick("jane@example.com", in: restored)
        #expect(restored.composedBody().html == sent)
    }

    @Test func anOutboxEditWithoutASignatureBlockGetsNone() async throws {
        let fixture = try await fixture()
        let model = try await outbox(fixture, html: "<p>Hello</p><p>Jane</p>")
        defer { model.discard() }
        #expect(model.signature == nil)
        try pick("sales@example.com", in: model)
        #expect(model.composedBody().html == "<p>Hello</p><p>Jane</p>")
    }

    @Test func editAsNewReplacesTheSignature() async throws {
        let fixture = try await fixture(html: "<p>Hello</p>" + ComposedHTML.signatureBlock(janeHTML))
        let model = await composer(.editAsNew(messageId: fixture.messageId))
        defer { model.discard() }
        #expect(model.document.html() == "<p>Hello</p>")
        try pick("sales@example.com", in: model)
        #expect(model.composedBody().html == "<p>Hello</p>" + ComposedHTML.signatureBlock("<p>SALES</p>"))
    }

    @Test func aServerDraftReplacesTheSignature() async throws {
        let fixture = try await fixture(html: "<p>Hello</p>" + ComposedHTML.signatureBlock(janeHTML))
        let model = await composer(.draft(draftId: fixture.messageId))
        defer { model.discard() }
        #expect(model.signature == janeHTML)
        try pick("sales@example.com", in: model)
        #expect(model.composedBody().html == "<p>Hello</p>" + ComposedHTML.signatureBlock("<p>SALES</p>"))
    }
}
