// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

public import Foundation

/// Reads jCard (RFC 7095): one `["vcard", […]]`, or a list of them.
public enum JCardReader {
    public static func read(
        _ data: Data, maximumBytes: Int = VCardFileContents.maximumBytes
    ) throws(VCardFileError) -> VCardFileContents {
        guard data.count <= maximumBytes else { throw .tooLarge(maximumBytes: maximumBytes) }
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw .unreadable }
        let found: [Any]
        if isCard(top) {
            found = [top]
        } else {
            guard top.isEmpty || top.contains(where: isCard) else { throw .unreadable }
            found = top
        }
        let cards = found.compactMap(card)
        return VCardFileContents(cards: cards, skippedCount: found.count - cards.count)
    }

    private static func isCard(_ value: Any) -> Bool {
        ((value as? [Any])?.first as? String)?.lowercased() == "vcard"
    }

    private static func card(_ value: Any) -> VCard? {
        guard isCard(value), let parts = value as? [Any], parts.count >= 2, let list = parts[1] as? [Any] else {
            return nil
        }
        var properties: [TypedCardProperty] = []
        for entry in list {
            guard let property = property(entry) else { return nil }
            properties.append(property)
        }
        return TypedCardProperty.card(properties)
    }

    /// `["tel", {"type": ["work", "cell"]}, "text", "+49 30 1"]`
    private static func property(_ value: Any) -> TypedCardProperty? {
        guard let parts = value as? [Any], parts.count >= 4, let name = parts[0] as? String,
            let parameters = parts[1] as? [String: Any], let type = parts[2] as? String
        else { return nil }
        var property = TypedCardProperty(name: name, type: type.lowercased(), values: [])
        for value in parts.dropFirst(3) {
            if let components = value as? [Any] {
                property.values.append(.structured(components.map { ($0 as? [Any] ?? [$0]).map(text) }))
            } else {
                property.values.append(.single(text(value)))
            }
        }
        // Sorted, because a JSON object has no order and the same file should give the same card.
        for (name, value) in parameters.sorted(by: { $0.key < $1.key }) {
            let values = (value as? [Any] ?? [value]).map(text)
            if name.lowercased() == "group" {
                property.group = values.first
            } else {
                property.parameters.append(DirectoryParameter(name: name, values: values))
            }
        }
        return property
    }

    private static func text(_ value: Any) -> String {
        switch value {
        case let text as String: text
        case let number as NSNumber:
            CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        default: ""
        }
    }
}
