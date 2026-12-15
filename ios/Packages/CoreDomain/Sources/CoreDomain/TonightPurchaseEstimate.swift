import Foundation

public struct TonightPurchaseEstimate: Equatable, Sendable {
    public struct Line: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let package: String
        public let count: Int64
        public let cost: Money
        public let source: String
        public let observedAt: Date
    }

    public enum OmissionReason: Error, Equatable, Sendable {
        case productMatch, price, packageSize, usableStock, unitConversion, conflictingOffers, eligibility, currency, firstMeal, unmeasured
    }

    public struct Omission: Equatable, Identifiable, Sendable {
        public let id: UUID
        public let ingredient: String
        public let reason: OmissionReason
    }

    public let packages: [Line]
    public let omissions: [Omission]
    public let subtotal: Money?
    public let complete: Bool
    public let currency: Currency

    init(packages: [Line], omissions: [Omission] = [], subtotal: Money?, complete: Bool, currency: Currency) {
        self.packages = packages
        self.omissions = omissions
        self.subtotal = subtotal
        self.complete = complete
        self.currency = currency
    }

    /// Charges are the shopper-reviewed increase over the shop without this second
    /// meal. Existing cart fees and threshold waivers are not new cash costs.
    public func additionalCash(addedCharges: Money?, chargesComplete: Bool) throws -> (known: Money?, complete: Bool) {
        _ = try Currency.matching([currency, subtotal?.currency, addedCharges?.currency])
        if complete && packages.isEmpty { return (Money(minorUnits: 0, currency: currency), true) }
        guard let addedCharges else { return (subtotal, false) }
        guard addedCharges.minorUnits >= 0 else { throw CheckoutError.invalidEvidence }
        return (try subtotal?.adding(addedCharges) ?? addedCharges, complete && chargesComplete)
    }

    /// Optional, user-entered estimates stay in this review and never become
    /// a pack selection, a receipt or a pantry observation.
    public struct ReviewedPack: Equatable, Sendable {
        public let offer: PackOffer
        let source: String
        let date: Date

        public init(offer: PackOffer, source: String, date: Date) throws {
            guard let price = offer.price, price.minorUnits >= 0,
                  let usable = offer.usableQuantity, usable.amount > .zero,
                  date.timeIntervalSinceReferenceDate.isFinite, !source.isEmpty, !offer.label.isEmpty else {
                throw CheckoutError.invalidEvidence
            }
            try usable.validate()
            self.offer = offer
            self.source = source
            self.date = date
        }
    }

    private struct Observation: Equatable {
        let offer: PackOffer
        let source: String
        let date: Date
        let details: MealEligibilityEvidence?
    }

    private struct QuotedNeed {
        let observation: Observation
        let packs: Rational // Exact shortfall divided by usable package size, before rounding.
        let price: Money
        let rows: [PantryMealMatcher.IngredientReview]
    }

    private struct Needs {
        var quoted: [UUID: QuotedNeed] = [:]
        var unpricedFoods: Set<UUID> = []
        var hasUnidentifiedFood = false
        var omissions: [UUID: OmissionReason] = [:]
    }

    /// A following meal is reviewed against the free pantry stock remaining after the first.
    /// Compare whole packages for both meals with those already needed for the first meal.
    public static func estimate(_ review: PantryMealMatcher.Review, after first: PantryMealMatcher.Review? = nil,
                                workspace: LedgerWorkspace, workspaceID: UUID, shopID: UUID?, at now: Date,
                                currency fallbackCurrency: Currency = .groceryDefault(),
                                reviewedPacks: [UUID: ReviewedPack] = [:]) throws -> Self {
        guard first == nil || reviewedPacks.isEmpty else { throw CheckoutError.invalidEvidence }
        let selectedShop = workspace.shops.first { $0.id == shopID }
        let currency = selectedShop?.basis.currency ?? fallbackCurrency
        let unknown = Self(packages: [], omissions: [], subtotal: nil, complete: false, currency: currency)
        let revision = workspace.dinnerPlanning.privateMealPreferences?.revision
        for meal in [first, review].compactMap({ $0 }) {
            guard meal.eligibility.eligible, !meal.ingredients.isEmpty, meal.preferenceRevision == revision else { return unknown }
        }
        if let first {
            guard first.recipe.id != review.recipe.id, first.canProjectRemainder,
                  let batch = first.batchUse, batch.lotID == review.batchUse?.lotID else { return unknown }
        }
        let unmeasured = review.ingredients.filter { $0.ingredient.checkedWithoutAmount == true }.map {
            Omission(id: $0.id, ingredient: $0.ingredient.name, reason: .unmeasured)
        }
        guard !review.numericIngredients.isEmpty else {
            return Self(packages: [], omissions: unmeasured, subtotal: nil, complete: false, currency: currency)
        }
        if review.numericIngredients.allSatisfy(\.covered) {
            return Self(packages: [], omissions: unmeasured, subtotal: Money(minorUnits: 0, currency: currency), complete: unmeasured.isEmpty, currency: currency)
        }
        guard let shop = selectedShop else { return unknown }
        let next = try needs(review, workspace: workspace, workspaceID: workspaceID, shop: shop, at: now, reviewedPacks: reviewedPacks)
        let prior = try first.map { try needs($0, workspace: workspace, workspaceID: workspaceID, shop: shop, at: now) } ?? Needs()
        // An unidentified baseline purchase might supply any of the second meal's missing food.
        guard !prior.hasUnidentifiedFood else { return unknown }

        var lines: [Line] = []
        var subtotal = Money(minorUnits: 0, currency: currency)
        var missing = next.omissions
        for (foodID, need) in next.quoted.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            let baseline = prior.quoted[foodID]
            guard !prior.unpricedFoods.contains(foodID), baseline == nil || baseline?.observation == need.observation else {
                for row in need.rows { missing[row.id] = .firstMeal }
                continue
            }
            let previous = baseline?.packs ?? .zero
            let count = try previous.adding(need.packs).roundedUp() - previous.roundedUp()
            guard count > 0 else { continue }
            let cost = try need.price.multiplied(by: count)
            subtotal = try subtotal.adding(cost)
            lines.append(Line(id: foodID, package: need.observation.offer.label, count: count,
                              cost: cost, source: need.observation.source, observedAt: need.observation.date))
        }
        let omissions = review.numericIngredients.compactMap { row in
            missing[row.id].map { Omission(id: row.id, ingredient: row.ingredient.name, reason: $0) }
        }
        let hasMeasuredSubtotal = !lines.isEmpty || omissions.isEmpty
        return Self(packages: lines, omissions: omissions + unmeasured, subtotal: hasMeasuredSubtotal ? subtotal : nil,
                    complete: omissions.isEmpty && unmeasured.isEmpty, currency: currency)
    }

    private static func needs(_ review: PantryMealMatcher.Review, workspace: LedgerWorkspace,
                              workspaceID: UUID, shop: ShoppingLedger, at now: Date,
                              reviewedPacks: [UUID: ReviewedPack] = [:]) throws -> Needs {
        let shopID = shop.id
        let accepted = workspace.dinnerPlanning.acceptedDinners.filter { $0.template == review.recipe }
        let sources = Set(accepted.compactMap(\.sourceIdeaID))
        let evidence = workspace.dinnerPlanning.ideas.filter { sources.contains($0.id) }
            .flatMap { $0.supplyEvidence ?? [] }
            .filter { $0.workspaceID == workspaceID && $0.shopID == shopID && $0.basisRevision == shop.basisRevision }
        let profile = workspace.dinnerPlanning.privateMealPreferences
        var groups: [UUID: [PantryMealMatcher.IngredientReview]] = [:]
        var result = Needs()
        for row in review.numericIngredients where !row.covered {
            let savedFoodIDs = Set(evidence.filter {
                $0.id == row.id && $0.ingredientName == row.ingredient.name && $0.pack != nil
            }.compactMap(\.foodID))
            if row.foodID == nil, reviewedPacks[row.id] != nil {
                // One ad hoc pack belongs only to its ingredient. Never join
                // two unlinked ingredients merely because their names match.
                groups[row.id, default: []].append(row)
            } else if let foodID = row.foodID ?? (savedFoodIDs.count == 1 ? savedFoodIDs.first : nil) {
                groups[foodID, default: []].append(row)
            } else {
                result.hasUnidentifiedFood = true
                result.omissions[row.id] = .productMatch
            }
        }
        for (foodID, rows) in groups {
            var quotes: [Observation] = []
            for row in rows {
                quotes += evidence.compactMap { entry in
                    guard entry.id == row.id, entry.ingredientName == row.ingredient.name,
                          entry.foodID == foodID, let pack = entry.pack, let source = entry.source,
                          let date = entry.observedAt, date <= now else { return nil }
                    return Observation(offer: pack, source: source, date: date, details: entry.foodDetails)
                }
            }
            if let manual = reviewedPacks[foodID] {
                guard manual.date <= now else { throw CheckoutError.invalidEvidence }
                quotes = [Observation(offer: manual.offer, source: manual.source, date: manual.date, details: nil)]
            }
            if quotes.isEmpty, let selected = try workspace.currentPackSelection(shopID: shopID, lineID: foodID, workspaceID: workspaceID),
               selected.reviewedAt <= now, let pack = selected.selectedOffer {
                quotes = [Observation(offer: pack, source: selected.source, date: selected.reviewedAt, details: nil)]
            }
            let priced: Result<QuotedNeed, OmissionReason>
            if let quote = quotes.first {
                if !quotes.allSatisfy({ $0 == quote }) { priced = .failure(.conflictingOffers) }
                else if !MealEligibilityPolicy.evaluateFood(profile: profile, labels: [quote.offer.label], evidence: quote.details).eligible {
                    priced = .failure(.eligibility)
                } else if let price = quote.offer.price, price.currency != shop.basis.currency { priced = .failure(.currency) }
                else { priced = try quotedNeed(rows: rows, quote: quote, exclusions: review.recipe.exclusions) }
            } else { priced = .failure(.price) }
            switch priced {
            case .success(let need): result.quoted[foodID] = need
            case .failure(let reason):
                result.unpricedFoods.insert(foodID)
                for row in rows { result.omissions[row.id] = reason }
            }
        }
        return result
    }

    private static func quotedNeed(rows: [PantryMealMatcher.IngredientReview], quote: Observation,
                                   exclusions: [String]) throws -> Result<QuotedNeed, OmissionReason> {
        guard let usable = quote.offer.usableQuantity, usable.amount > .zero else { return .failure(.packageSize) }
        guard let price = quote.offer.price else { return .failure(.price) }
        var needed = Rational.zero
        for row in rows {
            guard !row.hasUnresolvedStock else { return .failure(.usableStock) }
            let quantity: Quantity
            if let coverage = row.coverage, coverage.issues.isEmpty, let shortfall = coverage.shortfall, shortfall > .zero {
                quantity = Quantity(amount: shortfall, unit: coverage.unit, originalLiteral: shortfall.description)
            } else if row.foodID == nil, let original = row.ingredient.quantity {
                // A reviewed purchase identity may exist before the first pantry
                // lot. In this scenario no pantry quantity has been credited.
                quantity = original
            } else { return .failure(.usableStock) }
            do { try permittedProduct(quote.offer.label, exclusions: exclusions + row.ingredient.exclusions) }
            catch LedgerError.excludedIngredient { return .failure(.eligibility) }
            guard let converted = try quantity.converted(to: usable.unit, using: quote.offer.confirmedConversion) else { return .failure(.unitConversion) }
            needed = try needed.adding(converted)
        }
        return .success(QuotedNeed(observation: quote, packs: try needed.divided(by: usable.amount), price: price, rows: rows))
    }
}
