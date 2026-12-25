// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import Testing

@testable import NextcloudMail

/// The words that stand in for a blocked image. The recorded body is a server's; the
/// fragments are written here because no real message has every way of hiding a picture.
@Suite("Blocked images keep their descriptions")
struct BlockedImageTextTests {
    private static let proxy =
        "https://cloud.example.com/index.php/apps/mail/proxy?id=1&amp;hmac=x&amp;src=https%3A%2F%2Fshop.example%2Fhero.jpg"

    private static func image(_ attributes: String, original: String = proxy) -> String {
        """
        <img \(attributes) src="/apps/mail/img/blocked-image.png" style="display: none !important;" \
        data-original-src="\(original)">
        """
    }

    private static func render(
        _ fragment: String, showsRemoteImages: Bool = false, server: String = "https://cloud.example.com"
    ) throws -> RenderedMessage {
        let policy = MessageRenderPolicy(
            server: try #require(URL(string: server)), messageRemoteId: 1, showsRemoteImages: showsRemoteImages)
        return MessageHTMLRewriter(policy: policy).render(fragment: fragment, baseFontSize: 13)
    }

    /// The document's text outside tags and stylesheets, as written: still escaped.
    private static func text(of document: String) -> String {
        let body = MessageDocument.bodyContent(of: document)
        return HTMLScanner.tokens(of: body).compactMap { token in
            if case .text(let text) = token { text } else { nil }
        }
        .joined()
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test("a described image is replaced by its words, and nothing loads")
    func descriptionIsShown() throws {
        let rendered = try Self.render(Self.image("alt=\"The autumn collection\""))
        #expect(Self.text(of: rendered.document) == "The autumn collection")
        #expect(try RenderedDocument.loadableURLs(in: rendered.document).isEmpty)
        #expect(rendered.hasBlockedRemoteContent)
        #expect(rendered.remoteImagesShown == 0)
    }

    @Test("once images show, the words are gone and the picture has its description")
    func wordsGoWhenImagesShow() throws {
        let rendered = try Self.render(
            Self.image("alt=\"The autumn collection\""), showsRemoteImages: true)
        #expect(Self.text(of: rendered.document).isEmpty)
        #expect(RenderedDocument.elements("span", in: rendered.document).isEmpty)
        #expect(try RenderedDocument.loadableURLs(in: rendered.document).count == 1)
        let image = try #require(RenderedDocument.elements("img", in: rendered.document).first)
        #expect(image.attributes.contains(HTMLAttribute(name: "alt", value: "The autumn collection")))
    }

    @Test("a description is text whatever it contains")
    func descriptionIsEscaped() throws {
        let alt = "&lt;/span&gt;&lt;img src=&quot;https://evil.test/x.png&quot;&gt; &amp;amp; &lt;b&gt;"
        let rendered = try Self.render(Self.image("alt=\"\(alt)\" class=\"a&quot; onclick=&quot;x\""))
        #expect(Self.text(of: rendered.document) == alt)
        #expect(RenderedDocument.elements("img", in: rendered.document).count == 1)
        #expect(RenderedDocument.elements("b", in: rendered.document).isEmpty)
        let span = try #require(RenderedDocument.elements("span", in: rendered.document).first)
        #expect(span.attributes.map(\.name) == ["class", "style"])
    }

    @Test(
        "an image with nothing to say, or that its author hid, stays silent",
        arguments: [
            "", "alt", "alt=\"\"", "alt=\"  \"",
            // What HTMLPurifier writes when the author wrote no `alt`.
            "alt=\"hero.jpg\"",
            "alt=\"Offer\" data-original-style=\"color:red; DISPLAY : none !important\"",
            "alt=\"Offer\" data-original-style=\"visibility:hidden\"",
            "alt=\"Offer\" data-original-style=\"opacity:0\"",
            "alt=\"Offer\" data-original-style=\"max-height:0px;overflow:hidden\"",
            "alt=\"Offer\" aria-hidden=\"true\"",
            "alt=\"Offer\" role=\"presentation\"",
            "alt=\"Offer\" hidden",
            "alt=\"Offer\" width=\"1\" height=\"1\"",
            "alt=\"Offer\" width=\"600\" height=\"1\"",
        ])
    func silentImages(_ attributes: String) throws {
        let rendered = try Self.render(Self.image(attributes))
        #expect(Self.text(of: rendered.document).isEmpty)
        #expect(RenderedDocument.elements("span", in: rendered.document).isEmpty)
    }

    @Test("ordinary sizes and styles do not count as hidden")
    func ordinaryStyles() throws {
        let rendered = try Self.render(
            Self.image("alt=\"Offer\" width=\"100%\" height=\"32\" data-original-style=\"display:block;height:auto\""))
        #expect(Self.text(of: rendered.document) == "Offer")
    }

    @Test("the words carry the picture's classes, so a stylesheet that hides it hides them")
    func classesAreCarried() throws {
        let rendered = try Self.render(
            "<style>.mobile { display: none }</style>" + Self.image("alt=\"Offer\" class=\"mobile\""))
        let span = try #require(RenderedDocument.elements("span", in: rendered.document).first)
        #expect(span.attributes.contains(HTMLAttribute(name: "class", value: "mobile")))
    }

    @Test("an inline attachment is not blocked, so it gets no words")
    func inlineAttachment() throws {
        let rendered = try Self.render(
            "<img alt=\"Logo\" src=\"https://cloud.example.com/index.php/apps/mail/api/messages/1/attachment/2\">")
        #expect(rendered.inlineAttachmentIds == ["2"])
        #expect(Self.text(of: rendered.document).isEmpty)
    }

    @Test("an image-only link is checked against the words the reader now sees")
    func imageOnlyLink() throws {
        let link = "<a href=\"https://login.evil.test/x\">\(Self.image("alt=\"paypal.com\""))</a>"
        let target = try #require(URL(string: "https://login.evil.test/x"))
        #expect(
            try Self.render(link).verdict(for: target) == .confirm(shown: "paypal.com", target: "login.evil.test"))
        #expect(try Self.render(link, showsRemoteImages: true).verdict(for: target) == .open)
    }

    @Test("the recorded message shows its nine descriptions and nothing for the pixel")
    func recordedBody() throws {
        let body = String(decoding: try FixtureBytes.data("message-html-remote-images.html"), as: UTF8.self)
        let added = { (rendered: RenderedMessage) in
            RenderedDocument.elements("span", in: rendered.document).count
        }
        let server = "http://cloud.example.com"
        let blocked = try Self.render(body, server: server)
        let shown = try Self.render(body, showsRemoteImages: true, server: server)
        #expect(added(blocked) - added(shown) == 9)
        for alt in ["The autumn collection", "Hoodies", "Mastodon"] {
            #expect(Self.text(of: blocked.document).contains(alt))
        }
        // Not the collection's: the message's own heading says that one too.
        #expect(!Self.text(of: shown.document).contains("Mastodon"))
    }
}
