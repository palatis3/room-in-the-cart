import CoreDomain
import SwiftUI

func threeText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ThreeFoods")
}

/// This scratchpad stays separate from inventory. Receipts and reviewed photos
/// supply names only. The shopper supplies current amounts and commitments.
enum ThreeFoods {
    struct Food: Equatable {
        var name = ""
        var amount = ""
        var held = ""
        var key: String { ThreeFoods.key(name) }
        var selectionKey: String { ThreeFoods.ingredient(name).map { ThreeFoods.key($0.name) } ?? key }
        var isBlank: Bool { name.allSatisfy(\.isWhitespace) && amount.isEmpty && held.isEmpty }

        static func number(_ source: String) -> Rational? {
            let text = source.trimmingCharacters(in: .whitespaces)
            guard text.count <= 12 else { return nil }
            let pair = text.split(separator: "/", omittingEmptySubsequences: false)
            if pair.count == 2, let n = Int64(pair[0]), let d = Int64(pair[1]) { return try? Rational(n, d) }
            let decimal = text.replacingOccurrences(of: ",", with: ".")
            let parts = decimal.split(separator: ".", omittingEmptySubsequences: false)
            // Accept either decimal keyboard, never silently shrink 1,000 to 1.
            guard parts.count <= 2 else { return nil }
            if parts.count == 2, parts[1].count == 3, parts[0].contains(where: { $0 != "0" }) { return nil }
            return try? Rational(decimal: (decimal.hasPrefix(".") ? "0" : "") + decimal)
        }
        var free: Rational? {
            guard let total = Self.number(amount),
                  let reserved = Self.number(held.isEmpty ? "0" : held) else { return nil }
            return try? total.subtracting(reserved)
        }
        var valid: Bool { (amount.isEmpty && held.isEmpty) || (!key.isEmpty && free != nil) }
    }

    static func receiptNames(_ rows: [(String, Date)]) -> [String] {
        var seen = Set<String>()
        return rows.sorted { $0.1 > $1.1 }.compactMap { name, _ in
            let normalized = Food(name: name).selectionKey
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { return nil }
            return name
        }
    }

