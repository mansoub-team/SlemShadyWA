import AskChatsCore
import Foundation

extension Strings {
    enum Sync {
        static let opening = "Opening WhatsApp to get the latest messages…"
        static let waiting = "Waiting for WhatsApp to connect…"
        static let receiving = "WhatsApp is receiving new messages…"
        static let checking = "Checking that nothing new is still arriving…"

        static func step(_ step: SyncStep?) -> String {
            switch step {
            case nil: Backup.preparing
            case .openingWhatsApp: opening
            case .waitingForWhatsApp: waiting
            case .receivingMessages: receiving
            case .checkingForMore: checking
            case .readingMessages(let done, let total): Backup.progress(done: done, total: total)
            case .savingFiles(let done, let total): "Saving files: \(count(done)) of \(count(total))"
            case .readingPictures(let done, let total):
                "Reading the words in pictures: \(count(done)) of \(count(total))"
            }
        }

        /// What the user has to do, and may do, during a step.
        static func advice(_ step: SyncStep?) -> String {
            guard let step else { return Backup.keepOpen }
            guard step.needsWhatsApp else { return Backup.finishedWithWhatsApp }
            return step.hasMessages ? Backup.messagesReady : Backup.keepOpen
        }

        static func timeLeft(_ seconds: TimeInterval) -> String {
            if seconds < 60 { return "less than a minute left" }
            let minutes = Int((seconds / 60).rounded())
            return minutes < 60 ? "about \(minutes) min left" : "about \(count(Int((seconds / 3_600).rounded(.up)))) h left"
        }

        private static func count(_ number: Int) -> String { number.formatted(.number.locale(Strings.locale)) }
    }
}

extension SyncStep {
    /// How far a step with a known end is.
    var fraction: Double? {
        switch self {
        case .readingMessages(let done, let total), .savingFiles(let done, let total),
            .readingPictures(let done, let total):
            total > 0 ? Double(min(done, total)) / Double(total) : nil
        default: nil
        }
    }
}
