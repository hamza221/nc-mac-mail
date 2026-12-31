// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import CryptoKit
internal import Foundation

/// The secret in an external invitation. Whoever has it can accept in the invited person's place, so
/// no description, dump or interpolation of it, or of anything holding it, shows the value.
public struct InvitationToken: Sendable, Hashable, Decodable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable
{
    /// For a request, a link or a code. Nothing else has a reason to read it.
    let value: String

    init(_ value: String) { self.value = value }

    public init(from decoder: any Decoder) throws {
        value = try decoder.singleValueContainer().decode(String.self)
    }

    /// Names the invitation where the token must not go: in the database and in the views. The
    /// server makes tokens at random, so this does not lead back to one.
    public var fingerprint: String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public var description: String { "InvitationToken" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// An invitation somebody was given: which server it is from, and its token.
public struct InvitationReference: Sendable, Hashable {
    /// The other server as it is shown and as our server gets it: `cloud.example.org`, with a port
    /// or a folder when it has one, and with `http://` when the invitation says so. In ASCII, so
    /// that a name written with letters that only look right does not look right.
    public let server: String
    public let token: InvitationToken

    /// Reads what web Contacts reads: the link, the code `token@server`, and that code in Base64.
    ///
    /// Nil for everything else, a link that is not http or https and one that does not name the
    /// inviting server included: the host of the link can be a page that serves many servers.
    public init?(pasted text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let found = Self.read(text) ?? Self.decoded(text).flatMap(Self.read) else { return nil }
        self = found
    }

    private init?(token: String, server: String) {
        guard Self.isToken(token), let server = Self.serverName(server) else { return nil }
        self.token = InvitationToken(token)
        self.server = server
    }

    private static func read(_ text: String) -> InvitationReference? {
        // At the start only: in a code the server can have a scheme too.
        if text.contains(/^[A-Za-z][A-Za-z0-9+.\-]*:\/\//) {
            guard let link = URLComponents(string: text), isWeb(link.scheme) else { return nil }
            func value(_ name: String) -> String? {
                link.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
            }
            guard let token = value("token"), let server = value("providerDomain") ?? value("provider") else {
                return nil
            }
            return InvitationReference(token: token, server: server)
        }
        guard let at = text.lastIndex(of: "@") else { return nil }
        return InvitationReference(token: String(text[..<at]), server: String(text[text.index(after: at)...]))
    }

    /// As a browser's `atob` does, without insisting on the padding.
    private static func decoded(_ text: String) -> String? {
        let bare = text.trimmingCharacters(in: ["="])
        let padded = bare + String(repeating: "=", count: (4 - bare.count % 4) % 4)
        return Data(base64Encoded: padded).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// It becomes one part of a path. Other servers may write tokens in their own way, so this only
    /// refuses what cannot be one, or would be read as something else in a path.
    private static func isToken(_ text: String) -> Bool {
        text.contains { $0.isLetter || $0.isNumber }
            && !text.unicodeScalars.contains {
                CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
                    || $0 == "/" || $0 == "\\"
            }
    }

    private static func serverName(_ text: String) -> String? {
        let text = text.contains("://") ? text : "https://" + text
        // `URL` writes a name with other letters as DNS does, `xn--…`.
        guard let url = URL(string: text), var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
            isWeb(parts.scheme), let host = parts.encodedHost, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            !text.contains(where: \.isWhitespace)
        else { return nil }
        parts.encodedHost = host.lowercased()
        parts.scheme = parts.scheme?.lowercased()
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let name = parts.string else { return nil }
        return name.hasPrefix("https://") ? String(name.dropFirst("https://".count)) : name
    }

    private static func isWeb(_ scheme: String?) -> Bool {
        ["http", "https"].contains(scheme?.lowercased())
    }
}