    /// Apply only explicitly reviewed names to empty rows. Even when the
    /// picker opened earlier, existing amounts and held portions take priority.
    static func addingReviewedNames(_ names: [String], to foods: [Food]) -> [Food] {
        var rows = foods
        var used = Set(foods.map { PhotoFood.reviewKey($0.name) })
        for name in names {
            guard let slot = rows.firstIndex(where: \.isBlank) else { break }
            let candidate = Food(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !candidate.key.isEmpty, used.insert(PhotoFood.reviewKey(candidate.name)).inserted else { continue }
            rows[slot] = candidate
        }
        return rows
    }

    struct Idea: Identifiable {
        let recipe: MealTemplate
        let gap: MealIngredient?
        let needsCount: Bool
        var id: UUID { recipe.id }
    }

    static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "‑" })
            .joined(separator: " ")
    }

    static let recipes = DinnerPatternCatalog.patterns

    static let suggestions: [MealIngredient] = {
        var seen = Set<String>()
        return recipes.flatMap(\.ingredients).filter { seen.insert($0.name).inserted }
    }()

    // Keep regional wording in the starter, outside the published recipe
    // edition. Only complete, equivalent forms can accept an amount directly.
    private static let equivalentNames: [String: [String]] = [
        "Cooked rice": ["Freshly cooked rice", "Cooked white rice", "Cooked brown rice",
                        "Arroz recién cocido", "Arroz blanco cocido", "Arroz integral cocido"],
        "Cooked beans": ["Cooked black beans", "Cooked pinto beans", "Frijol cocido",
                         "Frijoles negros cocidos", "Frijoles pintos cocidos", "Frijoles bayos cocidos"],
        "Corn kernels": ["Maíz desgranado", "Elotes desgranados", "Kernels of corn"],
        "Shredded cabbage": ["Repollo finamente rallado", "Col finamente rallada"],
        "Prepared salsa": ["Salsa lista para comer", "Ready to eat salsa"],
        "Sliced bread": ["Bread slices", "Pan de caja rebanado", "Pan de molde rebanado", "Rebanadas de pan"],
        "Tomatoes": ["Tomate rojo", "Tomates rojos", "Jitomate bola", "Jitomates bola"],
        "Drained canned tuna": ["Canned tuna drained", "Drained tinned tuna", "Atún de lata escurrido",
                                "Atún en lata escurrido", "Atún escurrido de lata"],
        "Spinach": ["Baby spinach", "Spinach leaves", "Espinaca baby", "Espinacas baby", "Hojas de espinaca"],
        "Ready-to-eat peas": ["Arvejas listas para comer", "Chícharos listos para consumirse"],
        "Dry short pasta": ["Short dry pasta", "Pasta seca corta", "Dry macaroni", "Macarrones secos"],
        "Tomato sauce": ["Salsa de jitomate"],
        "Raw ground beef": ["Raw beef mince", "Raw minced beef", "Carne cruda molida de res", "Res molida cruda"],
        "Shredded cheese": ["Queso ya rallado", "Queso rallado fino", "Finely shredded cheese"]
    ]

    private struct Form {
        let ingredient: MealIngredient
        let accepted: Set<String>
        let hints: Set<String>
    }

    private static let forms: [Form] = suggestions.map { item in
        let labels = item.formNames ?? []
        let aliases = labels.flatMap { equivalentNames[$0] ?? [] }
        let accepted = Set(([item.name] + labels + aliases).map(key))
        let recipe = recipes.first { $0.ingredients.contains(item) }
        let hints = recipe.map { DinnerPatternCatalog.reviewNames(for: item, in: $0, includeGeneric: true) } ?? []
        return Form(ingredient: item, accepted: accepted, hints: accepted.union(hints.map(key)))
    }

    static func ingredient(_ name: String) -> MealIngredient? {
        let query = key(name)
        let matches = forms.filter { $0.accepted.contains(query) }
        return matches.count == 1 ? matches[0].ingredient : nil
    }

    /// Spelling corrections and generic product names can suggest a form.
    /// They never confirm preparation, make quantities available or change a recipe.
    static func suggestions(for name: String) -> [MealIngredient] {
        let query = key(name)
        guard !query.isEmpty, query.count <= 48 else { return [] }
        let words = Set(query.split(separator: " ").filter { $0.count >= 3 })
            .subtracting(["raw", "cooked", "dry", "fresh", "crudo", "cruda", "cocido", "cocida", "con", "para"])
        func rank(_ form: Form) -> Int {
            if form.hints.contains(query) { return 0 }
            if form.hints.contains(where: { $0.hasPrefix(query) }) { return 1 }
            if form.hints.contains(where: { $0.contains(query) || closeSpelling(query, $0) }) { return 2 }
            if form.hints.contains(where: { !words.isDisjoint(with: $0.split(separator: " ")) }) { return 3 }
            return 4
        }
        return forms.map { ($0.ingredient, rank($0)) }.filter { $0.1 < 4 }
            .sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    /// One insertion, omission, replacement or adjacent transposition.
    private static func closeSpelling(_ query: String, _ label: String) -> Bool {
        guard min(query.count, label.count) >= 4, abs(query.count - label.count) <= 1 else { return false }
        let lhs = Array(query), rhs = Array(label)
        guard let i = lhs.indices.first(where: { $0 >= rhs.count || lhs[$0] != rhs[$0] }) else { return true }
        if lhs.count > rhs.count { return lhs.dropFirst(i + 1).elementsEqual(rhs.dropFirst(i)) }
        if rhs.count > lhs.count { return lhs.dropFirst(i).elementsEqual(rhs.dropFirst(i + 1)) }
        if lhs.dropFirst(i + 1).elementsEqual(rhs.dropFirst(i + 1)) { return true }
        return i + 1 < lhs.count && lhs[i] == rhs[i + 1] && lhs[i + 1] == rhs[i]
            && lhs.dropFirst(i + 2).elementsEqual(rhs.dropFirst(i + 2))
    }

    /// A name match is a possible dish, never proof of enough food.
    /// Preview rows deliberately have no shopping action or stock mutation.
    struct Preview: Identifiable {
        let recipe: MealTemplate
        let unchecked: [Food]
        let missing: MealIngredient?
        let needsStove: Bool
        var id: UUID { recipe.id }
    }

    static func hasDuplicates(_ foods: [Food]) -> Bool {
        let names = foods.filter { !$0.key.isEmpty }.map(\.selectionKey)
        return Set(names).count != names.count
    }

    static func canFind(_ foods: [Food]) -> Bool {
        (2...3).contains(foods.count) && foods.filter({ !$0.key.isEmpty }).count >= 2
            && foods.allSatisfy(\.valid) && !hasDuplicates(foods)
    }

    private static func checkedEntries(_ foods: [Food], extra: Food? = nil) -> [String: Food]? {
        guard canFind(foods) else { return nil }
        var result: [String: Food] = [:]
        for food in foods {
            if let item = ingredient(food.name) { result[item.name] = food }
        }
        if let extra {
            guard let item = ingredient(extra.name), result[item.name] == nil,
                  let available = extra.free, available > .zero else { return nil }
            result[item.name] = extra
        }
        return result
    }

    struct Recovery {
        let name: String
        let dishes: [MealTemplate]
    }

    /// A sheet that outlives its question cannot apply an answer to a different search.
    struct Search: Equatable {
        let foods: [Food]
        let extra: Food?
        let profile: MealPreferenceProfile?

        func accepts(_ answer: Food, for name: String, current: Search) -> Bool {
            guard self == current, answer.name == name, let free = answer.free, free > .zero else { return false }
            if let extra { return extra.name == name }
            return recoveries(foods, profile: profile).contains { $0.name == name }
        }
    }

    /// Ask only about an absent form which completes a set of recipe names.
    /// Missing counts stay unknown, and a known deficit cannot be solved by
    /// suggesting an unrelated ingredient. Ties keep the same order in both languages.
    static func recoveries(_ foods: [Food], profile: MealPreferenceProfile?) -> [Recovery] {
        guard let entries = checkedEntries(foods), !entries.isEmpty else { return [] }
        let typed = Set(foods.map(\.key))
        var covered = Set(forms.filter { !$0.hints.isDisjoint(with: typed) }.map { $0.ingredient.name })
        // A shopper who typed a near miss needs to confirm that form in the editor.
        for food in foods where !food.isBlank && ingredient(food.name) == nil {
            if let suggestion = suggestions(for: food.name).first { covered.insert(suggestion.name) }
        }
        var options: [String: [MealTemplate]] = [:]
        for recipe in recipes {
            let absent = recipe.ingredients.filter { entries[$0.name] == nil }
            guard absent.count == 1, let name = absent.first?.name, !covered.contains(name),
                  recipe.ingredients.allSatisfy({ line in
                      guard let required = line.quantity else { return false }
                      guard let available = entries[line.name]?.free else { return true }
                      return available >= required.amount
                  }), MealEligibilityPolicy.evaluate(profile: profile, template: recipe).eligible else { continue }
            options[name, default: []].append(recipe)
        }
        return suggestions.compactMap { form in
            options[form.name].map { Recovery(name: form.name, dishes: $0) }
        }.sorted { $0.dishes.count > $1.dishes.count }
    }

    /// An explicitly measured extra food can only reveal dishes using that food
    /// and the original rows. It never expands or replaces the three editable rows.
    private static func candidates(_ entries: [String: Food], extra: Food?) -> [MealTemplate] {
        guard let extra else { return recipes }
        guard let name = ingredient(extra.name)?.name else { return [] }
        return recipes.filter { recipe in
            recipe.ingredients.contains { $0.name == name } &&
                recipe.ingredients.allSatisfy { entries[$0.name] != nil }
        }
    }

    static func previews(_ foods: [Food], profile: MealPreferenceProfile?, stovetop: Bool, extra: Food? = nil) -> [Preview] {
        guard let entries = checkedEntries(foods, extra: extra) else { return [] }
        return candidates(entries, extra: extra).compactMap { recipe -> Preview? in
            let matches = recipe.ingredients.compactMap { entries[$0.name] }
            guard matches.count >= 2, MealEligibilityPolicy.evaluate(profile: profile, template: recipe).eligible else { return nil }
            let unchecked = matches.filter { $0.free == nil }
            let stove = !stovetop && recipe.eligibilityEvidence?.requiredAppliances != []
            guard !unchecked.isEmpty || stove else { return nil }
            let missing = recipe.ingredients.filter { line in
                guard let row = entries[line.name] else { return true }
                guard let available = row.free, let required = line.quantity else { return false }
                return available < required.amount
            }
            guard missing.count < 2 else { return nil }
            return Preview(recipe: recipe, unchecked: unchecked, missing: missing.first, needsStove: stove)
        }.sorted { lhs, rhs in
            if (lhs.missing == nil) != (rhs.missing == nil) { return lhs.missing == nil }
            if lhs.recipe.ingredients.count != rhs.recipe.ingredients.count {
                return lhs.recipe.ingredients.count > rhs.recipe.ingredients.count
            }
            if lhs.needsStove != rhs.needsStove { return !lhs.needsStove }
            return false
        }
    }

    static func ideas(_ foods: [Food], profile: MealPreferenceProfile?, stovetop: Bool, extra: Food? = nil) -> [Idea] {
        guard let entries = checkedEntries(foods, extra: extra) else { return [] }
        return candidates(entries, extra: extra).compactMap { recipe -> Idea? in
            guard recipe.ingredients.filter({ entries[$0.name] != nil }).count >= 2,
                  MealEligibilityPolicy.evaluate(profile: profile, template: recipe).eligible,
                  stovetop || recipe.eligibilityEvidence?.requiredAppliances == [] else { return nil }
            var gap: MealIngredient?
            var unsure = false
            for line in recipe.ingredients {
                guard let q = line.quantity else { return nil }
                let entry = entries[line.name]
                if let value = entry?.free, value >= q.amount { continue }
                guard gap == nil else { return nil }
                gap = line
                if let entry {
                    if let free = entry.free, let short = try? q.amount.subtracting(free) {
                        gap?.quantity = Quantity(amount: short, unit: q.unit, originalLiteral: short.description)
                    } else { unsure = true }
                }
            }
            return Idea(recipe: recipe, gap: gap, needsCount: unsure)
        }
    }

    static func unused(_ foods: [Food], for recipe: MealTemplate) -> String? {
        let used = Set(recipe.ingredients.map(\.name))
        let names = foods.filter { !$0.key.isEmpty && !used.contains(ingredient($0.name)?.name ?? "") }.map(\.name)
        return names.count < 2 ? names.first : names.formatted(.list(type: .and))
    }

    struct Addition: Identifiable {
        let id = UUID()
        let item: MealIngredient
        let shop: ShoppingLedger?
        let revision: Int64
        /// A locked order stays intact. A new list must be named and reviewed before saving.
        var replacingSelection: UUID? = nil
        var destination: String {
            if replacingSelection != nil { return threeText("Groceries for two") }
            return shop?.title ?? ledgerText("Shopping list")
        }
        var alreadyListed: Bool {
            shop?.lines.contains { !$0.isTrashed && !$0.isHandled &&
                (ingredient($0.name)?.name == item.name || key($0.name) == key(item.name)) } == true
        }
        func apply(to workspace: inout LedgerWorkspace, canEdit: (UUID) -> Bool) throws {
            guard let quantity = item.quantity, quantity.amount > .zero,
                  workspace.selectedShopID == (shop?.id ?? replacingSelection),
                  shop.map({ canEdit($0.id) }) ?? true else { throw LedgerError.stalePreview }
            if let shop, let i = workspace.shops.firstIndex(where: { $0.id == shop.id && $0.revision == shop.revision }) {
                try workspace.shops[i].addManualLine(name: item.name, quantity: quantity)
            } else {
                guard shop == nil, workspace.shops.isEmpty || workspace.shops.contains(where: { $0.id == replacingSelection }) else { throw LedgerError.stalePreview }
                var list = ShoppingLedger(title: destination)
                try list.addManualLine(name: item.name, quantity: quantity)
                workspace.shops.append(list)
                workspace.selectedShopID = list.id
            }
        }
    }
}

