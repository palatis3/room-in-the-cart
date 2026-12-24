import CoreDomain
import Foundation

/// One private worksheet. Recipe servings are never assumed to be sellable pieces.
struct BakeryBatch: Equatable {
    struct Ingredient: Identifiable, Equatable {
        let id: UUID
        let packQuantity: Quantity?
        let namedCountLabel: String?
        let fromRecipe: Bool
        var name: String
        var price = ""
        var packSize = ""
        var byPack = false {
            didSet { if oldValue != byPack { price = ""; packSize = "" } }
        }

        init(_ source: MealIngredient? = nil) {
            id = source?.id ?? UUID()
            name = source?.name ?? ""
            namedCountLabel = source?.reviewedGroceryCountLabel
            packQuantity = source.flatMap { ingredient in
                guard let quantity = ingredient.quantity, quantity.amount > .zero else { return nil }
                if quantity.unit == .count {
                    // An imported line may retain its named measure only in the original wording.
                    for literal in [quantity.originalLiteral, ingredient.originalWording].compactMap({ $0 }) {
                        guard GroceryCountMeasure(quantity: quantity, literal: literal, name: ingredient.name) == .plain
                        else { return nil }
                    }
                }
                return quantity
            }
            fromRecipe = source != nil
        }

        var usablePackSize: Rational? {
            let text = BakeryBatch.number(packSize)
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            // Either separator in 1,000 or 1.000 could denote grouping. Keep 0.125 usable.
            if parts.count == 2, parts[0] != "0", parts[1].count == 3 { return nil }
            guard let size = try? Rational(decimal: text), size > .zero else { return nil }
            return size
        }

        func cost() throws -> Rational {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.ingredient }
            let cents = try Rational(BakeryBatch.cents(price))
            guard byPack else { return cents }
            guard let quantity = packQuantity, let size = usablePackSize else { throw Failure.ingredient }
            // Pack size is explicitly entered in the recipe unit. No density or package inference.
            return try quantity.amount.divided(by: size).multiplied(by: cents)
        }
    }

    enum Failure: Error { case ingredient, packaging, yield, amount }

    struct Costs: Equatable {
        let ingredients: Money
        let packaging: Money
        let batch: Money
        let average: Money
        let exactMinor: Rational
        let pieces: Int64
    }

    /// Every field here appears in the buyer preview. No recipe, source or cost fields.
    struct Quote: Equatable {
        let product: String
        let pieces: Int64
        let price: Money
        let total: Money
    }

    private(set) var currency: Currency
    var ingredients: [Ingredient]
    var pieces = "" {
        didSet { if oldValue != pieces { confirmed = false } }
    }
    var confirmed = false
    var packaging = ""
    var individualPacks = false {
        didSet { if oldValue != individualPacks { packaging = "" } }
    }
    var askingPrice = ""
    var product = ""

    init(recipe: MealTemplate?, currency: Currency) {
        self.currency = currency
        let rows = recipe?.ingredients.map { Ingredient($0) } ?? []
        ingredients = rows.isEmpty ? [Ingredient()] : rows
    }

    var hasPrices: Bool {
        !packaging.isEmpty || !askingPrice.isEmpty || ingredients.contains { !$0.price.isEmpty }
    }

    mutating func changeCurrency(_ new: Currency) {
        guard new != currency else { return }
        currency = new
        for index in ingredients.indices { ingredients[index].price = "" }
        packaging = ""
        askingPrice = ""
    }

    private static func number(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
    }

    private static func cents(_ value: String) throws -> Int64 {
        let text = number(value)
        if let separator = text.firstIndex(of: "."), text[separator...].count > 3 { throw Failure.amount }
        return try Money.minorUnits(decimal: text)
    }

    var pieceCount: Int64? {
        let text = pieces.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int64(text), count > 0 else { return nil }
        return count
    }

    /// Keep fractional cents across ingredients. Round only the displayed sums and average.
    private func rounded(_ exact: Rational) -> Money {
        let n = exact.numerator, d = exact.denominator
        let tail = n % d
        return Money(minorUnits: n / d + (tail >= d - tail ? 1 : 0), currency: currency)
    }

    func usedCost(_ ingredient: Ingredient) -> Money? {
        guard let exact = try? ingredient.cost() else { return nil }
        return rounded(exact)
    }

    func costs() throws -> Costs {
        guard confirmed, let count = pieceCount else { throw Failure.yield }
        guard !ingredients.isEmpty else { throw Failure.ingredient }
        let food = try ingredients.reduce(Rational.zero) { try $0.adding($1.cost()) }
        guard let entered = try? Self.cents(packaging) else { throw Failure.packaging }
        let boxes = try Money(minorUnits: entered, currency: currency).multiplied(by: individualPacks ? count : 1)
        let exact = try food.adding(Rational(boxes.minorUnits))
        return Costs(ingredients: rounded(food), packaging: boxes, batch: rounded(exact),
                     average: rounded(try exact.divided(by: Rational(count))), exactMinor: exact, pieces: count)
    }

    func sale() -> (each: Money, total: Money)? {
        guard confirmed, let count = pieceCount, let minor = try? Self.cents(askingPrice), minor > 0 else { return nil }
        let each = Money(minorUnits: minor, currency: currency)
        guard let total = try? each.multiplied(by: count) else { return nil }
        return (each, total)
    }

    func quote() -> Quote? {
        let label = product.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 80,
              label.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              let result = try? costs(), let sale = sale() else { return nil }
        return Quote(product: label, pieces: result.pieces, price: sale.each, total: sale.total)
    }

    func approvedQuote(_ preview: Quote) -> Quote? { quote() == preview ? preview : nil }
}
