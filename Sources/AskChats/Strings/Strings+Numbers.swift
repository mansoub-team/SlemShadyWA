import AskChatsCore
import Foundation

extension Strings {
    /// The state line of a number.
    enum Status {
        static let never = "Never synced"
        static let off = "Not synced: set to Never"
        static let queued = "Waiting for its turn"
        static let waitingForYou = "Waiting for your OK"
        static func upToDate(_ when: String) -> String { "Up to date · \(when)" }
        static func synced(_ when: String) -> String { "Synced \(when)" }
        static func maybeBehind(_ when: String) -> String { "Synced \(when), WhatsApp was still receiving" }
        static func upToNewest(_ when: String) -> String { "Synced \(when), up to its newest message" }
        static func notConfirmed(_ when: String) -> String { "Synced \(when), not confirmed up to date" }

        static func behindDetail(_ newest: Date?, calendar: Calendar = .current) -> String {
            guard let newest else { return "WhatsApp was still receiving, so newer messages may be missing." }
            let day = Formatting.shortDate(newest, calendar: calendar)
            let time = Formatting.time(newest, calendar: calendar)
            return "WhatsApp was still receiving. The newest message saved is from \(day), \(time)."
        }

        static func unknownDetail(_ newest: Date?, calendar: Calendar = .current) -> String {
            let start = "AskChats cannot tell whether the WhatsApp app was connected."
            guard let newest else { return "\(start) Newer messages may be missing." }
            let day = Formatting.shortDate(newest, calendar: calendar)
            let time = Formatting.time(newest, calendar: calendar)
            return "\(start) The newest message saved is from \(day), \(time)."
        }

        static func ago(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
            let seconds = now.timeIntervalSince(date)
            if seconds < 60 { return "just now" }
            if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
            if seconds < NumberState.freshFor { return "\(Int(seconds / 3_600)) h ago" }
            let days = calendar.dateComponents(
                [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
            if days <= 1 { return Time.yesterdayInSentence }
            return days <= 30 ? Time.daysAgo(days) : "on \(Formatting.shortDate(date, calendar: calendar))"
        }

        /// The short form of a step, for one line.
        static func syncing(_ step: SyncStep?) -> String {
            let part = switch step {
            case nil: "checking the number"
            case .openingWhatsApp: "opening WhatsApp"
            case .waitingForWhatsApp: "waiting for WhatsApp"
            case .receivingMessages: "receiving messages"
            case .checkingForMore: "checking for more"
            case .readingMessages(let done, let total): "\(count(done)) of \(count(total))"
            case .savingFiles(let done, let total): "files \(count(done)) of \(count(total))"
            case .readingPictures(let done, let total): "pictures \(count(done)) of \(count(total))"
            }
            return "Syncing · \(part)"
        }

        static func count(_ number: Int) -> String { number.formatted(.number.locale(Strings.locale)) }
    }

    enum Mode {
        static let label = "Keep up to date"
        static let automatic = "Automatic"
        static let ask = "Ask every time"
        static let never = "Never"
        static let automaticHelp = "AskChats syncs this number by itself: when it opens, every few hours and when your agent asks. It only reads."
        static let askHelp = "Every sync waits for your OK."
        static let neverHelp = "Nothing is read from this number, whoever asks."
        static let confirm = "Keep Up to Date"
        static func confirmTitle(_ name: String) -> String { "Keep \(name) up to date automatically?" }
        static func offNotice(_ name: String) -> String { "\(name) is set to Never. Choose another mode to sync it." }
    }

    enum Number {
        static let syncNow = "Sync Now"
        static let more = "More"
        static let delete = "Delete Chats…"
        static let deleteChat = "Delete This Chat…"
        static let export = "Export…"
        static let exportTitle = "Export this number"
        static func exportName(_ name: String) -> String { "\(name).askchats" }
        static func summaryNotes(_ notes: [String]) -> String { notes.joined(separator: " ") }
    }
}
