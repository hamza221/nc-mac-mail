// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Testing

@testable import NextcloudMail

@Suite("Recipient suggestions: the highlight")
struct RecipientSuggestionSelectionTests {
    private func person(_ name: String) -> RecipientSuggestion {
        let email = "\(name.lowercased())@example.com"
        return RecipientSuggestion(id: email, email: email, label: name, kind: .mail(count: 1))
    }

    @Test func theHighlightFollowsThePersonNotThePosition() {
        var selection = RecipientSuggestionSelection()
        selection.replace(with: [person("Ada"), person("Bob")])
        #expect(selection.highlighted == person("Ada"))
        selection.move(1)
        selection.replace(with: [person("Alan"), person("Ada"), person("Bob")])
        #expect(selection.highlighted == person("Bob"))
    }

    @Test func aPersonWhoLeftTheListIsNotReplacedByAnother() {
        var selection = RecipientSuggestionSelection()
        selection.replace(with: [person("Ada"), person("Bob")])
        selection.replace(with: [person("Bob"), person("Cleo")])
        #expect(selection.highlighted == nil)
        selection.move(1)
        #expect(selection.highlighted == person("Bob"))
    }

    /// Between a keystroke and its results the old list is still on screen.
    @Test func theListOfThePreviousTermHighlightsNobody() {
        var selection = RecipientSuggestionSelection()
        selection.replace(with: [person("Ada")])
        selection.termChanged()
        #expect(selection.highlighted == nil)
        selection.replace(with: [])
        selection.replace(with: [person("Bob")])
        #expect(selection.highlighted == person("Bob"))
    }

    @Test func aListThatGrowsPastTheVisibleOnesDropsTheHighlight() {
        var selection = RecipientSuggestionSelection()
        selection.replace(with: [person("Ada")])
        let others = (0..<RecipientSuggestionSelection.visibleCount).map { person("Other\($0)") }
        selection.replace(with: others + [person("Ada")])
        #expect(selection.highlighted == nil)
        selection.move(-1)
        #expect(selection.highlighted == others.last)
    }
}

@Suite("Recipient chips")
struct RecipientChipTests {
    @Test func anAddressThatIsItsOwnNameIsSpokenOnce() {
        let address = ComposerAddress(email: "sam@work.example", label: "sam@work.example")
        let chip = RecipientChip(address, isExternal: false)
        #expect(chip.spoken == "sam@work.example")
        #expect(chip.removeLabel == "Remove sam@work.example")
    }

    @Test func namesakesShowAndSpeakTheirAddress() {
        let work = ComposerAddress(email: "sam@work.example", label: "Sam")
        let home = ComposerAddress(email: "sam@home.example", label: "Sam")
        let names = RecipientChip.ambiguousNames(in: [work, home, work])
        let chips = [work, home].map { RecipientChip($0, isExternal: false, ambiguousNames: names) }
        #expect(chips.map(\.text) == ["Sam <sam@work.example>", "Sam <sam@home.example>"])
        #expect(chips.map(\.spoken) == ["Sam, sam@work.example", "Sam, sam@home.example"])
        #expect(chips[0].removeLabel != chips[1].removeLabel)
    }

    @Test func oneAddressInTwoFieldsIsNotAmbiguous() {
        let sam = ComposerAddress(email: "sam@work.example", label: "Sam")
        #expect(RecipientChip.ambiguousNames(in: [sam, sam]).isEmpty)
    }

    @Test func anExternalAddressSaysSo() {
        let chip = RecipientChip(ComposerAddress(email: "sam@out.example", label: "Sam"), isExternal: true)
        #expect(chip.flag == .external)
        #expect(chip.text == "Sam")
        #expect(chip.spoken.contains("sam@out.example"))
        #expect(chip.spoken.contains(RecipientChip.Flag.external.text))
        #expect(chip.help.contains(RecipientChip.Flag.external.text))
    }
}

@Suite("Attachment chips")
@MainActor
struct AttachmentChipTests {
    private func item(_ id: Int64, _ kind: String, size: Int64? = 1_000) -> ComposerModel.AttachmentItem {
        ComposerModel.AttachmentItem(id: id, kind: kind, fileName: "notes.txt", size: size, isUploaded: true)
    }

    @Test func theKindTellsSameNamedFilesApart() {
        let items = [item(1, "local"), item(2, "cloud"), item(3, "message")]
        let chips = items.indices.map { DraftAttachmentChip(at: $0, in: items) }
        #expect(Set(chips.map(\.text)).count == 1)
        #expect(Set(chips.map(\.spoken)).count == 3)
        #expect(Set(chips.map(\.removeLabel)).count == 3)
    }

    @Test func thePositionIsSpokenOnlyForTwins() {
        let twins = [item(1, "local"), item(2, "local"), item(3, "local", size: 9_000)]
        let chips = twins.indices.map { DraftAttachmentChip(at: $0, in: twins) }
        #expect(chips[0].spoken.hasSuffix("1 of 3"))
        #expect(chips[1].spoken.hasSuffix("2 of 3"))
        #expect(!chips[2].spoken.contains("3 of 3"))
    }
}
