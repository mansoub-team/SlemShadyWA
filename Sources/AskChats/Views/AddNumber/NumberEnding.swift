import AskChatsCore

/// A number shown by its last four digits only: all that is needed to tell numbers apart before one is added.
enum NumberEnding {
    static func digits(_ account: AccountID) -> String { String(account.rawValue.suffix(4)) }

    /// Wrapped in a left-to-right isolate so the dots stay in front inside right-to-left text.
    static func text(_ account: AccountID) -> String {
        "\u{2066}" + Strings.AddNumber.ending(digits(account)) + "\u{2069}"
    }

    /// What VoiceOver reads instead of the dots.
    static func spoken(_ account: AccountID) -> String { Strings.AddNumber.spoken(digits(account)) }
}
