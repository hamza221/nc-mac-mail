// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The protocol a Mail account talks to its mail server: `protocol` in the account payload
/// (`MailAccount::toJson`, Mail 5.11 and later). The server keeps answering the same REST API
/// either way; only the server settings differ.
public enum MailProtocol: String, Codable, Sendable, CaseIterable, Hashable {
    case imap
    case jmap

    /// A payload without the field comes from a server that predates JMAP, so it is IMAP. An
    /// unknown value is read as IMAP too: that is the only form the app can show for it.
    public init(payloadValue: String?) {
        self = payloadValue.flatMap(MailProtocol.init(rawValue:)) ?? .imap
    }
}

/// One line of `POST /api/discovery`'s newline-delimited JSON (`DiscoveryController`,
/// nextcloud/mail#14215, Mail 6.0). Shape read from `DiscoveryEvent::jsonSerialize` and
/// `src/models/discovery.ts` on nextcloud/mail main, not recorded: no fixture server
/// answers it yet.
///
/// The stream is framed by `{"type":"control","disposition":"start"}` and `…"end"}`; a
/// missing end means the server aborted discovery. Between them the IMAP and JMAP
/// connectors interleave `probe` progress, `candidate` results and one `complete` each.
public enum DiscoveryEvent: Decodable, Sendable, Hashable {
    case control(disposition: String)
    case probe(protocol: String, step: String, status: String)
    case candidate(DiscoveryCandidate, source: String)
    case complete(protocol: String, found: Bool)
    /// A type a newer server added; skipped, as the web client skips it.
    case other

    private enum CodingKeys: String, CodingKey {
        case type
        case disposition
        case `protocol`
        case step
        case status
        case source
        case found
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "control":
            self = .control(disposition: try container.decode(String.self, forKey: .disposition))
        case "probe":
            self = .probe(
                protocol: try container.decode(String.self, forKey: .protocol),
                step: try container.decode(String.self, forKey: .step),
                status: try container.decode(String.self, forKey: .status))
        case "complete":
            self = .complete(
                protocol: try container.decode(String.self, forKey: .protocol),
                found: try container.decodeLenientBool(forKey: .found))
        case "candidate":
            // A protocol a newer server added is skipped like an unknown event type.
            guard MailProtocol(rawValue: try container.decode(String.self, forKey: .protocol)) != nil else {
                self = .other
                return
            }
            self = .candidate(
                try DiscoveryCandidate(from: decoder), source: try container.decode(String.self, forKey: .source))
        default:
            self = .other
        }
    }
}

/// A server configuration discovery found for one protocol, coded as the candidate event
/// carries it: `{"protocol": "imap", "config": {"imap": {…}}}` or the same with `jmap`.
public enum DiscoveryCandidate: Codable, Sendable, Hashable {
    case imap(ImapDiscovery)
    case jmap(JmapDiscovery)

    private enum CodingKeys: String, CodingKey {
        case `protocol`
        case config
    }

    private enum ConfigKeys: String, CodingKey {
        case imap
        case jmap
    }

    public var mailProtocol: MailProtocol {
        switch self {
        case .imap: .imap
        case .jmap: .jmap
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let config = try container.nestedContainer(keyedBy: ConfigKeys.self, forKey: .config)
        switch try container.decode(MailProtocol.self, forKey: .protocol) {
        case .imap: self = .imap(try config.decode(ImapDiscovery.self, forKey: .imap))
        case .jmap: self = .jmap(try config.decode(JmapDiscovery.self, forKey: .jmap))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mailProtocol, forKey: .protocol)
        var config = container.nestedContainer(keyedBy: ConfigKeys.self, forKey: .config)
        switch self {
        case .imap(let imap): try config.encode(imap, forKey: .imap)
        case .jmap(let jmap): try config.encode(jmap, forKey: .jmap)
        }
    }
}

/// `ServerEndpoint::jsonSerialize`: `{"username","host","port","security"}`, security
/// `ssl`, `tls` (STARTTLS) or `none`.
public struct DiscoveryEndpoint: Codable, Sendable, Hashable {
    public let username: String
    public let host: String
    public let port: Int
    public let security: String

    public init(username: String, host: String, port: Int, security: String) {
        self.username = username
        self.host = host
        self.port = port
        self.security = security
    }
}

/// `ImapServerConfiguration`: the IMAP server and, when known, the SMTP server.
public struct ImapDiscovery: Codable, Sendable, Hashable {
    public let incoming: DiscoveryEndpoint
    public let outgoing: DiscoveryEndpoint?

    public init(incoming: DiscoveryEndpoint, outgoing: DiscoveryEndpoint?) {
        self.incoming = incoming
        self.outgoing = outgoing
    }
}

/// `JmapServerConfiguration`: the HTTP endpoint, the session resource's path (default
/// `/.well-known/jmap`) and the authentication methods the server advertised (`password`,
/// `oauth2`), empty when unknown.
public struct JmapDiscovery: Codable, Sendable, Hashable {
    public let endpoint: DiscoveryEndpoint
    public let path: String
    public let authentication: [String]

    public init(endpoint: DiscoveryEndpoint, path: String, authentication: [String]) {
        self.endpoint = endpoint
        self.path = path
        self.authentication = authentication
    }
}
