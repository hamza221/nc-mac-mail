// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import SwiftUI
import Testing
import Vision

@testable import NextcloudMail

@Suite("Contact QR code")
@MainActor
struct ContactQRCodeTests {
    /// A card that is exactly `bytes` long as a QR code would hold it.
    private static func card(bytes: Int) throws -> VCard {
        var card = try ContactDraftTests.card("UID:a", "FN:Ada Forty", "PHOTO;ENCODING=b;TYPE=GIF:R0lGODlhAQ==")
        card.setText("x", for: "NOTE")
        // Folding adds three bytes a line, so the last few are found by trying.
        var length = bytes - ContactQRCode.data(for: card).count - (bytes / 74) * 3
        repeat {
            card.setText(String(repeating: "x", count: max(1, length)), for: "NOTE")
            length += 1
        } while ContactQRCode.data(for: card).count < bytes
        return card
    }

    private static func read(_ image: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    /// The code at the size of the sheet, one pixel a point: worse than any screen shows it.
    private static func shown(_ card: VCard) throws -> CGImage {
        let code = try #require(ContactQRCode.image(for: card))
        let renderer = ImageRenderer(
            content: Image(decorative: code, scale: 1).interpolation(.none).resizable()
                .frame(width: ContactQRCodeSheet.side, height: ContactQRCodeSheet.side))
        renderer.scale = 1
        return try #require(renderer.cgImage)
    }

    @Test(arguments: [200, 900, ContactQRCode.maximumBytes])
    func aCodeScansAsTheCardWithoutItsPicture(_ bytes: Int) throws {
        let card = try Self.card(bytes: bytes)
        let data = ContactQRCode.data(for: card)
        #expect(data.count <= ContactQRCode.maximumBytes && data.count >= bytes)
        let text = try #require(try Self.read(try Self.shown(card)).first)
        #expect(text == String(decoding: data, as: UTF8.self))
        let read = try #require(try VCardParser.parse(text).first)
        #expect(read.note == card.note && read.property("PHOTO") == nil && card.property("PHOTO") != nil)
    }

    @Test func aCardOverTheLimitHasNoCode() throws {
        #expect(ContactQRCode.image(for: try Self.card(bytes: ContactQRCode.maximumBytes + 1)) == nil)
    }
}
