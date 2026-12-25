// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// The words that stand in for an image the server blocked.
///
/// The sanitiser hides a blocked image with `display:none!important`, which hides its `alt`
/// with it: an image-only link has no name and a picture's description is lost until the
/// reader loads remote content. The words are text and nothing else — escaped, in an element
/// with no URL — so showing them asks the network for nothing.
nonisolated struct BlockedImageText: Equatable {
    /// The description, escaped for the document.
    let escaped: String
    /// The author's classes, escaped. A stylesheet that hides the picture by class, as mail
    /// with a desktop and a mobile version of one picture does, then hides its words too.
    private let classes: String?

    /// Nil for an image the server did not block, and for one with nothing to say: a
    /// decorative one, one its author hid, a spacer or a tracking pixel.
    init?(_ tag: HTMLStartTag) {
        guard tag.name == "img", let original = tag.value("data-original-src") else { return nil }
        guard
            let alt = tag.value("alt")?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty,
            alt != Self.fileName(ofProxied: original),
            !Self.isHidden(tag), !Self.isSpacer(tag)
        else { return nil }
        escaped = HTMLEntities.escapeAttribute(alt)
        classes = tag.value("class").map(HTMLEntities.escapeAttribute)
    }

    /// The spaces keep it apart from the text and the other images beside it. The size and the
    /// line height are set because mail zeroes them around images to close the gaps.
    func html(baseFontSize: Double) -> String {
        let classAttribute = classes.map { " class=\"\($0)\"" } ?? ""
        let style = "font-size:max(1em,\(baseFontSize)px);line-height:1.5"
        return "<span\(classAttribute) style=\"\(style)\"> \(escaped) </span>"
    }

    /// What HTMLPurifier writes into `alt` when the author wrote none: the `basename` of the
    /// image's own URL, which the proxy URL carries as `src`. A file name is a missing
    /// description, not a meaningful one.
    private static func fileName(ofProxied original: String) -> String? {
        let items = URLComponents(string: original)?.queryItems
        return items?.first { $0.name == "src" }?.value?.split(separator: "/").last.map(String.init)
    }

    /// Hidden by the author, read from the style the server saved: `style` itself has the
    /// server's `display:none` on it whatever the author wrote.
    private static func isHidden(_ tag: HTMLStartTag) -> Bool {
        if tag.attributes.contains(where: { $0.name == "hidden" }) { return true }
        if tag.value("aria-hidden")?.lowercased() == "true" { return true }
        if let role = tag.value("role")?.lowercased(), role == "presentation" || role == "none" { return true }
        let style = declarations(tag.value("data-original-style"))
        return style["display"] == "none" || style["visibility"] == "hidden"
            || style["opacity"].flatMap(Double.init) == 0
    }

    /// Under 5 px either way, the size below which the server's own filter calls an image a
    /// tracking pixel.
    private static func isSpacer(_ tag: HTMLStartTag) -> Bool {
        let style = declarations(tag.value("data-original-style"))
        let lengths = [
            tag.value("width"), tag.value("height"),
            style["width"], style["height"], style["max-width"], style["max-height"],
        ]
        return lengths.contains { length in pixels(length).map { $0 < 5 } ?? false }
    }

    /// `12`, `12px`; nil for a percentage, `auto` or any other unit.
    private static func pixels(_ length: String?) -> Double? {
        guard var length = length?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        if length.hasSuffix("px") { length.removeLast(2) }
        return Double(length)
    }

    private static func declarations(_ style: String?) -> [String: String] {
        var found: [String: String] = [:]
        for declaration in (style ?? "").lowercased().split(separator: ";") {
            let parts = declaration.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = parts[1].replacingOccurrences(of: "!important", with: "")
            found[parts[0].trimmingCharacters(in: .whitespacesAndNewlines)] =
                value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return found
    }
}

nonisolated extension HTMLStartTag {
    fileprivate func value(_ name: String) -> String? {
        attributes.first { $0.name == name }?.value
    }
}
