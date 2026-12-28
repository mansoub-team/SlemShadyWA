import Foundation

public enum BrowserEngine: String, Sendable { case chromium, safari }

/// A browser that can be scripted.
public struct BrowserApp: Hashable, Sendable {
    public let name: String
    public let bundleID: String
    public let engine: BrowserEngine

    public static let safari = BrowserApp(name: "Safari", bundleID: "com.apple.Safari", engine: .safari)

    /// `nil` for a bundle ID that is not in the catalog.
    public static func known(bundleID: String) -> BrowserApp? {
        if bundleID == safari.bundleID { return safari }
        return ChromiumBrowser.known.first { $0.bundleID == bundleID }?.app
    }
}

public struct WhatsAppTab: Hashable, Sendable {
    public var id: String
    /// `nil` when the number could not be read from the tab.
    public var number: AccountID?
    public init(id: String, number: AccountID?) { self.id = id; self.number = number }
}

public enum TabLookup: Hashable, Sendable {
    case tabs([WhatsAppTab])
    /// Looking would have shown a macOS prompt, or the browser did not answer.
    case unknown
    /// The user has refused to let this app control the browser.
    case denied
}

public protocol WhatsAppTabLookup: Sendable {
    /// Must not prompt, and must not start the browser.
    func whatsAppTabs(in browser: BrowserApp) async -> TabLookup
}

/// Everything discovery asks of the machine, so tests can supply their own.
public struct ScanEnvironment: Sendable {
    public var home: URL
    public var isRunning: @Sendable (String) -> Bool
    public var tabs: any WhatsAppTabLookup
    /// Numbers last read from Safari, which cannot be asked about them while it is closed.
    public var safariNumbers: @Sendable () -> [AccountID] = { [] }

    public init(home: URL, isRunning: @escaping @Sendable (String) -> Bool, tabs: any WhatsAppTabLookup) {
        self.home = home; self.isRunning = isRunning; self.tabs = tabs
    }

    public static let runningApplicationCheck: @Sendable (String) -> Bool = { RunningApplications.isRunning($0) }

    var applicationSupport: URL { home.appendingPathComponent("Library/Application Support", isDirectory: true) }
}

enum Folders {
    /// Visible subfolders in name order. Unreadable folders count as empty.
    static func children(of folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return all.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}
