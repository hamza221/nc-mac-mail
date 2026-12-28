// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The faults web Contacts repairs when a contact is opened. Pure: each gives back the repaired
/// card and what it changed, and a card without the fault comes back as it was. Nothing here
/// saves; the view offers it.
public enum VCardRepair {
    public enum Change: Sendable, Hashable {
        /// The card had no name to show; it is now this.
        case addedName(String)
        /// A line of this property said a type twice.
        case removedRepeatedTypes(property: String)
        /// `GENDER;TYPE=F:` became `GENDER:F`.
        case movedGenderFromType(code: String)
    }

    /// Every repair, in one go.
    public static func all(_ card: VCard) -> (card: VCard, changes: [Change]) {
        var result = card
        var changes: [Change] = []
        for repair in [gender, repeatedTypes, missingName] {
            let step = repair(result)
            result = step.card
            changes += step.changes
        }
        return (result, changes)
    }

    /// First and last name as on the web; then organisation, nickname and address, as the server
    /// itself does for a card without `FN`. A card with none of them is left alone.
    @Sendable public static func missingName(_ card: VCard) -> (card: VCard, changes: [Change]) {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard trim(card.formattedName ?? "").isEmpty else { return (card, []) }
        let name = [card.name?.given, card.name?.family].compactMap { $0 }.map(trim).filter { !$0.isEmpty }
            .joined(separator: " ")
        let candidates: [String?] = [name, card.organization.first, card.nicknames.first, card.emails.first?.value]
        guard let found = candidates.lazy.compactMap({ $0 }).map(trim).first(where: { !$0.isEmpty }) else {
            return (card, [])
        }
        var card = card
        card.setText(found, for: "FN")
        return (card, [.addedName(found)])
    }

    @Sendable public static func repeatedTypes(_ card: VCard) -> (card: VCard, changes: [Change]) {
        var card = card
        var changes: [Change] = []
        for index in card.properties.indices {
            let types = card.properties[index].typeValues
            var seen: Set<String> = []
            let unique = types.filter { seen.insert($0.uppercased()).inserted }
            guard unique.count != types.count else { continue }
            card.properties[index].replaceTypeValues(unique)
            changes.append(.removedRepeatedTypes(property: card.properties[index].name.uppercased()))
        }
        return (card, changes)
    }

    /// Only a type that is a gender code: any other is not a gender, and is left.
    @Sendable public static func gender(_ card: VCard) -> (card: VCard, changes: [Change]) {
        guard let types = card.property("GENDER")?.types.values,
            let code = types.first(where: { type in ContactChoice.genders.contains { $0.id == type } })
        else { return (card, []) }
        var card = card
        let identity = card.gender?.identity ?? ""
        card.gender = VCardGender(code: code, identity: identity)
        return (card, [.movedGenderFromType(code: code)])
    }
}
