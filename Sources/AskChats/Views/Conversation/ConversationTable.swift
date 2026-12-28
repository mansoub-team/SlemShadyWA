import SwiftUI

/// SwiftUI wrapper around `ConversationScroller`.
struct ConversationTable: NSViewRepresentable {
    let model: ConversationModel
    var voicePlayer: VoicePlayer?
    var width: CGFloat
    var highlight: Int64?
    var scrollToBottomRequest: Int
    @Binding var isAtBottom: Bool
    @Environment(\.layoutDirection) private var layoutDirection

    @MainActor final class Coordinator {
        let scroller = ConversationScroller()
        var handledScrollRequest = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scroller.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        let scroller = context.coordinator.scroller
        let model = model
        scroller.voicePlayer = voicePlayer
        scroller.onNearTop = { Task { await model.loadOlder() } }
        scroller.onNearBottom = { Task { await model.loadNewer() } }
        scroller.onBottomVisibility = { isAtBottom = $0 }
        let style = RowStyle(
            bubbleWidth: Self.bubbleWidth(for: width), highlight: highlight,
            layoutDirection: layoutDirection, now: Calendar.current.startOfDay(for: .now))
        scroller.update(rows: model.rows, focus: model.focus, style: style)
        if scrollToBottomRequest != context.coordinator.handledScrollRequest {
            context.coordinator.handledScrollRequest = scrollToBottomRequest
            scroller.scrollToBottom()
        }
    }

    /// Stepped, so resizing the window does not measure every row again on each frame.
    static func bubbleWidth(for width: CGFloat) -> CGFloat {
        let available = (width - 2 * Theme.Spacing.xl) * Theme.Size.bubbleWidthFraction
        let stepped = (available / 24).rounded(.down) * 24
        return min(Theme.Size.bubbleMaxWidth, max(240, stepped))
    }
}
