import AskChatsCore
import SwiftUI

struct ConversationView: View {
    let model: ConversationModel
    @State private var isAtBottom = true
    @State private var scrollRequest = 0
    /// One per open chat: leaving the chat ends the view, which stops the sound.
    @State private var voice: VoicePlayer

    /// `media` is where the files of messages are kept; without it, voice messages show but make no sound.
    init(model: ConversationModel, media: MediaFolder? = nil) {
        self.model = model
        _voice = State(initialValue: VoicePlayer(media: media))
    }

    var body: some View {
        GeometryReader { proxy in
            ConversationTable(
                model: model, voicePlayer: voice, width: proxy.size.width, highlight: model.focus.rowID,
                scrollToBottomRequest: scrollRequest, isAtBottom: $isAtBottom)
        }
        .onAppear { voice.nextClip = { [model] id in VoiceQueue.next(after: id, in: model.rows) } }
        .onDisappear { voice.stop() }
        .background(WindowCloseObserver { voice.stop() })
        .overlay(alignment: .top) { status }
        .overlay(alignment: .bottomTrailing) { latestButton }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .background(Theme.Colors.conversationBackground)
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.s) {
            Avatar(chat: model.chat)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.chat.name).font(.headline).lineLimit(1).help(model.chat.name)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var subtitle: String {
        model.chat.isArchived ? Strings.Chat.archived : PhoneFormat.isolated(model.account)
    }

    @ViewBuilder private var status: some View {
        if let error = model.errorMessage {
            pill(Label(error, systemImage: "exclamationmark.triangle"))
        } else if model.isLoadingOlder {
            pill(Label(Strings.Chat.loadingOlder, systemImage: "arrow.up"))
        }
    }

    private func pill(_ content: some View) -> some View {
        content
            .font(.callout)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, Theme.Spacing.s)
    }

    @ViewBuilder private var latestButton: some View {
        if model.isLoaded && (!isAtBottom || model.hasNewer) {
            Button {
                if model.hasNewer {
                    Task { await model.openLatest() }
                } else {
                    scrollRequest += 1
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 32, height: 32)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.Colors.bubbleBorder))
            }
            .buttonStyle(.plain)
            .padding(Theme.Spacing.l)
            .help(Strings.Chat.latest)
            .accessibilityLabel(Strings.Chat.latest)
        }
    }
}
