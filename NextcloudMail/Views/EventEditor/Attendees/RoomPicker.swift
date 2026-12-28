// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// Every room and resource of the server, by building, with what is known about the event's time.
struct RoomPicker: View {
    let model: EventEditorModel
    let rooms: [BookableRoom]
    let times: AttendeeTimes
    let text: EventEditorText

    @State private var filter: RoomFilter
    /// Addresses. Nothing is on the event before Done.
    @State private var chosen: Set<String>
    /// Those the event had when the sheet opened. The order goes by them, so that nothing moves under the
    /// pointer.
    private let booked: Set<String>
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    static let size = CGSize(width: 520, height: 600)

    init(
        model: EventEditorModel, rooms: [BookableRoom], times: AttendeeTimes, text: EventEditorText,
        filter: RoomFilter = RoomFilter()
    ) {
        self.model = model
        self.rooms = rooms
        self.times = times
        self.text = text
        booked = Set(model.draft.bookings.compactMap(\.email))
        _chosen = State(initialValue: booked)
        _filter = State(initialValue: filter)
    }

    var body: some View {
        let groups = filter.groups(rooms, pinned: booked, attendance: attendance)
        VStack(alignment: .leading, spacing: 0) {
            filters.padding(theme.metrics.spacing.comfortable)
            Divider()
            if groups.isEmpty {
                VStack(spacing: theme.metrics.spacing.standard) {
                    Text("No room matches").foregroundStyle(.secondary)
                    Button("Clear Filters") { filter = RoomFilter() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.rooms) { row($0) }
                        } header: {
                            header(group)
                        }
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            HStack {
                Text(verbatim: text.whenHere(model.draft.times, zones: model.zones))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done", action: apply).keyboardShortcut(.defaultAction).buttonStyle(NCButtonStyle.primary)
            }
            .padding(theme.metrics.spacing.comfortable)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Rooms and resources"))
    }

    private func attendance(_ room: BookableRoom) -> Attendance { times.attendance(of: room.email, at: model.time) }

    // MARK: - Filters

    private var filters: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            TextField("Search rooms", text: $filter.text, prompt: Text("Name, building or room number"))
                .accessibilityLabel(Text("Search rooms"))
                .textFieldStyle(.roundedBorder)
            HStack(spacing: theme.metrics.spacing.standard) {
                picker(String(localized: "Building"), RoomFilter.buildings(rooms), $filter.building) { $0 }
                picker(String(localized: "Floor"), RoomFilter.floors(rooms), $filter.floor) { $0 }
                picker(String(localized: "Kind"), RoomFilter.types(rooms), $filter.type, RoomFilter.title(ofType:))
            }
            HStack(spacing: theme.metrics.spacing.comfortable) {
                Stepper(value: $filter.seats, in: 0...500) {
                    Text(verbatim: seats).monospacedDigit()
                }
                .accessibilityLabel(Text("Seats"))
                .accessibilityValue(Text(verbatim: seats))
                features
                Toggle("Free only", isOn: $filter.isFree)
            }
        }
    }

    private var seats: String {
        filter.seats == 0
            ? String(localized: "Any number of seats") : String(localized: "\(filter.seats) seats or more")
    }

    @ViewBuilder
    private func picker(
        _ title: String, _ values: [String], _ value: Binding<String?>, _ name: @escaping (String) -> String
    ) -> some View {
        if !values.isEmpty {
            Picker(title, selection: value) {
                Text("Any").tag(String?.none)
                ForEach(values, id: \.self) { Text(verbatim: name($0)).tag(Optional($0)) }
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private var features: some View {
        let all = RoomFilter.features(rooms)
        if !all.isEmpty {
            Menu {
                ForEach(all, id: \.self) { feature in
                    Toggle(
                        RoomFilter.title(ofFeature: feature),
                        isOn: Binding(
                            get: { filter.features.contains(feature) },
                            set: { if $0 { filter.features.insert(feature) } else { filter.features.remove(feature) } }
                        ))
                }
            } label: {
                Text(
                    verbatim: filter.features.isEmpty
                        ? String(localized: "Equipment")
                        : filter.features.map(RoomFilter.title(ofFeature:)).sorted().formatted(.list(type: .and)))
            }
            .frame(maxWidth: 150)
            .accessibilityLabel(Text("Equipment"))
        }
    }

    // MARK: - The list

    private func header(_ group: RoomFilter.Group) -> some View {
        HStack {
            Text(verbatim: group.building ?? String(localized: "Other rooms and resources"))
            Spacer()
            Text("\(group.freeCount) of \(group.rooms.count) free").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ room: BookableRoom) -> some View {
        let attendance = attendance(room)
        let isBooked = booked.contains(room.email.lowercased())
        return Toggle(isOn: binding(room)) {
            HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
                (room.isRoom ? MailSymbol.room : .resource).view(size: .small, label: .decorative)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: room.name)
                    if !room.summary.isEmpty {
                        Text(verbatim: room.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: theme.metrics.spacing.standard)
                if isBooked {
                    SignedWord(
                        symbol: .answerYes, words: String(localized: "On this event"),
                        color: AnyShapeStyle(theme.colors.success.element))
                } else {
                    SignedWord(symbol: attendance.symbol, words: words(attendance), color: attendance.color(theme))
                }
            }
        }
        .toggleStyle(.checkbox)
        .accessibilityElement(children: .combine)
    }

    private func words(_ attendance: Attendance) -> String {
        attendance.isInTheWay ? String(localized: "Already booked") : text.attendance(attendance)
    }

    private func binding(_ room: BookableRoom) -> Binding<Bool> {
        let email = room.email.lowercased()
        return Binding {
            chosen.contains(email)
        } set: { isChosen in
            if isChosen { chosen.insert(email) } else { chosen.remove(email) }
        }
    }

    private func apply() {
        // From the back, because removing one moves the lines after it.
        for booking in model.draft.bookings.reversed() {
            if let email = booking.email, !chosen.contains(email) { model.draft.remove(booking) }
        }
        model.book(rooms.filter { chosen.contains($0.email.lowercased()) && !booked.contains($0.email.lowercased()) })
        dismiss()
    }
}
