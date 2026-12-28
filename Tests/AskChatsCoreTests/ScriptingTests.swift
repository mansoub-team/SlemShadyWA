import Testing
@testable import AskChatsCore

private let chrome = BrowserApp(name: "Google Chrome", bundleID: chromeID, engine: .chromium)

/// Only application-free scripts run here: nothing in these tests talks to a browser.
@Suite struct ScriptingTests {
    private let echo = "on askcecho(a, b)\n  return a & \"|\" & b\nend askcecho"

    @Test func argumentsArriveAsValuesNotAsScript() async throws {
        let hostile = "\" & (do shell script \"exit 1\") & \"\\\n'; }"
        let runner = OSAScriptRunner()
        #expect(try await runner.run(echo, handler: "askcecho", arguments: [hostile, "مرحبا 👋"]) == "\(hostile)|مرحبا 👋")
    }

    @Test func manyCallsFromManyTasksAllAnswer() async throws {
        let runner = OSAScriptRunner(), script = echo
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for index in 0..<20 {
                group.addTask { try await runner.run(script, handler: "askcecho", arguments: ["\(index)", "x"]) == "\(index)|x" }
            }
            for try await isCorrect in group { #expect(isCorrect) }
        }
    }

    @Test func errorsKeepTheirNumber() async {
        let script = "on askcfail()\n  error \"refused\" number -1743\nend askcfail"
        await #expect(throws: AppleScriptError(number: -1743, message: "refused")) {
            try await OSAScriptRunner().run(script, handler: "askcfail", arguments: [])
        }
    }

    @Test func aSilentAppCannotHangTheCaller() async {
        let start = ContinuousClock().now
        await #expect(throws: AppleScriptError(number: -1712, message: "no answer in time")) {
            try await OSAScriptRunner(timeout: 1).run(
                "on askcwait()\n  delay 30\nend askcwait", handler: "askcwait", arguments: [])
        }
        #expect(ContinuousClock().now - start < .seconds(10))
    }

    @Test func aLongArgumentArrivesWhole() async throws {
        let long = String(repeating: "false_201000000009@c.us_3EB0 %20\n", count: 8000)
        #expect(try await OSAScriptRunner().run(echo, handler: "askcecho", arguments: [long, "end"]) == "\(long)|end")
    }

    @Test func turnsSystemErrorsIntoWhatToDo() {
        func mapped(_ number: Int, _ message: String = "", _ browser: BrowserApp = chrome) -> SourceError {
            .scripting(AppleScriptError(number: number, message: message), browser: browser)
        }
        guard case .notReady(.needsPermission(let permission)) = mapped(-1743) else { Issue.record("-1743"); return }
        #expect(permission.contains("System Settings > Privacy & Security > Automation"))
        let off = "Executing JavaScript through AppleScript is turned off. To turn it on, from the menu bar…"
        guard case .notReady(.needsSetting(let setting)) = mapped(12, off) else { Issue.record("setting"); return }
        #expect(setting.contains("View > Developer > Allow JavaScript from Apple Events"))
        let safari = "You must enable 'Allow JavaScript from Apple Events' in the Developer section"
        guard case .notReady(.needsSetting(let steps)) = mapped(8, safari, .safari) else { Issue.record("safari"); return }
        #expect(steps.contains("Settings > Developer"))
        #expect(mapped(-600) == .notReady(.needsAppOpen))
        #expect(mapped(-1, "failed for 201000000001") == .scriptFailed("AppleScript error -1: failed for …"))
    }

    @Test func scriptsNameTheBrowserAndNeverLaunchIt() {
        for source in [BrowserScripts.listTabs(chrome), BrowserScripts.evaluate(chrome), BrowserScripts.ask(chrome),
                       BrowserScripts.listTabs(.safari), BrowserScripts.evaluate(.safari), BrowserScripts.ask(.safari)] {
            #expect(source.contains("is not running then return"))
            #expect(source.contains("https://web.whatsapp.com/"))
        }
        #expect(BrowserScripts.literal(#"a"b\c"#) == #""a\"b\\c""#)
    }

    @Test func encodesEverythingThatIsNotPlain() {
        #expect(BrowserTabs.percentEncoded("a b%#?&\n'é") == "a%20b%25%23%3F%26%0A%27%C3%A9")
    }
}
