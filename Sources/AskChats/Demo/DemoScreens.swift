import AppKit
import AskChatsCore

/// Puts the demo app into the state named by `--screen`, for screenshots and manual checks.
@MainActor
enum DemoScreens {
    static func show(_ options: LaunchOptions, in model: AppModel, router: WindowRouter) async {
        guard options.isDemo, model.summary(DemoNumbers.shop) != nil else { return }
        await model.select(.account(DemoNumbers.shop))
        if let chatID = options.chatID {
            await model.openChat(chatID)
        }
        switch options.screen {
        case .main, .empty, .nowhatsapp, .firstrun: break
        case .settings: router.openSettings()
        case .agents: openSettings(.agents, model, router)
        case .deletions: await showDeletions(model, router)
        case .deletechats: model.startDeleting(DemoNumbers.shop, chatID: DemoData.longChatID)
        case .filesettings: openSettings(.sync, model, router)
        case .browsersettings: openSettings(.browsers, model, router)
        case .keepautomatic: await model.choose(.automatic, for: DemoNumbers.warehouse)
        case .confirm: preview(.confirm, in: model)
        case .progress: preview(.running(.readingMessages(done: 4_800, total: 12_480)), in: model)
        case .result: preview(.finished(DemoBackupRunner.report(for: DemoNumbers.shop, source: "Google Chrome")), in: model)
        case .failure: preview(.failed(sampleFailure), in: model)
        case .search: search("أوردر", in: model)
        case .noresults: search("zebra crossing", in: model)
        case .addnumber: model.openAddNumber()
        case .chromesetup: model.openAddNumber(setUp: model.places.place(DemoMac.chromeWarehouse))
        case .firefoxsetup: model.openAddNumber(setUp: model.places.place(DemoMac.firefoxSales))
        case .hit: await showHit(model)
        case .syncing: await model.sync.sync([DemoNumbers.shop], trigger: .user)
        case .questionAutomatic: model.sync.ask(.automatic(DemoNumbers.warehouse))
        case .questionRemove: await askToRemove(model)
        case .import: model.importFromPhone()
        }
    }

    private static var sampleFailure: FailureAdvice {
        FailureAdvice(SourceError.accountChanged(expected: DemoNumbers.shop, found: DemoNumbers.newLine))
    }

    private static func preview(_ stage: BackupStage, in model: AppModel) {
        guard let source = model.preferredSource(for: DemoNumbers.shop),
              let request = model.request(for: source) else { return }
        model.backup.preview(request, stage: stage)
    }

    private static func openSettings(_ tab: SettingsTab, _ model: AppModel, _ router: WindowRouter) {
        model.settingsTab = tab
        router.openSettings()
        NSApp.activate()
    }

    private static func oldMessages(_ account: AccountID, chatID: String? = nil) -> RemovalRequest {
        RemovalRequest(account: account, chatID: chatID, before: Date.now.addingTimeInterval(-20 * 86_400))
    }

    private static func askToRemove(_ model: AppModel) async {
        let request = oldMessages(DemoNumbers.shop)
        guard let preview = try? await model.client.previewRemoval(request) else { return }
        model.sync.ask(.remove(request, preview))
    }

    private static func showDeletions(_ model: AppModel, _ router: WindowRouter) async {
        // Through the same door as an agent's request, so names are kept as they are in the app.
        for request in [
            oldMessages(DemoNumbers.shop, chatID: DemoData.longChatID),
            RemovalRequest(account: DemoNumbers.warehouse, chatID: "201000000041@c.us"),
        ] {
            guard let preview = try? await model.client.previewRemoval(request) else { continue }
            await model.answer(.remove(request, preview), yes: true)
        }
        await model.reloadRemovals()
        openSettings(.archive, model, router)
    }

    private static func search(_ query: String, in model: AppModel) {
        model.search.scope = .allNumbers
        model.search.query = query
        model.search.isPresented = true
    }

    /// Opens a message from the middle of the long chat, as a search result would.
    private static func showHit(_ model: AppModel) async {
        let hits = try? await model.client.search("الفاتورة اتبعتت", account: DemoNumbers.shop, limit: 200)
        if let hits, !hits.isEmpty {
            await model.openHit(hits[hits.count / 2])
        }
    }
}
