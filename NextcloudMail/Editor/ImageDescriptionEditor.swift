// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// What the description editor's two controls hold, and the `alt` they mean together.
nonisolated struct ImageDescription: Equatable {
    var text: String
    var isDecorative: Bool

    init(alt: String?) {
        text = alt ?? ""
        isDecorative = alt?.isEmpty == true
    }

    /// An empty field is no description. Only the user can say that an image is decorative,
    /// because that hides it from screen readers altogether.
    var alt: String? {
        if isDecorative { return "" }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The popover on an image that edits its description.
struct ImageDescriptionEditor: View {
    let onSave: (String?) -> Void

    @Environment(\.ncTheme) private var theme
    @State private var description: ImageDescription

    init(alt: String?, onSave: @escaping (String?) -> Void) {
        self.onSave = onSave
        _description = State(initialValue: ImageDescription(alt: alt))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text("Image description").font(.headline)
            TextField("Describe the image", text: $description.text)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text("Image description"))
                .disabled(description.isDecorative)
                .onSubmit(save)
            Toggle("Decorative image", isOn: $description.isDecorative)
                .toggleStyle(.checkbox)
            Text("Screen readers read the description aloud and skip decorative images.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Save", action: save)
                .buttonStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: 320)
    }

    private func save() {
        onSave(description.alt)
    }
}
