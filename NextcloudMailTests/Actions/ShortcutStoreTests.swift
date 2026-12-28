// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NextcloudUI
import SwiftUI
import Testing

@testable import NextcloudMail

/// The user's own shortcuts: what is kept, and what is refused.
@Suite("Custom shortcuts")
@MainActor
struct ShortcutStoreTests {
    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "shortcuts-\(UUID().uuidString)"))
    }

    @Test("a chosen key, a removed key and a named key survive a relaunch")
    func choicesPersist() {
        let store = ShortcutStore(defaults: defaults)
        let colon = NCKeyboardShortcut(":", modifiers: [.command, .shift])
        let backspace = NCKeyboardShortcut(.delete, modifiers: [.command])
        #expect(store.set(colon, for: .triage(.archive)) == nil)
        #expect(store.set(backspace, for: .triage(.junk)) == nil)
        store.clear(.triage(.star))

        let relaunched = ShortcutStore(defaults: defaults)
        #expect(relaunched.shortcut(for: .triage(.archive)) == colon)
        #expect(relaunched.shortcut(for: .triage(.junk)) == backspace)
        #expect(relaunched.shortcut(for: .triage(.star)) == nil)
        #expect(relaunched.shortcut(for: .triage(.unread)) == TriageAction.unread.defaultShortcut)

        relaunched.resetAll()
        #expect(ShortcutStore(defaults: defaults).shortcut(for: .triage(.star)) == TriageAction.star.defaultShortcut)
    }

    @Test("two commands never share a key, and a removed key is free again")
    func keysAreUnique() {
        let store = ShortcutStore(defaults: defaults)
        let archiveKey = NCKeyboardShortcut("a", modifiers: [])
        #expect(store.set(archiveKey, for: .triage(.move)) == .taken(by: TriageAction.archive.title))
        #expect(store.shortcut(for: .triage(.move)) == nil)

        store.clear(.triage(.archive))
        #expect(store.set(archiveKey, for: .triage(.move)) == nil)
        // Archive's default now belongs to Move.
        #expect(store.reset(.triage(.archive)) == .taken(by: TriageAction.move.title))

        #expect(store.reset(.triage(.move)) == nil)
        #expect(store.reset(.triage(.archive)) == nil)
        #expect(store.shortcut(for: .triage(.archive)) == archiveKey)
        #expect(store.hasCustomizations == false)
    }

    @Test("a default that arrives later does not take a key the user chose")
    func theUsersChoiceBeatsANewDefault() {
        // What an update leaves behind when it gives Archive the key Move was given before.
        defaults.set(["move": "0:a"], forKey: ShortcutStore.defaultsKey)
        let store = ShortcutStore(defaults: defaults)
        #expect(store.shortcut(for: .triage(.move)) == NCKeyboardShortcut("a", modifiers: []))
        #expect(store.shortcut(for: .triage(.archive)) == nil)
    }

    @Test("keys that belong to typing, the list or macOS are refused")
    func protectedKeysAreRefused() {
        let store = ShortcutStore(defaults: defaults)
        #expect(store.set(NCKeyboardShortcut("q"), for: .triage(.move)) == .reserved)
        #expect(
            store.set(NCKeyboardShortcut("k", modifiers: [.shift]), for: .composer(.send)) == .needsCommandOrControl)
        #expect(store.set(NCKeyboardShortcut(.downArrow, modifiers: []), for: .triage(.move)) == .needsCommandOrControl)
        #expect(store.set(NCKeyboardShortcut("\u{F704}", modifiers: []), for: .triage(.move)) == .unsupportedKey)
        #expect(store.set(NCKeyboardShortcut(.escape), for: .triage(.move)) == .unsupportedKey)
        #expect(store.set(NCKeyboardShortcut("k", modifiers: [.shift]), for: .triage(.move)) == nil)
    }

    @Test("a calendar letter can be reused in mail but not by a command available in both")
    func calendarKeys() throws {
        let store = ShortcutStore(defaults: defaults)
        let week = try #require(CalendarCommand.week.shortcut)
        let taken = ShortcutRejection.taken(by: CalendarCommand.week.title(in: nil))
        #expect(store.set(week, for: .triage(.search)) == taken)
        #expect(store.set(week, for: .toggleSidebar) == taken)
        #expect(store.set(week, for: .triage(.move)) == nil)
        #expect(store.set(CalendarCommand.toggleShortcut, for: .triage(.move)) == .reserved)

        defaults.set(["search": "0:w"], forKey: ShortcutStore.defaultsKey)
        let upgraded = ShortcutStore(defaults: defaults)
        #expect(upgraded.shortcut(for: .triage(.search)) == TriageAction.search.defaultShortcut)
    }

    @Test("the defaults obey the rules the user's keys do")
    func defaultsAreValid() {
        let store = ShortcutStore(defaults: defaults)
        for command in ShortcutCommand.all {
            #expect(store.reset(command) == nil, "\(command.title)")
        }
        #expect(Set(ShortcutCommand.all.map(\.id)).count == ShortcutCommand.all.count)
    }

    @Test(
        "a key press is read as the menu bar will match it",
        arguments: [
            (UInt16(51), "\u{7F}", NSEvent.ModifierFlags().rawValue, NCKeyboardShortcut(.delete, modifiers: [])),
            (
                123, "\u{F702}", NSEvent.ModifierFlags([.function, .numericPad]).rawValue,
                NCKeyboardShortcut(.leftArrow, modifiers: [])
            ),
            (36, "\r", NSEvent.ModifierFlags.command.rawValue, NCKeyboardShortcut(.return)),
            (53, "\u{1B}", 0, NCKeyboardShortcut(.escape, modifiers: [])),
        ])
    func eventsBecomeShortcuts(
        _ keyCode: UInt16, _ characters: String, _ flags: UInt, _ expected: NCKeyboardShortcut
    ) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .init(rawValue: flags), timestamp: 0, windowNumber: 0,
                context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        #expect(NCKeyboardShortcut(event: event) == expected)
    }

    @Test("a press is recorded from the settings window, and left alone in any other")
    func recordingStaysInItsWindow() throws {
        let settings = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        let composer = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        let store = ShortcutStore(defaults: defaults)
        let recorder = ShortcutRecorder()
        defer { recorder.stop() }

        recorder.start(.triage(.star), in: settings) { store.set($0, for: .triage(.star)) }
        #expect(recorder.handle(try press("w", in: composer)) != nil)
        #expect(recorder.command == nil)
        #expect(store.isCustomized(.triage(.star)) == false)

        recorder.start(.triage(.star), in: settings) { store.set($0, for: .triage(.star)) }
        #expect(recorder.handle(try press("a", in: settings)) == nil)
        // Refused, and still recording.
        #expect(recorder.rejection(for: .triage(.star)) == .taken(by: TriageAction.archive.title))
        #expect(recorder.command == .triage(.star))
        #expect(recorder.handle(try press("w", in: settings)) == nil)
        #expect(recorder.command == nil)
        #expect(store.shortcut(for: .triage(.star)) == NCKeyboardShortcut("w", modifiers: []))
    }

    private func press(_ key: String, in window: NSWindow) throws -> NSEvent {
        let keyCode: UInt16 = key == "a" ? 0 : 13
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false,
                keyCode: keyCode))
    }
}
