import Foundation
import AskChatsCore
import Observation

enum SidebarItem: Hashable, Sendable {
    case account(AccountID)
}

/// The one sheet the main window shows. What the user opened comes before what an agent asks.
enum WindowSheet: Identifiable, Equatable {
    case sync(BackupRequest)
    case delete(DeletionModel)
    case phoneImport
    case addNumber(AddNumberModel)
    case question(AppQuestion)

    var id: String {
        switch self {
        case .sync(let request): "sync \(request.id)"
        case .delete(let model): "delete \(model.id)"
        case .phoneImport: "import"
        case .addNumber: "add number"
        case .question(let question): "question \(question.hashValue)"
        }
    }

    static func == (a: WindowSheet, b: WindowSheet) -> Bool { a.id == b.id }
}

/// State shared by the window, the menu bar item and the reminder.
@MainActor @Observable
final class AppModel {
    let environment: AppEnvironment
    let client: ArchiveClient
    let search = SearchModel()
    let sync: SyncCenter
    let backup: BackupModel
    let places: PlacesModel
    let phoneImport: ImportModel
    let agents: AgentsModel
    /// Jobs that an update must not cut off.
    let work: WorkTracker

    var deletion: DeletionModel?
    /// The Add Number sheet while it is open.
    var addNumber: AddNumberModel?
    /// A number is being added, so that a second press does nothing.
    var isAdding = false
    var renaming: AccountID?
    var confirmingAutomatic: AccountID?
    /// Something to tell that is not an error.
    var notice: String?
    /// Modes an agent made more careful, shown until the user undoes or dismisses them.
    var agentChanges: [AgentModeChange] = []
    var settingsTab = SettingsTab.general
    var removals: [Removal] = []
    var removedChatNames: [String: String] = [:]
    var firstRunDone: Bool

    private(set) var accounts: [AccountSummary] = []
    private(set) var sources: [DetectedSource] = []
    private(set) var hasScanned = false
    /// The archive has been read once.
    private(set) var hasLoaded = false
    private var scanning: Task<Void, Never>?
    private var scanAgain = false
    private(set) var isScanning = false
    private(set) var sidebarSelection: SidebarItem?
    private(set) var chats: [ChatSummary] = []
    private(set) var chatsAccount: AccountID?
    private(set) var conversation: ConversationModel?
    var errorMessage: String?

    init(environment: AppEnvironment, work: WorkTracker? = nil) {
        let work = work ?? WorkTracker()
        self.work = work
        self.environment = environment
        places = PlacesModel(machine: environment.machine, work: work)
        phoneImport = ImportModel(importer: environment.importer, work: work)
        agents = AgentsModel(agents: environment.agents)
        firstRunDone = environment.preferences.flag(.firstRunDone)
        client = ArchiveClient(archive: environment.archive)
        sync = SyncCenter(runner: environment.runner, client: client, preferences: environment.preferences)
        backup = BackupModel(sync: sync)
        sync.onFinish = { [weak self] in await self?.reload() }
        sync.lookAround = { [weak self] in
            guard let self else { return ([], []) }
            await rescan()
            await reload()
            return (accounts, sources)
        }
        places.onChange = { [weak self] in
            await self?.rescan()
            await self?.reload()
        }
        phoneImport.onFinish = { [weak self] in await self?.reload() }
    }

    var sheet: WindowSheet? {
        if let request = backup.request { return .sync(request) }
        if let deletion { return .delete(deletion) }
        if phoneImport.isPresented { return .phoneImport }
        if let addNumber { return .addNumber(addNumber) }
        return sync.questions.first.map(WindowSheet.question)
    }

    var currentAccount: AccountID? {
        if case .account(let id) = sidebarSelection { id } else { nil }
    }

    func summary(_ account: AccountID) -> AccountSummary? { accounts.first { $0.id == account } }

    /// Where to read a number from.
    func preferredSource(for account: AccountID) -> DetectedSource? {
        sources.best(for: account)
    }

    func start() async {
        await reload()
        await rescan()
    }

