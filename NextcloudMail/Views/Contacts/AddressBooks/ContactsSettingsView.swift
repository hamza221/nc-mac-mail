// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// Web Contacts' settings that are not address books: the sort order, kept per Mac, and "Update avatars
/// from social media", which is the server's own setting of one login (ADR-0158).
struct ContactsSettingsView: View {
    let sessionId: String

    @Environment(AppSession.self) private var session
    @Environment(ContactsBrowser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme
    @AppStorage(ContactsSortOrder.storageKey) private var orderKey = ContactsSortOrder.default.rawValue

    /// Whether the server has such a job.
    @State private var isOffered = false
    /// Nil until the server has said, or the user has chosen.
    @State private var updatesPictures: Bool?
    @State private var failure: String?

    var body: some View {
        CalendarManagementFrame(title: String(localized: "Contacts settings")) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
                Picker("Sort contacts by", selection: $orderKey) {
                    ForEach(ContactsSortOrder.allCases) { order in
                        Text(order.title).tag(order.rawValue)
                    }
                }
                if isOffered {
                    Toggle(isOn: Binding(get: { updatesPictures ?? false }, set: set)) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Update avatars from social media")
                            Text("Your server looks for new pictures once a week.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .disabled(updatesPictures == nil)
                }
            }
            if let failure { CalendarFailureLine(text: failure) }
        } buttons: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .task(id: browser.login(sessionId).loginId) {
            guard let loginId = browser.login(sessionId).loginId else { return }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await observeServer(loginId) }
                group.addTask { await observeSetting(loginId) }
            }
        }
    }

    private func observeServer(_ loginId: Int64) async {
        do {
            for try await row in browser.store.observeServerSnapshot(loginId: loginId) {
                isOffered = ServerFeature.socialPictureSetting.isAvailable(on: row?.snapshot)
            }
        } catch { Self.stopped(error) }
    }

    private func observeSetting(_ loginId: Int64) async {
        do {
            for try await isOn in ContactWriter.observeUpdatesPicturesFromSocialNetworks(
                loginId: loginId, in: browser.store)
            {
                updatesPictures = isOn
            }
        } catch { Self.stopped(error) }
    }

    private static func stopped(_ error: any Error) {
        ContactsBrowser.logger.error(
            "contact settings observation stopped: \(String(describing: type(of: error)), privacy: .public)")
    }

    private func set(_ isOn: Bool) {
        failure = nil
        Task {
            do {
                guard let actions = browser.actions(sessionId: sessionId), let queue = actions.queue else {
                    throw AddressBookActions.Failure.noQueue
                }
                try await queue.contacts.setUpdatesPicturesFromSocialNetworks(isOn, loginId: actions.loginId)
            } catch {
                failure = AddressBookActions.message(for: error)
            }
        }
    }
}
