import Foundation
import AskChatsCore
import Observation

/// What the confirmation sheet asks about.
struct BackupRequest: Identifiable, Equatable {
    var source: DetectedSource
    var account: AccountID
    var label: String?
    var lastBackupAt: Date?
    var id: String { source.id }
}

enum BackupStage: Equatable {
    case confirm
    case running(SyncStep?)
    case finished(SyncReport)
    case failed(FailureAdvice)

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }
}

@MainActor @Observable
final class BackupModel {
    var request: BackupRequest?
    private(set) var stage = BackupStage.confirm

    private let sync: SyncCenter
    private var task: Task<Void, Never>?
    /// What the running sync is about, also while its sheet is put away.
    private var running: BackupRequest?

    init(sync: SyncCenter) {
        self.sync = sync
    }

    /// Shows the confirmation. A sync that is still running is shown instead.
    func ask(_ new: BackupRequest) {
        guard !stage.isRunning else {
            request = request ?? running
            return
        }
        stage = .confirm
        request = new
    }

    /// Starts the backup the user just confirmed. The approval comes from the confirm button only.
    func start(approval: BackupApproval) {
        guard stage == .confirm, let request, approval.account == request.account else { return }
        stage = .running(nil)
        running = request
        task = Task {
            do {
                let report = try await sync.run(
                    request.source, account: approval.account,
                    approve: { BackupApproval(userApproved: approval.account) },
                    onStep: { [weak self] step in self?.update(step) })
                end(.finished(report), showsHidden: false)
            } catch {
                end(.failed(FailureAdvice(error)), showsHidden: !(error is CancellationError))
            }
        }
    }

    func stop() {
        task?.cancel()
    }

    /// Puts the sheet away while the sync goes on. The bar at the bottom of the window shows how far it is.
    func hide() {
        if stage.isRunning { request = nil }
    }

    /// Someone who put the sheet away hears only about a failure.
    private func end(_ result: BackupStage, showsHidden: Bool) {
        let isHidden = request == nil
        stage = isHidden && !showsHidden ? .confirm : result
        if isHidden, showsHidden { request = running }
        running = nil
    }

    func close() {
        guard !stage.isRunning else { return }
        request = nil
    }

    /// Shows a sheet state for screenshots. Runs nothing and creates no approval.
    func preview(_ request: BackupRequest, stage: BackupStage) {
        self.stage = stage
        self.request = request
    }

    private func update(_ step: SyncStep) {
        if stage.isRunning { stage = .running(step) }
    }
}
