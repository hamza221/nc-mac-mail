// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// Reads a file of contacts, whichever of the three formats it is in.
///
/// What it is, is read from its first character and not from its name: a file from a mail or a
/// download may be called anything.
public enum VCardFileReader {
    public static func read(
        _ data: Data, maximumBytes: Int = VCardFileContents.maximumBytes,
        maximumCards: Int = VCardFileContents.maximumCards
    ) throws(VCardFileError) -> VCardFileContents {
        let contents = try contents(data, maximumBytes: maximumBytes)
        guard contents.cards.count + contents.skippedCount <= maximumCards else {
            throw .tooManyCards(maximum: maximumCards)
        }
        return contents
    }

    private static func contents(_ data: Data, maximumBytes: Int) throws(VCardFileError) -> VCardFileContents {
        guard data.count <= maximumBytes else { throw .tooLarge(maximumBytes: maximumBytes) }
        let blanks = Data([0x20, 0x09, 0x0A, 0x0D, 0xEF, 0xBB, 0xBF, 0xFE, 0xFF, 0x00])
        switch data.first(where: { !blanks.contains($0) }) {
        case UInt8(ascii: "["): return try JCardReader.read(data, maximumBytes: maximumBytes)
        case UInt8(ascii: "<"): return try XCardReader.read(data, maximumBytes: maximumBytes)
        default: break
        }
        let contents = VCardParser.parseSkipping(text(data))
        // No card and nothing that wanted to be one: not a file of contacts, unless it is empty.
        guard !contents.cards.isEmpty || contents.skippedCount > 0 || data.allSatisfy(blanks.contains) else {
            throw .unreadable
        }
        return contents
    }

    private static func text(_ data: Data) -> String {
        // Address books of older Macs and of Outlook are UTF-16, and say so.
        if data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE]),
            let text = String(data: data, encoding: .utf16)
        {
            return text
        }
        let data = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        return VCardParser.text(Data(data))
    }
}
