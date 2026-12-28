import AppKit
import AskChatsCore
import SwiftUI

private struct VoicePlayerKey: EnvironmentKey {
    static let defaultValue: VoicePlayer? = nil
}

extension EnvironmentValues {
    /// The player of the open chat. Rows live in an `NSTableView`, so `ConversationScroller` passes it in.
    /// Without one, a voice message keeps its plain line.
    var voicePlayer: VoicePlayer? {
        get { self[VoicePlayerKey.self] }
        set { self[VoicePlayerKey.self] = newValue }
    }
}

extension AppEnvironment {
    /// Where the files of messages are kept. `nil` when the archive has no folder (the demo).
    var voiceMedia: MediaFolder? {
        archiveFolder.map { MediaFolder(root: AppFolders(root: $0).media) }
    }
}

/// Calls `onClose` when the window that holds this view closes.
struct WindowCloseObserver: NSViewRepresentable {
    var onClose: @MainActor () -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) { view.onClose = onClose }

    @MainActor
    final class ObserverView: NSView {
        var onClose: @MainActor () -> Void = {}
        private var token: (any NSObjectProtocol)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
            guard let window else { return }
            token = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            }
        }
    }
}
