import Foundation
import Combine
import CoreDomain
import RecordArchive

/// A private, no-shop read. The source library and pantry basis are reloaded before
/// opening a choice; reviewed names never allocate another shop's held stock.
@MainActor final class TonightMealModel: ObservableObject {
    struct Batch: Equatable {
        let originID: UUID
        let lotID: UUID
    }
    let batch: Batch?
    init(batch: Batch? = nil) { self.batch = batch }

    var selectedLot: ConfirmedStockLot? {
        guard let batch, let input, batch.originID == input.basis.originID else { return nil }
        return input.freeLots.first {
            $0.id == batch.lotID && $0.usable.amount > .zero && !input.unresolvedFoods.contains($0.foodID) &&
                !input.confirmedZeroFoods.contains($0.foodID)
        }
    }

    /// Matching a product shared by several lots does not prove that the selected
    /// lot contributed. Use this predicate for readiness, the visible action and its handler.
    func usesFocusedBatch(_ review: PantryMealMatcher.Review) -> Bool {
        guard let batch else { return true }
        guard let lot = selectedLot else { return false }
        return review.projectedUse(from: lot)?.lotID == batch.lotID
    }

    func canPlanFromPantry(_ review: PantryMealMatcher.Review) -> Bool {
        Self.canChoose(review) && usesFocusedBatch(review)
    }

    func recountLots(for food: UUID, in lots: [InventoryLot]) -> [InventoryLot] {
        let focus = selectedLot?.foodID ?? focusedReviewLot?.foodID
        return lots.filter { $0.foodID == food && $0.count.quantity == nil && (focus != food || $0.id == batch?.lotID) }
    }

    struct Food: Identifiable, Equatable {
        let id: UUID
        let name: String
        let detail: String
        var productUnit: UnitOfMeasure?
        var packIdentity: [String] = []
        var packLabel: String?
        var recordedNames: Set<String> = []
        static func nameKey(_ name: String) -> String {
            name.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        var nameKeys: Set<String> {
            Set((recordedNames.isEmpty ? [name] : Array(recordedNames)).map(Self.nameKey))
        }
        func hasRecordedName(_ candidate: String) -> Bool { nameKeys.contains(Self.nameKey(candidate)) }
        var productDigest: String? {
            guard let productUnit else { return nil }
            return try? ArchiveCodec.digest(ArchiveCodec.canonical([productUnit.rawValue, name] + packIdentity))
        }
    }
    struct Source: Identifiable, Equatable {
        let id: String
        let recipe: ImportedRecipe
    }
    struct SavedRecipe: Identifiable, Equatable {
        let id: String
        let template: MealTemplate
        let acceptedAt: Date?
    }
    struct Input: Equatable {
        let workspace: LedgerWorkspace
        let ledgerRevision: Int64
        let basis: LedgerCanonicalPackStockEvidence.Basis
        let foods: [Food]
        let freeLots: [ConfirmedStockLot]
        let unresolvedFoods: Set<UUID>
        let sources: [Source]
        var reservedFoods: Set<UUID> = []
        var partiallyUncountedFoods: Set<UUID> = []
        var confirmedZeroFoods: Set<UUID> = []
        var feedbackOwner: String? = nil
        var rememberedProducts: [RecipeProductMatch] = []
        // Includes genuine presence-only observations, never a released or unsupported receipt.
        var reviewLots: [InventoryLot] = []
    }
    enum Failure: Error { case unavailable, stale, recipeChanged }
    @Published private(set) var input: Input?
    @Published private(set) var reviews: [PantryMealMatcher.Review] = []
    @Published private(set) var pantryIdeas: [PantryIdea] = []
    private var confirmedAbsent: [UUID: Set<UUID>] = [:]
    private var confirmedEquipment: Set<UUID> = []
    private var foodsByName: [String: [Food]] = [:]
    @Published private(set) var firstRecipeID: UUID?
    private(set) var pairingRevision = UUID()
    @Published private(set) var followingMeals: [PantryMealMatcher.Review] = []
    @Published private(set) var matches: [UUID: [UUID: UUID]] = [:]
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    private var generation = UUID()
    private var manualMatches: [UUID: [UUID: UUID]] = [:]
    private var overriddenIngredients: [UUID: Set<UUID>] = [:]
    private var selectedVersions: [UUID: MealTemplate] = [:]
    private var foodEvidence: [UUID: MealEligibilityEvidence] = [:]