extension PantryModel {
    /// Buying something is evidence for a name, never a remaining amount.
    var threeFoodReceiptNames: [String] {
        guard phase == .ready, let snapshot else { return [] }
        var rows = recentPurchases.map { ($0.reviewedFood.name, $0.receivedAt) }
        for lot in snapshot.lots where snapshot.receiptAcquiredLots.contains(lot.id) {
            rows.append((lot.name, lot.confirmedAt))
        }
        return ThreeFoods.receiptNames(rows)
    }
}

struct ThreeFoodsLink: View {
    var purchases: [String] = []
    var body: some View {
        NavigationLink {
            ThreeFoodsView(purchases: purchases)
        } label: {
            HistoryRouteLabel(threeText("Start with two or three foods"),
                              detail: threeText("See what you can cook or what’s missing."),
                              symbol: "fork.knife", tint: DinnerTint.honey)
        }.accessibilityIdentifier("three.start")
    }
}

private struct ThreeFoodsView: View {
    let purchases: [String]
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var owner: CapturePrivateIdentity?
    @State private var workspace: UUID?
    @State private var foods = Array(repeating: ThreeFoods.Food(), count: 3)
    @State private var skippedPhotoDuplicate = false
    @State private var showingIdeas = false
    @State private var stove = false
    @State private var addition: ThreeFoods.Addition?
    @State private var countRequest: ThreeFoodCount.Request?
    @State private var extra: ThreeFoods.Food?
    @State private var passed = Set<String>()
    @State private var skipped = false
    @AccessibilityFocusState private var questionFocused: Bool
    @State private var saved: [UUID: String] = [:]
    @State private var failed = false
    @State private var saving = false
    @FocusState private var focused: Int?

