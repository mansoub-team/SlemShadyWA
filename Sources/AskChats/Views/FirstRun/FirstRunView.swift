import AskChatsCore
import SwiftUI

/// The first thing a new user sees: what was found, which numbers to keep up to date, and Start.
struct FirstRunView: View {
    let model: AppModel
    @State private var automatic: Set<AccountID> = []

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section(Strings.FirstRun.found) {
                    if model.numbersToAdd.isEmpty {
                        Text(model.hasScanned ? Strings.FirstRun.none : Strings.Sidebar.looking)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.numbersToAdd, id: \.self, content: number)
                }
                if !model.places.needingStep.isEmpty {
                    Section(Strings.FirstRun.steps) {
                        ForEach(model.places.needingStep) { place in
                            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                                Text(place.fullTitle).font(.headline)
                                PlaceStepView(model: model, place: place)
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            footer
        }
        .frame(maxWidth: Theme.Size.firstRunWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(Strings.App.name)
        .task { await watch() }
    }

    private var header: some View {
        VStack(spacing: Theme.Spacing.s) {
            if model.environment.isDemo { DemoBadge() }
            Image(systemName: "archivebox")
                .font(.system(size: Theme.Size.firstRunSymbol))
                .foregroundStyle(Theme.Colors.accent)
                .accessibilityHidden(true)
            Text(Strings.FirstRun.title).font(.title.weight(.semibold))
            Text(Strings.FirstRun.sentence)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.top, Theme.Spacing.l)
    }

    private var footer: some View {
        VStack(spacing: Theme.Spacing.m) {
            Text(Strings.Mode.automaticHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(Strings.FirstRun.start) {
                Task { await model.finishFirstRun(automatic: automatic) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(Theme.Spacing.l)
    }

    @ViewBuilder private func number(_ account: AccountID) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Toggle(isOn: isAutomatic(account)) {
                Text(NumberEnding.text(account))
                    .font(.headline)
                    .monospacedDigit()
                    .accessibilityLabel(NumberEnding.spoken(account))
                Text(Strings.FirstRun.automatic).font(.callout).foregroundStyle(.secondary)
            }
            if let place = model.placeNeedingSetup(account) {
                Divider()
                PlaceStepView(model: model, place: place)
            }
        }
    }

    private func isAutomatic(_ account: AccountID) -> Binding<Bool> {
        Binding(
            get: { automatic.contains(account) },
            set: { on in
                if on { automatic.insert(account) } else { automatic.remove(account) }
            })
    }

    private func watch() async {
        while !Task.isCancelled {
            await model.places.refreshFirefox()
            try? await Task.sleep(for: .seconds(2))
        }
    }
}
