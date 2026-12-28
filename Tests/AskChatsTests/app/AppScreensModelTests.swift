import AskChatsCore
import Foundation
import Testing
@testable import AskChats

private let shop = DemoNumbers.shop
private let warehouse = DemoNumbers.warehouse

@MainActor private func demoModel(_ scenario: DemoScenario = .standard) async -> AppModel {
    let model = AppModel(environment: .demo(scenario))
    await model.start()
    return model
}

@MainActor @Suite struct NumberActionTests {
    @Test func makingANumberAutomaticWaitsForTheConfirmation() async {
        let model = await demoModel()
        await model.choose(.automatic, for: warehouse)
        #expect(model.confirmingAutomatic == warehouse && model.mode(warehouse) == .ask)
        await model.confirmAutomatic(warehouse)
        #expect(model.mode(warehouse) == .automatic && model.confirmingAutomatic == nil)
        await model.choose(.never, for: warehouse)
        #expect(model.mode(warehouse) == .never && model.confirmingAutomatic == nil)
    }

    @Test func syncNowConfirmsAnAskNumberAndRefusesOneSetToNever() async {
        let model = await demoModel()
        await model.syncNow(warehouse)
        #expect(model.backup.request?.account == warehouse)
        model.backup.close()
        await model.syncNow(DemoNumbers.oldOffers)
        #expect(model.backup.request == nil && model.notice?.contains("Never") == true)
    }

    @Test func syncNowShowsTheMissingStepInsteadOfAConfirmation() async {
        let model = await demoModel()
        await model.syncNow(DemoNumbers.sales)
        #expect(model.backup.request == nil && model.stepPlace?.id == DemoMac.firefoxSales)
        #expect(model.sheet?.id == "add number")
    }

    @Test func switchingANumberOffDropsItsOpenQuestions() async {
        let model = await demoModel()
        model.sync.ask(.sync(warehouse))
        #expect(model.state(of: warehouse).text == Strings.Status.waitingForYou)
        await model.choose(.never, for: warehouse)
        #expect(model.sync.questions.isEmpty)
    }

    @Test func namedNumbersComeFirst() async {
        let model = await demoModel()
        #expect(model.numbers == [shop, DemoNumbers.oldOffers, warehouse])
    }

    @Test func aScanAskedForDuringAScanIsWaitedFor() async {
        let model = AppModel(environment: .demo())
        async let first: Void = model.rescan()
        await model.rescan()
        #expect(!model.sources.isEmpty && !model.isScanning)
        await first
    }

    @Test func numbersFoundOnTheMacAreNotListedUntilTheyAreAdded() async {
        let model = await demoModel()
        #expect(!model.numbers.contains(DemoNumbers.sales))
        #expect(model.numbersToAdd.contains(DemoNumbers.sales))
        #expect(model.state(of: DemoNumbers.sales).text == "Never synced")
        #expect(model.placeNeedingSetup(DemoNumbers.sales)?.id == DemoMac.firefoxSales)
        #expect(model.placeNeedingSetup(shop) == nil)
    }

    @Test func whatTheUserOpenedStaysInFrontOfAnAgentsQuestion() async {
        let model = await demoModel()
        let question = AppQuestion.automatic(warehouse)
        model.sync.ask(question)
        #expect(model.sheet == .question(question))
        model.startDeleting(shop)
        #expect(model.sheet?.id.hasPrefix("delete") == true)
        model.deletion = nil
        await model.answer(question, yes: false)
        #expect(model.sheet == nil && model.mode(warehouse) == .ask)
    }

    @Test func firstRunIsShownOnceAndOnlyTurnsOnWhatWasChosen() async {
        let model = await demoModel(.firstRun)
        #expect(model.showsFirstRun)
        #expect(model.numbers.isEmpty && model.numbersToAdd.count == 4)
        await model.finishFirstRun(automatic: [shop])
        #expect(!model.showsFirstRun)
        #expect(model.numbers == [shop] && model.mode(shop) == .automatic)
        #expect(model.sync.progress[shop] != nil && model.sync.progress[warehouse] == nil)
        #expect(model.numbersToAdd.contains(warehouse))
    }

    @Test func anArchiveWithChatsHasNoFirstRun() async {
        #expect(await !demoModel().showsFirstRun)
        #expect(await !demoModel(.emptyArchive).showsFirstRun)
    }
}

