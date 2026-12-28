// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// A question in the form it is about, in place of an alert over it: at the foot of the event editor and of
/// the booking sheets. VoiceOver is told when it comes up.
struct QuestionBar<Buttons: View>: View {
    let title: String
    var details: String?
    @ViewBuilder let buttons: () -> Buttons

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Text(verbatim: title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            if let details {
                Text(verbatim: details).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            // Side by side where they fit, which three buttons in a panel do not.
            ViewThatFits(in: .horizontal) {
                HStack(content: buttons)
                VStack(alignment: .leading, content: buttons)
            }
        }
        .padding(theme.metrics.spacing.standard)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.element))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
        .onAppear { AccessibilityNotification.Announcement(title).post() }
    }
}
