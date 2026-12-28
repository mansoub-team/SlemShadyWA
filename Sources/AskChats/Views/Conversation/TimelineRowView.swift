import AskChatsCore
import SwiftUI

struct TimelineRowView: View {
    let row: TimelineRow
    let style: RowStyle

    var body: some View {
        switch row {
        case .day(let day):
            CenteredNote(text: Formatting.dayTitle(day, now: style.now), isHeader: true)
                .padding(.vertical, Theme.Spacing.s)
        case .message(let archived, let showsSender):
            MessageRow(archived: archived, showsSender: showsSender, style: style)
        }
    }
}

/// Day separators and group events sit in the middle.
struct CenteredNote: View {
    var text: String
    var isHeader = false

    var body: some View {
        Text(text)
            .font(isHeader ? .caption.weight(.semibold) : .caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .background(Theme.Colors.otherBubble.opacity(0.85), in: Capsule())
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Theme.Spacing.xl)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }
}

struct MessageRow: View {
    let archived: ArchivedMessage
    let showsSender: Bool
    let style: RowStyle

    private var message: Message { archived.message }

    var body: some View {
        if message.kind == .system {
            CenteredNote(text: message.text ?? Strings.Chat.kindName(.system))
                .padding(.vertical, Theme.Spacing.xs)
        } else {
            HStack(spacing: 0) {
                if message.isFromMe { Spacer(minLength: 0) }
                VStack(alignment: message.isFromMe ? .trailing : .leading, spacing: -Theme.Spacing.xs) {
                    BubbleView(
                        message: message, showsSender: showsSender,
                        isHighlighted: style.highlight == archived.rowID, maxWidth: style.bubbleWidth)
                    if !archived.reactions.isEmpty {
                        ReactionsView(reactions: archived.reactions)
                            .padding(.horizontal, Theme.Spacing.s)
                    }
                }
                if !message.isFromMe { Spacer(minLength: 0) }
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, showsSender ? Theme.Spacing.s : Theme.Spacing.xxs)
            .padding(.bottom, Theme.Spacing.xxs)
        }
    }
}

struct ReactionsView: View {
    let reactions: [Reaction]

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach(grouped, id: \.emoji) { group in
                Text(group.names.count > 1 ? "\(group.emoji) \(group.names.count)" : group.emoji)
                    .font(.callout)
                    .help(Strings.Chat.reaction(group.emoji, names: group.names.joined(separator: ", ")))
                    .accessibilityLabel(
                        Strings.Chat.reaction(group.emoji, names: group.names.joined(separator: ", ")))
            }
        }
        .padding(.horizontal, Theme.Spacing.s)
        .padding(.vertical, Theme.Spacing.xxs)
        .background(Theme.Colors.otherBubble, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.Colors.bubbleBorder))
    }

    private var grouped: [(emoji: String, names: [String])] {
        var order: [String] = []
        var names: [String: [String]] = [:]
        for reaction in reactions where !reaction.emoji.isEmpty {
            if names[reaction.emoji] == nil { order.append(reaction.emoji) }
            names[reaction.emoji, default: []].append(reaction.senderName ?? Strings.Chat.you)
        }
        return order.map { ($0, names[$0] ?? []) }
    }
}
