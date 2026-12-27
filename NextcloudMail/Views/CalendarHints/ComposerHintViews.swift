// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import NextcloudUI
import SwiftUI

/// Keeps a composer's ``ComposerHints`` up to date, and puts the day beside the composer.
struct ComposerHintsFollower: ViewModifier {
    let hints: ComposerHints
    let model: ComposerModel

    @Environment(AppSession.self) private var session
    /// Counts the changes of the text, which the editor's storage announces and SwiftUI cannot see.
    @State private var edits = 0

    /// A pause in typing.
    private static let pause: Duration = .milliseconds(600)
    static let dayWidth: CGFloat = 280

    /// What the answers about recipients depend on.
    private struct People: Equatable {
        let recipients: [ComposerAddress]
        let loginId: Int64?
        let logins: [CalendarLogin]
    }

    private struct Clash: Equatable {
        let time: DateInterval?
        let logins: [CalendarLogin]
        let zone: TimeZone?
    }

    private var people: People {
        // The user can be a recipient of their own message, and knows where they are.
        let own = Set(model.identities.map { $0.email.lowercased() })
        return People(
            recipients: (model.to + model.cc + model.bcc).filter { !own.contains($0.email.lowercased()) },
            loginId: hints.login?.loginId, logins: hints.shell?.catalog.logins ?? [])
    }

    func body(content: Content) -> some View {
        let people = people
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity)
            if hints.isDayOpen, let shell = hints.shell, let focus = hints.focus {
                Divider()
                ComposerDay(shell: shell, focus: focus, hints: hints, model: model).frame(width: Self.dayWidth)
            }
        }
        .onChange(of: session.calendar.isInMail, initial: true) { _, isInMail in
            hints.connect(isInMail ? session.calendar : nil)
        }
        .task(id: [model.accountId, hints.shell == nil ? nil : 1]) {
            await hints.resolve(accountId: model.accountId)
            if hints.login != nil { session.calendar.booking?.opened([.appointments]) }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSTextStorage.didProcessEditingNotification, object: model.document.storage)
        ) { _ in edits += 1 }
        .task(id: [edits, hints.shell == nil ? 0 : 1]) {
            guard hints.shell != nil, (try? await Task.sleep(for: Self.pause)) != nil else { return }
            await hints.read(model.document.plainText())
        }
        .task(
            id: Clash(time: hints.question, logins: people.logins, zone: hints.shell?.clock.timeZone)
        ) {
            await hints.followClashes(uid: await answeredEvent())
        }
        .task(id: people) {
            let results = hints.login.flatMap { session.engine.serverResults(sessionId: $0.sessionId) }
            await hints.followAbsences(people.recipients, results: results)
        }
        .task(id: people) { await hints.followMeeting(with: people.recipients) }
    }

    /// Writing about an event is no clash with it.
    private func answeredEvent() async -> String? {
        guard case .reply(let messageId, _) = model.request else { return nil }
        return try? await model.session.store.message(id: messageId)?.invitationUID
    }
}

/// The lines under the subject: a clash, and who is away.
struct ComposerHintLines: View {
    let hints: ComposerHints

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    /// More than this are a number.
    private static let named = 3

