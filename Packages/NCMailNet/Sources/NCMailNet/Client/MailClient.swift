// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation
internal import NCMailCore
internal import OSLog

/// The Nextcloud Mail HTTP client.
///
/// A value type with no mutable state, so an actor can hold one without a
/// warning and two actors can share one without a lock. It writes to the
/// database and never to a view: the invariant in `CLAUDE.md` starts here.
public struct MailClient: Sendable {
    private let server: URL
    private let credentials: any MailCredentials
    private let transport: any MailTransport
    private let retryPolicy: RetryPolicy
    private let userAgent: String

    /// - Parameters:
    ///   - server: the instance root, for example `https://cloud.example.com`.
    ///   - credentials: login name and app password, from WS-01's Keychain.
    ///   - transport: swapped for a fake in tests.
    ///   - retryPolicy: `.standard` retries a read three times at 2 s, 8 s and
    ///     30 s. A mutation is never retried whatever this says.
    public init(
        server: URL,
        credentials: any MailCredentials,
        transport: any MailTransport = URLSessionTransport(),
        retryPolicy: RetryPolicy = .standard,
        clientVersion: String = MailClient.defaultVersion
    ) {
        self.server = server
        self.credentials = credentials
        self.transport = transport
        self.retryPolicy = retryPolicy
        userAgent = "Nextcloud Mail (macOS)/\(clientVersion)"
    }

    /// Falls back to a literal when the bundle has no version, which is the
    /// case for a package test target.
    public static let defaultVersion: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    // MARK: - Verbs

    public func get<T: Decodable & Sendable>(_ endpoint: Endpoint<T>) async throws -> T {
        try await perform(endpoint, body: nil as Data?)
    }

    public func post<T: Decodable & Sendable>(
        _ endpoint: Endpoint<T>,
        body: (some Encodable & Sendable)?
    ) async throws -> T {
        try await perform(endpoint, body: body)
    }

    public func post<T: Decodable & Sendable>(_ endpoint: Endpoint<T>) async throws -> T {
        try await perform(endpoint, body: nil as Data?)
    }

    public func put<T: Decodable & Sendable>(
        _ endpoint: Endpoint<T>,
        body: (some Encodable & Sendable)?
    ) async throws -> T {
        try await perform(endpoint, body: body)
    }

    public func put<T: Decodable & Sendable>(_ endpoint: Endpoint<T>) async throws -> T {
        try await perform(endpoint, body: nil as Data?)
    }

    public func patch<T: Decodable & Sendable>(
        _ endpoint: Endpoint<T>,
        body: (some Encodable & Sendable)?
    ) async throws -> T {
        try await perform(endpoint, body: body)
    }

    public func delete<T: Decodable & Sendable>(_ endpoint: Endpoint<T>) async throws -> T {
        try await perform(endpoint, body: nil as Data?)
    }

