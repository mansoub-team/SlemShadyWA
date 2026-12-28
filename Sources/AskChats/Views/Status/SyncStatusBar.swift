import SwiftUI

/// Slim lines at the bottom of the window: the number being synced, and what an agent changed.
struct SyncStatusBar: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ForEach(model.agentChanges) { change in
                line { notice(change) }
            }
            if let activity = model.sync.activity {
                line { progress(activity) }
            }
        }
    }

    private func line(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: Theme.Spacing.s) { content() }
                .font(.callout)
                .padding(.horizontal, Theme.Spacing.m)
                .padding(.vertical, Theme.Spacing.s)
        }
        .background(.bar)
    }

    @ViewBuilder private func notice(_ change: AgentModeChange) -> some View {
        Image(systemName: change.mode.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
        Text(Strings.AgentChange.text(model.name(change.account), change.mode)).lineLimit(2)
        Spacer(minLength: Theme.Spacing.m)
        Button(Strings.AgentChange.undo) { Task { await model.undo(change) } }
            .controlSize(.small)
        Button { model.dismiss(change) } label: {
            Label(Strings.AgentChange.dismiss, systemImage: "xmark")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help(Strings.AgentChange.dismiss)
    }

    @ViewBuilder private func progress(_ activity: SyncCenter.Activity) -> some View {
        HStack(spacing: Theme.Spacing.s) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(model.name(activity.account)).fontWeight(.medium).lineLimit(1)
            Text(Strings.Sync.step(activity.step))
                .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            Spacer(minLength: Theme.Spacing.m)
            if let seconds = activity.timeLeft.seconds {
                Text(Strings.Sync.timeLeft(seconds)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let part = activity.step?.fraction {
                ProgressView(value: part).frame(width: Theme.Size.statusProgress)
            }
        }
        .accessibilityElement(children: .combine)
        .help(Strings.Sync.advice(activity.step))
        Button(Strings.Backup.stop) { model.sync.stop() }.controlSize(.small)
    }
}
