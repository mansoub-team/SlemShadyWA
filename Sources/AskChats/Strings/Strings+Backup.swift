extension Strings {
    enum Backup {
        static let question = "Sync this number?"
        static let confirm = "Sync"
        static let confirmHelp = "Command-Return"
        static let which = "Number"
        static let readOnly = "AskChats only reads. Nothing in WhatsApp is opened, marked as read or changed."
        static let never = "Never synced"
        static let runningTitle = "Syncing"
        static let preparing = "Checking the signed-in number…"
        static let keepOpen = "Keep WhatsApp open for now. AskChats says when it is no longer needed."
        static let messagesReady = "The chats are ready to read. Keep WhatsApp open while their files are saved."
        static let finishedWithWhatsApp = "Finished with WhatsApp. You can close it."
        static let stop = "Stop"
        static let hide = "Continue in Background"
        static func filesWaiting(_ count: Int) -> String {
            let number = count.formatted(.number.locale(Strings.locale))
            return count == 1
                ? "1 older file follows with the next sync."
                : "\(number) older files follow, some with each sync, so that WhatsApp is not hurried."
        }
        static let finishedTitle = "Sync finished"
        static let failedTitle = "Sync did not finish"
        static let nothingNew = "Everything was already archived."
        static let tryAgain = "Try Again…"
        static func synced(_ when: String) -> String { "Synced \(when)" }
        static func foundIn(_ place: String) -> String { "Found in \(place)" }
        static func progress(done: Int, total: Int) -> String {
            "\(done.formatted(.number.locale(Strings.locale))) of \(total.formatted(.number.locale(Strings.locale))) messages"
        }
        static func summary(added: Int, updated: Int, kept: Int) -> String {
            guard added + updated + kept > 0 else { return nothingNew }
            return "\(added) new, \(updated) updated, \(kept) kept after deletion"
        }
    }

    enum Failure {
        static let stopped = "The sync was stopped."
        static let stoppedNext = "What was already read is kept. Run it again to read the rest."
        static let accountChangedNext = "Sign that number back in, or start again and approve the new number."
        static let unreadableNext = "Open WhatsApp, wait until the chats appear, then try again."
        static let notReadyNext = "Fix that, press Refresh, then sync again."
        static let scriptNext = "Check that the WhatsApp tab is open and finished loading, then try again."
        static let dataNext = "WhatsApp may have changed. Nothing was lost; check for a newer version of AskChats."
        static let expiredNext = "Start the sync again and confirm the number."
        static let generalNext = "Nothing was removed from the archive. Try again."
        static func notOnThisMac(_ number: String) -> String {
            "\(number) is not signed in on this Mac. Sign it in at web.whatsapp.com or in WhatsApp, then try again."
        }
    }
}
