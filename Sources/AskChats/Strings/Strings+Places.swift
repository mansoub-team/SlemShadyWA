extension Strings {
    /// The step a browser or app on this Mac needs before its WhatsApp can be read.
    enum Setup {
        static let needsStep = "Needs one step"
        static let ready = "Ready to sync"
        static let nextStep = "Next step"
        static let checkAgain = "Check Again"
        static let allowAccess = "Allow Access…"
        static let openWhatsApp = "Open WhatsApp Web"
        static let linkHint = "Then link your number from your phone: WhatsApp > Settings > Linked devices."
        static let openFullDisk = "Open Full Disk Access…"
        static let fullDiskHelp = "Turn AskChats on in that list, then quit AskChats and open it again."
        static let firefox = "Set Up Firefox"
        static let firefoxHelp = "Firefox asks to add the AskChats add-on: press Add. It lets AskChats read WhatsApp Web, and nothing else."
        static let firefoxOpening = "Opening Firefox…"
        static let firefoxWaiting = "Waiting for Firefox. Press Add in Firefox's question, and keep Firefox open."
        static let firefoxConnected = "Connected"
        static let firefoxNotConnected = "Not connected"
        static let firefoxNoAddOn = "This build of AskChats has no Firefox add-on."
        static let firefoxTimedOut = "Firefox has not connected yet. Check that the add-on is added, then press Set Up Firefox again."
        static let noFirefox = "Firefox was not found. Install it, then try again."

        static func shortName(_ browser: String) -> String {
            browser.hasPrefix("Google ") ? String(browser.dropFirst("Google ".count)) : browser
        }

        static func setUp(_ browser: String) -> String { "Set Up \(shortName(browser))" }

        static func chromiumHelp(_ browser: String) -> String {
            let name = shortName(browser)
            return "\(name) closes and opens again. This lets AskChats read WhatsApp Web, and other apps you allow to control \(name) could use it too."
        }

        static func restarting(_ browser: String) -> String { "Closing and opening \(shortName(browser))…" }
    }

    /// Settings > Browsers.
    enum Browsers {
        static let tab = "Browsers"
        static let chromiumSection = "Chrome and relatives"
        static let turnOff = "Turn Off"
        static let none = "No browser has the setting on."
        static let firefoxSection = "Firefox"
        static let helper = "Helper for the add-on"
        static let installed = "Installed"
        static let notInstalled = "Not installed"
        static let addOn = "Add-on"
        static let removeHelper = "Remove Helper"

        static func allowed(_ profiles: String) -> String { "Allow JavaScript from Apple Events is on for \(profiles)." }
        static func turnOffHelp(_ browser: String) -> String { "Turning it off closes and opens \(Setup.shortName(browser))." }
    }
}

extension Strings {
    /// What a detected WhatsApp still needs.
    enum Readiness {
        static let readyHelp = "AskChats reads this WhatsApp only after you agree for this number."
        static let noTabTitle = "WhatsApp is not open"
        static let connectingTitle = "Waiting for Firefox to connect"
        static let connectingHelp = "The AskChats add-on connects by itself. A sync waits for it."
        static let settingTitle = "One setting is off"
        static let permissionTitle = "macOS permission needed"
        static let unsupportedTitle = "Not supported yet"
        static func appClosedTitle(_ app: String) -> String { "\(app) is closed" }
        static func appClosedHelp(_ app: String) -> String { "A sync opens \(app) by itself." }
        static func noTabHelp(_ app: String) -> String { "A sync opens web.whatsapp.com in \(app) by itself." }
    }
}