@MainActor @Suite struct DeletionTests {
    @Test func oneChatIsPreviewedDeletedAndRestored() async throws {
        let model = await demoModel()
        model.startDeleting(shop, chatID: DemoData.longChatID)
        let deletion = try #require(model.deletion)
        await deletion.load()
        #expect(deletion.preview?.messages == DemoData.longHistoryCount && deletion.canDelete)
        await model.finishDeleting(deletion)
        #expect(model.deletion == nil && model.removals.map(\.messages) == [DemoData.longHistoryCount])
        #expect(await model.removedChatName(DemoData.longChatID, account: shop) == "Delivery team")
        await model.restore(try #require(model.removals.first))
        #expect(model.removals.isEmpty)
    }

    @Test func nothingCanBeDeletedBeforeSomethingIsChosenAndCounted() async throws {
        let model = await demoModel()
        model.startDeleting(shop)
        let deletion = try #require(model.deletion)
        #expect(!deletion.canDelete)
        deletion.scope = .oneChat
        await deletion.load()
        #expect(deletion.request == nil && deletion.preview == nil && !deletion.canDelete)
        deletion.scope = .beforeDate
        deletion.before = Date(timeIntervalSince1970: 0)
        await deletion.refresh()
        #expect(deletion.preview?.messages == 0 && !deletion.canDelete)
    }
}

@MainActor @Suite struct AgentDeletionTests {
    @Test func aChatDeletedForAnAgentKeepsItsNameInTheList() async throws {
        let model = await demoModel()
        let request = RemovalRequest(account: warehouse, chatID: "201000000041@c.us")
        let question = AppQuestion.remove(request, try await model.client.previewRemoval(request))
        model.sync.ask(question)
        await model.answer(question, yes: true)
        #expect(await model.removedChatName("201000000041@c.us", account: warehouse) == "Karim (driver)")
    }
}

@MainActor @Suite struct ImportModelTests {
    private func opened(_ work: WorkTracker = WorkTracker()) async -> ImportModel {
        let model = ImportModel(importer: DemoImporter(), work: work)
        await model.open([])
        return model
    }

    @Test func theOwnerIsAlwaysAskedWhenUnknown() async throws {
        let model = await opened()
        #expect(model.items.map(\.owner) == [.unknown, .name("Shop")])
        #expect(model.failures.map(\.fileName) == ["holiday-photos.zip"])
        #expect(!model.canImport)
        model.setOwner(.wroteNothing, for: try #require(model.items.first).id)
        #expect(model.canImport)
    }

    @Test func anotherNumberForgetsTheChosenChat() async throws {
        let model = await opened()
        let team = try #require(model.items.last)
        #expect(team.chatID == DemoData.longChatID)
        await model.setAccount(warehouse, for: team.id)
        #expect(model.items.last?.chatID == nil && model.items.last?.matches == [])
        #expect(model.items.last?.account == warehouse)
    }

    @Test func theDateOrderCanBeCorrectedWithoutLosingTheAnswers() async throws {
        let model = await opened()
        let id = try #require(model.items.first).id
        model.setOwner(.name("Nile Print"), for: id)
        await model.setDateOrder(.monthDayYear, for: id)
        #expect(model.items.first?.dateOrder == .monthDayYear && model.items.first?.owner == .name("Nile Print"))
    }

    @Test func openingMoreFilesDoesNotReplaceAnImportThatIsRunning() async throws {
        let model = await opened()
        model.setOwner(.wroteNothing, for: try #require(model.items.first).id)
        let running = Task { await model.start() }
        while !model.isWorking { await Task.yield() }
        await model.open([])
        #expect(model.isWorking)
        await running.value
        #expect(model.items.isEmpty)
    }

    @Test func importingCountsAsWorkAndReportsEachChat() async throws {
        let work = WorkTracker()
        let model = await opened(work)
        model.setOwner(.wroteNothing, for: try #require(model.items.first).id)
        var reloaded = false
        model.onFinish = {
            reloaded = true
            #expect(work.isBusy)
        }
        await model.start()
        #expect(reloaded && !work.isBusy)
        guard case .finished(let outcomes) = model.stage else {
            Issue.record("The import must end with a result.")
            return
        }
        #expect(outcomes.map(\.chatName) == ["أستاذ عادل", "Delivery team"])
        await model.close()
        #expect(!model.isPresented)
    }

    @Test func filesAreOnlyMentionedWhenThereAreSome() {
        #expect(Strings.Import.files(present: 0, missing: 0).isEmpty)
        #expect(Strings.Import.files(present: 31, missing: 4) == "31 files, 4 not in the export")
    }

    @Test func aTypedNumberMayUseArabicDigitsAndSpaces() {
        #expect(ImportModel.account(typed: "+20 100 000 0009")?.rawValue == "201000000009")
        #expect(ImportModel.account(typed: "٢٠١٠٠٠٠٠٠٠٠٩")?.rawValue == "201000000009")
        #expect(ImportModel.account(typed: "123") == nil)
    }
}

@MainActor @Suite struct AgentsModelTests {
    @Test func anAgentIsConnectedAndDisconnected() async {
        let model = AgentsModel(agents: DemoAgent.all())
        model.refresh()
        #expect(model.statuses.map(\.isConnected) == [true, false])
        await model.setConnected(true, name: "Codex")
        #expect(model.statuses.map(\.isConnected) == [true, true])
        await model.setConnected(false, name: "Claude Code")
        #expect(model.statuses.map(\.isConnected) == [false, true])
    }
}