    /// A route that answers newline-delimited JSON (`application/x-ndjson`), one element per
    /// line — `POST /api/discovery`. The server streams it; the whole body is read before
    /// decoding, because the result lands in the database, not in a view that could show
    /// the lines as they arrive. Blank lines are skipped.
    public func postLines<Element: Decodable & Sendable>(
        _ endpoint: Endpoint<[Element]>,
        body: some Encodable & Sendable
    ) async throws -> [Element] {
        let (data, _) = try await sendWithRetries(endpoint, bodyData: try encode(body, for: endpoint))
        let decoder = JSONDecoder()
        do {
            return try data.split(separator: UInt8(ascii: "\n")).compactMap { line in
                line.allSatisfy { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\r") }
                    ? nil : try decoder.decode(Element.self, from: Data(line))
            }
        } catch {
            MailLog.net.error(
                "decode failed for \(endpoint.name, privacy: .public): \(MailLog.shape(of: error), privacy: .public)"
            )
            throw MailError.decoding(error, endpoint: endpoint.name)
        }
    }

    /// The raw bytes of an endpoint that does not answer JSON: an attachment, an
    /// avatar, or the sanitised HTML fragment.
    public func bytes(_ endpoint: Endpoint<Data>) async throws -> (Data, HTTPURLResponse) {
        try await sendWithRetries(endpoint, bodyData: nil)
    }

    /// The two upload routes (`POST /api/attachments`, `POST
    /// /api/smime/certificates`) take `multipart/form-data` instead of JSON.
    /// Both are mutations, so the endpoint is never retried whatever its flag
    /// says — the drainer owns replaying an upload.
    public func upload<T: Decodable & Sendable>(
        _ endpoint: Endpoint<T>,
        multipart form: MultipartForm
    ) async throws -> T {
        let (data, _) = try await sendWithRetries(endpoint, bodyData: form.encoded(), contentType: form.contentType)
        return try decode(data, for: endpoint)
    }

    // MARK: - Machinery

    private func perform<T: Decodable & Sendable>(
        _ endpoint: Endpoint<T>,
        body: (some Encodable & Sendable)?
    ) async throws -> T {
        let bodyData = try body.map { try encode($0, for: endpoint) }
        let (data, _) = try await sendWithRetries(endpoint, bodyData: bodyData)
        return try decode(data, for: endpoint)
    }

    private func encode<T>(_ body: some Encodable & Sendable, for endpoint: Endpoint<T>) throws -> Data {
        do {
            return try JSONEncoder().encode(body)
        } catch {
            throw MailError.decoding(error, endpoint: endpoint.name)
        }
    }

    private func decode<T: Decodable & Sendable>(_ data: Data, for endpoint: Endpoint<T>) throws -> T {
        // A 204 or an empty 200 is a success with nothing to read. Types that
        // can say "nothing there" opt in through EmptyBodyRepresentable.
        if data.isEmpty, let emptyType = T.self as? any EmptyBodyRepresentable.Type,
            let empty = emptyType.init() as? T
        {
            // emptyType is T.self, so its init() builds a T.
            return empty
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            MailLog.net.error(
                "decode failed for \(endpoint.name, privacy: .public): \(MailLog.shape(of: error), privacy: .public)"
            )
            throw MailError.decoding(error, endpoint: endpoint.name)
        }
    }

    private func sendWithRetries<T>(
        _ endpoint: Endpoint<T>,
        bodyData: Data?,
        contentType: String = "application/json"
    ) async throws -> (Data, HTTPURLResponse) {
        let request = try buildRequest(endpoint, bodyData: bodyData, contentType: contentType)
        let attempts = endpoint.isRetryable ? retryPolicy.maximumAttempts : 1
        var lastError: any Error = MailError.transport(URLError(.unknown))

        for attempt in 0..<attempts {
            if attempt > 0 {
                guard let delay = retryDelay(for: lastError, attempt: attempt) else { break }
                try await retryPolicy.sleep(delay)
            }
            do {
                let (data, response) = try await transport.send(request)
                if let error = MailClient.error(
                    for: response, data: data, endpoint: endpoint.name, rateLimitWindow: endpoint.rateLimitWindow)
                {
                    guard isRetryable(error, on: endpoint) else { throw error }
                    lastError = error
                    MailLog.net.debug(
                        "retrying \(endpoint.name, privacy: .public) after \(response.statusCode, privacy: .public)"
                    )
                    continue
                }
                return (data, response)
            } catch let error as MailError {
                guard isRetryable(error, on: endpoint) else { throw error }
                lastError = error
            } catch {
                lastError = MailError.transport(error)
            }
        }
        throw lastError
    }

    private func buildRequest<T>(
        _ endpoint: Endpoint<T>,
        bodyData: Data?,
        contentType: String = "application/json"
    ) throws -> URLRequest {
        var request = URLRequest(url: try endpoint.url(relativeTo: server))
        request.httpMethod = endpoint.method.rawValue
        request.setValue(credentials.basicAuthorizationHeader, forHTTPHeaderField: "Authorization")
        // Load-bearing: passesCSRFCheck() returns true as soon as this header is
        // present, which is what lets an app password work on the /api/ routes.
        request.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        if let bodyData {
            request.httpBody = bodyData
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    /// Only a read or a sync is retried here, and only for a failure that
    /// another attempt could plausibly fix. A 4xx other than 429 will answer the
    /// same way forever, and a declared rate limit window is minutes long: the caller decides
    /// what to do with it, nobody sleeps on it here.
    private func isRetryable<T>(_ error: any Error, on endpoint: Endpoint<T>) -> Bool {
        switch error {
        case MailError.transport: true
        case MailError.rateLimited: endpoint.rateLimitWindow == nil
        case MailError.server(let status, _): status >= 500
        default: false
        }
    }

    private func retryDelay(for error: any Error, attempt: Int) -> Duration? {
        // A server that said how long to wait is obeyed exactly; guessing
        // shorter is how a client loses its backfill budget.
        if case MailError.rateLimited(let retryAfter) = error, let retryAfter {
            return retryAfter
        }
        return retryPolicy.delay(beforeAttempt: attempt)
    }

    // MARK: - Status mapping

    /// The failure for a response, or nil when it succeeded.
    static func error(
        for response: HTTPURLResponse,
        data: Data,
        endpoint: String,
        rateLimitWindow: Duration? = nil
    ) -> MailError? {
        let failure = MailFailureBody.parse(data)
        switch response.statusCode {
        case 200, 201, 204:
            return nil
        case 202:
            // Two controllers answer 202. Sync's IncompleteSyncException is the
            // fail envelope (or nothing): the server took the work and is not
            // done. Drafts and outbox answer 202 to every update, delete, move
            // and send with the *success* envelope — those calls worked.
            return failure?.status == "success" ? nil : .syncInProgress
        case 400:
            if failure?.isMailboxNotCached == true { return .mailboxNotCached }
            if let connectFailure = failure?.connectFailure { return connectFailure }
            return .server(status: 400, message: failure?.message)
        case 401:
            return .unauthorized
        case 403:
            return .forbidden
        case 404, 410:
            return .notFound
        case 428:
            return .mailboxNotCached
        case 429:
            return .rateLimited(retryAfter: retryAfter(from: response) ?? rateLimitWindow)
        case 503:
            return .rateLimited(retryAfter: retryAfter(from: response))
        default:
            return .server(status: response.statusCode, message: failure?.message)
        }
    }

    /// `Retry-After` is either a count of seconds or an HTTP date.
    static func retryAfter(from response: HTTPURLResponse) -> Duration? {
        let raw = response.value(forHTTPHeaderField: "Retry-After")
        guard let header = raw?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return nil }
        if let seconds = Int64(header) {
            return seconds > 0 ? .seconds(seconds) : .zero
        }
        guard let date = httpDateFormatter.date(from: header) else { return nil }
        let interval = date.timeIntervalSinceNow
        return interval > 0 ? .seconds(interval) : .zero
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()
}

/// Logging for the network layer.
///
/// Nothing here ever interpolates a URL, a header, a mailbox name or a payload.
/// An endpoint name and a status code are the whole vocabulary, which is why
/// they are marked public: everything that could carry mail is simply absent.
enum MailLog {
    static let net = Logger(subsystem: "com.nextcloud.mail", category: "net")

    /// Which field an answer got wrong, and how. Foundation's own description has pieces of the answer in it:
    /// a value no case of an enum has, a number that is too large, and the keys of a dictionary, which can be
    /// anything a user wrote.
    static func shape(of error: any Error) -> String {
        guard let error = error as? DecodingError else { return String(describing: type(of: error)) }
        switch error {
        case .typeMismatch(let type, let context): return "not \(type) at \(path(context.codingPath))"
        case .valueNotFound(let type, let context): return "no \(type) at \(path(context.codingPath))"
        case .keyNotFound(let key, let context): return "missing \(path(context.codingPath + [key]))"
        case .dataCorrupted(let context): return "corrupted at \(path(context.codingPath))"
        @unknown default: return "DecodingError"
        }
    }

    /// Only the names our own types give to fields. Those are cases without a value.
    private static func path(_ keys: [any CodingKey]) -> String {
        guard !keys.isEmpty else { return "the top" }
        return keys.map { key in
            if let index = key.intValue, key.stringValue == "Index \(index)" { return "\(index)" }
            let mirror = Mirror(reflecting: key)
            return mirror.displayStyle == .enum && mirror.children.isEmpty ? key.stringValue : "*"
        }.joined(separator: ".")
    }
}