    private var identity: CapturePrivateIdentity? {
        guard child?.presented != true, !ledger.isRecoveredCopy, household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }

    private var search: ThreeFoods.Search {
        .init(foods: foods, extra: extra, profile: ledger.workspace.dinnerPlanning.privateMealPreferences)
    }

    private var live: Bool {
        owner != nil && owner == identity && workspace != nil && workspace == ledger.sourceWorkspaceID && ledger.ready
    }

    var body: some View {
        Group {
            if live {
                if showingIdeas { results } else { entry }
            } else if workspace != nil {
                Text(tonightText("Refresh before reviewing this match."))
            } else { ProgressView() }
        }
        .navigationTitle(threeText("Two or three foods"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .onAppear {
            if workspace == nil {
                workspace = ledger.sourceWorkspaceID
                owner = identity
            }
        }
        .onChange(of: identity) { _, current in if owner != current { dismiss() } }
        .onChange(of: foods) { _, _ in
            saved.removeAll()
            if !showingIdeas { passed.removeAll(); skipped = false }
        }
        .onChange(of: extra) { _, _ in saved.removeAll() }
        .sheet(item: $countRequest) { request in
            if live {
                ThreeFoodCount(request: request) { updated in
                    guard live, scene == .active else { return }
                    if let original = request.search {
                        guard original.accepts(updated, for: request.food.name, current: search) else { return }
                        extra = updated
                    } else if foods.indices.contains(request.id), foods[request.id] == request.food {
                        foods[request.id] = updated
                    }
                }
            }
        }
        .sheet(item: $addition) { request in
            NavigationStack {
                if live { review(request) }
            }.interactiveDismissDisabled(saving)
        }
    }

    private var findDinners: some View {
        Button(threeText("Find dinners")) { focused = nil; showingIdeas = true }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(!ThreeFoods.canFind(foods))
            .accessibilityIdentifier("three.find")
    }

    private var entry: some View {
        WorkingForm {
            Section {
                HistoryPanel(threeText("What’s in your kitchen?"),
                             detail: threeText("Pick two foods and add a third if you like. Leave amounts blank if you’re unsure. Your pantry won’t change."),
                             pose: .cook, tint: DinnerTint.honey)
                ThreeFoodsPhotoButton(availableSlots: foods.filter(\.isBlank).count) { names in
                    guard live, scene == .active, !showingIdeas else { return }
                    focused = nil
                    let updated = ThreeFoods.addingReviewedNames(names, to: foods)
                    skippedPhotoDuplicate = foods.filter(\.isBlank).count - updated.filter(\.isBlank).count < names.count
                    foods = updated
                }
                if skippedPhotoDuplicate {
                    Text(threeText("A food from the photo was already here. We kept your original entry."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            ForEach(foods.indices, id: \.self) { index in
                ThreeFoodRow(food: $foods[index], purchases: purchases, index: index, focused: $focused)
            }
            Section {
                if ThreeFoods.previews(foods, profile: ledger.workspace.dinnerPlanning.privateMealPreferences,
                                       stovetop: false).contains(where: \.needsStove) {
                    Toggle(threeText("I can use a stovetop"), isOn: $stove)
                }
                if ThreeFoods.hasDuplicates(foods) {
                    Text(threeText("Choose different foods. Count each one only once.")).foregroundStyle(Theme.warning)
                }
            } footer: {
                Text(threeText("Use what you have today. Include any food you’re saving for later in the total and enter it under Held."))
            }
            if typeSize.isAccessibilitySize {
                Section { findDinners }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            if focused == nil {
                if !typeSize.isAccessibilitySize { findDinners.padding().background(Theme.canvas) }
            } else {
                keyboardActions
            }
        }
    }

    private var keyboardActions: some View {
        HStack(spacing: 10) {
            if let field = focused, field.isMultiple(of: 3), foods.indices.contains(field / 3) {
                let index = field / 3
                let food = foods[index]
                if food.key.count >= 2, ThreeFoods.ingredient(food.name) == nil,
                   let suggestion = ThreeFoods.suggestions(for: food.name).first {
                    Button {
                        guard focused == field, foods[index] == food else { return }
                        foods[index] = .init(name: suggestion.name)
                        focused = nil
                    } label: {
                        Text(verbatim: suggestion.name).font(.subheadline.weight(.semibold))
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 44)
                    }
                    .accessibilityHint(threeText("Choose a match only if it’s the food you have, prepared as shown."))
                    .accessibilityIdentifier("three.keyboardSuggestion.\(index)")
                }
            }
            Spacer(minLength: 0)
            Button(ledgerText("Done")) { focused = nil }.fixedSize().frame(minHeight: 44)
        }.padding(.horizontal).background(Theme.surface)
    }

    private var results: some View {
        let profile = ledger.workspace.dinnerPlanning.privateMealPreferences
        let ideas = ThreeFoods.ideas(foods, profile: profile, stovetop: stove, extra: extra)
        let ready = ideas.filter { $0.gap == nil }
        let possible = ideas.filter { $0.gap != nil && !$0.needsCount }
        let preview = ThreeFoods.previews(foods, profile: profile, stovetop: stove, extra: extra)
        let choices = Array(preview.prefix(3))
        let unchecked = foods.filter { food in choices.contains { $0.unchecked.contains(food) } }
        let hasStoveOption = stove || preview.contains(where: \.needsStove)
        let noMatches = choices.isEmpty && ready.isEmpty && possible.isEmpty
        return WorkingForm {
            Section {
                if !noMatches {
                    HistoryPanel(threeText("Dinner for two"), detail: threeText("These ideas use the foods you entered. Check ingredients and any restrictions before cooking."),
                                 pose: ready.isEmpty ? .search : .cook, tint: DinnerTint.sage)
                }
                if hasStoveOption {
                    Toggle(threeText("I can use a stovetop"), isOn: $stove)
                }
                if let extra {
                    Button {
                        countRequest = .init(id: foods.count, food: extra, search: search)
                    } label: {
                        ShopActionLabel(threeText("Extra food") + " · " + extra.name, systemImage: "pencil")
                    }.accessibilityIdentifier("three.extra.edit")
                    Button(threeText("Remove extra food")) { self.extra = nil }
                        .accessibilityIdentifier("three.extra.remove")
                }
                Button(threeText("Edit my foods")) { extra = nil; showingIdeas = false }
                    .accessibilityIdentifier("three.edit")
            }
            group(ready, heading: "Cook now", symbol: "frying.pan")
            if !choices.isEmpty {
                Section {
                    ForEach(choices) { option in previewCard(option) }
                } header: { HistoryHeading(threeText("Ideas to check"), symbol: "lightbulb") }
            }
            if !unchecked.isEmpty {
                Section {
                    ForEach(unchecked, id: \.key) { food in
                        Button {
                            if let index = foods.firstIndex(of: food) {
                                countRequest = .init(id: index, food: food)
                            }
                        } label: {
                            ShopActionLabel(food.name, systemImage: "pencil")
                        }.accessibilityIdentifier("three.checkAmount")
                    }
                } header: { HistoryHeading(threeText("Check amounts"), symbol: "questionmark.circle") }
                  footer: { Text(threeText("Tap a food to enter its amount. Nothing goes on your list until you confirm.")) }
            }
            if noMatches {
                let remaining = skipped || extra != nil ? [] : ThreeFoods.recoveries(foods, profile: profile)
                    .filter { !passed.contains($0.name) }
                if let question = remaining.first {
                    recovery(question, hasAlternative: remaining.count > 1)
                } else {
                    Section {
                        Text(threeText("No close match yet. Check the food names, amounts and kitchen settings, or try another pair."))
                    }
                }
            }
            group(possible, heading: "One item away", symbol: "basket")
        }
    }

    private func previewCard(_ option: ThreeFoods.Preview) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: option.recipe.title).marketJournalTitle(.title3)
                .accessibilityIdentifier("three.preview.title")
            CatalogRecipeBookmarkButton(recipe: option.recipe)
            if option.needsStove {
                Label(threeText("Needs a stovetop"), systemImage: "flame").font(.subheadline)
            }
            if let other = option.missing {
                Text(verbatim: threeText("Also needed") + " · " + other.name)
            }
            unusedFood(for: option.recipe)
            if let food = option.unchecked.first, let index = foods.firstIndex(of: food) {
                Button {
                    countRequest = .init(id: index, food: food)
                } label: {
                    JournalActionLabel(threeText("Check amounts") + " · " + food.name, systemImage: "pencil")
                }.buttonStyle(.plain)
                    .accessibilityValue(Text(verbatim: option.recipe.title))
                    .accessibilityIdentifier("three.preview.checkAmount")
                if option.missing != nil {
                    Text(threeText("Check amounts first. Then you can review what to add to your list."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            directions(for: option.recipe)
        }.padding(.vertical, 6)
    }

    private func recovery(_ question: ThreeFoods.Recovery, hasAlternative: Bool) -> some View {
        Section {
            Text(verbatim: String(format: threeText("Do you have %@?"), locale: .current, question.name.lowercased()))
                .marketJournalTitle(.title3)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($questionFocused)
                .accessibilityIdentifier("three.recovery.question")
            if let dish = question.dishes.first {
                Text(verbatim: threeText("Possible dinner") + " · " + dish.title)
                if !stove && dish.eligibilityEvidence?.requiredAppliances != [] {
                    Label(threeText("Needs a stovetop"), systemImage: "flame")
                }
            }
            Button(threeText("Check amount")) {
                countRequest = .init(id: foods.count, food: .init(name: question.name), search: search)
            }.buttonStyle(PrimaryAction(journal: true)).accessibilityIdentifier("three.recovery.check")
            if hasAlternative {
                Button(threeText("Try another food")) {
                    passed.insert(question.name)
                    questionFocused = true
                }.accessibilityIdentifier("three.recovery.next")
            }
            Button(threeText("Skip")) { skipped = true }
                .accessibilityIdentifier("three.recovery.skip")
        } footer: {
            Text(threeText("This checks one more food for this search. Your entries and pantry stay the same."))
        }
    }

    @ViewBuilder private func unusedFood(for recipe: MealTemplate) -> some View {
        if let name = ThreeFoods.unused(foods, for: recipe) {
            Label(threeText("Unused in this dish") + " · " + name, systemImage: "leaf")
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    private func directions(for recipe: MealTemplate) -> some View {
        DisclosureGroup(threeText("Ingredients and steps")) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(recipe.ingredients) { line in MealIngredientLine(ingredient: line) }
                ForEach(Array((recipe.recipeSteps ?? []).enumerated()), id: \.offset) { index, step in
                    Text(verbatim: "\(index + 1). " + step.instruction)
                }
                PublicDinnerShare(recipe: recipe)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    @ViewBuilder private func group(_ ideas: [ThreeFoods.Idea], heading: String, symbol: String) -> some View {
        if !ideas.isEmpty {
            Section {
                ForEach(ideas) { idea in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(verbatim: idea.recipe.title).marketJournalTitle(.title3)
                        CatalogRecipeBookmarkButton(recipe: idea.recipe)
                        unusedFood(for: idea.recipe)
                        MealFacts(recipe: idea.recipe)
                        if let gap = idea.gap, let q = gap.quantity {
                            Text(verbatim: gap.name + " · " + cookingQuantity(q)).font(.headline)
                            if idea.needsCount {
                                Button(threeText("Check what’s available")) {
                                    if let index = foods.firstIndex(where: { ThreeFoods.ingredient($0.name)?.name == gap.name }) {
                                        countRequest = .init(id: index, food: foods[index])
                                    }
                                }
                            } else if let title = saved[gap.id] {
                                Label(title, systemImage: "checkmark.circle.fill")
                            } else {
                                Button(threeText("Review missing item")) {
                                    failed = false
                                    let locked = ledger.shop.map { !pickup.canEditPrivateShoppingList($0.id) } ?? false
                                    addition = .init(item: gap, shop: locked ? nil : ledger.shop, revision: ledger.revision,
                                                     replacingSelection: locked ? ledger.shop?.id : nil)
                                }.buttonStyle(PrimaryAction(journal: true))
                                    .disabled(!pickup.ready || pickup.saving || pickup.hasPendingSave)
                                    .accessibilityIdentifier("three.review")
                            }
                        }
                        directions(for: idea.recipe)
                    }.padding(.vertical, 6)
                }
            } header: { HistoryHeading(threeText(heading), symbol: symbol) }
        }
    }

    private func canSave(_ request: ThreeFoods.Addition) -> Bool {
        live && scene == .active && pickup.ready && !pickup.saving && !pickup.hasPendingSave &&
            (request.shop.map { pickup.canEditPrivateShoppingList($0.id) } ?? true)
    }

    private func review(_ request: ThreeFoods.Addition) -> some View {
        let title = request.replacingSelection != nil ? threeText("Create list and add item") :
            threeText(request.alreadyListed ? "Add another line" : "Add to list")
        return WorkingForm {
            Section {
                HistoryPanel(request.destination, detail: threeText("Only add this if you’ve checked that it’s missing. Your pantry and dinner plan stay as they are."),
                             pose: .basket, tint: DinnerTint.honey)
                MealIngredientLine(ingredient: request.item)
                if request.replacingSelection != nil {
                    Text(threeText("Your current list is locked. This creates a new list and leaves the order unchanged."))
                        .foregroundStyle(Theme.secondary)
                }
                if request.alreadyListed {
                    Text(threeText("Already on this list. Adding another line will keep both amounts.")).foregroundStyle(Theme.warning)
                }
                if failed || ledger.revision != request.revision || !canSave(request) {
                    Text(threeText("Couldn’t add this item. Check your list and review again.")).foregroundStyle(Theme.warning)
                }
                Button(title) {
                    saving = true
                    Task {
                        defer { saving = false }
                        let ok = await ledger.change(key: "three-\(request.id)", reviewedPantryBasis: nil,
                                                     authorize: { canSave(request) }) { workspace in
                            guard ledger.revision == request.revision, scene == .active else { throw LedgerError.stalePreview }
                            try request.apply(to: &workspace, canEdit: pickup.canEditPrivateShoppingList)
                        }
                        guard live else { return }
                        if ok {
                            saved[request.item.id] = threeText("Added to list") + " · " + request.destination
                            addition = nil
                        } else { failed = true }
                    }
                }.buttonStyle(PrimaryAction(journal: true))
                    .disabled(!canSave(request) || saving || ledger.saving || ledger.hasPendingSave || request.revision != ledger.revision)
                    .accessibilityIdentifier("three.add")
            }
        }
        .navigationTitle(threeText("Review missing item"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(ledgerText("Cancel")) { addition = nil }.disabled(saving)
            }
        }
    }
}

private struct ThreeFoodCount: View {
    struct Request: Identifiable {
        let id: Int
        let food: ThreeFoods.Food
        var search: ThreeFoods.Search?
    }

    let request: Request
    let accept: (ThreeFoods.Food) -> Void
    @State private var draft: ThreeFoods.Food
    @FocusState private var focused: Int?
    @Environment(\.dismiss) private var dismiss

    init(request: Request, accept: @escaping (ThreeFoods.Food) -> Void) {
        self.request = request
        self.accept = accept
        _draft = State(initialValue: request.food)
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                ThreeFoodRow(food: $draft, purchases: [], index: request.id, focused: $focused, amountOnly: true)
                if request.search != nil, draft.free == .zero {
                    Text(threeText("None available. Cancel to try another food.")).foregroundStyle(Theme.warning)
                }
                Text(threeText("Use what you have today. Include any food you’re saving for later in the total and enter it under Held."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(pantryText("Amount"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ledgerText("Done")) { accept(draft); dismiss() }
                        .disabled(draft.free == nil || (request.search != nil && draft.free == .zero))
                        .accessibilityIdentifier("three.countDone")
                }
            }
        }
    }
}

private struct ThreeFoodRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var food: ThreeFoods.Food
    let purchases: [String]
    let index: Int
    let focused: FocusState<Int?>.Binding
    var amountOnly = false

    private func choose(_ name: String) {
        food = .init(name: name)
        focused.wrappedValue = nil
    }
    var body: some View {
        let label = amountOnly ? food.name : threeText("Food") + " \(index + 1)"
            + (index == 2 ? " · " + threeText("Optional") : "")
        let match = ThreeFoods.ingredient(food.name)
        let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        Section {
            if !amountOnly {
                layout {
                    TextField(label, text: $food.name).textFieldStyle(WorkingInputStyle())
                        .autocorrectionDisabled()
                        .focused(focused, equals: 3 * index)
                        .accessibilityIdentifier("three.food.\(index)")
                    Menu {
                        if !purchases.isEmpty {
                            Section(threeText("Recent receipts")) {
                                ForEach(purchases.prefix(20), id: \.self) { name in
                                    Button(name) { choose(name) }
                                }
                            }
                        }
                        Section(threeText("Recipe ingredients")) {
                            ForEach(ThreeFoods.suggestions) { ingredient in
                                Button(ingredient.name) { choose(ingredient.name) }
                            }
                        }
                    } label: {
                        Text(threeText("Choose")).font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 10).frame(minWidth: 44, minHeight: 44)
                            .background(DinnerTint.honey, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel(threeText("Choose a food") + " \(index + 1)")
                    .accessibilityIdentifier("three.menu.\(index)")
                }
                .onChange(of: food.name) { _, _ in food.amount = ""; food.held = "" }
            }
            if let line = match, let q = line.quantity {
                if ThreeFoods.key(line.name) != food.key {
                    Label(line.name, systemImage: "fork.knife").font(.subheadline).foregroundStyle(Theme.secondary)
                }
                layout {
                    amount(threeText("Total"), value: $food.amount, offset: 1)
                    amount(threeText("Held"), value: $food.held, offset: 2)
                }
                if !food.valid {
                    Text(threeText("Use a number like 1 or 0.5. Held can’t exceed the total.")).foregroundStyle(Theme.warning)
                } else if let free = food.free {
                    let unit = pantryUnit(q.unit, singular: free > .zero && free <= .one)
                    Text(verbatim: threeText("Available") + " · " + amountText(free) + " " + unit)
                        .foregroundStyle(Theme.secondary)
                }
            } else if !food.key.isEmpty {
                let options = ThreeFoods.suggestions(for: food.name)
                Text(threeText(options.isEmpty
                    ? "No match yet. Check the spelling or choose a recipe ingredient from the menu."
                    : "Choose a match only if it’s the food you have, prepared as shown."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if !options.isEmpty {
                    ForEach(options) { line in
                        Button { choose(line.name) } label: {
                            Text(verbatim: line.name).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                            .accessibilityIdentifier("three.suggestion.\(index)")
                    }
                }
            }
        } header: {
            let unit = match?.quantity.map { " · " + pantryUnit($0.unit) } ?? ""
            Text(verbatim: label + unit).textCase(nil).font(.headline)
        }
    }

    private func amount(_ label: String, value: Binding<String>, offset: Int) -> some View {
        WorkingField(label) {
            TextField(label, text: value, prompt: Text(offset == 1 ? threeText("Unsure") : "0"))
                .keyboardType(.decimalPad).textFieldStyle(WorkingInputStyle())
                .focused(focused, equals: 3 * index + offset)
                .accessibilityLabel(food.name + " · " + label)
                .accessibilityIdentifier("three.amount.\(index).\(offset)")
        }
    }
}
