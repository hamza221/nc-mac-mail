// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The sheet of an appointment schedule
/// ([ux-spec.md](../../../docs/product/ux-spec.md#appointment-schedule)).
struct AppointmentFormView: View {
    let center: BookingCenter
    @Bindable var model: AppointmentFormModel

    @FocusState private var isNameFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    static let size = CGSize(width: 640, height: 680)
    private static let hour = 3_600
    private static let day = 86_400

    private var text: BookingText { BookingText(calendar: model.services.clock.calendar, locale: locale) }

    var body: some View {
        VStack(spacing: 0) {
            if model.isSaved {
                AppointmentSavedView(center: center, model: model)
            } else {
                ScrollView {
                    fields
                        .disabled(model.isOffline || model.isBusy)
                        .padding(theme.metrics.spacing.loose)
                }
                Divider()
                footer.padding(theme.metrics.spacing.comfortable)
            }
        }
        .textFieldStyle(.roundedBorder)
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
        .interactiveDismissDisabled()
        .onAppear { isNameFocused = model.isNew }
        .task { await model.followWorkingHours() }
    }

    private var title: String {
        model.isNew ? String(localized: "New appointment schedule") : String(localized: "Appointment schedule")
    }

    // MARK: - Fields

    private var fields: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(verbatim: title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let account = model.account.title {
                    Text(verbatim: account).foregroundStyle(.secondary)
                }
            }
            row("Name") {
                TextField("Name", text: $model.draft.name, prompt: Text("What others can book"))
                    .labelsHidden().accessibilityLabel(Text("Name"))
                    .focused($isNameFocused)
            }
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                row("Location") {
                    TextField("Location", text: $model.draft.location, prompt: Text("Add a location"))
                        .labelsHidden().accessibilityLabel(Text("Location"))
                        .disabled(model.draft.makesConversation)
                }
                if model.hasConversations {
                    Toggle("Create a Talk conversation for each booking", isOn: $model.draft.makesConversation)
                        .toggleStyle(.checkbox)
                    caption("Its link is in the confirmation email.")
                }
            }
            row("Description") { BookingNotesField(text: $model.draft.notes) }
            pair {
                row("Duration") {
                    BookingMinutesField(
                        title: String(localized: "Duration"), minutes: $model.draft.minutes,
                        choices: [15, 30, 45, 60, 90, 120], text: text)
                }
            } _: {
                row("Bookings can start every") {
                    lengths("Bookings can start every", $model.draft.increment, in: 300...Self.hour)
                }
            }
            pair {
                row("Booking calendar") { bookingCalendar }
            } _: {
                row("Also busy when there are events in") { busyCalendars }
            }
            row("Who can find it") {
                Picker("Who can find it", selection: $model.draft.visibility) {
                    Text("Private – only with the link").tag(AppointmentSettings.Visibility.private)
                    Text("Public – on your profile page").tag(AppointmentSettings.Visibility.public)
                }
                .labelsHidden()
                .fixedSize()
            }
            Divider()
            heading("Weekly hours")
            AppointmentHoursField(hours: $model.draft.hours, clock: model.services.clock)
            Divider()
            heading("Limits")
            pair {
                row("Free time before") {
                    lengths("Free time before", $model.draft.before, in: 0...Self.hour, zero: "None")
                }
            } _: {
                row("Free time after") {
                    lengths("Free time after", $model.draft.after, in: 0...Self.hour, zero: "None")
                }
            }
            pair {
                row("Shortest notice") {
                    lengths("Shortest notice", $model.draft.notice, in: 0...7 * Self.day, zero: "None")
                }
            } _: {
                row("Most bookings per day") {
                    TextField("Most bookings per day", text: $model.draft.dailyMaximum, prompt: Text("No limit"))
                        .labelsHidden().accessibilityLabel(Text("Most bookings per day"))
                        .frame(width: 100)
                }
            }
            row("How far ahead") {
                lengths(
                    "How far ahead",
                    Binding(get: { model.draft.future ?? 0 }, set: { model.draft.future = $0 == 0 ? nil : $0 }),
                    in: 7 * Self.day...365 * Self.day, zero: "No limit")
            }
            pair {
                dayLimit("First day", moment: $model.draft.firstDay, isEnd: false)
            } _: {
                dayLimit("Last day", moment: $model.draft.lastDay, isEnd: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row<Content: View>(
        _ title: String.LocalizationValue, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        EventFieldRow(title: String(localized: title), content: content)
    }

    private func pair(@ViewBuilder _ first: () -> some View, @ViewBuilder _ second: () -> some View) -> some View {
        HStack(alignment: .top, spacing: theme.metrics.spacing.loose) {
            first()
            second()
        }
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// - Parameter zero: what no length at all is called, where that is a choice.
    private func lengths(
        _ title: LocalizedStringKey, _ value: Binding<Int>, in range: ClosedRange<Int>, zero: LocalizedStringKey? = nil
    ) -> some View {
        Picker(title, selection: value) {
            if let zero { Text(zero).tag(0) }
            ForEach(BookingText.lengths(range, including: value.wrappedValue), id: \.self) { length in
                Text(verbatim: text.length(length)).tag(length)
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    // MARK: - Calendars

    private var bookingCalendar: some View {
        let chosen = model.bookable.first { $0.uri == model.draft.calendarURI }
        return Menu {
            ForEach(model.bookable) { calendar in
                Toggle(isOn: Binding(get: { calendar == chosen }, set: { _ in model.draft.book(into: calendar) })) {
                    label(calendar)
                }
            }
        } label: {
            if let chosen { label(chosen) } else { Text("No calendar") }
        }
        .fixedSize()
        .accessibilityLabel(Text("Booking calendar"))
        .accessibilityValue(Text(verbatim: chosen?.info.name ?? ""))
    }

    private var busyCalendars: some View {
        let chosen = model.otherCalendars.filter { model.draft.busyURIs.contains($0.uri) }
        let names =
            chosen.isEmpty
            ? String(localized: "No other calendar")
            : chosen.count == 1 ? chosen[0].info.name : String(localized: "\(chosen.count) calendars")
        return Menu {
            ForEach(model.otherCalendars) { calendar in
                Toggle(
                    isOn: Binding(
                        get: { model.draft.busyURIs.contains(calendar.uri) },
                        set: { isOn in
                            if isOn {
                                model.draft.busyURIs.append(calendar.uri)
                            } else {
                                model.draft.busyURIs.removeAll { $0 == calendar.uri }
                            }
                        })
                ) { label(calendar) }
            }
        } label: {
            Text(verbatim: names)
        }
        .fixedSize()
        .disabled(model.otherCalendars.isEmpty)
        .accessibilityLabel(Text("Also busy when there are events in"))
        .accessibilityValue(Text(verbatim: chosen.map(\.info.name).formatted(.list(type: .and).locale(locale))))
    }

    private func label(_ calendar: BookingCalendar) -> some View {
        Label {
            Text(verbatim: calendar.info.name)
        } icon: {
            EventSwatch.image(calendar.info.color)
        }
        .labelStyle(.titleAndIcon)
    }

    // MARK: - First and last day

    private func dayLimit(_ title: LocalizedStringKey, moment: Binding<Int?>, isEnd: Bool) -> some View {
        let calendar = hoursCalendar
        // The last day ends at the midnight after it.
        let shown = Binding<Date>(
            get: { Date(timeIntervalSince1970: TimeInterval((moment.wrappedValue ?? 0) - (isEnd ? 1 : 0))) },
            set: { moment.wrappedValue = limit($0, calendar, isEnd: isEnd) })
        return HStack {
            Toggle(
                title,
                isOn: Binding(
                    get: { moment.wrappedValue != nil },
                    set: { moment.wrappedValue = $0 ? limit(model.services.clock.now, calendar, isEnd: isEnd) : nil })
            )
            .toggleStyle(.checkbox)
            if moment.wrappedValue != nil {
                DatePicker(title, selection: shown, displayedComponents: .date)
                    .labelsHidden()
                    .datePickerStyle(.compact)
                    .environment(\.calendar, calendar)
                    .environment(\.timeZone, calendar.timeZone)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func limit(_ date: Date, _ calendar: Calendar, isEnd: Bool) -> Int {
        let start = calendar.startOfDay(for: date)
        let limit = isEnd ? calendar.date(byAdding: .day, value: 1, to: start) ?? start : start
        return Int(limit.timeIntervalSince1970)
    }

    /// The days are days where the hours are.
    private var hoursCalendar: Calendar {
        var calendar = model.services.clock.calendar
        calendar.timeZone = TimeZone(identifier: model.draft.hours.zoneId) ?? calendar.timeZone
        return calendar
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        switch model.question {
        case .discard:
            BookingQuestionBar(
                title: String(localized: "Discard your changes?"), confirm: String(localized: "Discard"),
                action: { center.discard() }, cancel: { model.question = nil })
        case .delete:
            BookingQuestionBar(
                title: String(localized: "Delete this appointment schedule?"),
                details: String(localized: "Its link stops working at once. Events that were booked stay."),
                confirm: String(localized: "Delete"),
                action: { Task { await model.delete() } }, cancel: { model.question = nil })
        case .meeting, nil:
            VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                BookingStatusLine(
                    failure: model.failure, isOffline: model.isOffline, problem: model.draft.problem(text),
                    notice: model.draft.hours.isEmpty
                        ? String(localized: "Without weekly hours nobody can book.") : nil)
                HStack {
                    if !model.isNew {
                        Button("Delete…", role: .destructive) { model.question = .delete }
                            .disabled(model.isBusy || model.isOffline)
                    }
                    if model.isBusy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Cancel", role: .cancel) { center.requestClose() }.keyboardShortcut(.cancelAction)
                    Button(model.isNew ? "Save" : "Update") { Task { await model.save() } }
                        .buttonStyle(NCButtonStyle.primary)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!model.canSave)
                }
            }
        }
    }
}

/// After saving: the page is what one came for.
private struct AppointmentSavedView: View {
    let center: BookingCenter
    let model: AppointmentFormModel

    @State private var isCopied = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let title =
            model.isNew
            ? String(localized: "Appointment schedule created") : String(localized: "Appointment schedule updated")
        VStack(spacing: theme.metrics.spacing.comfortable) {
            MailSymbol.proposalAnswered.view(size: .large, label: .decorative)
                .foregroundStyle(theme.colors.success.element)
            Text(verbatim: title).font(.title2.weight(.semibold))
            if let page = model.saved.flatMap(model.account.bookingPage) {
                Text("Share the link with the people who may book.").foregroundStyle(.secondary)
                HStack {
                    Button("Preview") { model.services.open(page) }
                    Button(isCopied ? "Link Copied" : "Copy Link") {
                        model.services.copy(page)
                        isCopied = true
                        AccessibilityNotification.Announcement(String(localized: "Link copied")).post()
                    }
                }
            }
            Button("Done") { center.requestClose() }
                .buttonStyle(NCButtonStyle.primary)
                .keyboardShortcut(.defaultAction)
        }
        .padding(theme.metrics.spacing.loose)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { AccessibilityNotification.Announcement(title).post() }
    }
}
