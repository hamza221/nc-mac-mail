// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import Observation
import SwiftUI

/// The group action under way, and what is left to say about the last one. The sidebar shows both
/// beside the groups, where the action was started.
@MainActor
@Observable
final class ContactGroupWork {
    struct Progress: Equatable {
        let sessionId: String
        let title: String
        let total: Int
        var done = 0
        /// Most actions are over before anybody could read about them.
        var isShown = false
    }

    struct Notice: Equatable {
        let sessionId: String
        let text: String
    }

    fileprivate(set) var progress: Progress?
    var notice: Notice?

    /// One at a time: two could be about the same group, and the second would miss whom the first
    /// has yet to reach.
    var isBusy: Bool { progress != nil }

    fileprivate func say(_ sentences: [String], sessionId: String) {
        guard !sentences.isEmpty else { return }
        let text = sentences.joined(separator: " ")
        notice = Notice(sessionId: sessionId, text: text)
        AccessibilityNotification.Announcement(text).post()
    }
}

extension ContactsBrowser {
    /// New people for a group, which this creates when there is none of that name.
    func addToGroups(_ names: [String], contactIds: [Int64], sessionId: String, leftOut: Int = 0) async {
        let title =
            names.count == 1
            ? String(localized: "Adding to “\(names[0])”") : String(localized: "Adding to \(names.count) groups")
        await changeGroups(.add(names), of: contactIds, sessionId: sessionId, title: title, leftOut: leftOut)
    }

    /// What is dropped on a group. Nobody was asked about read-only contacts, so this says how many
    /// it left out.
    func canDrop(_ payload: ContactDragPayload, sessionId: String) -> Bool {
        payload.sessionId == sessionId && !payload.contactIds.isEmpty && !groupWork.isBusy
    }

    func drop(_ payloads: [ContactDragPayload], on group: String, sessionId: String) async {
        let model = login(sessionId)
        let ids = Set(payloads.filter { canDrop($0, sessionId: sessionId) }.flatMap(\.contactIds))
        let dropped = model.entries.filter { ids.contains($0.id) && !$0.categories.contains(group) }
        let split = ContactsByRight(dropped, books: model.books)
        guard !dropped.isEmpty else { return }
        await addToGroups(
            [group], contactIds: split.writable.map(\.id), sessionId: sessionId, leftOut: split.readOnly.count)
    }

    /// Renames a group, or joins it to the one that has the name already. A selected group stays
    /// selected under its new name.
    func renameGroup(_ name: String, to other: String, sessionId: String, navigation: NavigationState) async {
        let changed = await changeGroups(
            .rename(name, to: other), of: changeableMembers(name, sessionId), sessionId: sessionId,
            title: String(localized: "Renaming “\(name)”"))
        if changed > 0, navigation.selection == .contacts(sessionId: sessionId, scope: .group(name)) {
            navigation.select(.contacts(sessionId: sessionId, scope: .group(other)))
        }
    }

    /// Takes the group off its members. The contacts stay.
    func removeGroup(_ name: String, sessionId: String, navigation: NavigationState) async {
        let model = login(sessionId)
        let staysForSome = !ContactsByRight(model.members(of: name), books: model.books).readOnly.isEmpty
        let changed = await changeGroups(
            .remove(name), of: changeableMembers(name, sessionId), sessionId: sessionId,
            title: String(localized: "Deleting “\(name)”"))
        if changed > 0, !staysForSome,
            navigation.selection == .contacts(sessionId: sessionId, scope: .group(name))
        {
            navigation.select(.contacts(sessionId: sessionId, scope: .all))
        }
    }

    private func changeableMembers(_ group: String, _ sessionId: String) -> [Int64] {
        let model = login(sessionId)
        return ContactsByRight(model.members(of: group), books: model.books).writable.map(\.id)
    }

    /// - Returns: how many contacts were changed.
    @discardableResult
    private func changeGroups(
        _ change: ContactGroupChange, of contactIds: [Int64], sessionId: String, title: String, leftOut: Int = 0
    ) async -> Int {
        let work = groupWork
        guard !work.isBusy else { return 0 }
        work.notice = nil
        work.progress = .init(sessionId: sessionId, title: title, total: contactIds.count)
        let reveal = Task {
            try await Task.sleep(for: .milliseconds(300))
            work.progress?.isShown = true
        }
        defer {
            reveal.cancel()
            work.progress = nil
        }
        var sentences: [String] = []
        if leftOut > 0 {
            sentences.append(ContactGroupWording.leftOut(leftOut))
        }
        defer { work.say(sentences, sessionId: sessionId) }
        guard let actions = actions(sessionId: sessionId) else {
            sentences.append(String(localized: "Sign in to this account to edit contacts."))
            return 0
        }
        do {
            let model = login(sessionId)
            let result = try await model.updatingOnce {
                try await actions.changeGroups(
                    change, of: contactIds, in: ContactsByRight.writableBooks(model.books)
                ) { work.progress?.done = $0 }
            }
            if result.failed > 0 {
                sentences.append(ContactGroupWording.failed(result.failed))
            }
            return result.changed
        } catch {
            sentences.append(String(localized: "Sign in to this account to edit contacts."))
            return 0
        }
    }
}

extension ContactsLoginModel {
    func members(of group: String) -> [ContactEntry] {
        entries.filter { !$0.record.isGroup && $0.categories.contains(group) }
    }
}
