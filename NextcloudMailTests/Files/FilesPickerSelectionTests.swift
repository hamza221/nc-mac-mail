// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailSync
import Testing

@testable import NextcloudMail

/// What can be selected to browse is not what can be attached.
@MainActor
@Suite("Files picker selection")
struct FilesPickerSelectionTests {
    private let folder = FilesEntry(path: "/Docs", name: "Docs", isFolder: true)
    private let pdf = FilesEntry(path: "/a.pdf", name: "a.pdf", isFolder: false, mime: "application/pdf")
    private let png = FilesEntry(path: "/b.png", name: "b.png", isFolder: false, mime: "image/png")
    private var entries: [FilesEntry] { [folder, pdf, png] }

    @Test func aFolderIsSelectableButNeverAttachedInFileMode() {
        let mode = FilesPicker.Mode.files()
        #expect(mode.isSelectable(folder, filter: .all))
        #expect(mode.choice(from: entries, selection: ["/Docs"], filter: .all).isEmpty)
        #expect(!mode.leavesOutFolders(entries, selection: ["/Docs"], filter: .all))
    }

    @Test func aMixedSelectionAttachesItsFilesAndSaysTheFolderIsLeftOut() {
        let mode = FilesPicker.Mode.files()
        let selection: Set = ["/Docs", "/a.pdf", "/b.png"]
        #expect(mode.choice(from: entries, selection: selection, filter: .all) == [pdf, png])
        #expect(mode.choice(from: entries, selection: selection, filter: .images) == [png])
        #expect(mode.leavesOutFolders(entries, selection: selection, filter: .all))
    }

    @Test func folderModeChoosesOnlyFolders() {
        let mode = FilesPicker.Mode.folder
        #expect(!mode.isSelectable(pdf, filter: .all))
        #expect(mode.choice(from: entries, selection: ["/Docs", "/a.pdf"], filter: .all) == [folder])
        #expect(!mode.leavesOutFolders(entries, selection: ["/Docs"], filter: .all))
    }

    @Test func onlyASingleSelectedFolderOpens() {
        #expect(FilesPicker.Mode.openableFolder(in: entries, selection: ["/Docs"]) == folder)
        #expect(FilesPicker.Mode.openableFolder(in: entries, selection: ["/a.pdf"]) == nil)
        #expect(FilesPicker.Mode.openableFolder(in: entries, selection: ["/Docs", "/a.pdf"]) == nil)
    }
}
