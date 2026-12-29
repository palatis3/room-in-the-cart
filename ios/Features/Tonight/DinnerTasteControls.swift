import CoreDomain
import SwiftUI

func tasteText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "DinnerTaste")
}

extension TonightMealModel.IdeaFilter {
    var label: String {
        switch self {
        case .all: tasteText("All ideas")
        case .useFirst: tasteText("Use first")
        case .different: tasteText("Something different")
        case .noShopping: tasteText("No shopping needed")
        case .quick: tasteText("20 minutes or less")
        }
    }
}

extension TonightMealModel.TasteReason {
    var label: String {
        switch self {
        case .lessOften: tasteText("You asked to see this less often.")
        case .bookmarked: tasteText("You bookmarked this recipe.")
        case .pinned: tasteText("On your Cook soon list.")
        case .liked: tasteText("You gave this dinner positive feedback.")
        case .effort: tasteText("You marked this as too much effort.")
        }
    }
}

struct DinnerTasteControls: View {
    @Binding var filter: TonightMealModel.IdeaFilter
    let taste: DinnerTaste?
    let save: (DinnerTaste.Change) -> Void
    @State private var confirming: DinnerTaste?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(TonightMealModel.IdeaFilter.allCases, id: \.self) { choice in
                    Button { filter = choice } label: {
                        Label(choice.label, systemImage: filter == choice ? "checkmark.circle.fill" : "circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(filter == choice ? .isSelected : [])
                    .disabled(choice == .different && taste == nil)
                }
                if filter == .different {
                    Text(tasteText("Skips bookmarks, Cook soon, recent feedback and dinners you asked to see less often."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                Divider()
                if let taste {
                    Text(tasteText("Your pantry and meal preferences come first. Personal choices only sort similar matches on this iPhone."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    if !taste.useSavedChoices {
                        Button(tasteText("Use bookmarks, Cook soon and feedback again")) { save(.useSaved) }
                            .buttonStyle(.borderless).frame(minHeight: 44)
                    }
                    if taste.useSavedChoices || !taste.lessOften.isEmpty {
                        Button(tasteText("Reset idea order")) { confirming = taste }
                            .buttonStyle(.borderless).frame(minHeight: 44)
                            .accessibilityIdentifier("pantryMeals.resetTaste")
                    }
                } else {
                    Text(tasteText("Personal sorting is unavailable. Refresh to try again."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
        } label: {
            Label(filter == .all ? tasteText("Filters and idea order") : filter.label,
                  systemImage: "line.3.horizontal.decrease.circle")
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
        }
        .confirmationDialog(tasteText("Reset idea order?"), isPresented: Binding(
            get: { confirming != nil && confirming == taste },
            set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible) {
            Button(tasteText("Reset idea order"), role: .destructive) { save(.reset) }
            Button(ledgerText("Cancel"), role: .cancel) {}
        } message: {
            Text(tasteText("This clears “Show less often” and stops using bookmarks, Cook soon and feedback to sort ideas. Your saved recipes, feedback and meal restrictions stay the same."))
        }
        .privacySensitive()
    }
}
