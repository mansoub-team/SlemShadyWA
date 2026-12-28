import AskChatsCore
import SwiftUI

@main
struct AskChatsApp: App {
    static let mainWindowID = "main"
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        // Otherwise AppKit takes argument values such as `confirm` for files to open and shows no window.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
    }

    var body: some Scene {
        Window(Strings.App.name, id: Self.mainWindowID) {
            RootView(launch: delegate.launch) { model in MainWindow(model: model) }
                .moveToApplicationsHint(delegate.launch.updater)
        }
        .defaultSize(Theme.Size.mainWindow)
        .commands {
            AppCommands(model: delegate.launch.model, updater: delegate.launch.updater, router: delegate.launch.router)
        }

        Settings {
            RootView(launch: delegate.launch) { model in
                SettingsView(
                    model: model, reminder: delegate.launch.reminder, loginItem: delegate.launch.loginItem,
                    updater: delegate.launch.updater, router: delegate.launch.router)
            }
        }

        MenuBarExtra {
            if let model = delegate.launch.model {
                MenuBarContent(model: model)
            } else {
                Button(Strings.Menu.quit) { NSApp.terminate(nil) }
            }
        } label: {
            MenuBarLabel(router: delegate.launch.router, model: delegate.launch.model)
        }
        .menuBarExtraStyle(.menu)
    }
}

/// Shows the content, or why the archive could not be opened.
struct RootView<Content: View>: View {
    let launch: Launch
    @ViewBuilder let content: (AppModel) -> Content

    var body: some View {
        if let model = launch.model {
            content(model).tint(Theme.Colors.accent)
        } else {
            ContentUnavailableView(
                Strings.App.openFailedTitle, systemImage: "exclamationmark.triangle",
                description: Text(launch.failure ?? ""))
                .frame(minWidth: 480, minHeight: 320)
        }
    }
}

struct AppCommands: Commands {
    let model: AppModel?
    let updater: Updater
    let router: WindowRouter

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(Strings.Update.check) { updater.checkNow() }
                .disabled(!updater.canCheck)
        }
        CommandGroup(after: .newItem) {
            Button(Strings.Number.syncNow) {
                guard let model, let account = model.currentAccount else { return }
                router.openMain()
                Task { await model.syncNow(account) }
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(model?.canSyncNow != true)
            Button(Strings.AddNumber.button) {
                router.openMain()
                model?.openAddNumber()
            }
            .disabled(model == nil)
            Button(Strings.Import.menu) {
                router.openMain()
                model?.importFromPhone()
            }
                .disabled(model == nil)
        }
        CommandGroup(after: .textEditing) {
            Button(Strings.Search.prompt) { model?.search.isPresented = true }
                .keyboardShortcut("f")
        }
        CommandGroup(after: .toolbar) {
            Button(Strings.App.refresh) {
                Task { await model?.rescan() }
            }
            .keyboardShortcut("r")
        }
    }
}
