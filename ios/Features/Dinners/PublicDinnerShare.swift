import CoreDomain
import SwiftUI

func publicDinnerText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PublicDinnerShare")
}

/// A locator for a bundled original. Never send the caller's template, a local
/// identifier, a shopping shortfall or the ingredients the sender entered.
struct PublicDinnerLink: Identifiable {
    let id: String
    let recipe: MealTemplate
    static let originals = DinnerPatternCatalog.patterns.compactMap { PublicDinnerLink(recipe: $0) }

    // The sender's text can be in either language. Index only authored titles
    // and ingredient forms, independently of pantry setup and personal recipes.
    private static let titles: [UUID: String] = {
        let spanish = Bundle.main.url(forResource: "es", withExtension: "lproj").flatMap { Bundle(url: $0) }
        return Dictionary(uniqueKeysWithValues: DinnerPatternCatalog.originalLanguagePatterns.map { recipe in
            let translated = spanish?.localizedString(forKey: recipe.title, value: nil, table: "Dinners")
            return (recipe.id, recipe.title + " " + (translated ?? ""))
        })
    }()

    func matches(_ query: String) -> Bool {
        query.isEmpty || PrivateRecipeSearch.matches(query, title: Self.titles[recipe.id] ?? recipe.title,
            ingredients: recipe.ingredients.flatMap { [$0.name] + ($0.formNames ?? []) })
    }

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
              let original = Self.originals.first(where: { $0.id == code }) else { return nil }
        self = original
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
        let find = publicDinnerText("On iPhone, search for this title in Room in the Cart → Dinners → Original recipes.")
        return [recipe.title, serves, items.joined(separator: "\n"), steps.joined(separator: "\n"), find].joined(separator: "\n\n")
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

struct PublicDinnerCatalog: View {
    @State private var query = ""
    @State private var selected: PublicDinnerLink?

    var body: some View {
        let results = PublicDinnerLink.originals.filter { $0.matches(query) }
        JournalList {
            Section {
                PrivateRecipeSearchField(query: $query, identifier: "publicDinner.search")
            } footer: {
                Text(publicDinnerText("Search in English or Spanish. Check ingredients before cooking."))
            }
            Section {
                if results.isEmpty {
                    Text(tonightText("No matching recipes")).foregroundStyle(Theme.secondary)
                    Button(pantryMealText("Clear search")) { query = "" }
                }
                ForEach(results) { link in
                    Button { selected = link } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: link.recipe.title).marketJournalTitle(.title3)
                            MealFacts(recipe: link.recipe)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("publicDinner.open." + link.id)
                }
            }
        }
        .navigationTitle(publicDinnerText("Original recipes"))
        .scrollDismissesKeyboard(.interactively)
        .privacySensitive()
        .sheet(item: $selected) { PublicDinnerReader(link: $0, fromCatalog: true) }
    }
}

/// Only an explicit bookmark action can save the original in the recipient's workspace.
struct PublicDinnerReader: View {
    let link: PublicDinnerLink
    var fromCatalog = false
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
                    CatalogRecipeBookmarkButton(recipe: recipe, saveTitle: publicDinnerText("Save to Bookmarked ideas"))
                        .privacySensitive()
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
            .navigationTitle(publicDinnerText(fromCatalog ? "Original recipes" : "Shared recipe"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Done")) { dismiss() }
                        .accessibilityIdentifier("publicDinner.done")
                }
            }
        }
    }
}
