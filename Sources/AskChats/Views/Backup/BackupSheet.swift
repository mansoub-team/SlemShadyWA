import AskChatsCore
import SwiftUI

/// Confirmation, progress and result of one sync the user asked for.
struct BackupSheet: View {
    let model: AppModel
    let request: BackupRequest

    private var backup: BackupModel { model.backup }

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            if model.environment.isDemo { DemoBadge() }
            number
            switch backup.stage {
            case .confirm: confirm
            case .running(let step): running(step)
            case .finished(let report): finished(report)
            case .failed(let advice): failed(advice)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: Theme.Size.sheetWidth)
        .interactiveDismissDisabled(backup.stage.isRunning)
    }

    private var number: some View {
        VStack(spacing: Theme.Spacing.xs) {
            if let label = request.label {
                Text(label).font(.headline).foregroundStyle(.secondary)
            }
            Text(PhoneFormat.isolated(request.account))
                .font(.system(size: Theme.Size.phoneFont, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .textSelection(.enabled)
                .accessibilityLabel("\(Strings.Backup.which) \(request.account.rawValue)")
            Text(Strings.Backup.foundIn(place)).font(.callout).foregroundStyle(.secondary)
            Text(Formatting.lastSync(request.lastBackupAt, now: .now))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var place: String {
        request.source.profileName.map { "\(request.source.appName) · \($0)" } ?? request.source.appName
    }

    private var confirm: some View {
        VStack(spacing: Theme.Spacing.l) {
            Text(Strings.Backup.question).font(.title3.weight(.semibold))
            Text(Strings.Backup.readOnly)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(Strings.App.cancel, role: .cancel) { backup.close() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                // Command-Return, not Return: a sheet opened from a reminder must not be approved by typing.
                Button(Strings.Backup.confirm) {
                    backup.start(approval: BackupApproval(userApproved: request.account))
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help(Strings.Backup.confirmHelp)
            }
            .controlSize(.large)
        }
    }

    private func running(_ step: SyncStep?) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            Text(Strings.Backup.runningTitle).font(.title3.weight(.semibold))
            if let part = step?.fraction {
                ProgressView(value: part)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(Strings.Sync.step(step)).font(.callout).monospacedDigit()
            if let seconds = timeLeft {
                Text(Strings.Sync.timeLeft(seconds)).font(.callout).foregroundStyle(.secondary)
            }
            Text(Strings.Sync.advice(step))
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(Strings.Backup.stop) { backup.stop() }
                Spacer()
                Button(Strings.Backup.hide) { backup.hide() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
    }

    private var timeLeft: TimeInterval? {
        model.sync.activity.flatMap { $0.account == request.account ? $0.timeLeft.seconds : nil }
    }

    private func finished(_ report: SyncReport) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            Label(Strings.Backup.finishedTitle, systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.Colors.accent)
            Text(Formatting.summary(of: report.messages)).multilineTextAlignment(.center)
            ForEach(remarks(report), id: \.self) { remark in
                Text(remark)
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(Strings.App.done) { backup.close() }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
        }
    }

    /// How recent the data is, when WhatsApp had not caught up, which files follow, and what went wrong.
    private func remarks(_ report: SyncReport) -> [String] {
        (report.isUpToDate ? [] : [report.isConfirmed
            ? Strings.Status.behindDetail(report.newestMessageAt)
            : Strings.Status.unknownDetail(report.newestMessageAt)])
            + (report.filesWaiting > 0 ? [Strings.Backup.filesWaiting(report.filesWaiting)] : [])
            + report.notes
    }

    private func failed(_ advice: FailureAdvice) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            Label(Strings.Backup.failedTitle, systemImage: "exclamationmark.triangle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.Colors.deletedMark)
            Text(advice.message).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(advice.nextStep)
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(Strings.App.done) { backup.close() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(Strings.Backup.tryAgain) {
                    Task { await model.askToBackUp(request.account) }
                }
            }
            .controlSize(.large)
        }
    }
}
