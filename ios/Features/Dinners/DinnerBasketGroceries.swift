import Foundation
import CoreDomain

/// List a repeated name once in the summary. Its underlying needs and prices
/// stay separate until the shopper explicitly groups them.
func dinnerGroceryNames(_ names: [String]) -> String {
    var seen = Set<String>()
    return names.filter { seen.insert($0).inserted }.formatted(.list(type: .and))
}

struct DinnerBasketGroceryDraft: Identifiable {
    struct Label: Hashable {
        let name: String
        let dimension: UnitDimension?
        let notes: String
        let exclusions: [String]
    }
    struct Source: Hashable {
        let workspace: UUID
        let shop: UUID
        let revision: UUID
        let basisRevision: Int
        let currency: Currency
        let branch: String
    }
    struct IngredientBasis: Hashable, Identifiable {
        let id: ThreeDinnerBasket.Member
        let recipeTitle: String
        let recipeRevision: Int
        let quantity: Quantity?
    }
    struct EvidenceKey: Hashable {
        let source: Source
        let label: Label
        let existingLine: UUID?
        let existingQuantity: Quantity?
        let ingredients: Set<IngredientBasis>
        let savedQuote: UUID?
    }
    let id = UUID()
    let origin: Source
    var savedQuote: UUID?
    private var evidenceKey: EvidenceKey {
        .init(source: origin, label: label, existingLine: existingLine, existingQuantity: existingQuantity,
              ingredients: Set(members), savedQuote: savedQuote)
    }
    let label: Label
    var existingLine: UUID?
    var existingQuantity: Quantity?
    var members: [IngredientBasis] = []
    var combine = false
    var needsPriceReview = false
    var priceDetailsExpanded = false
    var amount = ""
    var unit: UnitOfMeasure = .count
    var price = ""
    var source = ""
    var observed = Date()
    var selectedOffer: PackOffer?

    var hasMultipleNeeds: Bool { members.count + (existingLine == nil ? 0 : 1) > 1 }
    private var split: Bool { !combine && hasMultipleNeeds }
    var canEnterPack: Bool { !split || existingLine != nil }

    var reviewPriority: Int {
        if needsPriceReview { return 0 }
        if price.isEmpty || amount.isEmpty { return 1 }
        return 2
    }

    static func prepare(recipes: [AcceptedDinner], shop: ShoppingLedger, history: [LedgerPackSelection],
                        workspace: UUID, preserving previous: [Self] = []) throws -> [Self] {
        try prepare(inputs: recipes.map { ($0.id, $0.template) }, shop: shop, history: history,
                    workspace: workspace, preserving: previous)
    }

