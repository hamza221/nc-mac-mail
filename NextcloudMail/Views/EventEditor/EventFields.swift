// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import NCMailCore
import NextcloudUI
import SwiftUI

/// A caption over a control, for the narrow quick editor and the sheet alike.
struct EventFieldRow<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            // The control says its own name to VoiceOver.
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A round swatch as an image, because a menu draws nothing else.
enum EventSwatch {
    static func image(_ color: NCRGB) -> Image {
        let size = NSSize(width: 10, height: 10)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return Image(nsImage: image)
    }
}

struct EventTitleField: View {
    @Bindable var model: EventEditorModel

    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("Title", text: $model.draft.title, prompt: Text("Title"))
            .textFieldStyle(.plain)
            .font(.title3.weight(.semibold))
            .strikethrough(model.isCancelled)
            .disabled(!model.canEditInvitation)
            .focused($isFocused)
            .onAppear { if model.isNew { isFocused = true } }
    }
}

/// The calendar, by login. Choosing another one moves the event when it is saved.
struct EventCalendarField: View {
    let model: EventEditorModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            Menu {
                ForEach(model.groups) { group in
                    if group.calendars.contains(where: \.isWritable) {
                        Section(model.groups.count > 1 ? group.title : "") {
                            ForEach(group.calendars.filter(\.isWritable)) { row($0) }
                        }
                    }
                }
            } label: {
                Label {
                    Text(verbatim: name)
                } icon: {
                    if let calendar = model.calendar { EventSwatch.image(calendar.info.color) }
                }
                .labelStyle(.titleAndIcon)
            }
            .disabled(!model.canChangeCalendar)
            .accessibilityLabel(Text("Calendar"))
            .accessibilityValue(Text(verbatim: name))
            if let reason {
                Text(verbatim: reason).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ calendar: EventCalendarChoice) -> some View {
        Toggle(isOn: Binding(get: { model.calendarId == calendar.id }, set: { _ in model.setCalendar(calendar.id) })) {
            Label {
                Text(verbatim: calendar.info.name)
            } icon: {
                EventSwatch.image(calendar.info.color)
            }
        }
        .disabled(!model.canMove(to: calendar))
    }

    private var name: String {
        guard let calendar = model.calendar else { return String(localized: "No calendar") }
        guard model.groups.count > 1, let login = model.group?.title else { return calendar.info.name }
        return "\(calendar.info.name) · \(login)"
    }

    private var reason: String? {
        guard model.canEdit else { return nil }
        if !model.canChangeCalendar {
            return String(localized: "One date of a series stays in its calendar.")
        }
        let isBlocked = model.groups.flatMap(\.calendars).contains { $0.isWritable && !model.canMove(to: $0) }
        return isBlocked ? String(localized: "An event with attendees stays in its account.") : nil
    }
}

/// All-day, start and end, and the zone of each.
struct EventTimeFields: View {
    let model: EventEditorModel
    let text: EventEditorText

    @State private var isShowingZones = false
    @Environment(\.ncTheme) private var theme

    private var times: ICalEventTimes { model.draft.times }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            Toggle("All day", isOn: Binding(get: { times.isAllDay }, set: { model.setAllDay($0) }))
                .toggleStyle(.checkbox)
                .disabled(!model.canChangeAllDay)
                .help(
                    model.canEditInvitation && !model.canChangeAllDay
                        ? String(localized: "All dates of a series are all-day, or none.") : "")
            Grid(alignment: .leading, horizontalSpacing: theme.metrics.spacing.standard) {
                row(String(localized: "Starts"), reading: times.start, zone: times.startZone) { start in
                    model.changeTimes { $0.setStart(start) }
                } setZone: { zone in
                    model.changeTimes { $0.setStartZone(zone, in: model.zones) }
                }
                row(String(localized: "Ends"), reading: times.end, zone: times.endZone) { end in
                    model.changeTimes { $0.setEnd(end, in: model.zones) }
                } setZone: { zone in
                    model.changeTimes { $0.setEndZone(zone, in: model.zones) }
                }
            }
            if !times.isAllDay {
                if showsZones {
                    if text.hasOtherZone(times) {
                        Text(verbatim: text.whenHere(times, zones: model.zones))
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel(Text("On your clock: \(text.whenHere(times, zones: model.zones))"))
                    }
                } else if model.canEditInvitation {
                    Button("Choose Time Zones") { isShowingZones = true }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        }
        .disabled(!model.canEditInvitation)
    }

    private var showsZones: Bool { !times.isAllDay && (isShowingZones || text.hasOtherZone(times)) }

