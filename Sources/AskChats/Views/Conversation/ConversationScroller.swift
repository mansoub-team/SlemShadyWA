import AppKit
import SwiftUI

/// What a row needs besides its data.
struct RowStyle: Equatable {
    var bubbleWidth: CGFloat
    var highlight: Int64?
    var layoutDirection: LayoutDirection
    var now: Date
}

/// A table of conversation rows with exactly measured heights, so inserting older pages above the
/// visible message can move the scroll position by precisely the same amount.
@MainActor
final class ConversationScroller: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// Distance from an edge at which the next page is asked for.
    static let loadDistance: CGFloat = 600

    let scrollView = NSScrollView()
    let table = ConversationTableView()
    var onNearTop: () -> Void = {}
    var onNearBottom: () -> Void = {}
    var onBottomVisibility: (Bool) -> Void = { _ in }
    /// Handed to every row, which cannot reach the SwiftUI environment around the table.
    var voicePlayer: VoicePlayer?

    private(set) var rows: [TimelineRow] = []
    private var style = RowStyle(bubbleWidth: 0, highlight: nil, layoutDirection: .leftToRight, now: .now)
    private var focus: ConversationModel.Focus?
    private var heights: [TimelineRow: CGFloat] = [:]
    private var isAdjusting = false
    private var wasAtBottom = true
    /// A search result kept centred while the view settles, until the user scrolls.
    private var centredRow: Int64?
    private var viewSize = CGSize.zero
    private lazy var measurer = NSHostingController(rootView: AnyView(EmptyView()))

    override init() {
        super.init()
        configure()
    }

    private func configure() {
        let column = NSTableColumn(identifier: .init("message"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(Strings.Chat.conversation)

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Theme.Spacing.m, right: 0)
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        center.addObserver(
            self, selector: #selector(sizeChanged), name: NSView.frameDidChangeNotification,
            object: scrollView.contentView)
    }

    func update(rows newRows: [TimelineRow], focus newFocus: ConversationModel.Focus, style newStyle: RowStyle) {
        let isNewFocus = newFocus.generation != focus?.generation
        let styleChanged = newStyle != style
        guard isNewFocus || styleChanged || newRows != rows else { return }
        let anchor = isNewFocus ? nil : currentAnchor()
        if newStyle.bubbleWidth != style.bubbleWidth || newStyle.layoutDirection != style.layoutDirection {
            heights.removeAll()
        }
        rows = newRows
        style = newStyle
        focus = newFocus
        if isNewFocus { centredRow = newFocus.rowID }
        reload()
        if let centredRow {
            scroll(to: centredRow)
        } else if isNewFocus || wasAtBottom {
            scroll(to: nil)
        } else if let anchor {
            restore(anchor)
        }
    }

    func scrollToBottom() {
        centredRow = nil
        scroll(to: nil)
    }

    private func reload() {
        isAdjusting = true
        table.sizeLastColumnToFit()
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        // The table estimates rows it has not reached yet. Asking for each rectangle makes every
        // position exact, so nothing shifts later. Heights are cached, so this is cheap.
        for index in rows.indices {
            _ = table.rect(ofRow: index)
        }
        table.layoutSubtreeIfNeeded()
        isAdjusting = false
    }

    // MARK: - Scroll position

    /// A visible message and how far its bottom edge sits below the top of the view. The bottom edge is
    /// used because a row may lose its sender name when older messages appear above it.
    struct Anchor: Equatable {
        var rowID: Int64
        var offset: CGFloat
    }

    func currentAnchor() -> Anchor? {
        let visible = scrollView.contentView.bounds
        let range = table.rows(in: visible)
        for index in range.lowerBound..<range.upperBound where rows.indices.contains(index) {
            if case .message(let archived, _) = rows[index] {
                return Anchor(rowID: archived.rowID, offset: table.rect(ofRow: index).maxY - visible.minY)
            }
        }
        return nil
    }

    private func restore(_ anchor: Anchor) {
        guard let index = index(of: anchor.rowID) else { return }
        setOffset(table.rect(ofRow: index).maxY - anchor.offset)
    }

    private func index(of rowID: Int64) -> Int? {
        rows.firstIndex { $0.id == .message(rowID) }
    }

    private func scroll(to rowID: Int64?) {
        let height = scrollView.contentView.bounds.height
        if let rowID, let index = index(of: rowID) {
            setOffset(table.rect(ofRow: index).midY - height / 2)
        } else {
            setOffset(table.frame.height + scrollView.contentInsets.bottom)
        }
    }

    private func setOffset(_ y: CGFloat) {
        let clip = scrollView.contentView
        viewSize = clip.bounds.size
        let insets = scrollView.contentInsets
        let lowest = -insets.top
        let highest = max(lowest, table.frame.height - clip.bounds.height + insets.bottom)
        isAdjusting = true
        clip.scroll(to: NSPoint(x: 0, y: min(max(y, lowest), highest)))
        scrollView.reflectScrolledClipView(clip)
        isAdjusting = false
        noteBottom()
    }

    private func noteBottom() {
        let visible = scrollView.contentView.bounds
        let atBottom = visible.maxY >= table.frame.height - 24
        guard atBottom != wasAtBottom else { return }
        wasAtBottom = atBottom
        // Reported after the current view update, which may be the caller.
        Task { @MainActor [onBottomVisibility] in onBottomVisibility(atBottom) }
    }

    @objc private func boundsChanged() {
        guard !isAdjusting, !rows.isEmpty else { return }
        // Same size, new position: the user scrolled.
        if scrollView.contentView.bounds.size == viewSize { centredRow = nil }
        noteBottom()
        let visible = scrollView.contentView.bounds
        if visible.minY < Self.loadDistance { onNearTop() }
        if table.frame.height - visible.maxY < Self.loadDistance { onNearBottom() }
    }

    @objc private func sizeChanged() {
        viewSize = scrollView.contentView.bounds.size
        guard !isAdjusting, !rows.isEmpty, centredRow != nil || wasAtBottom else { return }
        scroll(to: centredRow)
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let item = rows[row]
        if let known = heights[item] { return known }
        let width = style.bubbleWidth + 2 * Theme.Spacing.xl
        measurer.rootView = view(for: item)
        let fitted = measurer.sizeThatFits(in: CGSize(width: width, height: 100_000))
        let height = max(1, fitted.height.rounded(.up))
        heights[item] = height
        return height
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("row")
        let reused = tableView.makeView(withIdentifier: identifier, owner: nil) as? NSHostingView<AnyView>
        let host = reused ?? NSHostingView(rootView: AnyView(EmptyView()))
        host.identifier = identifier
        host.sizingOptions = []
        host.rootView = view(for: rows[row])
        return host
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    private func view(for row: TimelineRow) -> AnyView {
        AnyView(
            TimelineRowView(row: row, style: style)
                .environment(\.layoutDirection, style.layoutDirection)
                .environment(\.voicePlayer, voicePlayer)
        )
    }
}

/// Lets text inside rows be selected, and scrolls with the keyboard.
final class ConversationTableView: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let scroll = enclosingScrollView else { return super.keyDown(with: event) }
        let page = scroll.contentView.bounds.height * 0.9
        let delta: CGFloat
        switch event.specialKey {
        case .upArrow: delta = -48
        case .downArrow: delta = 48
        case .pageUp: delta = -page
        case .pageDown: delta = page
        case .home: delta = -frame.height
        case .end: delta = frame.height
        default: return super.keyDown(with: event)
        }
        let highest = max(0, frame.height - scroll.contentView.bounds.height)
        let y = min(max(scroll.contentView.bounds.minY + delta, 0), highest)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
