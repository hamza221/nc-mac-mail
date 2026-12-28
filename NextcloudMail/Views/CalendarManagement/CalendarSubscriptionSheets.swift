// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NCMailSync
import NextcloudUI
import OSLog
import Observation
import SwiftUI

/// Asks for the address of a calendar, and then shows the review a clicked link gets (WS-58).
struct CalendarSubscriptionSheet: View {
    let shell: CalendarShell
    let login: String

    @State private var text = ""
    @State private var review: CalendarSubscribeModel?
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let review {
            CalendarSubscribeView(model: review)
        } else {
            CalendarManagementFrame(title: String(localized: "New Subscription")) {
                Text("Your server reads the calendar at this address again and again. You can only look at it.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                TextField("Address", text: $text, prompt: Text(verbatim: "https://example.com/calendar.ics"))
                    .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(Text("Address")).focused(
                        $isFocused)
                if !text.isEmpty, Self.address(text) == nil {
                    Text("An address starts with https://, http://, webcal:// or webcals://.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } buttons: {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Continue") {
                    guard let url = Self.address(text) else { return }
                    let model = CalendarSubscribeModel(url, shell: shell, store: shell.store)
                    model.loginId = login
                    review = model
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Self.address(text) == nil)
            }
            .onAppear { isFocused = true }
        }
    }

    /// What the web client takes. An address with a password in it would show that to the server's
    /// administrators and everybody who opens the subscription.
    nonisolated static func address(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
            ["http", "https", "webcal", "webcals"].contains(url.scheme?.lowercased() ?? ""),
            url.host()?.isEmpty == false
        else { return nil }
        return url
    }
}

/// Subscribing to the public holidays of a country.
@MainActor
@Observable
final class HolidayCalendarsModel {
    var filter = ""
    var loginId: String { didSet { if loginId != oldValue { subscribed = [] } } }
    /// The sources this login has.
    private(set) var subscribed: Set<String> = []
    private(set) var busy: Set<HolidayCalendar.ID> = []
    private(set) var hasFailed = false
    let all: [HolidayCalendar]

    @ObservationIgnored private let shell: CalendarShell

    init(login: String, shell: CalendarShell, all: [HolidayCalendar] = HolidayCalendar.bundled()) {
        loginId = login
        self.shell = shell
        self.all = all
    }

    var logins: [CalendarLogin] { shell.catalog.logins.filter { $0.rowId != nil } }
    var shown: [HolidayCalendar] { all.filter { $0.matches(filter) } }

    func isSubscribed(_ calendar: HolidayCalendar) -> Bool {
        calendar.source.map { subscribed.contains($0.absoluteString) } ?? false
    }

    /// For `.task(id: loginId)`.
    func observe() async {
        guard let row = logins.first(where: { $0.id == loginId })?.rowId else { return }
        do {
            for try await calendars in shell.store.observeCalendars(loginId: row) {
                subscribed = Set(calendars.compactMap(\.sourceURL))
            }
        } catch {
            CalendarManagementCenter.logger.error(
                "subscription observation stopped: \(String(describing: error), privacy: .public)")
        }
    }

    func subscribe(to calendar: HolidayCalendar) async {
        guard let source = calendar.source, !isSubscribed(calendar), busy.insert(calendar.id).inserted else { return }
        defer { busy.remove(calendar.id) }
        do {
            guard let writer = shell.writer(loginId), let row = logins.first(where: { $0.id == loginId })?.rowId else {
                throw CalendarWriteError.noSuchCalendar
            }
            try await writer.subscribe(
                to: source,
                CalendarChange(
                    name: calendar.calendarName,
                    color: WidgetSnapshot.Event.hex(NCUsernameColor.rgb(for: source.absoluteString))), loginId: row)
            hasFailed = false
        } catch {
            CalendarManagementCenter.logger.error(
                "subscribing failed: \(String(describing: error), privacy: .private)")
            hasFailed = true
        }
    }
}

struct HolidayCalendarsSheet: View {
    @State private var model: HolidayCalendarsModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    private static let listHeight: CGFloat = 320

    init(model: HolidayCalendarsModel) { _model = State(initialValue: model) }

    var body: some View {
        CalendarManagementFrame(title: String(localized: "Public Holidays")) {
            CalendarLoginPicker(logins: model.logins, selection: $model.loginId)
            TextField("Filter", text: $model.filter, prompt: Text("Country or region")).labelsHidden()
                .accessibilityLabel(Text("Filter"))
                .textFieldStyle(.roundedBorder)
            List(model.shown) { row($0) }.listStyle(.bordered).frame(height: Self.listHeight)
            if model.hasFailed {
                CalendarFailureLine(text: String(localized: "The subscription could not be added. Try again later."))
            }
            Text("The calendars are provided by Thunderbird. Your server downloads them from thunderbird.net.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .task(id: model.loginId) { await model.observe() }
    }

    private func row(_ calendar: HolidayCalendar) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: calendar.country)
                Text(verbatim: calendar.datespan).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if model.isSubscribed(calendar) {
                Text("Subscribed").foregroundStyle(.secondary)
            } else {
                Button("Subscribe") { Task { await model.subscribe(to: calendar) } }
                    .disabled(model.busy.contains(calendar.id))
                    .accessibilityLabel(Text("Subscribe to \(calendar.calendarName)"))
            }
        }
        .padding(.vertical, theme.metrics.spacing.hairline)
    }
}
