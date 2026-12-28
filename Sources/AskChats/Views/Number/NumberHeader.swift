import AskChatsCore
import SwiftUI

/// Above the chats of a number: how it stands, its mode and the one next button.
struct NumberHeader: View {
    let model: AppModel
    let account: AccountID

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            HStack {
                Text(PhoneFormat.isolated(account)).font(.headline).monospacedDigit().textSelection(.enabled)
                Spacer()
                Menu {
                    NumberMenu(model: model, account: account)
                } label: {
                    Label(Strings.Number.more, systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                state(now: max(context.date, .now))
            }
            HStack {
                ModePicker(model: model, account: account)
                    .labelsHidden()
                    .fixedSize()
                Spacer()
                action
            }
        }
        .padding(Theme.Spacing.m)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private func state(now: Date) -> some View {
        let state = model.state(of: account, now: now)
        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
            NumberStateLine(state: state).font(.callout)
            ForEach(details(state), id: \.self) { detail in
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func details(_ state: NumberState) -> [String] {
        var details = state.detail.map { $0 == state.text ? [] : [$0] } ?? []
        if case .done(let report) = model.sync.progress[account], !report.notes.isEmpty {
            details.append(Strings.Number.summaryNotes(report.notes))
        }
        return details
    }

    /// What must be set up comes before syncing, so there is only ever one button.
    @ViewBuilder private var action: some View {
        if let place = model.placeNeedingSetup(account) {
            Button(title(for: model.places.nextStep(for: place), place)) {
                model.openAddNumber(setUp: place, then: account)
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button(Strings.Number.syncNow) { Task { await model.syncNow(account) } }
                .buttonStyle(.borderedProminent)
                .disabled(model.mode(account) == .never || isSyncing)
        }
    }

    private var isSyncing: Bool {
        switch model.sync.progress[account] {
        case .waiting, .running: true
        default: false
        }
    }

    private func title(for step: NextStep, _ place: Place) -> String {
        switch step {
        case .setUpChromium: Strings.Setup.setUp(place.source.appName) + "…"
        case .setUpFirefox: Strings.Setup.firefox + "…"
        case .openFullDiskAccess: Strings.Setup.openFullDisk
        default: Strings.Setup.nextStep + "…"
        }
    }
}
