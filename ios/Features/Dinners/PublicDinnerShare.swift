import CoreDomain
import SwiftUI

private func publicDinnerText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PublicDinnerShare")
}

/// A locator for a bundled original. Never send the caller's template, a local
/// identifier, a shopping shortfall or the ingredients the sender entered.
struct PublicDinnerLink: Identifiable {
    let id: String
    let recipe: MealTemplate

    init?(recipe candidate: MealTemplate) {
        guard let code = DinnerPatternCatalog.shareCode(for: candidate),
              let original = DinnerPatternCatalog.patterns.first(where: { $0 == candidate }) else { return nil }
        id = code
        recipe = original
    }

    init?(url: URL, scheme: String?) {
        guard let scheme, !scheme.isEmpty, url.host == "dinner" else { return nil }
        let code = url.lastPathComponent
        guard url.absoluteString == "\(scheme)://dinner/\(code)",
              let original = DinnerPatternCatalog.patterns.first(where: {
                  DinnerPatternCatalog.shareCode(for: $0) == code
              }) else { return nil }
        self.init(recipe: original)
    }

    var page: URL? {
        // Enable only after the companion site's deployed catalog has been checked.
        #if PUBLIC_DINNER_PAGES_LIVE
        return URL(string: "https://api.roominthecart.com/dinner/" + id)
        #else
        return nil
        #endif
    }

    var recipeText: String {
        let serves = String(format: pantryMealText("Serves %@"), locale: .current, recipe.servings.description)
        let items = recipe.ingredients.map { "• " + $0.name + " · " + $0.reviewedAmountLabel }
        let steps = (recipe.recipeSteps ?? []).enumerated().map { "\($0.offset + 1). " + $0.element.instruction }
        return [recipe.title, serves, items.joined(separator: "\n"), steps.joined(separator: "\n")].joined(separator: "\n\n")
    }
}

struct PublicDinnerShare: View {
    let recipe: MealTemplate

    var body: some View {
        if let link = PublicDinnerLink(recipe: recipe) {
            Group {
                if let page = link.page {
                    ShareLink(item: page) {
                        Label(publicDinnerText("Share recipe link"), systemImage: "square.and.arrow.up")
                    }
                } else {
                    ShareLink(item: link.recipeText) {
                        Label(publicDinnerText("Share recipe"), systemImage: "square.and.arrow.up")
                    }
                }
            }
            .buttonStyle(.borderless)
            .accessibilityHint(publicDinnerText("Only the original recipe is shared."))
            .accessibilityIdentifier("publicDinner.share." + link.id)
        }
    }
}

/// Opening the public locator never joins a household or writes to a workspace.
struct PublicDinnerReader: View {
    let link: PublicDinnerLink
    @State private var checked = Set<Int>()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let recipe = link.recipe
        let steps = recipe.recipeSteps ?? []
        NavigationStack {
            WorkingForm {
                Section {
                    Text(verbatim: recipe.title).marketJournalTitle(.title).accessibilityAddTraits(.isHeader)
                    MealFacts(recipe: recipe)
                    PublicDinnerShare(recipe: recipe)
                }
                Section(publicDinnerText("Ingredients")) {
                    ForEach(recipe.ingredients) { MealIngredientLine(ingredient: $0) }
                }
                Section {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        MealInstructionRow(index: index, instruction: step.instruction, checked: $checked)
                    }
                } header: { MealMethodHeading(total: steps.count, checked: checked.count) }
            }
            .navigationTitle(publicDinnerText("Shared recipe"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Done")) { dismiss() }
                }
            }
        }
    }
}
