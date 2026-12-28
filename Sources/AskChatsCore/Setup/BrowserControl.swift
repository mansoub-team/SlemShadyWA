import AppKit
import Foundation

/// What setting up a browser asks of the running system.
public protocol BrowserControl: Sendable {
    func isRunning(_ bundleID: String) async -> Bool
    /// A normal quit, as from the menu. The browser may refuse or ask the user first.
    func askToQuit(_ bundleID: String) async
    /// Starts the browser again in the background with the windows it had.
    func reopen(_ bundleID: String) async throws
    func pause(_ duration: Duration) async throws
}

public struct SystemBrowserControl: BrowserControl {
    private let launcher: any ProcessLauncher

    public init(launcher: any ProcessLauncher = SystemProcessLauncher()) { self.launcher = launcher }

    public func isRunning(_ bundleID: String) async -> Bool { ScanEnvironment.runningApplicationCheck(bundleID) }

    public func askToQuit(_ bundleID: String) async {
        for application in RunningApplications.all(bundleID) { application.terminate() }
    }

    public func reopen(_ bundleID: String) async throws {
        try await launcher.open(["-g", "-b", bundleID, "--args", "--restore-last-session"])
    }

    public func pause(_ duration: Duration) async throws { try await Task.sleep(for: duration) }
}