    var body: some View {
        if let shell = hints.shell, !hints.clashes.isEmpty || !hints.away.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                if let time = hints.question, !hints.clashes.isEmpty {
                    Button {
                        hints.focus?.pick(shell.clock.day(of: time.start), time: time)
                        hints.isDayOpen = true
                    } label: {
                        ClashLine(text: Self.clash(hints.clashes, at: time, when: shell.when(locale)), isClash: true)
                    }
                    .buttonStyle(.plain)
                    .help("Show this day beside the message")
                    .accessibilityHint(Text("Shows this day beside the message"))
                }
                ForEach(hints.away.prefix(Self.named)) { person in
                    Label {
                        Text(verbatim: Self.away(person, when: shell.when(locale)))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        MailSymbol.recipientAway.view(size: .small, label: .decorative)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
                if hints.away.count > Self.named {
                    Text("\(hints.away.count - Self.named) more recipients are away.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// "Thu 14 Jan, 10:00: you have “Supplier meeting” then".
    static func clash(_ clashes: [CalendarClash], at time: DateInterval, when: EventWhen) -> String {
        let moment = when.moment(time.start, hasTime: true)
        let titles = clashes.prefix(2).map { "“\($0.title)”" }
        guard let first = titles.first else { return "" }
        let events =
            switch clashes.count {
            case 1: first
            case 2: String(localized: "\(first) and \(titles[1])")
            default: String(localized: "\(first), \(titles[1]) and \(clashes.count - 2) more")
            }
        return String(localized: "\(moment): you have \(events) then")
    }

    static func away(_ person: ComposerHints.Away, when: EventWhen) -> String {
        let away = String(localized: "\(person.name) is away until \(when.day(person.until)).")
        guard let replacement = person.replacement else { return away }
        return away + " " + String(localized: "\(replacement) takes over.")
    }
}

/// The Agenda button of the composer's toolbar.
struct ComposerDayButton: View {
    @Bindable var hints: ComposerHints

    var body: some View {
        Button {
            hints.isDayOpen.toggle()
        } label: {
            MailSymbol.agenda.view(label: .text(hints.isDayOpen ? "Hide Agenda" : "Show Agenda"))
        }
        .help(hints.isDayOpen ? "Hide Agenda" : "Show Agenda")
    }
}

/// Booking links and meeting proposals in the composer's … menu.
struct ComposerBookingItems: View {
    let hints: ComposerHints
    let model: ComposerModel

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let booking = hints.shell?.booking, let loginId = hints.login?.loginId {
            let links = booking.links(loginId: loginId)
            if !links.isEmpty {
                Menu("Insert Booking Link") {
                    ForEach(links) { link in
                        Button("\(link.name) (\(link.minutes) min)") { model.insert(booking: link) }
                    }
                }
            }
            if booking.canPropose(loginId: loginId) {
                Button("Propose Meeting Times\u{2026}") {
                    booking.propose(
                        to: (model.to + model.cc).map { EventSeed.Person(email: $0.email, name: $0.label) },
                        title: MessageEventSeed.title(model.subject), loginId: loginId)
                    MainWindow.bringForward(openWindow)
                }
            }
        }
    }
}

/// "Before your meeting with Sookie" in the Send menu.
struct SendAroundMeetingItems: View {
    let hints: ComposerHints
    let model: ComposerModel

    @Environment(\.locale) private var locale

    var body: some View {
        if let shell = hints.shell, let meeting = hints.meeting {
            let when = shell.when(locale)
            ForEach(SendAroundMeeting.options(meeting, now: .now)) { option in
                Button("\(option.title) \u{2013} \(when.moment(option.date, hasTime: true))") {
                    model.requestSend(at: option.date)
                }
            }
        }
    }
}

nonisolated enum SendAroundMeeting {
    struct Option: Identifiable, Equatable, Sendable {
        let title: String
        let date: Date
        var id: String { title }
    }

    /// Long enough to read it before one goes in.
    static let lead: TimeInterval = 3_600

    static func options(_ meeting: ComposerHints.Meeting, now: Date) -> [Option] {
        [
            Option(
                title: String(localized: "Before your meeting with \(meeting.name)"),
                date: meeting.start.addingTimeInterval(-lead)),
            Option(title: String(localized: "After your meeting with \(meeting.name)"), date: meeting.end),
        ].filter { $0.date > now }
    }
}

/// The window with mail in it, for what a composer or the settings open there.
@MainActor
enum MainWindow {
    static let sceneId = "main"

    static func bringForward(_ openWindow: OpenWindowAction) {
        // SwiftUI names a scene's windows after it: "main-AppWindow-1".
        let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("\(sceneId)-") == true }
        if let window { window.makeKeyAndOrderFront(nil) } else { openWindow(id: sceneId) }
    }
}