    @ViewBuilder
    private func row(
        _ title: String, reading: Date, zone: ICalEventTimes.Zone, set: @escaping (Date) -> Void,
        setZone: @escaping (ICalEventTimes.Zone) -> Void
    ) -> some View {
        GridRow {
            Text(verbatim: title).foregroundStyle(.secondary).accessibilityHidden(true)
            DatePicker(
                title, selection: Binding(get: { reading }, set: { set($0) }),
                displayedComponents: times.isAllDay ? [.date] : [.date, .hourAndMinute]
            )
            .labelsHidden()
            .datePickerStyle(.compact)
            // A reading is a clock in GMT (`ICalEventTimes`).
            .environment(\.calendar, text.readings)
            .environment(\.timeZone, .gmt)
            .fixedSize()
        }
        if showsZones {
            GridRow {
                Text(verbatim: "").accessibilityHidden(true)
                EventZoneMenu(title: title, zone: zone, text: text, set: setZone)
            }
        }
    }
}

/// Every zone the system has, by continent, with the likely ones first.
struct EventZoneMenu: View {
    let title: String
    let zone: ICalEventTimes.Zone
    let text: EventEditorText
    /// Off where something has to happen in one zone.
    var offersFloating = true
    let set: (ICalEventTimes.Zone) -> Void

    var body: some View {
        Menu {
            let here = ICalEventTimes.Zone(text.calendar.timeZone)
            choice(here)
            if here != .utc { choice(.utc) }
            if offersFloating { choice(.floating) }
            if zone != here, case .named = zone { choice(zone) }
            Divider()
            TimeZoneRegionMenus { set(.named($0)) }
        } label: {
            Text(verbatim: name(zone))
        }
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel(Text("Time zone of “\(title)”"))
        .accessibilityValue(Text(verbatim: name(zone)))
    }

    private func choice(_ choice: ICalEventTimes.Zone) -> some View {
        Toggle(name(choice), isOn: Binding(get: { choice == zone }, set: { _ in set(choice) }))
    }

    private func name(_ zone: ICalEventTimes.Zone) -> String {
        switch zone {
        case .floating: String(localized: "The same in every zone")
        case .utc, .named: text.zone(zone)
        }
    }
}

/// The system's zones as one menu for each continent.
struct TimeZoneRegionMenus: View {
    let choose: (_ identifier: String) -> Void

    private static let regions: [(name: String, zones: [String])] = {
        let zones = TimeZone.knownTimeZoneIdentifiers.filter { $0.contains("/") }
        let groups = Dictionary(grouping: zones) { String($0.prefix { $0 != "/" }) }
        return groups.map { ($0.key, $0.value.sorted()) }.sorted { $0.name < $1.name }
    }()

    var body: some View {
        ForEach(Self.regions, id: \.name) { region in
            Menu(region.name) {
                ForEach(region.zones, id: \.self) { id in
                    Button(id.dropFirst(region.name.count + 1).replacingOccurrences(of: "_", with: " ")) {
                        choose(id)
                    }
                }
            }
        }
    }
}

// MARK: - Text

/// The place, with the addresses of contacts as suggestions.
struct EventLocationField: View {
    @Bindable var model: EventEditorModel

    @State private var places = EventPlaces()
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Location", text: $model.draft.location, prompt: Text("Add a location"))
                .textInputSuggestions {
                    ForEach(places.matching(model.draft.location)) { place in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: place.name)
                            Text(verbatim: place.address).font(.caption).foregroundStyle(.secondary)
                        }
                        .textInputCompletion(place.address)
                    }
                }
                .focused($isFocused)
                .disabled(!model.canEditInvitation)
            EventLinks(text: model.draft.location)
        }
        .onChange(of: isFocused) { _, isFocused in
            if isFocused { Task { await places.load(from: model.services.store) } }
        }
    }
}

