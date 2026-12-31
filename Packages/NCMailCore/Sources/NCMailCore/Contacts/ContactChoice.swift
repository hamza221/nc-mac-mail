// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

/// One entry of a menu web Contacts offers, from `src/models/rfcProps.js` of `nextcloud/contacts`
/// at `2721dee`. Data, not text for the screen: ``name`` is the web's English string.
public struct ContactChoice: Sendable, Hashable, Identifiable {
    /// What the card gets: `WORK,CELL`, `F`, `SPOUSE`.
    public let id: String
    public let name: String
    /// An example of the value, where the web shows one.
    public let placeholder: String?

    init(_ id: String, _ name: String, placeholder: String? = nil) {
        self.id = id
        self.name = name
        self.placeholder = placeholder
    }

    public var types: VCardTypeSet { VCardTypeSet(id) }

    /// The entry for a line's types: the one that says most of them and nothing the line does not.
    /// Nil when there is none; then the types are shown as written. `VOICE` is on most numbers
    /// and only decides when nothing else does, so `HOME,CELL,VOICE` is "Home mobile" (ADR-0261).
    public static func best(for types: VCardTypeSet, in choices: [ContactChoice]) -> ContactChoice? {
        var best: (choice: ContactChoice, score: Int)?
        for choice in choices {
            let offered = choice.types.values
            guard offered.allSatisfy(types.contains) else { continue }
            let score = offered.reduce(0) { $0 + ($1 == "VOICE" ? 1 : 2) }
            if score > best?.score ?? 0 { best = (choice, score) }
        }
        return best?.choice
    }

    public static let genders = [
        ContactChoice("F", "Female"), ContactChoice("M", "Male"), ContactChoice("O", "Other"),
        ContactChoice("N", "None"), ContactChoice("U", "Unknown"),
    ]

    /// "Relationship to you", for ``VCard/relationship``.
    public static let relationships =
        family + [
            ContactChoice("FRIEND", "Friend"), ContactChoice("COLLEAGUE", "Colleague"),
            ContactChoice("MANAGER", "Line manager"), ContactChoice("ASSISTANT", "Assistant"),
        ]

    private static let family = [
        ContactChoice("SPOUSE", "Spouse"), ContactChoice("CHILD", "Child"), ContactChoice("MOTHER", "Mother"),
        ContactChoice("FATHER", "Father"), ContactChoice("PARENT", "Parent"), ContactChoice("BROTHER", "Brother"),
        ContactChoice("SISTER", "Sister"), ContactChoice("RELATIVE", "Relative"),
    ]

    private static let places = [
        ContactChoice("HOME", "Home"), ContactChoice("WORK", "Work"), ContactChoice("OTHER", "Other"),
    ]

    private static let phones = [
        ContactChoice("HOME,VOICE", "Home"), ContactChoice("HOME", "Home"), ContactChoice("WORK,VOICE", "Work"),
        ContactChoice("WORK", "Work"), ContactChoice("CELL", "Mobile"), ContactChoice("CELL,VOICE", "Mobile"),
        ContactChoice("WORK,CELL", "Work mobile"), ContactChoice("HOME,CELL", "Home mobile"),
        ContactChoice("FAX", "Fax"), ContactChoice("HOME,FAX", "Fax home"), ContactChoice("WORK,FAX", "Fax work"),
        ContactChoice("PAGER", "Pager"), ContactChoice("VOICE", "Voice"), ContactChoice("CAR", "Car"),
        ContactChoice("WORK,PAGER", "Work pager"),
    ]

    private static let messengers = [
        ContactChoice("DISCORD", "Discord"), ContactChoice("IRC", "IRC"), ContactChoice("KAKAOTALK", "KakaoTalk"),
        ContactChoice("KIK", "KiK"), ContactChoice("LINE", "Line"), ContactChoice("MATRIX", "Matrix"),
        ContactChoice("QQ", "QQ"), ContactChoice("SIGNAL", "Signal"), ContactChoice("SIP", "SIP"),
        ContactChoice("TELEGRAM", "Telegram"), ContactChoice("THREEMA", "Threema"),
        ContactChoice("WECHAT", "WeChat"), ContactChoice("WHATSAPP", "WhatsApp"), ContactChoice("XMPP", "XMPP"),
        ContactChoice("ZOOM", "Zoom"),
    ]

    private static let networks = [
        ContactChoice("FACEBOOK", "Facebook", placeholder: "https://facebook.com/…"),
        ContactChoice("GITHUB", "GitHub", placeholder: "https://github.com/…"),
        ContactChoice("INSTAGRAM", "Instagram", placeholder: "https://instagram.com/…"),
        ContactChoice("LINKEDIN", "LinkedIn", placeholder: "https://linkedin.com/…"),
        ContactChoice("XING", "Xing", placeholder: "https://www.xing.com/profile/…"),
        ContactChoice("PINTEREST", "Pinterest", placeholder: "https://pinterest.com/…"),
        ContactChoice("QZONE", "QZone", placeholder: "https://qzone.com/…"),
        ContactChoice("TUMBLR", "Tumblr", placeholder: "https://tumblr.com/…"),
        ContactChoice("TWITTER", "Twitter", placeholder: "https://twitter.com/…"),
        ContactChoice("WECHAT", "WeChat", placeholder: "https://wechat.com/…"),
        ContactChoice("YOUTUBE", "YouTube", placeholder: "https://youtube.com/…"),
        ContactChoice("MASTODON", "Mastodon", placeholder: "https://mastodon.social/…"),
        ContactChoice("DIASPORA", "Diaspora", placeholder: "https://joindiaspora.com/…"),
        ContactChoice(
            "NEXTCLOUD", "Nextcloud", placeholder: "Link to profile page (https://nextcloud.example.com/…)"),
        ContactChoice("OTHER", "Other", placeholder: "https://example.com/…"),
    ]

    private static let relations =
        [
            ContactChoice("CONTACT", "Contact"), ContactChoice("AGENT", "Agent"),
            ContactChoice("EMERGENCY", "Emergency"), ContactChoice("FRIEND", "Friend"),
            ContactChoice("COLLEAGUE", "Colleague"), ContactChoice("COWORKER", "Co-worker"),
            ContactChoice("MANAGER", "Line manager"), ContactChoice("ASSISTANT", "Assistant"),
        ] + family

    fileprivate static func types(of field: VCardField) -> [ContactChoice] {
        switch field {
        case .email, .address, .cloud: places
        case .phone: phones
        case .messenger: messengers
        case .social: networks
        case .related: relations
        case .url, .location, .pronouns, .language: []
        }
    }
}

extension VCardField {
    /// The types web Contacts offers for the field, in its order. Empty where it offers none.
    public var typeChoices: [ContactChoice] { ContactChoice.types(of: self) }

    /// The types of a new line. The web takes `HOME` from an admin setting that no route tells.
    public var defaultTypes: VCardTypeSet {
        switch self {
        case .email, .address, .cloud: "HOME"
        case .phone: "HOME,VOICE"
        case .messenger: "SIGNAL"
        case .social: "FACEBOOK"
        case .related: "CONTACT"
        case .url, .location, .pronouns, .language: []
        }
    }
}
