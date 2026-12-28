import AskChatsCore
import SwiftUI

/// The numbers that can be added, the places that need one step first, and how to find a missing number.
struct AddNumberList: View {
    /// More rows than this scroll.
    private static let listMaxHeight: CGFloat = 280

    let model: AppModel
    @State private var contentHeight: CGFloat = 0

    private var numbers: [AccountID] { model.numbersToAdd }
    private var steps: [Place] { model.places.needingStep }

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            Text(Strings.AddNumber.title).font(.title3.weight(.semibold))
            if numbers.isEmpty && steps.isEmpty {
                Text(Strings.AddNumber.noneFound)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                rows
            }
            Text(Strings.AddNumber.missingHelp)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            footer
        }
    }

    /// Scrolls only when there are more rows than fit.
    private var rows: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.m) {
                if !numbers.isEmpty {
                    group {
                        ForEach(numbers, id: \.self, content: numberRow)
                    }
                }
                if !steps.isEmpty {
                    Text(Strings.Setup.needsStep)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    group {
                        ForEach(steps, content: stepRow)
                    }
                }
            }
            .background(
                GeometryReader { Color.clear.preference(key: ListHeightKey.self, value: $0.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
        .onPreferenceChange(ListHeightKey.self) { contentHeight = $0 }
        .frame(height: min(max(contentHeight, 1), Self.listMaxHeight))
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(.quinary, in: RoundedRectangle(cornerRadius: Theme.Radius.bubble))
    }

    private func numberRow(_ account: AccountID) -> some View {
        row {
            Text(NumberEnding.text(account))
                .font(.headline)
                .monospacedDigit()
                .accessibilityLabel(NumberEnding.spoken(account))
        } button: {
            Button(Strings.AddNumber.add) { Task { await model.add(account) } }
                .accessibilityLabel(Strings.AddNumber.addLabel(NumberEnding.digits(account)))
                .disabled(model.isAdding)
        }
    }

    private func stepRow(_ place: Place) -> some View {
        row {
            Text(place.fullTitle)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(place.fullTitle)
        } button: {
            Button(Strings.AddNumber.setUp) { model.addNumber?.setUp(place) }
                .accessibilityLabel(Strings.AddNumber.setUpLabel(place.fullTitle))
        }
    }

    private func row<Label: View, Action: View>(
        @ViewBuilder _ label: () -> Label, @ViewBuilder button: () -> Action
    ) -> some View {
        HStack(spacing: Theme.Spacing.m) {
            label()
            Spacer(minLength: Theme.Spacing.s)
            button()
        }
        .padding(.horizontal, Theme.Spacing.m)
        .padding(.vertical, Theme.Spacing.s)
    }

    private var footer: some View {
        HStack {
            Button {
                Task { await model.rescan() }
            } label: {
                if model.isScanning {
                    HStack(spacing: Theme.Spacing.s) {
                        ProgressView().controlSize(.small)
                        Text(Strings.AddNumber.looking)
                    }
                } else {
                    Text(Strings.AddNumber.lookAgain)
                }
            }
            .disabled(model.isScanning)
            Spacer()
            Button(Strings.App.done) { model.closeAddNumber() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.large)
    }
}

private struct ListHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