    var recipes: [MealTemplate] {
        guard let input else { return [] }
        // Two persisted copies with the same identity but different contents are
        // ambiguous. Do not silently pick whichever happens to sort first.
        let unique = Self.recipes(in: input.workspace)
        let resolved = selectedVersions.values.filter { selected in savedRecipes.contains { $0.template == selected } }
        return (unique + resolved.filter { selected in !unique.contains { $0.id == selected.id } })
            .sorted { $0.title == $1.title ? $0.id.uuidString < $1.id.uuidString : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    static func recipes(in workspace: LedgerWorkspace) -> [MealTemplate] {
        let all = workspace.mealTemplates + workspace.dinnerPlanning.acceptedDinners.map(\.template)
        return Dictionary(grouping: all, by: \.id).values.compactMap { values in
            guard let first = values.first, values.allSatisfy({ $0 == first }), !first.ingredients.isEmpty else { return nil }
            return first
        }.sorted { $0.title == $1.title ? $0.id.uuidString < $1.id.uuidString : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    var savedRecipes: [SavedRecipe] {
        guard let input else { return [] }
        return input.workspace.mealTemplates.map { SavedRecipe(id: "free:" + $0.id.uuidString, template: $0, acceptedAt: nil) } +
            input.workspace.dinnerPlanning.acceptedDinners.map { SavedRecipe(id: "accepted:" + $0.id.uuidString, template: $0.template, acceptedAt: $0.acceptedAt) }
    }
    private var discoveryRecipes: [MealTemplate] {
        guard input != nil else { return [] }
        let storedIDs = Set(savedRecipes.map { $0.template.id })
        return recipes + DinnerPatternCatalog.patterns.filter { !storedIDs.contains($0.id) }
    }
    func isBundledRecipe(_ recipe: MealTemplate) -> Bool {
        guard let input else { return false }
        return BundledDinnerRegistry.contains(recipe, in: DinnerPatternCatalog.patterns, workspace: input.workspace)
    }

    var conflictingRecipes: [SavedRecipe] {
        let groups = Dictionary(grouping: savedRecipes, by: { $0.template.id })
        return savedRecipes.filter { source in
            groups[source.template.id]?.contains { $0.template != source.template } == true
        }
    }
    func selectVersion(_ source: SavedRecipe) throws {
        guard savedRecipes.contains(source) else { throw Failure.recipeChanged }
        selectedVersions[source.template.id] = source.template
        confirmedAbsent[source.template.id] = nil
        confirmedEquipment.remove(source.template.id)
        manualMatches[source.template.id] = nil; overriddenIngredients[source.template.id] = nil
        try rebuild()
    }
    var suggestions: [PantryMealMatcher.Review] {
        let feedback = input.flatMap { current in
            current.feedbackOwner.map { current.workspace.mealFeedbackSignals(owner: $0, at: Date()) }
        } ?? [:]
        if let batch {
            guard selectedLot != nil else { return [] }
            return DinnerLibraryPairings.usingBatch(batch.lotID, reviews: reviews, feedback: feedback)
        }
        return PantryMealMatcher.ranked(reviews, feedback: feedback)
    }
    var homeScreenChoices: [PantryMealMatcher.Review] {
        guard let input, !failed, let profile = input.workspace.dinnerPlanning.privateMealPreferences,
              profile.settings.availableAppliances != nil else { return [] }
        // Reactions personalize the private Tonight screen. Widget consent
        // covers the reviewed meal title and count without that preference signal.
        return PantryMealMatcher.ranked(reviews).filter {
            $0.preferenceRevision == profile.revision && $0.recipe.eligibilityEvidence?.requiredAppliances != nil &&
                $0.allIngredientsCovered && Self.canChoose($0)
        }
    }
    var needsReview: [PantryMealMatcher.Review] {
        let suggestions = Set(suggestions.map(\.id))
        return reviews.filter { !suggestions.contains($0.id) }
    }
    func invalidate() {
        clearPairing()
        resetDiscoveryEvidence()
        foodsByName.removeAll()
        generation = UUID(); input = nil; matches = [:]; manualMatches = [:]; overriddenIngredients = [:]; foodEvidence = [:]; selectedVersions = [:]; reviews = []; busy = false; failed = false
    }
    func refresh(authorize: @escaping () -> Bool, load: () async throws -> Input) async {
        guard authorize() else { invalidate(); return }
        guard !busy else { return }
        let token = generation
        busy = true
        defer { if generation == token { busy = false } }
        do {
            let next = try await load()
            guard token == generation else { return }
            guard authorize() else { invalidate(); return }
            let identicalInput = input == next
            if !identicalInput, let old = input, old.basis != next.basis || old.workspace.withoutMealFeedback().withoutRecipeShortcuts() != next.workspace.withoutMealFeedback().withoutRecipeShortcuts() || old.feedbackOwner != next.feedbackOwner || old.reviewLots != next.reviewLots || old.foods != next.foods || old.freeLots != next.freeLots || old.unresolvedFoods != next.unresolvedFoods || old.partiallyUncountedFoods != next.partiallyUncountedFoods || old.confirmedZeroFoods != next.confirmedZeroFoods || old.reservedFoods != next.reservedFoods || old.sources != next.sources {
                clearPairing()
                resetDiscoveryEvidence()
                matches = [:]; manualMatches = [:]; overriddenIngredients = [:]; foodEvidence = [:]; selectedVersions = [:]
            }
            if input?.foods != next.foods {
                var index: [String: [Food]] = [:]
                for food in next.foods {
                    for key in food.nameKeys { index[key, default: []].append(food) }
                }
                foodsByName = index
            }
            input = next
            try rebuild(retainingCharges: identicalInput)
            failed = false
        } catch {
            guard token == generation else { return }
            clearPairing()
            resetDiscoveryEvidence()
            foodsByName.removeAll()
            input = nil; reviews = []; matches = [:]; manualMatches = [:]; overriddenIngredients = [:]; foodEvidence = [:]; selectedVersions = [:]; failed = true
        }
    }
    /// A recount may carry the cook's reviewed identities across that single stock update.
    /// Quantities, restrictions and reservations always go through the fresh matcher.
    struct RecountLinks {
        let recipe: MealTemplate
        let basis: LedgerCanonicalPackStockEvidence.Basis
        let owner: String?
        let ledgerRevision: Int64
        let ingredients: [UUID: Food]
        let equipmentConfirmed: Bool
    }

    func recountLinks(for recipe: MealTemplate) -> RecountLinks? {
        guard let input, isBundledRecipe(recipe) else { return nil }
        let products = matches[recipe.id, default: [:]].compactMapValues { id in
            input.foods.first { $0.id == id && $0.productDigest != nil }
        }
        return RecountLinks(recipe: recipe, basis: input.basis, owner: input.feedbackOwner,
            ledgerRevision: input.ledgerRevision, ingredients: products, equipmentConfirmed: confirmedEquipment.contains(recipe.id))
    }

    func restoreAfterRecount(_ prior: RecountLinks, savedRevision: Int64) throws {
        guard let input, input.basis.originID == prior.basis.originID, input.basis.sourceHeads == prior.basis.sourceHeads,
              input.basis.inventoryRevision == savedRevision, savedRevision > prior.basis.inventoryRevision,
              savedRevision - prior.basis.inventoryRevision == 1, input.ledgerRevision == prior.ledgerRevision,
              input.feedbackOwner == prior.owner, isBundledRecipe(prior.recipe) else { throw Failure.stale }
        let current = Dictionary(uniqueKeysWithValues: input.foods.map { ($0.id, $0) })
        for (ingredient, old) in prior.ingredients where current[old.id]?.productDigest == old.productDigest {
            guard let food = current[old.id], let line = prior.recipe.ingredients.first(where: { $0.id == ingredient }),
                  canLinkGroupedFood(food, to: line, in: prior.recipe) else { continue }
            manualMatches[prior.recipe.id, default: [:]][ingredient] = old.id
        }
        if prior.equipmentConfirmed { confirmedEquipment.insert(prior.recipe.id) }
        try rebuild()
    }

    func match(recipeID: UUID, ingredientID: UUID, foodID: UUID?) throws {
        guard let input, let recipe = discoveryRecipes.first(where: { $0.id == recipeID }),
              let ingredient = recipe.ingredients.first(where: { $0.id == ingredientID && $0.checkedWithoutAmount != true }) else { throw Failure.stale }
        if let foodID {
            guard let food = input.foods.first(where: { $0.id == foodID }),
                  canLinkGroupedFood(food, to: ingredient, in: recipe) else { throw Failure.stale }
        }
        confirmedAbsent[recipeID]?.remove(ingredientID)
        manualMatches[recipeID, default: [:]][ingredientID] = foodID
        overriddenIngredients[recipeID, default: []].insert(ingredientID)
        try rebuild()
    }
    func isConfirmedAbsent(recipeID: UUID, ingredientID: UUID) -> Bool {
        confirmedAbsent[recipeID]?.contains(ingredientID) == true
    }

    func confirmAbsent(recipeID: UUID, ingredientID: UUID) throws {
        guard let recipe = discoveryRecipes.first(where: { $0.id == recipeID }),
              recipe.ingredients.contains(where: { $0.id == ingredientID && ($0.quantity?.amount ?? .zero) > .zero })
        else { throw Failure.stale }
        manualMatches[recipeID]?[ingredientID] = nil
        overriddenIngredients[recipeID, default: []].insert(ingredientID)
        confirmedAbsent[recipeID, default: []].insert(ingredientID)
        try rebuild()
    }

    func requiresEquipmentCheck(for recipe: MealTemplate) -> Bool {
        guard let input, let required = recipe.eligibilityEvidence?.requiredAppliances, !required.isEmpty else { return false }
        return input.workspace.dinnerPlanning.privateMealPreferences?.settings.availableAppliances == nil &&
            !confirmedEquipment.contains(recipe.id)
    }
    func confirmEquipment(for recipe: MealTemplate) throws {
        guard discoveryRecipes.contains(recipe), requiresEquipmentCheck(for: recipe) else { throw Failure.stale }
        confirmedEquipment.insert(recipe.id)
        try rebuild()
    }

    // An allocation covers a food ID, not a chosen spelling. A zero-quantity
    // "Cooked rice" record cannot authorize a sibling labeled "Dry rice".
    func canLinkGroupedFood(_ food: Food, to ingredient: MealIngredient, in recipe: MealTemplate) -> Bool {
        guard food.nameKeys.count > 1 else { return true }
        let forms = isBundledRecipe(recipe) ? ingredient.formNames ?? [ingredient.name] : [ingredient.name]
        return food.nameKeys.isSubset(of: Set(forms.map(Food.nameKey)))
    }

    func suggestedFoods(for ingredient: MealIngredient, in recipe: MealTemplate) -> [Food] {
        nameCandidates(for: ingredient, in: recipe).filter { canLinkGroupedFood($0, to: ingredient, in: recipe) }
    }

    private func nameCandidates(for ingredient: MealIngredient, in recipe: MealTemplate) -> [Food] {
        guard input != nil, recipe.ingredients.contains(ingredient), ingredient.quantity != nil,
              overriddenIngredients[recipe.id]?.contains(ingredient.id) != true else { return [] }
        let names = isBundledRecipe(recipe) ? ingredient.formNames ?? [ingredient.name] : [ingredient.name]
        var seen = Set<UUID>()
        return names.flatMap { foodsByName[Food.nameKey($0)] ?? [] }.filter { seen.insert($0.id).inserted }
    }

    /// Discovery can ask about common labels without admitting them to bulk confirmation.
    func candidateFoods(for ingredient: MealIngredient, in recipe: MealTemplate) -> [Food] {
        let exact = nameCandidates(for: ingredient, in: recipe)
        guard isBundledRecipe(recipe), recipe.ingredients.contains(ingredient), ingredient.quantity != nil,
              overriddenIngredients[recipe.id]?.contains(ingredient.id) != true else { return exact }
        let terms = DinnerPatternCatalog.reviewNames(for: ingredient, in: recipe, includeGeneric: exact.isEmpty)
        var seen = Set(exact.map(\.id))
        return exact + terms.flatMap { foodsByName[Food.nameKey($0)] ?? [] }.filter { seen.insert($0.id).inserted }
    }

    func declineSuggestion(for ingredient: MealIngredient, in recipe: MealTemplate) throws {
        guard discoveryRecipes.contains(recipe), matches[recipe.id]?[ingredient.id] == nil,
              !candidateFoods(for: ingredient, in: recipe).isEmpty else { throw Failure.stale }
        try match(recipeID: recipe.id, ingredientID: ingredient.id, foodID: nil)
    }

    /// Confirmation is all-or-nothing and accepts only the single currently offered
    /// exact-form candidate per line. Competing labels must be reviewed individually.
    func confirmSuggestions(_ links: [UUID: UUID], for recipe: MealTemplate) throws {
        guard !links.isEmpty, discoveryRecipes.contains(recipe) else { throw Failure.stale }
        for (id, food) in links {
            guard let ingredient = recipe.ingredients.first(where: { $0.id == id }),
                  matches[recipe.id]?[id] == nil, !isConfirmedAbsent(recipeID: recipe.id, ingredientID: id),
                  candidateFoods(for: ingredient, in: recipe).map(\.id) == [food],
                  suggestedFoods(for: ingredient, in: recipe).map(\.id) == [food] else { throw Failure.stale }
        }
        manualMatches[recipe.id, default: [:]].merge(links) { _, confirmed in confirmed }
        overriddenIngredients[recipe.id, default: []].formUnion(links.keys)
        try rebuild()
    }

    private func resetDiscoveryEvidence() {
        confirmedAbsent = [:]
        confirmedEquipment = []
        pantryIdeas = []
    }
    /// Allocation coverage can normalize repeated ingredients to a shared unit.
    /// Unknown stock never becomes a known zero merely because a provisional
    /// coverage row happened to contain zero shortfall.
    static func missingQuantity(_ row: PantryMealMatcher.IngredientReview) -> Quantity? {
        guard !row.hasUnresolvedStock else { return nil }
        guard let coverage = row.coverage else { return row.ingredient.quantity }
        guard coverage.issues.isEmpty, let amount = coverage.shortfall else { return nil }
        return Quantity(amount: amount, unit: coverage.unit, originalLiteral: amount.description)
    }
    static func saveReviewedTemplate(_ candidate: MealTemplate, editing source: MealTemplate?, in workspace: inout LedgerWorkspace) throws {
        try candidate.validate()
        if let source, let index = workspace.mealTemplates.firstIndex(of: source) {
            guard source.id == candidate.id else { throw Failure.recipeChanged }
            workspace.mealTemplates[index] = candidate
        } else {
            if let source, !workspace.dinnerPlanning.acceptedDinners.contains(where: { $0.template == source }) { throw Failure.recipeChanged }
            // The first slot is the Free reusable recipe. Imported older files
            // can contain additional templates; replacing Free must retain them.
            if workspace.mealTemplates.isEmpty { workspace.mealTemplates.append(candidate) }
            else { workspace.mealTemplates[0] = candidate }
        }
    }
    static func canChoose(_ review: PantryMealMatcher.Review) -> Bool {
        review.canChooseUsingPantry
    }
    func reviewFood(_ food: Food, evidence: MealEligibilityEvidence, original: Input) throws {
        guard let input, input.basis == original.basis, input.workspace == original.workspace,
              input.foods.contains(food) else { throw Failure.stale }
        try evidence.validate()
        foodEvidence[food.id] = evidence
        try rebuild()
    }
    func assertCurrent(_ original: Input, recipe: MealTemplate, matches originalMatches: [UUID: UUID]) throws {
        guard let input, original.basis == input.basis, original.workspace.withoutRecipeShortcuts() == input.workspace.withoutRecipeShortcuts(),
              original.sources == input.sources, original.rememberedProducts == input.rememberedProducts, original.foods == input.foods, original.reviewLots == input.reviewLots,
              original.freeLots == input.freeLots, original.unresolvedFoods == input.unresolvedFoods, original.partiallyUncountedFoods == input.partiallyUncountedFoods,
              original.confirmedZeroFoods == input.confirmedZeroFoods, original.reservedFoods == input.reservedFoods, original.feedbackOwner == input.feedbackOwner, discoveryRecipes.contains(recipe), matches[recipe.id, default: [:]] == originalMatches else { throw Failure.stale }
    }
    private func rebuild(retainingCharges: Bool = false) throws {
        do { try rebuildCurrentInput(retainingCharges: retainingCharges) }
        catch {
            invalidate()
            failed = true
            throw error
        }
    }

    private func rebuildCurrentInput(retainingCharges: Bool) throws {
        guard let input else { return }
        let candidates = discoveryRecipes
        matches = manualMatches
        if let owner = input.feedbackOwner, !input.rememberedProducts.isEmpty {
            let byRecipe = Dictionary(grouping: input.rememberedProducts.filter {
                $0.key.owner == owner && $0.key.pantryID == input.basis.originID
            }, by: \.key.recipeID)
            for recipe in candidates {
                guard let saved = byRecipe[recipe.id] else { continue }
                let digest = try bindingDigest(recipe)
                for entry in saved {
                    guard entry.recipeRevision == recipe.revision, entry.recipeDigest == digest,
                          overriddenIngredients[recipe.id]?.contains(entry.key.ingredientID) != true,
                          let ingredient = recipe.ingredients.first(where: { $0.id == entry.key.ingredientID }),
                          let food = input.foods.first(where: { $0.id == entry.foodID }),
                          food.productDigest == entry.productDigest, usableProduct(food, for: ingredient, recipe: recipe, input: input)
                    else { continue }
                    matches[recipe.id, default: [:]][ingredient.id] = food.id
                }
            }
        }
        let evaluated = try evaluate(candidates, lots: input.freeLots, input: input)
        let savedIDs = Set(savedRecipes.map { $0.template.id })
        reviews = evaluated.filter { savedIDs.contains($0.id) }
        pantryIdeas = rankPantryIdeas(evaluated, input: input)
        if let firstRecipeID {
            if retainingCharges { try updateFollowingMeals(after: firstRecipeID) }
            else { try showFollowingMeals(after: firstRecipeID) }
        }
    }
    func matchKey(recipe: MealTemplate, ingredient: MealIngredient) -> RecipeProductMatch.Key? {
        guard let input, let owner = input.feedbackOwner else { return nil }
        return .init(owner: owner, pantryID: input.basis.originID, recipeID: recipe.id, ingredientID: ingredient.id)
    }
    func storedProduct(_ key: RecipeProductMatch.Key) -> RecipeProductMatch? {
        input?.rememberedProducts.first { $0.key == key }
    }
    private func bindingDigest(_ recipe: MealTemplate) throws -> String {
        guard isBundledRecipe(recipe),
              let original = DinnerPatternCatalog.originalLanguagePatterns.first(where: { $0.id == recipe.id })
        else { return try ArchiveCodec.digest(ArchiveCodec.canonical(recipe)) }
        let facts = try ArchiveCodec.digest(ArchiveCodec.canonical(original))
        return try ArchiveCodec.digest(ArchiveCodec.canonical(["bundled-dinner", facts]))
    }

    private func usableProduct(_ food: Food, for ingredient: MealIngredient, recipe: MealTemplate, input: Input) -> Bool {
        guard ingredient.quantity != nil, food.productDigest != nil, canLinkGroupedFood(food, to: ingredient, in: recipe),
              !input.unresolvedFoods.contains(food.id),
              input.confirmedZeroFoods.contains(food.id) || input.freeLots.contains(where: { $0.foodID == food.id && $0.usable.amount > .zero })
        else { return false }
        var rules = MealPreferenceSettings()
        rules.exclusions = recipe.exclusions + ingredient.exclusions
        let evidence = foodEvidence[food.id]
        return MealEligibilityPolicy.evaluate(profile: input.workspace.dinnerPlanning.privateMealPreferences, template: recipe).eligible &&
            MealEligibilityPolicy.evaluateFood(profile: input.workspace.dinnerPlanning.privateMealPreferences, labels: [food.name], evidence: evidence).eligible &&
            MealEligibilityPolicy.evaluateFood(profile: .init(settings: rules), labels: [food.name], evidence: evidence).eligible
    }
    func rememberedCandidate(recipe: MealTemplate, ingredient: MealIngredient) -> RecipeProductMatch? {
        guard let input, let key = matchKey(recipe: recipe, ingredient: ingredient),
              let id = matches[recipe.id]?[ingredient.id], let food = input.foods.first(where: { $0.id == id }),
              let product = food.productDigest, usableProduct(food, for: ingredient, recipe: recipe, input: input),
              pantryIdeas.first(where: { $0.review.recipe == recipe })?.review.ingredients.first(where: { $0.id == ingredient.id })?.hasConfirmedStock == true,
              let digest = try? bindingDigest(recipe) else { return nil }
        return .init(key: key, recipeRevision: recipe.revision, recipeDigest: digest, foodID: id, productDigest: product)
    }
    func clearSelectionAfterForgetting(_ key: RecipeProductMatch.Key) {
        manualMatches[key.recipeID]?[key.ingredientID] = nil
        overriddenIngredients[key.recipeID, default: []].insert(key.ingredientID)
        try? rebuild()
    }
    func evaluate(_ recipes: [MealTemplate], lots: [ConfirmedStockLot], input: Input) throws -> [PantryMealMatcher.Review] {
        let knownFoodIDs = input.confirmedZeroFoods.union(input.freeLots.map(\.foodID))
        var uncounted = Set(input.foods.map(\.id)).subtracting(knownFoodIDs).union(input.unresolvedFoods)
        // A scoped unknown lot remains a check even if a measured sibling of
        // the same product would suffice on the ordinary whole-pantry screen.
        var supplies = lots
        if selectedLot == nil, let focus = focusedReviewLot {
            uncounted.insert(focus.foodID)
            supplies.removeAll { $0.foodID == focus.foodID }
        }
        return try recipes.map { recipe in
            let profile = input.workspace.dinnerPlanning.privateMealPreferences
            @MainActor func review(unresolved: Set<UUID>) throws -> PantryMealMatcher.Review {
                try PantryMealMatcher.review(recipe: recipe, reviewedFoods: matches[recipe.id, default: [:]],
                    globallyFreeLots: supplies, unresolvedFoods: unresolved, profile: profile,
                    foodEvidence: foodEvidence, firstLotID: selectedLot?.id)
            }
            let result = try review(unresolved: uncounted)
            guard !input.partiallyUncountedFoods.isEmpty else { return result }
            // Measured portions can prove enough even with an uncounted second lot.
            // They cannot establish how much to buy when part of the stock is unknown.
            let uncertain = Set(result.ingredients.filter { !$0.covered }.compactMap(\.foodID))
                .intersection(input.partiallyUncountedFoods)
            return uncertain.isEmpty ? result : try review(unresolved: uncounted.union(uncertain))
        }
    }
    func clearPairing() {
        pairingRevision = UUID()
        firstRecipeID = nil
        followingMeals = []
    }
    func showFollowingMeals(after recipeID: UUID) throws {
        clearPairing()
        try updateFollowingMeals(after: recipeID)
    }
    private func updateFollowingMeals(after recipeID: UUID) throws {
        guard let input, let lot = selectedLot, let first = reviews.first(where: { $0.id == recipeID }),
              first.batchUse?.lotID == lot.id, first.canProjectRemainder else { clearPairing(); return }
        let projected = try PantryMealMatcher.review(recipe: first.recipe, reviewedFoods: matches[first.id, default: [:]],
            globallyFreeLots: input.freeLots, unresolvedFoods: input.unresolvedFoods,
            profile: input.workspace.dinnerPlanning.privateMealPreferences, foodEvidence: foodEvidence,
            firstLotID: lot.id, projectRemainder: true)
        guard let remaining = projected.stockAfterMeal else { clearPairing(); return }
        let candidates = try evaluate(recipes.filter { $0.id != recipeID }, lots: remaining, input: input)
        followingMeals = DinnerLibraryPairings.usingBatch(lot.id, reviews: candidates.filter { Self.canChoose($0) })
        firstRecipeID = recipeID
    }
    static func input(workspace: LedgerWorkspace, ledgerRevision: Int64,
                      context: PantryPackStockReview.Context, sources: [Source], confirmedPacks: [ConfirmedPantryPack]? = []) throws -> Input {
        let live = try PantryLiveStockProjection.buildGlobal(snapshot: context.snapshot, mapping: context.mapping, at: context.asOf)
        let basis = LedgerCanonicalPackStockEvidence.Basis(originID: live.basis.originID,
            inventoryRevision: live.basis.inventoryRevision,
            sourceHeads: live.basis.sourceHeads.map { .init(journeyID: $0.journeyID, revision: $0.storeRevision) })
        let grouped = Dictionary(grouping: live.lots, by: { $0.current.foodID })
        let packs = Dictionary(grouping: confirmedPacks ?? [], by: \.id)
        var foods: [Food] = []
        for (foodID, rows) in grouped {
            var names: [String] = []
            var details: [String] = []
            for row in rows {
                names.append(row.current.name)
                let place = pantryPlacePath(row.current.location, row.current.namedPlace)
                let count = pantryCount(row.current.count, estimate: row.current.countWording)
                let date = row.current.confirmedAt.formatted(date: .abbreviated, time: .shortened)
                details.append([place, count, date].joined(separator: " · "))
            }
            let distinctNames = Set(names)
            let name = distinctNames.sorted().joined(separator: " / ")
            let units = Set(rows.map { $0.current.unit })
            let variants = packs[foodID, default: []]
            let pack = variants.first
            let canRemember = distinctNames.count == 1 && units.count == 1 && confirmedPacks != nil && variants.count <= 1
            let identity = pack.map { [$0.key ?? "", $0.name, $0.size.amount.description, $0.size.unit.rawValue] } ?? []
            foods.append(Food(id: foodID, name: name, detail: details.joined(separator: "\n"),
                              productUnit: canRemember ? units.first : nil, packIdentity: identity, packLabel: pack?.label, recordedNames: distinctNames))
        }
        foods.sort { left, right in
            if left.name == right.name { return left.id.uuidString < right.id.uuidString }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
        let resolved = Set(live.lots.filter { $0.free != nil }.map(\.current.foodID))
        let uncounted = Set(live.lots.filter { $0.free == nil }.map(\.current.foodID))
        let unresolved = uncounted.subtracting(resolved)
            .union(context.snapshot.reservations.filter { $0.state == .unresolved }.map(\.foodID))
        let positive = Set(live.canonicalFreeLots.map(\.foodID))
        let reserved = context.reservedFoods
        let zero = resolved.subtracting(positive).subtracting(uncounted).subtracting(unresolved)
        return Input(workspace: workspace, ledgerRevision: ledgerRevision, basis: basis, foods: foods,
                     freeLots: live.canonicalFreeLots, unresolvedFoods: unresolved, sources: sources, reservedFoods: reserved,
                     partiallyUncountedFoods: uncounted.intersection(resolved), confirmedZeroFoods: zero,
                     reviewLots: live.lots.compactMap { row in
                         if let free = row.free, free.amount > .zero { return row.current }
                         guard row.current.count.quantity == nil, !reserved.contains(row.current.foodID),
                               row.issues.allSatisfy({ $0 == .inventory(.countUnknown) }) else { return nil }
                         return row.current
                     })
    }
}
