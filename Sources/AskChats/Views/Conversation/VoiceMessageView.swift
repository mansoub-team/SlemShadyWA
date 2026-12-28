import AskChatsCore
import SwiftUI

/// Sizes of the player inside a bubble. Fixed, so that a row is the same height in every state.
private enum VoiceMetrics {
    static let width: CGFloat = 288
    static let button: CGFloat = 32
    static let bar: CGFloat = 24
    static let track: CGFloat = 4
    static let knob: CGFloat = 12
    static let speedWidth: CGFloat = 38
}

/// The player of a saved voice or audio message: play, a progress line, times and speed.
struct VoiceMessageView: View {
    let clip: VoiceClip
    let player: VoicePlayer

    private var isActive: Bool { player.activeID == clip.id }
    private var isPlaying: Bool { isActive && player.isPlaying }
    // Only the active row reads the position, so a tick redraws one row and not every voice message.
    private var position: TimeInterval { isActive ? player.position : 0 }
    private var total: TimeInterval { isActive && player.duration > 0 ? player.duration : clip.duration ?? 0 }
    private var fraction: Double { total > 0 ? min(1, position / total) : 0 }
    private var failure: String? { player.failure?.id == clip.id ? player.failure?.message : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Spacing.s) {
                playButton
                VoiceProgressBar(
                    fraction: fraction, isEnabled: player.canPlay,
                    accessibilityValue: Strings.Voice.progress(elapsed: position, total: total),
                    onScrub: { player.seek(clip, fraction: $0) },
                    onAdjust: { player.skip(clip, by: $0) })
                speedButton
            }
            times.padding(.leading, VoiceMetrics.button + Theme.Spacing.s)
        }
        .frame(maxWidth: VoiceMetrics.width, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private var playButton: some View {
        Button { player.toggle(clip) } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: VoiceMetrics.button, height: VoiceMetrics.button)
                .background(Theme.Colors.accent.opacity(player.canPlay ? 1 : 0.55), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!player.canPlay)
        .help(isPlaying ? Strings.Voice.pause : Strings.Voice.play(clip.kind))
        .accessibilityLabel(isPlaying ? Strings.Voice.pause : Strings.Voice.play(clip.kind))
    }

    private var speedButton: some View {
        Button { player.cycleRate() } label: {
            Text(Strings.Voice.speedValue(player.rate))
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: VoiceMetrics.speedWidth, height: 22)
                .background(Theme.Colors.quoteFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!player.canPlay)
        .help(Strings.Voice.speedHelp)
        .accessibilityLabel(Strings.Voice.speed)
        .accessibilityValue(Strings.Voice.speedValue(player.rate))
    }

    /// Elapsed on one side, the whole length on the other. A note takes the place of the length.
    private var times: some View {
        HStack {
            Text(Formatting.duration(position))
            Spacer(minLength: Theme.Spacing.s)
            if let note {
                Text(note.text).lineLimit(1).help(note.help)
            } else {
                Text(Formatting.duration(total))
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }

    private var note: (text: String, help: String)? {
        if let failure { return (Strings.Voice.cannotPlay, failure) }
        if !player.canPlay { return (Strings.Voice.demoNote, Strings.Voice.demoNote) }
        return nil
    }
}

/// A thin line that fills as the clip plays. A click or a drag anywhere on it moves the clip there.
/// Timelines are not mirrored in right-to-left layouts, as in Apple's own players.
struct VoiceProgressBar: View {
    var fraction: Double
    var isEnabled: Bool
    var accessibilityValue: String
    var onScrub: (Double) -> Void
    var onAdjust: (TimeInterval) -> Void

    private static let step: TimeInterval = 5

    var body: some View {
        GeometryReader { proxy in
            let travel = max(1, proxy.size.width - VoiceMetrics.knob)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18)).frame(height: VoiceMetrics.track)
                Capsule().fill(Theme.Colors.accent)
                    .frame(width: VoiceMetrics.knob / 2 + travel * fraction, height: VoiceMetrics.track)
                Circle().fill(Theme.Colors.accent)
                    .frame(width: VoiceMetrics.knob, height: VoiceMetrics.knob)
                    .offset(x: travel * fraction)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { value in
                    onScrub(min(max((value.location.x - VoiceMetrics.knob / 2) / travel, 0), 1))
                })
        }
        .frame(height: VoiceMetrics.bar)
        .environment(\.layoutDirection, .leftToRight)
        .opacity(isEnabled ? 1 : 0.55)
        .allowsHitTesting(isEnabled)
        .accessibilityElement()
        .accessibilityLabel(Strings.Voice.position)
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onAdjust(Self.step)
            case .decrement: onAdjust(-Self.step)
            @unknown default: break
            }
        }
    }
}
