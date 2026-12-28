import AppKit
import Foundation

/// Which apps are running. About once in a thousand times macOS answers "none" for an app that is running,
/// when asked away from the main thread. One such answer ended a sync, so a "none" has to be confirmed.
enum RunningApplications {
    static let tries = 3
    static let pause: TimeInterval = 0.01

    static func isRunning(_ bundleID: String) -> Bool { !all(bundleID).isEmpty }

    static func all(_ bundleID: String) -> [NSRunningApplication] {
        confirmed { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) }
    }

    /// The first answer that is not empty; empty only when every try was.
    static func confirmed<Found>(
        tries: Int = tries, pause: TimeInterval = pause, _ ask: () -> [Found]
    ) -> [Found] {
        for attempt in 1...max(tries, 1) {
            let found = ask()
            if !found.isEmpty { return found }
            if attempt < tries { Thread.sleep(forTimeInterval: pause) }
        }
        return []
    }
}
