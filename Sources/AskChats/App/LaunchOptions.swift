import Foundation

/// Launch arguments. Screen and chat selection apply to demo mode only.
struct LaunchOptions: Equatable, Sendable {
    enum Screen: String, CaseIterable, Sendable {
        case main, confirm, progress, result, failure, search, noresults, settings
        case empty, nowhatsapp, hit
        case firstrun, addnumber, chromesetup, firefoxsetup, syncing, agents, deletions
        case `import`
        case keepautomatic, filesettings, browsersettings, deletechats
        case questionRemove = "question-remove"
        case questionAutomatic = "question-automatic"
    }

    enum Appearance: String, Sendable { case light, dark }

    var isDemo = false
    var screen = Screen.main
    var appearance: Appearance?
    var chatID: String?

    init(arguments: [String]) {
        isDemo = arguments.contains("--demo")
        appearance = Self.value(after: "--appearance", in: arguments).flatMap(Appearance.init(rawValue:))
        guard isDemo else { return }
        screen = Self.value(after: "--screen", in: arguments).flatMap(Screen.init(rawValue:)) ?? .main
        chatID = Self.value(after: "--chat", in: arguments)
    }

    var demoScenario: DemoScenario {
        switch screen {
        case .empty: .emptyArchive
        case .nowhatsapp: .noWhatsApp
        case .firstrun: .firstRun
        case .syncing: .syncing
        default: .standard
        }
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
