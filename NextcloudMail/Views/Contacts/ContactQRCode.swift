// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import CoreImage
import CoreImage.CIFilterBuiltins
import NCMailCore
import NextcloudUI
import SwiftUI

/// A contact as a QR code: the card without its picture, as web Contacts makes it (ADR-0264).
nonisolated enum ContactQRCode {
    /// What the largest QR code holds at this correction level. One byte more, and there is none.
    static let maximumBytes = 2_331
    /// The margin a scanner needs around the code, in modules.
    static let margin = 4

    /// What the code says.
    static func data(for card: VCard) -> Data {
        var card = card
        card.setText(nil, for: "PHOTO")
        return VCardSerializer.serialize(card)
    }

    /// One pixel for each module, with the margin; nil for a card that is too large.
    static func image(for card: VCard) -> CGImage? {
        let data = data(for: card)
        guard data.count <= maximumBytes else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        // Medium, the web's: the code may lose 15 % and still scans.
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let framed = code.extent.insetBy(dx: -CGFloat(margin), dy: -CGFloat(margin))
        let paper = CIImage(color: .white).cropped(to: framed)
        return CIContext().createCGImage(code.composited(over: paper), from: framed)
    }
}

struct ContactQRCodeSheet: View {
    let card: VCard
    let name: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            Text(verbatim: name).font(.headline)
            if let image = ContactQRCode.image(for: card) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.side, height: Self.side)
                    .accessibilityElement()
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(Text("QR code of \(name)"))
                Text("Scan it with a phone to add this contact there. The picture is not included.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                NCNoteCard(
                    .warning,
                    message:
                        "This contact is too large for a QR code. Long notes are the usual reason. Export it as a file instead."
                )
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.side + 2 * theme.metrics.spacing.loose)
    }

    /// Sheet chrome rather than a spacing token. The largest code has 185 modules across, so none is
    /// smaller than two points.
    static let side = 400.0
}