    static func prepare(inputs recipes: [(id: UUID, template: MealTemplate)], shop: ShoppingLedger,
                        history: [LedgerPackSelection], workspace: UUID, preserving previous: [Self] = []) throws -> [Self] {
        let origin = Source(workspace: workspace, shop: shop.id, revision: shop.revisionID,
                            basisRevision: shop.basisRevision, currency: shop.basis.currency, branch: shop.basis.branch)
        var rows: [Self] = []
        var indices: [Label: [Int]] = [:]
        for line in shop.lines where !line.isTrashed && !line.isHandled {
            let sources = shop.contributions(forLineID: line.id)
            let quantity = try shop.quantity(forLineID: line.id)
            let label = Label(name: line.name, dimension: quantity?.unit.dimension, notes: line.notes, exclusions: Array(Set(sources.flatMap(\.exclusions))).sorted())
            var row = Self(origin: origin, label: label, existingLine: line.id, existingQuantity: quantity, unit: quantity?.unit ?? .count)
            if let quote = history.last(where: { $0.sourceWorkspaceID == workspace && $0.shopID == shop.id &&
                $0.shopRevisionID == shop.revisionID && $0.basisRevision == shop.basisRevision &&
                $0.lineID == line.id && $0.request.itemName == line.name }), let offer = quote.selectedOffer {
                row.amount = offer.usableQuantity?.amount.description ?? ""
                row.unit = offer.usableQuantity?.unit ?? .count
                if let price = offer.price, price.currency == shop.basis.currency { row.price = String(format: "%lld.%02lld", price.minorUnits / 100, price.minorUnits % 100) }
                row.source = [shop.basis.branch, quote.source, offer.label].filter { !$0.isEmpty }.joined(separator: " · ")
                row.observed = quote.reviewedAt
                row.selectedOffer = offer
                row.savedQuote = quote.id
            }
            if !line.isChecked, !sources.isEmpty, sources.allSatisfy({ $0.notes == label.notes && Set($0.exclusions) == Set(label.exclusions) }) {
                indices[label, default: []].append(rows.count)
            }
            rows.append(row)
        }
        var recipeRows: [Label: Int] = [:]
        for recipe in recipes {
            for ingredient in recipe.template.ingredients {
                let label = Label(name: ingredient.name, dimension: ingredient.quantity?.unit.dimension, notes: ingredient.notes,
                                  exclusions: Array(Set(recipe.template.exclusions + ingredient.exclusions)).sorted())
                let index: Int
                if let matches = indices[label], matches.count == 1 { index = matches[0] }
                else if let previous = recipeRows[label] { index = previous }
                else {
                    index = rows.count
                    recipeRows[label] = index
                    rows.append(Self(origin: origin, label: label, unit: ingredient.quantity?.unit ?? .count))
                }
                let member = ThreeDinnerBasket.Member(recipe.id, ingredient.id)
                rows[index].members.append(.init(id: member, recipeTitle: recipe.template.title,
                                                 recipeRevision: recipe.template.revision, quantity: ingredient.quantity))
            }
        }
        let previousRows = Dictionary(grouping: previous, by: \.evidenceKey)
        let previouslyReviewed = previous.filter {
            $0.origin == origin && ($0.needsPriceReview || $0.combine || !$0.amount.isEmpty || !$0.price.isEmpty || !$0.source.isEmpty)
        }
        let editedLines = Set(previouslyReviewed.compactMap(\.existingLine))
        let editedIngredients = Set(previouslyReviewed.flatMap { $0.members.map(\.id) })
        let editedLabels = Set(previouslyReviewed.map(\.label))
        return rows.map { row in
            if let matches = previousRows[row.evidenceKey], matches.count == 1, let edited = matches.first { return edited }
            var refreshed = row
            refreshed.needsPriceReview = editedLabels.contains(row.label) ||
                row.existingLine.map(editedLines.contains) == true ||
                row.members.contains { editedIngredients.contains($0.id) }
            refreshed.priceDetailsExpanded = refreshed.needsPriceReview
            return refreshed
        }
    }

    func resolved(currency: Currency = .usd) throws -> [ThreeDinnerBasket.Food] {
        if !canEnterPack {
            return members.map { .init(name: label.name, members: [$0.id]) }
        }
        let quantity = try DinnerEntry.quantity(amount, unit: unit)
        let price = try DinnerEntry.money(price, currency: currency)
        let hasOffer = quantity != nil || price != nil || !source.isEmpty
        if hasOffer {
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, observed <= Date(),
                  quantity?.amount != .zero else { throw DinnerPlanningError.reviewRequired("packEvidence") }
        }
        let offer = hasOffer ? PackOffer(id: id.uuidString, label: label.name, usableQuantity: quantity, price: price,
            confirmedConversion: selectedOffer?.usableQuantity?.amount == quantity?.amount && selectedOffer?.usableQuantity?.unit == unit
                ? selectedOffer?.confirmedConversion : nil) : nil
        var result: [ThreeDinnerBasket.Food] = []
        result.append(.init(id: id, name: label.name, existingLine: existingLine, existingQuantity: existingQuantity,
            members: split ? [] : Set(members.map(\.id)), offer: offer, source: source, observedAt: observed))
        if split {
            result += members.map { .init(name: label.name, members: [$0.id]) }
        }
        return result
    }
}
