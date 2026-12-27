// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailCore
public import NCMailStore

/// What a ``BookingList``'s row says. The one place that knows the row's JSON, so the actor that
/// writes it and the view that reads it cannot disagree.
public enum BookingAnswer<Item: Sendable>: Sendable {
    /// Never asked, or still on its way.
    case waiting
    /// The last list the server gave, however old.
    case items([Item])
    /// It was asked and there has never been a list.
    case failed

    public var items: [Item]? {
        if case .items(let items) = self { return items }
        return nil
    }
}

extension BookingAnswer: Equatable where Item: Equatable {}

extension BookingAnswer where Item == AppointmentConfig {
    public init(_ row: ServerResultRecord?) { self.init(decoding: row) }
}

extension BookingAnswer where Item == MeetingProposal {
    public init(_ row: ServerResultRecord?) { self.init(decoding: row) }
}

extension BookingAnswer where Item: Decodable {
    fileprivate init(decoding row: ServerResultRecord?) {
        guard let row else {
            self = .waiting
            return
        }
        // A row that cannot be read any more is one the next answer replaces.
        guard case .ready(let data)? = try? ServerResultPayload(payloadJSON: row.payloadJSON),
            let items = try? data.decode([Item].self)
        else {
            self = .failed
            return
        }
        self = .items(items)
    }
}
