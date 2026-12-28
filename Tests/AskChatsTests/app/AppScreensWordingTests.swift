import AskChatsCore
import Foundation
import Testing
@testable import AskChats

private let shop = DemoNumbers.shop

@Suite struct NumberStateWordingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(
        minutesAgo: Double? = nil, _ progress: SyncProgress? = nil, isAsked: Bool = false
    ) -> NumberState {
        let synced = minutesAgo.map { now.addingTimeInterval(-60 * $0) }
        return NumberState.of(lastSync: synced, caughtUp: synced, progress: progress, isAsked: isAsked, now: now)
    }

    @Test func aRecentSyncIsUpToDateAndAnOldOneIsOnlyDated() {
        #expect(state(minutesAgo: 5) == NumberState(text: "Up to date · 5 min ago", tone: .good))
        #expect(state(minutesAgo: 0).text == "Up to date · just now")
        #expect(state(minutesAgo: 180).text == "Up to date · 3 h ago")
        #expect(state(minutesAgo: 16 * 1_440) == NumberState(text: "Synced 16 days ago", tone: .plain))
        #expect(state().text == "Never synced")
    }

    @Test func aRunningSyncShowsItsStep() {
        #expect(state(minutesAgo: 5, .running(.readingMessages(done: 2_400, total: 9_100))).text
            == "Syncing · 2,400 of 9,100")
        #expect(state(.running(.openingWhatsApp)).text == "Syncing · opening WhatsApp")
        #expect(state(.running(.savingFiles(done: 3, total: 18))).text == "Syncing · files 3 of 18")
        #expect(state(.waiting).tone == .busy)
    }

    @Test func aQuestionAndAnErrorAreSaidInWords() {
        #expect(state(minutesAgo: 5, isAsked: true).text == "Waiting for your OK")
        #expect(state(.needsYes).text == "Waiting for your OK")
        let failed = state(minutesAgo: 5, .failed("Open the app first."))
        #expect(failed.text == "Open the app first." && failed.tone == .problem)
        #expect(state(.off).text == "Not synced: set to Never")
    }

    @Test func aSyncThatWasNotUpToDateSaysHowRecentTheDataIs() {
        var report = SyncReport(
            account: shop, source: "x", finishedAt: now.addingTimeInterval(-120), messages: MergeResult(),
            newestMessageAt: now.addingTimeInterval(-7_200), isUpToDate: false)
        let behind = state(minutesAgo: 2, .done(report))
        #expect(behind.text == "Synced 2 min ago, WhatsApp was still receiving")
        #expect(behind.detail?.contains("newest message saved is from") == true)
        report.isUpToDate = true
        #expect(state(minutesAgo: 2, .done(report)).text == "Up to date · 2 min ago")
    }

    @Test func modesHaveNamesAndOneSentence() {
        #expect([SyncMode.automatic, .ask, .never].map(\.title) == ["Automatic", "Ask every time", "Never"])
        #expect(SyncMode.automatic.help.contains("only reads"))
    }

    @Test func chromeSetUpIsExplainedByItsShortName() {
        #expect(Strings.Setup.setUp("Google Chrome") == "Set Up Chrome")
        #expect(Strings.Setup.setUp("Brave") == "Set Up Brave")
        #expect(Strings.Setup.chromiumHelp("Google Chrome").hasPrefix("Chrome closes and opens again."))
    }

    @Test func theNewScreensCanBeNamedOnTheCommandLine() {
        for name in ["firstrun", "addnumber", "chromesetup", "firefoxsetup", "syncing", "question-remove",
                     "question-automatic", "import", "agents", "deletions"] {
            #expect(LaunchOptions(arguments: ["--demo", "--screen", name]).screen.rawValue == name)
        }
        #expect(LaunchOptions(arguments: ["--demo", "--screen", "firstrun"]).demoScenario == .firstRun)
    }
}

@Suite struct FileChoiceTests {
    @Test func everythingButVideoIsSavedUntilTheUserChoosesOtherwise() {
        let preferences = Preferences.memory()
        #expect(preferences.syncSettings.fileKinds == [.image, .document, .voice, .audio])
        preferences.setFileChoices([.voice])
        #expect(preferences.syncSettings.fileKinds == [.voice, .audio])
        preferences.setFileChoices([])
        #expect(preferences.syncSettings.fileKinds.isEmpty)
    }
}
