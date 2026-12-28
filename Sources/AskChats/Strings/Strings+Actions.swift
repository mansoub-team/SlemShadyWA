import AskChatsCore
import Foundation

extension Strings {
    /// What an agent asks for and only the user can agree to.
    enum Question {
        static let sync = "Your agent asked to sync this number"
        static let automatic = "Your agent asked to keep this number up to date automatically"
        static let remove = "Your agent asked to delete archived messages"
        static let syncConfirm = "Sync"
        static let notNow = "Not Now"
        static let keep = "Keep Them"
        static let untouched = "WhatsApp itself is not changed. You can undo this for 30 days."
        static func delete(_ messages: Int) -> String {
            messages == 1 ? "Delete 1 Message" : "Delete \(Status.count(messages)) Messages"
        }
    }

    enum AgentChange {
        static let undo = "Undo"
        static let dismiss = "Dismiss"
        static func text(_ name: String, _ mode: SyncMode) -> String {
            mode == .never
                ? "Your agent turned off syncing for \(name)."
                : "Your agent set \(name) to ask before every sync."
        }
    }

    enum Delete {
        static let title = "Delete chats from the archive"
        static let what = "Delete"
        static let oneChat = "One chat"
        static let beforeDate = "Everything before a date"
        static let chat = "Chat"
        static let chooseChat = "Choose a chat"
        static let date = "Messages before"
        static let counting = "Counting…"
        static let nothing = "Nothing to delete."
        static let confirm = "Delete"
        static let chats = "Chats"
        static let messages = "Messages"
        static let first = "First message"
        static let last = "Last message"
        static let chatsDeleted = "Recently deleted"
        static let noneDeleted = "Nothing deleted in the last 30 days."
        static let restore = "Restore"
        static let aGroup = "A group"
        static let oneChatName = "One chat"
        static let allChats = "All chats"

        static func scope(_ chat: String?, before: Date?) -> String {
            let chat = chat ?? allChats
            return before.map { "\(chat), before \(Formatting.shortDate($0))" } ?? chat
        }

        static func removed(_ messages: Int, until gone: Date) -> String {
            "\(Chat.messageCount(messages)) · can be restored until \(Formatting.shortDate(gone))"
        }
    }

    enum Import {
        static let menu = "Import Chats from Phone…"
        static let settings = "Choose Files…"
        static let settingsHelp = "On the phone, open a chat, choose Export chat and send the file to this Mac."
        static let title = "Import chats from the phone"
        static let panelMessage = "Choose chats exported from WhatsApp: .zip, .txt or folders."
        static let choose = "Choose"
        static let reading = "Reading the exports…"
        static let number = "Number"
        static let chooseNumber = "Choose a number"
        static let anotherNumber = "Another number…"
        static let numberField = "Number with country code"
        static let chat = "Put into"
        static let automaticChat = "Matching chat, or a new one"
        static let owner = "Which one is you?"
        static let chooseOwner = "Choose a name"
        static let wroteNothing = "I wrote nothing in this chat"
        static let dateOrder = "Date order"
        static let remove = "Remove"
        static let start = "Import"
        static let answerAll = "Choose the number and your name for every chat."
        static let finished = "Import finished"
        static let nothing = "Nothing was imported."
        static let problems = "Problems"

        static func order(_ order: ExportDateOrder) -> String {
            switch order {
            case .dayMonthYear: "Day, month, year"
            case .monthDayYear: "Month, day, year"
            case .yearMonthDay: "Year, month, day"
            }
        }

        static func importing(_ done: Int, of total: Int) -> String { "Importing chat \(done + 1) of \(total)…" }
        static func files(present: Int, missing: Int) -> String {
            if present + missing == 0 { return "" }
            return missing == 0 ? "\(Status.count(present)) files" : "\(Status.count(present)) files, \(Status.count(missing)) not in the export"
        }

        static func person(_ name: String, _ messages: Int) -> String { "\(name) (\(Status.count(messages)))" }

        static func dates(_ first: Date?, _ last: Date?) -> String {
            guard let first, let last else { return "" }
            let from = Formatting.shortDate(first), to = Formatting.shortDate(last)
            return from == to ? from : "\(from) to \(to)"
        }

        static func outcome(_ outcome: ImportOutcome) -> String {
            var parts = ["\(Status.count(outcome.added)) added"]
            if outcome.updated > 0 { parts.append("\(Status.count(outcome.updated)) updated") }
            if outcome.alreadySynced > 0 { parts.append("\(Status.count(outcome.alreadySynced)) already synced") }
            parts.append("\(Status.count(outcome.filesSaved)) files saved")
            if outcome.filesMissing > 0 { parts.append("\(Status.count(outcome.filesMissing)) files missing") }
            return parts.joined(separator: ", ")
        }
    }

    enum Agents {
        static let tab = "Agents"
        static let section = "Your AI agents"
        static let connect = "Connect"
        static let disconnect = "Disconnect"
        static let connected = "Connected"
        static let notConnected = "Not connected"
        static let notInstalled = "Not installed on this Mac"
        static let none = "No agent can be connected from here yet."
        static let privacy = "What an agent reads is sent to the company that runs it, such as Anthropic or OpenAI."
        static let examples = "Things to say to your agent"
        static let english = [
            "What is new on all my numbers since yesterday?",
            "Who paid this week? Make me a table.",
            "Which new customers wrote today?",
        ]
        static let arabic = [
            "ايه الجديد على كل أرقامي من امبارح؟",
            "مين دفع الأسبوع ده؟ اعملي جدول.",
            "مين العملاء الجداد اللي كلمونا النهارده؟",
        ]
    }

    enum FirstRun {
        static let title = "Welcome to AskChats"
        static let sentence = "AskChats keeps a copy of your WhatsApp chats on this Mac, so your AI agent can answer questions about them."
        static let found = "Numbers found on this Mac"
        static let automatic = "Keep up to date automatically"
        static let steps = "One step needed"
        static let none = "No WhatsApp number found yet. After you press Start, use Add Number to look again."
        static let start = "Start"
    }
}
