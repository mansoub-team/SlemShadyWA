import AskChatsCore
import SwiftUI

/// Adds a number found on this Mac: its last four digits and one button, or the one step a place still needs.
struct AddNumberSheet: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: Theme.Spacing.l) {
            if model.environment.isDemo { DemoBadge() }
            if let place = model.stepPlace {
                AddNumberStep(model: model, place: place)
            } else {
                AddNumberList(model: model)
            }
        }
        .padding(Theme.Spacing.xl)
        .frame(width: Theme.Size.sheetWidth)
        // Looks at the Mac again as it opens; what was found before shows at once.
        .task { await model.rescan() }
        .onChange(of: model.stepPlace?.id) { old, new in
            if old != nil, new == nil { Task { await model.stepFinished() } }
        }
    }
}

/// The step of one place, inside the sheet. Back returns to the list.
private struct AddNumberStep: View {
    let model: AppModel
    let place: Place

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.m) {
            Text(place.fullTitle)
                .font(.title3.weight(.semibold))
                .lineLimit(2)
            PlaceStepView(model: model, place: place)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button(Strings.AddNumber.back) { model.addNumber?.backToList() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
            }
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: place.id) { await watchFirefox() }
        .onChange(of: place.id) { model.places.problem = nil }
    }

    /// "Connected" shows by itself once the add-on calls in.
    private func watchFirefox() async {
        guard place.kind == .firefox else { return }
        while !Task.isCancelled {
            await model.places.refreshFirefox()
            try? await Task.sleep(for: .seconds(2))
        }
    }
}