struct EventNotesField: View {
    @Bindable var model: EventEditorModel
    var minimumHeight: CGFloat = 60

    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            TextEditor(text: $model.draft.notes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: minimumHeight, maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .padding(theme.metrics.spacing.tight)
                .background(.quinary, in: .rect(cornerRadius: theme.metrics.radius.small))
                .overlay(alignment: .topLeading) {
                    if model.draft.notes.isEmpty {
                        Text("Add a description")
                            .foregroundStyle(.secondary)
                            .padding(theme.metrics.spacing.tight)
                            .padding(.horizontal, theme.metrics.spacing.tight)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .disabled(!model.canEdit)
                .accessibilityLabel(Text("Description"))
            if model.isWaitingForSummary {
                HStack(spacing: theme.metrics.spacing.tight) {
                    ProgressView().controlSize(.small)
                    Text("Asking the server for a title and a description…")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            EventLinks(text: model.draft.notes)
        }
    }
}

/// The links of a text that is being edited, to open them.
struct EventLinks: View {
    let text: String

    var body: some View {
        let links = EventEditorText.links(in: text).map(\.url)
        ForEach(Array(links.prefix(3).enumerated()), id: \.offset) { _, url in
            Link(destination: url) {
                Text(verbatim: url.absoluteString).lineLimit(1).truncationMode(.middle)
            }
            .font(.caption)
            .accessibilityLabel(Text("Open \(url.absoluteString)"))
        }
    }
}

// MARK: - Properties

/// One of a fixed set of values. A value from elsewhere stays, and is shown as it is written.
struct EventKeywordField: View {
    let title: String
    let choices: [(value: String, title: String)]
    @Binding var value: String?

    var body: some View {
        Picker(title, selection: $value) {
            ForEach(choices, id: \.value) { choice in
                Text(verbatim: choice.title).tag(tag(choice.value))
            }
            if let value, !choices.contains(where: { $0.value == value }) {
                Text(verbatim: value.capitalized).tag(Optional(value))
            }
        }
    }

    /// Nothing written means the first one.
    private func tag(_ choice: String) -> String? {
        value == nil && choice == choices.first?.value ? nil : choice
    }
}

struct EventCategoriesField: View {
    let model: EventEditorModel

    @State private var new = ""
    @Environment(\.ncTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if !model.draft.categories.isEmpty {
                ContactChipFlow(items: model.draft.categories) { name in
                    NCChip(
                        name, onRemove: model.canEdit ? { model.draft.categories.removeAll { $0 == name } } : nil)
                }
            }
            if model.canEdit {
                HStack {
                    TextField("New category", text: $new, prompt: Text("Add a category"))
                        .onSubmit { add(new) }
                    Menu("Choose") {
                        ForEach(EventEditorText.categories.filter { !model.draft.categories.contains($0) }, id: \.self)
                        {
                            name in
                            Button(name) { add(name) }
                        }
                    }
                    .fixedSize()
                    .accessibilityLabel(Text("Choose a category"))
                }
            }
        }
    }

    private func add(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if !model.draft.categories.contains(name) { model.draft.categories.append(name) }
        new = ""
    }
}

/// The event's own colour. iCalendar knows colours by their CSS names, so any other one becomes the
/// closest of those.
struct EventColorField: View {
    let model: EventEditorModel

    @Environment(\.ncTheme) private var theme

    private static let columns = [GridItem(.adaptive(minimum: 24), spacing: 6)]

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 6) {
                swatch(nil, title: String(localized: "Color of the calendar"), color: model.calendar?.info.color)
                ForEach(EventEditorText.colors, id: \.name) { color in
                    swatch(color.name, title: color.title, color: CSSColorNames.color(color.name))
                }
                if let own = model.draft.color, !EventEditorText.colors.contains(where: { $0.name == own }) {
                    swatch(own, title: own, color: CSSColorNames.color(own))
                }
            }
            if model.canEdit {
                ColorPicker("Other color", selection: other, supportsOpacity: false)
                    .font(.caption)
            }
        }
        .disabled(!model.canEdit)
    }

    private func swatch(_ name: String?, title: String, color: NCRGB?) -> some View {
        let isSelected = model.draft.color == name
        let fill = color ?? NCRGB(red: 0.5, green: 0.5, blue: 0.5)
        return Button {
            model.draft.color = name
        } label: {
            Circle()
                .fill(Color(red: fill.red, green: fill.green, blue: fill.blue))
                .frame(width: 20, height: 20)
                .overlay {
                    Group {
                        if isSelected {
                            MailSymbol.checkmark.view(size: .small, label: .decorative)
                        } else if name == nil {
                            // The calendar's own one is told apart by more than its place.
                            MailSymbol.calendar.view(size: .small, label: .decorative).scaleEffect(0.8)
                        }
                    }
                    .foregroundStyle(NCContrast.preferredForeground(on: fill) == NCRGB.white ? .white : .black)
                }
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var other: Binding<Color> {
        Binding {
            let color = model.draft.color.flatMap(CSSColorNames.color) ?? model.calendar?.info.color
            return color.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? .gray
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            model.draft.color = CSSColorNames.closest(
                to: NCRGB(red: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent))
        }
    }
}
