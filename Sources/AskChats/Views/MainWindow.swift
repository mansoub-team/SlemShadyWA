import AskChatsCore
import SwiftUI

struct MainWindow: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.showsFirstRun {
                FirstRunView(model: model)
            } else {
                VStack(spacing: 0) {
                    split
                    SyncStatusBar(model: model)
                }
            }
        }
        // Sheets are closed by their own buttons only, so that no system dismissal answers a question.
        .sheet(item: Binding(get: { model.sheet }, set: { _ in })) { sheet in
            content(of: sheet).interactiveDismissDisabled()
        }
        .numberDialogs(model)
        .alert(Strings.App.errorTitle, isPresented: isShown(\.errorMessage)) {
            Button(Strings.App.ok) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert(Strings.App.name, isPresented: isShown(\.notice)) {
            Button(Strings.App.ok) { model.notice = nil }
        } message: {
            Text(model.notice ?? "")
        }
        .frame(minWidth: Theme.Size.mainWindowMinimum.width, minHeight: Theme.Size.mainWindowMinimum.height)
    }

    private var split: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } content: {
            ChatListColumn(model: model)
                .navigationSplitViewColumnWidth(min: 290, ideal: 320, max: 420)
        } detail: {
            detail.navigationSplitViewColumnWidth(min: 380, ideal: 640)
        }
        .searchable(
            text: Bindable(model.search).query, isPresented: Bindable(model.search).isPresented,
            prompt: Strings.Search.prompt)
        .toolbar { toolbar }
    }

    @ViewBuilder private var detail: some View {
        if let conversation = model.conversation {
            ConversationView(model: conversation, media: model.environment.voiceMedia).id(ObjectIdentifier(conversation))
        } else if model.hasLoaded && model.numbers.isEmpty {
            ContentUnavailableView {
                Label(Strings.AddNumber.emptyTitle, systemImage: "plus.bubble")
            } description: {
                Text(Strings.AddNumber.emptyHelp)
            } actions: {
                Button(Strings.AddNumber.button) { model.openAddNumber() }
            }
        } else {
            ContentUnavailableView(
                Strings.Empty.chooseChatTitle, systemImage: "bubble.left.and.bubble.right",
                description: Text(Strings.Empty.chooseChatHelp))
        }
    }

    @ViewBuilder private func content(of sheet: WindowSheet) -> some View {
        switch sheet {
        case .sync(let request): BackupSheet(model: model, request: request)
        case .delete(let deletion): DeleteSheet(model: model, deletion: deletion)
        case .phoneImport: ImportSheet(model: model)
        case .addNumber: AddNumberSheet(model: model)
        case .question(let question): QuestionSheet(model: model, question: question).id(question)
        }
    }

    private func isShown(_ message: ReferenceWritableKeyPath<AppModel, String?>) -> Binding<Bool> {
        Binding(get: { model[keyPath: message] != nil }, set: { if !$0 { model[keyPath: message] = nil } })
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                Task { await model.rescan() }
            } label: {
                Label(Strings.App.refresh, systemImage: "arrow.clockwise")
            }
            .help(Strings.App.refreshHelp)
            .disabled(model.isScanning)
        }
    }
}
