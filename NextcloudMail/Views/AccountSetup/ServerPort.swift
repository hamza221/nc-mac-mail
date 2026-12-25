// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The one port rule of every server form: account setup, Mail server and Sieve server.
nonisolated enum ServerPort {
    static func isValid(_ port: Int) -> Bool { (1...65_535).contains(port) }

    /// The port typed into a field; 0, which no form accepts, for anything but a whole number.
    static func value(of text: String) -> Int {
        Int(text.trimmingCharacters(in: .whitespaces)) ?? 0
    }

    /// Why the field named `field` cannot be submitted, or nil when it can.
    static func problem(_ port: Int, field: String) -> String? {
        guard !isValid(port) else { return nil }
        return String(format: String(localized: "%@ must be a whole number from 1 to 65535."), field)
    }
}

/// A port field with its reason under it while the port is invalid.
///
/// It edits text rather than a number: a number field hands its value over only when editing
/// ends, so clicking Save would have sent the previous port in place of the one on screen.
struct ServerPortField: View {
    let title: String
    @Binding var port: Int

    @State private var text: String
    @FocusState private var isFocused: Bool
    @Environment(\.ncTheme) private var theme

    init(_ title: String, port: Binding<Int>) {
        self.title = title
        _port = port
        _text = State(initialValue: String(port.wrappedValue))
    }

    var body: some View {
        let problem = ServerPort.problem(port, field: title)
        TextField(title, text: typed)
            .focused($isFocused)
            .accessibilityHint(Text(problem ?? ""))
            // The port also follows the security choice and discovery.
            .onChange(of: port) { _, port in
                if ServerPort.value(of: text) != port { text = String(port) }
            }
            // On leaving the field, not on every digit of a port still being typed.
            .onChange(of: isFocused) { _, focused in
                if !focused, let problem { Announcer.announce(problem) }
            }
        if let problem {
            Text(problem)
                .font(.callout)
                .foregroundStyle(theme.colors.error.element)
        }
    }

    private var typed: Binding<String> {
        Binding(
            get: { text },
            set: { value in
                // A field may write its text back unchanged on focus, and an SMTP edit ends
                // the mirroring of the IMAP settings.
                guard value != text else { return }
                text = value
                port = ServerPort.value(of: value)
            })
    }
}
