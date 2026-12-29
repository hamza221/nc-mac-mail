// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import NextcloudMail

/// The group actions as a person starts them, in the real columns, off every display.
@Suite("Contact groups: in the window", .serialized)
@MainActor
struct ContactGroupsHostedTests {
    private func views<View: NSView>(_ type: View.Type, in window: NSWindow) -> [View] {
        func all(_ view: NSView) -> [View] { ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return window.contentView.map(all) ?? []
    }

    private func sheet(_ host: ShellHost) async throws -> NSWindow {
        #expect(await waitUntil { host.window.attachedSheet != nil })
        try await host.settle(.milliseconds(500))
        return try #require(host.window.attachedSheet)
    }

    private func type(_ text: String, in window: NSWindow) async throws {
        let field = try #require(views(NSTextField.self, in: window).first { $0.isEditable })
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        try await Task.sleep(for: .milliseconds(200))
    }

    private func press(_ key: String, _ code: UInt16, in window: NSWindow) throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        window.performKeyEquivalent(with: event)
    }

    /// The first group's menu, which is Dragonfly's: Sookie and Michel.
    private func choose(_ title: String, _ host: ShellHost) throws {
        let menu = try host.menu(with: "Add contacts")
        let index = menu.indexOfItem(withTitle: title)
        try #require(index >= 0, "\(title) is not in \(menu.items.map(\.title))")
        #expect(menu.items[index].isEnabled)
        menu.performActionForItem(at: index)
    }

    @Test func theMenuRenamesTheGroupItIsOn() async throws {
        let f = try await ContactGroupsFixture()
        let host = try await f.host(.group("Dragonfly"))
        defer { host.close() }
        try choose("Rename…", host)
        let sheet = try await sheet(host)
        try await type("The Inn", in: sheet)
        try press("\r", 36, in: sheet)
        #expect(await waitUntil { host.window.attachedSheet == nil })
        #expect(await waitUntil { f.model.members(of: "The Inn").count == 2 })
        #expect(
            await waitUntil {
                host.session.navigation.selection == .contacts(sessionId: f.sessionId, scope: .group("The Inn"))
            })
    }

    @Test(arguments: ["Cancel", "Delete group"])
    func deletingAGroupAsksAndKeepsTheContacts(answer: String) async throws {
        let f = try await ContactGroupsFixture()
        let host = try await f.host(.group("Dragonfly"))
        defer { host.close() }
        try choose("Delete…", host)
        let question = try await sheet(host)
        #expect(
            views(NSTextField.self, in: question).map(\.stringValue)
                .contains("The contacts stay. Only the group is removed from them."))
        try #require(views(NSButton.self, in: question).first { $0.title == answer }).performClick(nil)
        #expect(await waitUntil { host.window.attachedSheet == nil })
        if answer == "Cancel" {
            #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).isEmpty)
        } else {
            #expect(await waitUntil { f.model.members(of: "Dragonfly").isEmpty })
            #expect(host.session.navigation.selection == .contacts(sessionId: f.sessionId, scope: .all))
        }
        #expect(f.model.counts.all == 11)
    }

    /// The dialog has cleared its state by the time the button's task runs.
    @Test func theListsQuestionDeletesWhatItAskedAbout() async throws {
        let f = try await ContactGroupsFixture()
        let host = try await f.host()
        defer { host.close() }
        let luke = try #require(f.model.entries.first { $0.formattedName == "Luke Danes" })
        f.browser.requestDelete([luke.record], leftOut: 2)
        let question = try await sheet(host)
        #expect(
            views(NSTextField.self, in: question).contains {
                $0.stringValue.hasSuffix("2 read-only contacts are left out.")
            })
        try #require(views(NSButton.self, in: question).first { $0.title == "Delete" }).performClick(nil)
        #expect(await waitUntil { f.model.counts.all == 10 })
    }

    @Test func aNewGroupWaitsForANameAndSomebody() async throws {
        let f = try await ContactGroupsFixture()
        let host = try ShellHost(f.mirror, size: CGSize(width: 460, height: 520), takesClicks: true) { _ in
            AnyView(ContactGroupPeopleSheet(model: f.model, group: nil).environment(f.browser))
        }
        defer { host.close() }
        try await f.loaded()
        try await host.settle(.seconds(1))
        try await type("Town", in: host.window)
        try press("\r", 36, in: host.window)
        try await host.settle()
        #expect(try await f.queue.pendingDAVWrites(loginId: f.loginId).isEmpty)
        // Everybody but the two read-only ones, Brian first. His box is at the start of the row.
        let table = try #require(host.views(NSTableView.self).first)
        #expect(table.numberOfRows == 9)
        let row = table.convert(table.rect(ofRow: 0), to: nil)
        try await host.click(NSPoint(x: row.minX + 13, y: row.midY))
        try await host.settle()
        try press("\r", 36, in: host.window)
        #expect(await waitUntil { f.model.members(of: "Town").count == 1 })
    }

    /// SwiftUI delivers a drop of an undeclared type as an empty list, with a line in the log.
    @Test(arguments: ["contact-drag", "message-drag", "calendar-task-drag"])
    func whatTheAppDragsIsDeclared(name: String) {
        #expect(UTType("com.nextcloud.mail.\(name)")?.isDeclared == true)
    }

    @Test func contactsDroppedOnAGroupJoinIt() async throws {
        let f = try await ContactGroupsFixture()
        let host = try await f.host()
        defer { host.close() }
        let payload = ContactDragPayload(contactIds: f.ids("Luke Danes", "Kirk Gleason", "Gil"), sessionId: f.sessionId)
        let pasteboard = NSPasteboard(name: .init("ws64-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(try JSONEncoder().encode(payload), forType: .init("com.nextcloud.mail.contact-drag"))
        pasteboard.writeObjects([item])

        // The rows of the sidebar: the heading, All, Favorites, two books, and the first group.
        let table = try #require(host.views(NSTableView.self).min { $0.frame.width < $1.frame.width })
        let row = 5
        try #require(table.numberOfRows > row)
        let place = table.convert(table.rect(ofRow: row), to: nil)
        let drag = FakeDrag(pasteboard, at: NSPoint(x: place.midX, y: place.midY), in: host.window)
        // Each group row has a destination of its own; Dragonfly is the first group.
        let targets = host.views(NSView.self).filter {
            $0.registeredDraggedTypes.contains(.init("public.data")) && !($0 is NSTableView)
        }
        #expect(targets.count == 3)
        let target = try #require(targets.first { $0.convert($0.bounds, to: nil).contains(drag.draggingLocation) })
        #expect(target.draggingEntered(drag) != [])
        _ = target.draggingUpdated(drag)
        #expect(target.prepareForDragOperation(drag))
        #expect(target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        #expect(await waitUntil { f.model.members(of: "Dragonfly").count == 4 })
        #expect(f.browser.groupWork.notice?.text == "1 read-only contact was left out.")
    }
}

/// A drag that is over a window without a mouse.
private final class FakeDrag: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    weak var draggingDestinationWindow: NSWindow?

    init(_ pasteboard: NSPasteboard, at location: NSPoint, in window: NSWindow) {
        draggingPasteboard = pasteboard
        draggingLocation = location
        draggingDestinationWindow = window
    }

    let draggingSourceOperationMask: NSDragOperation = [.copy, .move, .generic]
    var draggedImageLocation: NSPoint { draggingLocation }
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 64
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
