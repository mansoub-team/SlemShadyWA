extension Strings {
    enum Settings {
        static let general = "General"
        static let openAtLogin = "Open AskChats at login"
        static let loginNeedsApproval = "Allow AskChats under System Settings > General > Login Items."
        static let demoLogin = "Off in demo mode."
        static let reminderSection = "Weekly reminder"
        static let reminder = "Remind me to sync"
        static let day = "Day"
        static let time = "Time"
        static let reminderHelp = "A reminder only asks. It never starts a sync. AskChats must be running."
        static let notificationsDenied = "Notifications are off. Allow AskChats under System Settings > Notifications."
        static let demoReminder = "Demo mode sends no notifications."
        static let archiveSection = "Archive"
        static let location = "Stored in"
        static let demoLocation = "Memory only (demo)"
        static let showInFinder = "Show in Finder"
        static let export = "Export…"
        static let exportTitle = "Export the archive"
        static let exportName = "AskChats archive.askchats"
        static let importAction = "Import…"
        static let importTitle = "Import an archive"
        static let exported = "Exported."
        static let imported = "Imported."
        static let working = "Working…"
        static let demoTransfer = "Demo mode: no file was read or written."
    }

    enum Files {
        static let tab = "Sync"
        static let section = "Files to save"
        static let pictures = "Pictures"
        static let documents = "Documents"
        static let voice = "Voice messages and audio"
        static let video = "Videos"
        static let help = "Messages are always saved. Video takes a lot of space."
    }

    enum Menu {
        static let questions = "An agent is waiting for your answer…"
        static let syncNow = "Sync Now"
        static let open = "Open AskChats"
        static let settings = "Settings…"
        static let quit = "Quit AskChats"
        static let label = "AskChats"
    }

    enum Notification {
        static let title = "Time to sync WhatsApp"
        static let body = "Nothing is read until you confirm the number."
        static let action = "Sync Now…"
    }
}