    func reload() async {
        do {
            accounts = try await client.accounts().sorted {
                ($0.lastBackupAt ?? .distantPast) > ($1.lastBackupAt ?? .distantPast)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        // Once the number has another mode, what the agent did is no longer news.
        agentChanges.removeAll { mode($0.account) != $0.mode }
        hasLoaded = true
        keepSelectionValid()
        await loadChats()
    }

    /// The selection is always a number that is in the list: the first one when it is gone or was never chosen.
    private func keepSelectionValid() {
        if let current = currentAccount, summary(current) == nil {
            sidebarSelection = nil
            conversation = nil
        }
        if sidebarSelection == nil, let first = accounts.first {
            sidebarSelection = .account(first.id)
        }
        if let conversation, conversation.account != currentAccount {
            self.conversation = nil
        }
    }

    /// Looks at this Mac again. A caller that arrives during a scan gets a scan made after it asked.
    func rescan() async {
        if let scanning {
            scanAgain = true
            return await scanning.value
        }
        let task = Task {
            isScanning = true
            repeat {
                scanAgain = false
                sources = await environment.scanner.scan()
                await places.refresh(sources: sources)
            } while scanAgain
            isScanning = false
            hasScanned = true
            scanning = nil
            await loadChats()
        }
        scanning = task
        await task.value
    }

    func select(_ item: SidebarItem?) async {
        guard let item, item != sidebarSelection else { return }
        sidebarSelection = item
        await loadChats()
        if let conversation, conversation.account != currentAccount {
            self.conversation = nil
        }
    }

    func closeConversation(of account: AccountID) {
        if conversation?.account == account { conversation = nil }
    }

    func openChat(_ chatID: String) async {
        guard let account = currentAccount, let chat = chats.first(where: { $0.id == chatID })?.chat,
              conversation?.account != account || conversation?.chat.id != chatID else { return }
        let model = ConversationModel(client: client, account: account, chat: chat)
        conversation = model
        await model.openLatest()
    }

    func openMatch(_ match: ChatMatch) async {
        await select(.account(match.account))
        await openChat(match.summary.id)
    }

    func openHit(_ hit: SearchHit) async {
        await select(.account(hit.account))
        let model = ConversationModel(client: client, account: hit.account, chat: hit.chat)
        conversation = model
        await model.open(at: hit.message)
    }

    func rename(_ account: AccountID, to label: String) async {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await client.setLabel(trimmed.isEmpty ? nil : trimmed, for: account)
        } catch {
            errorMessage = error.localizedDescription
        }
        await reload()
    }

    func request(for source: DetectedSource) -> BackupRequest? {
        guard let account = source.account else { return nil }
        let summary = summary(account)
        return BackupRequest(
            source: source, account: account, label: summary?.label, lastBackupAt: summary?.lastBackupAt)
    }

    /// Opens the confirmation for a number, or explains what is missing. Never starts a backup.
    func askToBackUp(_ account: AccountID) async {
        await rescan()
        guard let source = preferredSource(for: account) else {
            errorMessage = Strings.Failure.notOnThisMac(PhoneFormat.isolated(account))
            return
        }
        ask(source)
    }

    func ask(_ source: DetectedSource) {
        guard source.canSync, let request = request(for: source) else {
            // Show what is missing instead of a confirmation that could not work.
            backup.close()
            openAddNumber(setUp: places.place(source.id), then: source.account)
            return
        }
        backup.ask(request)
    }

    /// The reminder asks about the number that has waited longest and can be backed up now. Only added numbers count.
    func askAboutMostOverdue() async {
        await reload()
        await rescan()
        let added = sources.filter { source in source.account.map { summary($0) != nil } ?? false }
        let ready = added.filter { source in source.canSync && source.account.map { mode($0) } == .ask }
        let oldest = ready.min { lastSync(of: $0) < lastSync(of: $1) }
        if let source = oldest ?? added.first {
            ask(source)
        } else if !numbersToAdd.isEmpty || !places.needingStep.isEmpty {
            openAddNumber()
        } else {
            errorMessage = Strings.Empty.noWhatsAppHelp
        }
    }

    private func lastSync(of source: DetectedSource) -> Date {
        source.account.flatMap { summary($0)?.lastBackupAt } ?? .distantPast
    }

    private func loadChats() async {
        let account = currentAccount
        guard let account else {
            chats = []
            chatsAccount = nil
            return
        }
        do {
            let loaded = try await client.chats(account: account)
            guard account == currentAccount else { return }
            chats = loaded
            chatsAccount = account
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
