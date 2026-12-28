// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The words of a question about a change: who is asked, what moves where, who hears of it.
nonisolated struct CalendarQuestionText {
    let title: String
    let lines: [String]

    /// More names than this are a number.
    private static let shownNames = 3

    init(_ question: CalendarChanges.Question, labels: CalendarGridLabels) {
        let request = question.request
        title =
            request.verb == .resize
            ? String(localized: "Change the length of “\(request.title)”?")
            : String(localized: "Move “\(request.title)”?")
        var lines = [labels.spoken(request.range)]
        if question.scopes == [.series] {
            lines.append(String(localized: "This is the first date, so every date changes with it."))
        } else if question.isRecurring, question.scopes == [.occurrence] {
            lines.append(String(localized: "The other dates cannot follow, because of how this event repeats."))
        }
        if !question.people.isEmpty { lines.append(Self.emailed(question.people, locale: labels.locale)) }
        self.lines = lines
    }

    static func emailed(_ people: [String], locale: Locale) -> String {
        let hidden = people.count - shownNames
        var names = Array(people.prefix(shownNames))
        // "and 1 other" takes the room of the name.
        if hidden == 1, let last = people.last { names.append(last) }
        if hidden > 1 { names.append(String(localized: "\(hidden) others")) }
        let list = names.formatted(.list(type: .and).locale(locale))
        return people.count == 1
            ? String(localized: "\(list) will be emailed, and asked to answer again.")
            : String(localized: "\(list) will be emailed, and asked to answer again.", comment: "Several people")
    }

    static func button(_ scope: ICalScope, in question: CalendarChanges.Question) -> String {
        switch scope {
        case .occurrence where !question.isRecurring:
            question.request.verb == .resize ? String(localized: "Change") : String(localized: "Move")
        case .occurrence: String(localized: "This Event")
        case .future: String(localized: "This and All Future Events")
        case .series: String(localized: "All Events")
        }
    }
}

/// The question, the failure and the line with Undo, over a surface.
struct CalendarChangeDialogs: ViewModifier {
    @Bindable var changes: CalendarChanges
    let labels: CalendarGridLabels

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice = changes.notice {
                    CalendarNoticeBar(notice: notice, changes: changes, labels: labels)
                        .id(notice.id)
                        .transition(UndoSendBannerMotion(reduceMotion: reduceMotion).transition)
                }
            }
            .animation(.default, value: changes.notice?.id)
            // Not an alert: SwiftUI leaves out every button after the third, and the fourth is Cancel
            // (measured on macOS 26).
            .sheet(item: Binding(get: { changes.question }, set: { _ in })) { question in
                CalendarQuestionSheet(question: question, labels: labels) { scope in
                    Task { await changes.answer(question, scope) }
                }
                // Only its own buttons answer it.
                .interactiveDismissDisabled()
            }
            .alert(
                changes.failure?.title ?? "",
                isPresented: Binding(get: { changes.failure != nil }, set: { if !$0 { changes.failure = nil } }),
                presenting: changes.failure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(failure.message)
            }
    }
}

/// What moves where, who hears of it, and how much of it: the one question before a change.
struct CalendarQuestionSheet: View {
    let question: CalendarChanges.Question
    let labels: CalendarGridLabels
    /// Nil: cancel.
    let answer: (ICalScope?) -> Void

    @Environment(\.ncTheme) private var theme

    private static let width: CGFloat = 340

    var body: some View {
        let text = CalendarQuestionText(question, labels: labels)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text(text.title).font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(text.lines, id: \.self) { Text($0) }
            if question.isRecurring {
                VStack(spacing: theme.metrics.spacing.standard) {
                    ForEach(question.scopes, id: \.self) { button($0).frame(maxWidth: .infinity) }
                    cancel
                }
                .buttonSizing(.flexible)
            } else {
                HStack {
                    Spacer()
                    cancel
                    ForEach(question.scopes, id: \.self) { button($0) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Self.width, alignment: .leading)
        .padding(theme.metrics.spacing.loose)
    }

    /// Return is the answer that changes least.
    private func button(_ scope: ICalScope) -> some View {
        Button(CalendarQuestionText.button(scope, in: question)) { answer(scope) }
            .keyboardShortcut(scope == question.scopes.first ? .defaultAction : nil)
    }

    private var cancel: some View {
        Button("Cancel", role: .cancel) { answer(nil) }.keyboardShortcut(.cancelAction)
    }
}

/// "“Stand-up” moved to Thu 14 Jan, 10:00   Undo", drawn like the composer's "Sending message…".
struct CalendarNoticeBar: View {
    let notice: CalendarChanges.Notice
    let changes: CalendarChanges
    let labels: CalendarGridLabels

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let text = Self.text(notice, labels: labels)
        HStack(spacing: theme.metrics.spacing.standard) {
            Text(text).lineLimit(2)
            Button("Undo") { changes.undo(notice) }
                .help("Undo this change")
            Button {
                changes.dismissNotice()
            } label: {
                MailSymbol.remove.view(size: .small, label: .text("Dismiss"))
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, theme.metrics.spacing.loose)
        .padding(.vertical, theme.metrics.spacing.standard)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: theme.metrics.radius.element))
        .padding(theme.metrics.spacing.loose)
        .accessibilityElement(children: .contain)
        .onAppear { AccessibilityNotification.Announcement(text).post() }
    }

    static func text(_ notice: CalendarChanges.Notice, labels: CalendarGridLabels) -> String {
        let request = notice.request
        let when = labels.short(request.range)
        let text =
            request.verb == .resize
            ? String(localized: "“\(request.title)” is now \(when)")
            : String(localized: "“\(request.title)” moved to \(when)")
        return notice.isEmailed ? String(localized: "\(text). The attendees are emailed.") : text
    }
}

extension CalendarGridLabels {
    /// "Thu 14 Jan, 10:00 – 11:00", with the year when it is not this one.
    nonisolated func short(_ range: CalendarGridRange, now: Date = .now) -> String {
        let isThisYear = calendar.isDate(range.start, equalTo: now, toGranularity: .year)
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).day().month(.abbreviated)
        if !isThisYear { style = style.year() }
        let last = calendar.startOfDay(for: max(range.start, range.end.addingTimeInterval(-1)))
        let isOneDay = calendar.isDate(range.start, inSameDayAs: last)
        let first = range.start.formatted(style)
        if range.isAllDay { return isOneDay ? first : "\(first) – \(last.formatted(style))" }
        guard range.end > range.start else { return "\(first), \(time(range.start))" }
        return isOneDay
            ? "\(first), \(times(range))"
            : "\(first), \(time(range.start)) – \(range.end.formatted(style)), \(time(range.end))"
    }
}
