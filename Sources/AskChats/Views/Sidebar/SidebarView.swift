import AskChatsCore
import SwiftUI

/// The owner's numbers, and one quiet button to add another. Browsers and apps are not shown here.
struct SidebarView: View {
    let model: AppModel

    var body: some View {
        // Read here, not inside the binding, so the list redraws when the selection changes elsewhere.
        let current = model.sidebarSelection
        let selection = Binding(get: { current }, set: { item in Task { await model.select(item) } })
        return List(selection: selection) {
            Section(Strings.Sidebar.numbers) {
                if model.numbers.isEmpty {
                    Text(Strings.Sidebar.noNumbers).font(.callout).foregroundStyle(.secondary).selectionDisabled()
                }
                ForEach(model.numbers, id: \.self) { account in
                    NumberRow(model: model, account: account)
                        .tag(SidebarItem.account(account))
                        .contextMenu { NumberMenu(model: model, account: account) }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: Theme.Spacing.s) {
                addButton
                if model.environment.isDemo { DemoBadge() }
            }
            .padding(Theme.Spacing.s)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var addButton: some View {
        Button {
            model.openAddNumber()
        } label: {
            Label(Strings.AddNumber.button, systemImage: "plus")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Theme.Spacing.xs)
    }
}

struct DemoBadge: View {
    var body: some View {
        Label(Strings.App.demoBadge, systemImage: "theatermasks")
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.xs)
            .background(Theme.Colors.demoBadge, in: Capsule())
            .help(Strings.App.demoHelp)
            .accessibilityHint(Strings.App.demoHelp)
    }
}
