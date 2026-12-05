import Foundation

/// A count retains its reviewed measure. Sharing a food ID establishes the
/// ingredient, but does not establish how many pieces are in a bunch or box.
public enum GroceryCountMeasure: Equatable, Sendable {
    case plain
    case named(key: String, singular: String, plural: String)
    case unresolved

    private static let measures: [String: GroceryCountMeasure] = {
        let names = [
            ("bunch", "bunches", "manojo", "manojos"), ("box", "boxes", "caja", "cajas"),
            ("slice", "slices", "rebanada", "rebanadas"), ("bag", "bags", "bolsa", "bolsas"),
            ("bottle", "bottles", "botella", "botellas"), ("carton", "cartons", "cartón", "cartones"),
            ("can", "cans", "lata", "latas"), ("pack", "packs", "paquete", "paquetes")
        ]
        var result: [String: GroceryCountMeasure] = [:]
        for (singular, plural, spanish, spanishPlural) in names {
            for pair in [(singular, plural), (spanish, spanishPlural)] {
                let measure = GroceryCountMeasure.named(key: singular, singular: pair.0, plural: pair.1)
                result[pair.0] = measure
                result[pair.1] = measure
            }
        }
        result["package"] = .named(key: "pack", singular: "package", plural: "packages")
        result["packages"] = result["package"]
        return result
    }()

    public init(quantity: Quantity, literal: String, name: String) {
        guard quantity.unit == .count else { self = .plain; return }
        let food = normalizedProduct(name)
        var words = ListQuantityParser.itemTokens(literal.lowercased())
        guard !words.isEmpty else { self = .unresolved; return }
        let number = try? ListQuantityParser.takeAmount(from: &words, allowingWords: true, allowingDecimalComma: true)
        let remainder = normalizedProduct(words.joined(separator: " "))
        if let first = words.first, let measure = Self.measures[first] {
            var item = words.dropFirst()
            let hasConnector = item.first == "of" || item.first == "de"
            if hasConnector { item = item.dropFirst() }
            let namesItem = normalizedProduct(item.joined(separator: " ")) == food
            // In "2 bunches of cilantro" the food's display name can itself be
            // "Bunches of cilantro". Its explicit measure still governs the count.
            if (!hasConnector && item.isEmpty) || (!item.isEmpty && (namesItem || (hasConnector && remainder == food))) {
                guard number == nil || number == quantity.amount else { self = .unresolved; return }
                self = measure
                return
            }
            if remainder == food { self = .unresolved; return }
        }
        if normalizedProduct(literal) == food || (number != nil && (words.isEmpty || remainder == food)) {
            self = .plain
            return
        }
        guard number == quantity.amount, let first = words.popFirst() else { self = .unresolved; return }
        if words.first == "de" || words.first == "of" { words = words.dropFirst() }
        guard words.isEmpty || normalizedProduct(words.joined(separator: " ")) == food else { self = .unresolved; return }
        self = ["count", "ct", "each", "unit", "units", "unidad", "unidades", "piece", "pieces", "pieza", "piezas"].contains(first) ? .plain : .unresolved
    }

    static func reviewed(_ quantity: Quantity, name: String, originalWording: String?) -> Self {
        let current = Self(quantity: quantity, literal: quantity.originalLiteral, name: name)
        guard quantity.unit == .count, let originalWording, originalWording != quantity.originalLiteral else { return current }
        let original = Self(quantity: quantity, literal: originalWording, name: name)
        if current == .plain { return original }
        return original == .plain || current.agrees(with: original) ? current : .unresolved
    }

    public func agrees(with other: Self) -> Bool {
        switch (self, other) {
        case (.plain, .plain): true
        case let (.named(first, _, _), .named(second, _, _)): first == second
        default: false
        }
    }

    func label(for amount: Rational) -> String? {
        guard case let .named(_, singular, plural) = self else { return nil }
        return amount.description + " " + (amount > .zero && amount <= .one ? singular : plural)
    }
}

extension MealIngredient {
    public var reviewedGroceryCountLabel: String? {
        guard let quantity else { return nil }
        return groceryCountMeasure.label(for: quantity.amount)
    }

    var groceryCountMeasure: GroceryCountMeasure {
        guard let quantity, quantity.unit == .count else { return .plain }
        return .reviewed(quantity, name: name, originalWording: originalWording)
    }
}

extension Quantity {
    /// Rebase the measure from the original observation before changing its amount.
    /// An unrecognized count must not become a verified piece or package downstream.
    public func projectedBalance(_ value: Rational, named name: String) -> Quantity {
        guard value != amount || unit != .count else { return self }
        var wording = value.description
        if unit == .count {
            let source = GroceryCountMeasure(quantity: self, literal: originalLiteral, name: name)
            wording = source == .unresolved ? "" : source.label(for: value) ?? wording
        }
        return Quantity(amount: value, unit: unit, originalLiteral: wording, confirmedConversion: confirmedConversion)
    }

    public func reviewedGroceryCountLabel(named name: String) -> String? {
        GroceryCountMeasure(quantity: self, literal: originalLiteral, name: name).label(for: amount)
    }
}

extension LedgerContribution {
    var checkoutCountMeasure: GroceryCountMeasure {
        guard let quantity else { return .unresolved }
        if quantity.unit == .count, let packCount = originalPack?.count ?? capture?.packCount, packCount > 0,
           let contents = originalPack?.amountPerPack ?? capture?.amountPerPack, contents.unit == .count {
            let contentsMeasure = GroceryCountMeasure(quantity: contents, literal: contents.originalLiteral, name: productName)
            // The generated total for "one two-pack of peppers" describes two
            // edible units. Its outer package label is not their measure.
            let generated = originalPack?.total ?? (capture?.declaredQuantity == nil ? try? capture?.resolvedQuantity() : nil)
            if quantity == generated { return contentsMeasure }
            let edited = GroceryCountMeasure(quantity: quantity, literal: quantity.originalLiteral, name: productName)
            return edited.agrees(with: contentsMeasure) ? edited : .unresolved
        }
        return .reviewed(quantity, name: productName, originalWording: originalText)
    }

    /// A named reservation's display name is its meal or purpose. Preserve the
    /// source food's original measure while partitioning it for that reservation.
    public func checkoutPortion(_ value: Rational, unit: UnitOfMeasure) -> Quantity? {
        guard let quantity else { return nil }
        let measure = checkoutCountMeasure
        let wording = unit != .count || measure == .plain ? quantity.originalLiteral : measure.label(for: value) ?? ""
        return Quantity(amount: value, unit: unit, originalLiteral: wording)
    }
}
