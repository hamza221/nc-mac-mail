// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailFixtures
import NCMailTestSupport
import Testing

extension NCMailTestSupport.StubResponse {
    /// A recorded answer that is all headers: status line, ETag, an empty body.
    static func recordedHeaders(_ name: String) throws -> NCMailTestSupport.StubResponse {
        let lines = String(decoding: try FixtureBytes.data(name), as: UTF8.self).split(separator: "\n")
        let status = try #require(lines.first?.split(separator: " ").dropFirst().first.flatMap { Int($0) })
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return NCMailTestSupport.StubResponse(status: status, body: Data(), headers: headers)
    }
}
