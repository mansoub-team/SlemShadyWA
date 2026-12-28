import AskChatsCore
import Foundation
import Testing
@testable import AskChats

private let shop = DemoNumbers.shop
private let warehouse = DemoNumbers.warehouse
private let newLine = DemoNumbers.newLine
private let sales = DemoNumbers.sales

@MainActor private func addModel(_ scenario: DemoScenario = .standard) async -> AppModel {
    let model = AppModel(environment: .demo(scenario))
    await model.start()
    return model
}

private func source(
    _ id: String, _ account: AccountID?, _ readiness: Readiness = .ready, kind: SourceKind = .chromiumBrowser
) -> DetectedSource {
    DetectedSource(id: id, kind: kind, appName: "App", bundleID: "b", account: account, readiness: readiness)
}

@Suite struct AddNumberCandidateTests {
    @Test func aNumberFoundInSeveralPlacesIsOneRowAndAddedOnesAreLeftOut() {
        let found = AddNumberModel.candidates(
            added: [shop],
            sources: [source("a", warehouse), source("b", warehouse, .needsAppOpen), source("c", shop), source("d", newLine)])
        #expect(found == [warehouse, newLine])
    }

    @Test func numbersFoundOnlyWhereSyncingCannotWorkAreLeftOut() {
        let unsupported = Readiness.notSupportedYet("x")
        let found = AddNumberModel.candidates(
            added: [],
            sources: [source("a", shop, unsupported, kind: .otherApp), source("b", warehouse, unsupported),
                      source("c", warehouse), source("d", nil, .needsWhatsAppTab)])
        #expect(found == [warehouse])
    }

    @Test func theOrderDoesNotDependOnTheOrderOfTheScan() {
        let one = AddNumberModel.candidates(added: [], sources: [source("a", sales), source("b", newLine)])
        let two = AddNumberModel.candidates(added: [], sources: [source("b", newLine), source("a", sales)])
        #expect(one == two && one == [newLine, sales])
    }

    @Test func aNumberShowsOnlyItsLastFourDigitsAndIsSpokenInWords() {
        #expect(NumberEnding.text(shop) == "\u{2066}•••• 0001\u{2069}")
        #expect(!NumberEnding.text(shop).contains("20100"))
        #expect(NumberEnding.spoken(shop) == "number ending in 0001")
    }
}

@MainActor @Suite struct AddNumberFlowTests {
    @Test func theSidebarListsAddedNumbersOnlyAndTheOthersWaitToBeAdded() async {
        let model = await addModel()
        #expect(model.numbers == [shop, DemoNumbers.oldOffers, warehouse])
        #expect(model.numbersToAdd == [newLine, sales])
        #expect(model.summary(newLine) == nil)
    }

    @Test func addingANumberCreatesItsRowSelectsItAndOnlyAsksForTheFirstSync() async {
        let model = await addModel()
        model.openAddNumber()
        await model.add(newLine)
        #expect(model.mode(newLine) == .ask && model.numbers.contains(newLine))
        #expect(model.currentAccount == newLine)
        #expect(model.addNumber == nil && model.backup.request?.account == newLine)
        // Adding reads nothing: no sync was started and the archive holds no chat for it.
        #expect(model.sync.progress[newLine] == nil && model.chats.isEmpty)
        #expect(model.numbersToAdd == [sales])
    }

    @Test func aNumberThatNeedsAStepShowsTheStepInTheSheetAfterItIsAdded() async {
        let model = await addModel()
        model.openAddNumber()
        await model.add(sales)
        #expect(model.numbers.contains(sales) && model.currentAccount == sales)
        #expect(model.backup.request == nil)
        #expect(model.addNumber?.settingUp == DemoMac.firefoxSales && model.addNumber?.continuing == sales)
        #expect(model.stepPlace?.id == DemoMac.firefoxSales)
    }

    @Test func afterTheStepTheFirstSyncIsConfirmed() async throws {
        var environment = AppEnvironment.demo()
        var machine = environment.machine
        machine.pause = { _ in }
        environment.machine = machine
        let model = AppModel(environment: environment)
        await model.start()
        await model.add(sales)
        #expect(model.stepPlace != nil)
        model.places.setUpFirefox(profileID: DemoMac.firefoxProfile)
        await model.places.waitForFirefox()
        #expect(model.stepPlace == nil)
        await model.stepFinished()
        #expect(model.addNumber == nil && model.backup.request?.account == sales)
    }

    @Test func aStepOpenedFromTheListReturnsToTheListWithoutSyncing() async throws {
        let model = await addModel()
        model.openAddNumber()
        let place = try #require(model.places.needingStep.first)
        model.addNumber?.setUp(place)
        #expect(model.stepPlace?.id == place.id)
        model.addNumber?.backToList()
        #expect(model.stepPlace == nil && model.addNumber != nil)
        await model.stepFinished()
        #expect(model.addNumber != nil && model.backup.request == nil)
    }

    @Test func onlyPlacesWithoutAReadableNumberNeedAStepFirst() async {
        let model = await addModel()
        #expect(model.places.needingStep.map(\.id) == [DemoMac.chromePersonal])
    }

    @Test func theSheetComesAfterWhatTheUserOpenedAndBeforeAnAgentsQuestion() async {
        let model = await addModel()
        model.sync.ask(.automatic(warehouse))
        model.openAddNumber()
        #expect(model.sheet?.id == "add number")
        model.startDeleting(shop)
        #expect(model.sheet?.id.hasPrefix("delete") == true)
        model.deletion = nil
        model.closeAddNumber()
        #expect(model.sheet == .question(.automatic(warehouse)))
    }

    @Test func aSelectionThatIsNoLongerANumberFallsBackToTheFirstOne() async {
        let model = await addModel()
        await model.select(.account(newLine))
        await model.reload()
        #expect(model.currentAccount == model.accounts.first?.id)
        #expect(model.currentAccount != newLine)
    }

    @Test func withoutNumbersNothingIsSelectedAndTheFoundOnesWaitToBeAdded() async {
        let model = await addModel(.emptyArchive)
        #expect(model.numbers.isEmpty && model.currentAccount == nil)
        #expect(model.numbersToAdd == [shop, warehouse, newLine, sales])
    }

    @Test func theReminderOnlyAsksAboutNumbersThatWereAdded() async {
        let model = await addModel()
        await model.askAboutMostOverdue()
        #expect(model.backup.request?.account == warehouse)
        let empty = await addModel(.emptyArchive)
        await empty.askAboutMostOverdue()
        #expect(empty.backup.request == nil && empty.addNumber != nil)
    }

    @Test func startingWithNothingChosenLeavesEveryNumberUnadded() async {
        let model = await addModel(.firstRun)
        await model.finishFirstRun(automatic: [])
        #expect(model.numbers.isEmpty && model.numbersToAdd.count == 4 && !model.showsFirstRun)
        #expect(model.sync.progress.isEmpty)
    }
}
