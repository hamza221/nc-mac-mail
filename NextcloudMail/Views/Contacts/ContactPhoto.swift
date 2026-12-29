// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI
import UniformTypeIdentifiers

/// The picture side of a contact: decoding PHOTO, the square crop web Contacts makes, and
/// the file panels. Pure image work and AppKit panels; nothing here reaches the network.
enum ContactPhotoTools {
    /// Web Contacts' cropper output bound (`getCroppedCanvas({ maxWidth: 512, maxHeight: 512 })`).
    static let maxSide = 512

    static func cgImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The square at `rect` (image pixels, top-left origin), scaled down to ``maxSide`` and
    /// encoded as JPEG — the same picture web Contacts would store, smaller than its PNG.
    static func croppedJPEG(_ image: CGImage, rect: CGRect) -> Data? {
        guard let cropped = image.cropping(to: rect.integral) else { return nil }
        let side = min(cropped.width, maxSide)
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// The centred square at `zoom` (1 = the largest square that fits), moved by `offset`
    /// image pixels and kept inside the image.
    static func cropRect(imageSize: CGSize, zoom: Double, center: CGPoint) -> CGRect {
        let side = min(imageSize.width, imageSize.height) / max(zoom, 1)
        let x = min(max(center.x - side / 2, 0), imageSize.width - side)
        let y = min(max(center.y - side / 2, 0), imageSize.height - side)
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// The file extension for PHOTO's type, for Download.
    static func fileExtension(_ photo: VCardPhoto) -> String {
        let type = (photo.mediaType ?? "jpeg").lowercased()
        if type.contains("png") { return "png" }
        if type.contains("gif") { return "gif" }
        return "jpg"
    }

    @MainActor
    static func chooseImage() -> Data? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The bytes of a picture in the login's Nextcloud Files, which the login's Files engine downloads.
    @MainActor
    static func picture(
        _ entry: FilesEntry, sessionId: String, session: AppSession
    ) async -> Result<Data, FilesActionError> {
        guard !session.status.isOffline else { return .failure(.offline) }
        guard let context = await FilesContext.resolve(sessionId: sessionId, session: session),
            let sync = context.sync
        else { return .failure(.unavailable) }
        return await picture(entry, sync: sync, store: session.store, loginId: context.loginId)
    }

    /// The part a test can give a server of its own.
    @MainActor
    static func picture(
        _ entry: FilesEntry, sync: FilesListingSync, store: MailStore, loginId: Int64
    ) async -> Result<Data, FilesActionError> {
        var data: Data?
        // The same download as the composer's Insert image, whose types and size limit fit a contact too.
        let error = await FilesActions.insertImage(entry, sync: sync, store: store, loginId: loginId) {
            data = try? Data(contentsOf: $0)
        }
        if let error { return .failure(error) }
        return data.map(Result.success) ?? .failure(.failed("missing"))
    }

    @MainActor
    static func save(_ data: Data, suggestedName: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
        } catch {
            ContactsBrowser.logger.error(
                "photo download not written: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}

/// Where the crop square sits on the picture. The drag, the sliders and the arrow keys all move
/// it through here, so none can take it past the picture's edge.
struct ContactPhotoCrop: Equatable {
    enum Direction {
        case left, right, up, down
    }

    static let zoomRange = 1.0...4.0
    /// An arrow key press, as a share of the square's side: finer the closer the zoom.
    static let step = 0.05

    let imageSize: CGSize
    var zoom = Self.zoomRange.lowerBound
    private var center: CGPoint

    init(imageSize: CGSize) {
        self.imageSize = imageSize
        center = CGPoint(x: imageSize.width / 2, y: imageSize.height / 2)
    }

    var rect: CGRect { ContactPhotoTools.cropRect(imageSize: imageSize, zoom: zoom, center: center) }

    /// How far the square can move each way; nothing when it already spans the picture.
    var travel: CGSize {
        let rect = rect
        return CGSize(width: imageSize.width - rect.width, height: imageSize.height - rect.height)
    }

    /// 0 at the left edge, 1 at the right.
    var horizontal: Double {
        get { travel.width > 0 ? rect.minX / travel.width : 0.5 }
        set { move(to: CGPoint(x: newValue * travel.width + rect.width / 2, y: rect.midY)) }
    }

    /// 0 at the top edge, 1 at the bottom.
    var vertical: Double {
        get { travel.height > 0 ? rect.minY / travel.height : 0.5 }
        set { move(to: CGPoint(x: rect.midX, y: newValue * travel.height + rect.height / 2)) }
    }

    var isReset: Bool { self == Self(imageSize: imageSize) }

    mutating func move(to newCenter: CGPoint) {
        center = newCenter
        let clamped = rect
        center = CGPoint(x: clamped.midX, y: clamped.midY)
    }

    mutating func nudge(_ direction: Direction) {
        let rect = rect
        let distance = rect.width * Self.step
        switch direction {
        case .left: move(to: CGPoint(x: rect.midX - distance, y: rect.midY))
        case .right: move(to: CGPoint(x: rect.midX + distance, y: rect.midY))
        case .up: move(to: CGPoint(x: rect.midX, y: rect.midY - distance))
        case .down: move(to: CGPoint(x: rect.midX, y: rect.midY + distance))
        }
    }

    mutating func reset() { self = Self(imageSize: imageSize) }
}

/// Square crop of a chosen picture: drag to move, slider to zoom, as web Contacts' cropper
/// (`aspectRatio: 1`, `dragMode: "move"`), and the same movement by slider and arrow key.
struct ContactPhotoCropSheet: View {
    let image: CGImage
    let onDone: (Data?) -> Void

    @Environment(\.ncTheme) private var theme
    @State private var crop: ContactPhotoCrop
    @State private var dragStart: CGPoint?

    init(image: CGImage, onDone: @escaping (Data?) -> Void) {
        self.image = image
        self.onDone = onDone
        _crop = State(initialValue: ContactPhotoCrop(imageSize: CGSize(width: image.width, height: image.height)))
    }

    var body: some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            Text("Crop picture").font(.headline)
            picture
                .frame(width: Self.canvas, height: Self.canvas)
            adjustments
            HStack {
                Button("Cancel", role: .cancel) { onDone(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Reset") { crop.reset() }
                    .disabled(crop.isReset)
                Spacer()
                Button("Use picture") {
                    onDone(ContactPhotoTools.croppedJPEG(image, rect: crop.rect))
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primary)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.canvas + 2 * theme.metrics.spacing.loose)
    }

    private var picture: some View {
        GeometryReader { geometry in
            let imageSize = crop.imageSize
            let scale = min(geometry.size.width / imageSize.width, geometry.size.height / imageSize.height)
            let shown = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            let origin = CGPoint(
                x: (geometry.size.width - shown.width) / 2, y: (geometry.size.height - shown.height) / 2)
            let rect = crop.rect
            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: shown.width, height: shown.height)
                    .offset(x: origin.x, y: origin.y)
                Rectangle()
                    .strokeBorder(.tint, lineWidth: 2)
                    .frame(width: rect.width * scale, height: rect.height * scale)
                    .offset(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let start = dragStart ?? CGPoint(x: rect.midX, y: rect.midY)
                        dragStart = start
                        crop.move(
                            to: CGPoint(
                                x: start.x + value.translation.width / scale,
                                y: start.y + value.translation.height / scale))
                    }
                    .onEnded { _ in dragStart = nil }
            )
        }
        // `.edit` is what puts it in the Tab order whether or not Keyboard Navigation is on.
        .focusable(interactions: .edit)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            switch press.key {
            case .leftArrow: crop.nudge(.left)
            case .rightArrow: crop.nudge(.right)
            case .upArrow: crop.nudge(.up)
            default: crop.nudge(.down)
            }
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Crop area"))
        .accessibilityValue(
            Text(
                "Horizontal position \(crop.horizontal.formatted(Self.percent)), vertical position \(crop.vertical.formatted(Self.percent))"
            )
        )
        .accessibilityHint(Text("Use the arrow keys to move it."))
    }

    private var adjustments: some View {
        Grid(alignment: .leading) {
            adjustment("Zoom", value: $crop.zoom, in: ContactPhotoCrop.zoomRange)
            // Disabled where the square already spans the picture and there is nowhere to go.
            adjustment("Horizontal position", value: $crop.horizontal, in: 0...1)
                .disabled(crop.travel.width <= 0)
            adjustment("Vertical position", value: $crop.vertical, in: 0...1)
                .disabled(crop.travel.height <= 0)
        }
    }

    private func adjustment(
        _ title: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>
    ) -> some View {
        GridRow {
            // The slider carries the same words as its accessible name.
            Text(title).accessibilityHidden(true)
            Slider(value: value, in: range) { Text(title) }
                .labelsHidden()
        }
    }

    private static let percent = FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0))
    /// Sheet chrome rather than a spacing token, like the contact card popover's width.
    private static let canvas = 360.0
}

/// PHOTO at full size, with Download beside it.
struct ContactPhotoFullSizeSheet: View {
    let image: NSImage
    let onDownload: () -> Void
    let onClose: () -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(spacing: theme.metrics.spacing.standard) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: Self.maxSide, maxHeight: Self.maxSide)
                .accessibilityLabel(Text("Contact picture"))
            HStack {
                Button("Download…", action: onDownload)
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(theme.metrics.spacing.loose)
    }

    private static let maxSide = 640.0
}
