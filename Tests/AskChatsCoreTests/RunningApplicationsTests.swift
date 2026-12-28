import Foundation
import Testing
@testable import AskChatsCore

@Suite("Which apps are running")
struct RunningApplicationsTests {
    @Test("One wrong \"none\" from macOS is not believed")
    func oneEmptyAnswer() {
        var answers: [[Int]] = [[], [7]]
        let found = RunningApplications.confirmed(pause: 0) { answers.removeFirst() }
        #expect(found == [7])
        #expect(answers.isEmpty)
    }

    @Test("A running app is not asked about twice")
    func firstAnswerCounts() {
        var asked = 0
        let found = RunningApplications.confirmed(pause: 0) { asked += 1; return [7] }
        #expect(found == [7])
        #expect(asked == 1)
    }

    @Test("An app that is closed stays closed after every try")
    func closed() {
        var asked = 0
        let found = RunningApplications.confirmed(tries: 3, pause: 0) { () -> [Int] in asked += 1; return [] }
        #expect(found.isEmpty)
        #expect(asked == 3)
    }

    @Test("An app that does not exist is not running")
    func unknownApp() {
        #expect(!ScanEnvironment.runningApplicationCheck("com.example.askchats.no-such-app"))
    }
}
