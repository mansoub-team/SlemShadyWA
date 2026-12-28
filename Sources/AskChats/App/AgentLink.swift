import AskChatsCore
import Foundation

/// Answers the command line tool, agents and the Firefox extension on the app's private socket.
@MainActor
final class AgentLink {
    private let model: AppModel
    private let version: String
    private let showWindow: () -> Void
    private var server: LinkServer?

    init(model: AppModel, version: String, showWindow: @escaping () -> Void) {
        self.model = model
        self.version = version
        self.showWindow = showWindow
    }

    /// Returns `false` when another copy of the app is already answering.
    func start(at url: URL, bridge: FirefoxBridge = .shared) -> Bool {
        let server = LinkServer(path: url.path) { [weak self] channel in
            bridge.accept(channel) { [weak self] method, params in
                guard let self else { throw LinkError.closed }
                return try await self.answer(method, params)
            }
        }
        guard (try? server.start()) != nil else { return false }
        self.server = server
        return true
    }

    func stop() { server?.stop() }

    func answer(_ method: String, _ params: JSONValue) async throws -> JSONValue {
        guard let command = AppCommand(rawValue: method) else { throw LinkError.refused("Unknown request.") }
        switch command {
        case .status:
            await model.rescan()
            await model.reload()
            return try .encoding(status)
        case .sync:
            let accounts = try params.decoded(as: SyncCommand.self).accounts
            let answer = await model.sync.sync(accounts, trigger: .agent)
            if !model.sync.questions.isEmpty { showWindow() }
            return try .encoding(answer)
        case .syncStatus:
            return try .encoding(model.sync.answer(known: model.accounts))
        case .setMode:
            let wanted = try params.decoded(as: ModeCommand.self)
            return try .encoding(await setMode(wanted))
        case .remove:
            return try .encoding(await remove(try params.decoded(as: RemovalRequest.self)))
        case .show:
            showWindow()
            return .null
        }
    }

    /// An agent may make a number more careful, never less: that needs the user's click.
    private func setMode(_ wanted: ModeCommand) async throws -> Decision {
        await model.reload()
        let current = model.summary(wanted.account)?.mode ?? .ask
        if wanted.mode == current { return .nothingToDo }
        if wanted.mode == .automatic || current == .never {
            guard wanted.mode == .automatic else {
                throw LinkError.refused("This number is set to never sync. Only the user can change that, in AskChats.")
            }
            model.sync.ask(.automatic(wanted.account))
            showWindow()
            return .waitingForUser
        }
        try await model.client.setMode(wanted.mode, for: wanted.account)
        // Done at once, but never silently: the window says so and offers to undo it.
        model.noteAgentChange(wanted.account, from: current, to: wanted.mode)
        await model.reload()
        return .done
    }

    private func remove(_ request: RemovalRequest) async throws -> RemovalAnswer {
        let preview = try await model.client.previewRemoval(request)
        guard preview.messages > 0 else { return RemovalAnswer(preview: preview, decision: .nothingToDo) }
        // Messages that arrive while the question waits are not part of what the user agrees to.
        model.sync.ask(.remove(request.limited(to: preview), preview))
        showWindow()
        return RemovalAnswer(preview: preview, decision: .waitingForUser)
    }

    private var status: AppStatus {
        let numbers = model.numbers.map { account in
            let summary = model.summary(account)
            return NumberStatus(
                account: account, label: summary?.label, mode: summary?.mode ?? .ask, chats: summary?.chatCount ?? 0,
                messages: summary?.messageCount ?? 0, lastSyncAt: summary?.lastBackupAt,
                sources: model.sources.filter { $0.account == account }.map(SourceStatus.init))
        }
        return AppStatus(
            version: version, numbers: numbers, numbersToAdd: model.numbersToAdd.count,
            unknownSources: model.sources.filter { $0.account == nil }.map(SourceStatus.init),
            openQuestions: model.sync.questions.count, waiting: model.sync.questions.map(WaitingQuestion.init))
    }
}

extension WaitingQuestion {
    init(_ question: AppQuestion) {
        switch question {
        case .sync(let account): self.init(account: account, kind: .sync)
        case .automatic(let account): self.init(account: account, kind: .automatic)
        case .remove(let request, let preview): self.init(account: request.account, kind: .removal, messages: preview.messages)
        }
    }
}

extension SourceStatus {
    init(_ source: DetectedSource) {
        self.init(
            name: source.title, isReady: source.canSync,
            needs: source.canSync ? nil : SourceError.notReady(source.readiness).localizedDescription)
    }
}
