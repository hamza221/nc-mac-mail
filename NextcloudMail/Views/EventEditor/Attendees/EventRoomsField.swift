// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The rooms and resources of an event. Nothing where the server has none.
struct EventRoomsField: View {
    let model: EventEditorModel
    let text: EventEditorText

    @State private var rooms: [BookableRoom] = []
    @State private var times: AttendeeTimes
    @State private var isChoosing = false
    @Environment(\.ncTheme) private var theme

    init(model: EventEditorModel, text: EventEditorText) {
        self.model = model
        self.text = text
        _times = State(initialValue: AttendeeTimes(services: model.services))
    }

    var body: some View {
        let booked = model.draft.bookings
        Group {
            if !rooms.isEmpty || !booked.isEmpty {
                EventFieldRow(title: String(localized: "Rooms and resources")) {
                    VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                        ForEach(booked) { row($0) }
                        if booked.isEmpty { suggestions }
                        if !rooms.isEmpty, model.canInvite {
                            Button("Choose a Room…") { isChoosing = true }
                        }
                    }
                }
            }
        }
        .background {
            // Asks as long as nothing is shown, which is on most servers.
            Color.clear.task(id: model.group?.loginId) {
                rooms = []
                guard let sessionId = model.group?.sessionId else { return }
                await model.services.scheduling(sessionId)?.requestRooms()
                await model.followAnswer(.rooms, SchedulingKey.all, as: [BookableRoom].self) { rooms = $0.value ?? [] }
            }
        }
        .task(id: query) {
            guard let query else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await times.follow(query, ownTimes: model.savedTimes, wantsDetails: false)
        }
        .sheet(isPresented: $isChoosing) { RoomPicker(model: model, rooms: rooms, times: times, text: text) }
    }

    private var query: AttendeeTimesQuery? {
        rooms.isEmpty ? nil : model.timesQuery(for: rooms.map { $0.email.lowercased() }, around: model.time)
    }

    @ViewBuilder
    private var suggestions: some View {
        let people = model.draft.guestAddresses.count + 1
        let free = RoomFilter.suggestions(rooms, people: people) { times.attendance(of: $0.email, at: model.time) }
        if !free.isEmpty, model.canInvite {
            Text("Free at this time").font(.caption).foregroundStyle(.secondary)
            ForEach(free) { room in
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: room.name).lineLimit(1)
                        Text(verbatim: room.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button("Add") { model.book([room]) }
                        .controlSize(.small)
                        .accessibilityLabel(Text("Add \(room.name)"))
                }
            }
        }
    }

    private func row(_ booking: EventGuest) -> some View {
        let state = RoomState(booking) { times.attendance(of: booking.email ?? "", at: model.time) }
        return HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
            (booking.kind == .room ? MailSymbol.room : .resource).view(size: .medium, label: .decorative)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: booking.displayName).lineLimit(1).truncationMode(.middle)
                if let room = rooms.first(where: { $0.email.lowercased() == booking.email }), !room.summary.isEmpty {
                    Text(verbatim: room.summary).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SignedWord(symbol: state.symbol, words: state.words, color: state.color(theme))
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button {
                model.draft.remove(booking)
            } label: {
                MailSymbol.remove.view(size: .small, label: .text("Remove \(booking.displayName)"))
            }
            .buttonStyle(.borderless)
        }
    }
}

/// What is known about a booking. The room's own answer counts first: its reservation would otherwise make
/// it look taken. The rest is a forecast, because the server decides when the event is saved.
nonisolated enum RoomState: Hashable, Sendable {
    case booked, refused, stillFree, taken, notKnown, undelivered

    init(_ booking: EventGuest, attendance: () -> Attendance) {
        switch booking.status {
        case .accepted, .tentative, .delegated: self = .booked
        case .declined: self = .refused
        case .undelivered: self = .undelivered
        case .waiting, .notInvitedYet:
            switch attendance() {
            case .free: self = .stillFree
            case .busy, .tentative, .away: self = .taken
            case .unknown, .asking: self = .notKnown
            }
        }
    }

    var words: String {
        switch self {
        case .booked: String(localized: "Booked")
        case .refused: String(localized: "Not available")
        case .stillFree: String(localized: "Free, will be booked when you save")
        case .taken: String(localized: "Already booked")
        case .notKnown: String(localized: "Will be booked when you save, if it is free")
        case .undelivered: String(localized: "Could not be asked")
        }
    }

    var symbol: MailSymbol {
        switch self {
        case .booked, .stillFree: .answerYes
        case .refused, .taken, .undelivered: .answerNo
        case .notKnown: .unknownTime
        }
    }

    @MainActor
    func color(_ theme: NCTheme) -> AnyShapeStyle {
        switch self {
        case .booked, .stillFree: AnyShapeStyle(theme.colors.success.element)
        case .refused, .taken, .undelivered: AnyShapeStyle(theme.colors.error.element)
        case .notKnown: AnyShapeStyle(.secondary)
        }
    }
}

extension EventEditorModel {
    /// Puts rooms on the event. The first one gives its address to an event that has no place yet, as on the
    /// web; without an address, its name.
    func book(_ rooms: [BookableRoom]) {
        let isFirst = draft.bookings.isEmpty
        invite(rooms.map { EventInvitee(email: $0.email, name: $0.name, kind: $0.isRoom ? .room : .resource) })
        guard isFirst, draft.location.isEmpty, let room = rooms.first(where: \.isRoom) else { return }
        draft.location = room.address.flatMap { $0.isEmpty ? nil : $0 } ?? room.name
    }
}
