/// The AppleScript used to drive a browser. The only text built into a script is the browser's
/// bundle ID, which comes from the catalog; tab IDs and JavaScript are passed as arguments.
enum BrowserScripts {
    static let tabAddressPrefix = "https://web.whatsapp.com/"
    static let notRunning = "ASKC_NOT_RUNNING"
    static let noTab = "ASKC_NO_TAB"
    /// The page has not answered yet.
    static let noAnswer = "ASKC_NO_ANSWER"

    /// `listTabs` returns one tab ID per line.
    static let listHandler = "askclisttabs"
    static let evaluateHandler = "askcevaluate"
    static let askHandler = "askcask"
    /// How long one script waits for an answer before AskChats looks whether it should still wait.
    static let secondsPerWait = 12

    static func listTabs(_ browser: BrowserApp) -> String {
        switch browser.engine {
        case .chromium: handler("\(listHandler)()", browser, chromiumList)
        case .safari: handler("\(listHandler)()", browser, safariList)
        }
    }

    static func evaluate(_ browser: BrowserApp) -> String {
        switch browser.engine {
        case .chromium:
            chromiumOnTab("\(evaluateHandler)(askcTabID, askcCode)", browser,
                          "return execute askcTab javascript askcCode")
        case .safari:
            safariOnTab("\(evaluateHandler)(askcTabID, askcCode)", browser, "return do JavaScript askcCode in askcTab")
        }
    }

    /// Starts `askcStart` in the page, unless it is empty, then runs `askcRead` until it returns something.
    /// All in one script, because starting a script takes longer than what it does.
    static func ask(_ browser: BrowserApp) -> String {
        let signature = "\(askHandler)(askcTabID, askcStart, askcRead)"
        return switch browser.engine {
        // Only a `javascript:` address runs in the page's own world. The tab is then named by its ID: the
        // others may be moved or closed during the wait.
        case .chromium:
            chromiumOnTab(signature, browser, """
                if askcStart is not "" then set URL of askcTab to askcStart
                set askcWindowKey to id of askcWindow
                set askcTabKey to id of askcTab
                \(waiting("execute (tab id askcTabKey of window id askcWindowKey) javascript askcRead"))
                """)
        case .safari:
            safariOnTab(signature, browser, """
                if askcStart is not "" then do JavaScript askcStart in askcTab
                \(waiting("do JavaScript askcRead in askcTab"))
                """)
        }
    }

    /// Looks often at first: most answers are there within a tenth of a second.
    private static func waiting(_ question: String) -> String {
        """
        set askcWaited to 0
        set askcPause to 0.03
        repeat while askcWaited < \(secondsPerWait)
          delay askcPause
          set askcWaited to askcWaited + askcPause
          if askcPause < 0.25 then set askcPause to askcPause * 1.5
          set askcReply to \(question)
          if class of askcReply is text and askcReply is not "" then return askcReply
        end repeat
        return "\(noAnswer)"
        """
    }

    static func literal(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
    }

    /// Without the running check, `tell` would launch a browser the user has closed.
    private static func handler(_ signature: String, _ browser: BrowserApp, _ body: String) -> String {
        let application = "application id \(literal(browser.bundleID))"
        let name = signature.prefix { $0 != "(" }
        return """
            on \(signature)
              if \(application) is not running then return "\(notRunning)"
              tell \(application)
            \(body)
              end tell
              return "\(noTab)"
            end \(name)
            """
    }

    private static let chromiumList = """
        set askcOut to ""
        repeat with askcWindow in windows
          repeat with askcTab in tabs of askcWindow
            if URL of askcTab starts with "\(tabAddressPrefix)" then
              set askcOut to askcOut & ((id of askcTab) as text) & linefeed
            end if
          end repeat
        end repeat
        return askcOut
        """

    private static func chromiumOnTab(_ signature: String, _ browser: BrowserApp, _ action: String) -> String {
        handler(signature, browser, """
            repeat with askcWindow in windows
              repeat with askcTab in tabs of askcWindow
                if ((id of askcTab) as text) is askcTabID then
                  if URL of askcTab does not start with "\(tabAddressPrefix)" then return "\(noTab)"
                  \(action)
                end if
              end repeat
            end repeat
            """)
    }

    // Safari tabs have no ID, so one is made of the window's ID and the tab's position.
    private static let safariList = """
        set askcOut to ""
        repeat with askcWindow in windows
          try
            repeat with askcIndex from 1 to count of tabs of askcWindow
              if URL of tab askcIndex of askcWindow starts with "\(tabAddressPrefix)" then
                set askcOut to askcOut & ((id of askcWindow) as text) & "/" & (askcIndex as text) & linefeed
              end if
            end repeat
          end try
        end repeat
        return askcOut
        """

    private static func safariOnTab(_ signature: String, _ browser: BrowserApp, _ action: String) -> String {
        handler(signature, browser, """
            set AppleScript's text item delimiters to "/"
            set askcParts to text items of askcTabID
            set askcTab to tab ((item 2 of askcParts) as integer) of window id ((item 1 of askcParts) as integer)
            if URL of askcTab does not start with "\(tabAddressPrefix)" then return "\(noTab)"
            \(action)
            """)
    }
}
