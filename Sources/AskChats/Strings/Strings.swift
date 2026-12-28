import Foundation

/// All interface text, kept together so Arabic can be added later.
enum Strings {
    static let locale = Locale(identifier: "en_US")

    enum App {
        static let name = "AskChats"
        static let demoBadge = "Demo data"
        static let demoHelp = "Invented chats. Nothing on this Mac is read or changed."
        static let demoRefusal = "Demo mode: nothing on this Mac is opened or changed."
        static let refresh = "Refresh"
        static let refreshHelp = "Look for WhatsApp on this Mac again"
        static let syncHelp = "Sync the selected number"
        static let ok = "OK"
        static let cancel = "Cancel"
        static let done = "Done"
        static let errorTitle = "Something went wrong"
        static let openFailedTitle = "AskChats could not open its archive"
    }

    enum Sidebar {
        static let numbers = "Numbers"
        static let looking = "Looking…"
        static let noNumbers = "No numbers yet"
        static let unknownNumber = "Number not known yet"
        static let rename = "Rename…"
        static let renameTitle = "Name this number"
        static let renamePlaceholder = "Shop, Support, Personal…"
        static let save = "Save"
    }

    enum Time {
        static let today = "Today"
        static let yesterday = "Yesterday"
        static let todayInSentence = "today"
        static let yesterdayInSentence = "yesterday"
        static func daysAgo(_ days: Int) -> String { "\(days) days ago" }
    }

    enum Empty {
        static let archiveTitle = "Nothing archived yet"
        static let archiveHelp = "Add a number and sync it. Its chats will show here."
        static let noWhatsAppTitle = "No WhatsApp found"
        static let noWhatsAppHelp = "Sign in at web.whatsapp.com in your browser, or in the WhatsApp Mac app, then press Refresh."
        static let chooseChatTitle = "Choose a chat"
        static let chooseChatHelp = "Archived messages can be read here, even if the number is gone."
        static let numberNotArchivedTitle = "Not synced yet"
        static let numberNotArchivedHelp = "Press Sync Now to read its chats here."
        static let numberNeedsSetupHelp = "Finish the one step it needs, then sync to read its chats here."
        static let noResultsTitle = "No results"
        static func noResultsHelp(_ query: String) -> String { "Nothing matches “\(query)”." }
    }
}
