import Foundation

/// A temporary worksheet, independent of the ledger, pantry and planned servings.
struct ProteinPerPortion {
    enum Measure: String, CaseIterable { case grams, milliliters, pieces, cups }

    struct Ingredient: Equatable, Identifiable {
        let id = UUID()
        var name = ""
        var measure: Measure? {
            didSet {
                guard measure != oldValue else { return }
                // A label for 100 g is not a label for 100 pieces.
                labelAmount = ""
                amountUsed = ""
                proteinGrams = ""
            }
        }
        var labelAmount = ""
        var amountUsed = ""
        var proteinGrams = ""

        var gramsUsed: Decimal? {
            guard let measure,
                  let label = Self.number(labelAmount), label > 0,
                  let used = Self.number(amountUsed), used > 0,
                  let protein = Self.number(proteinGrams),
                  measure != .grams || protein <= label else { return nil }
            return protein * used / label
        }

        var hasInvalidValue: Bool {
            if !labelAmount.isEmpty && (Self.number(labelAmount) ?? 0) <= 0 { return true }
            if !amountUsed.isEmpty && (Self.number(amountUsed) ?? 0) <= 0 { return true }
            if !proteinGrams.isEmpty && Self.number(proteinGrams) == nil { return true }
            return false
        }

        var exceedsLabelMass: Bool {
            guard measure == .grams, let label = Self.number(labelAmount), let protein = Self.number(proteinGrams)
            else { return false }
            return protein > label
        }

        // Decimal(string:) accepts numeric prefixes. Check the entire label first,
        // including pasted values. A third decimal digit can look like grouping.
        private static func number(_ text: String) -> Decimal? {
            guard text.utf8.count <= 16 else { return nil }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
            let parts = value.split(separator: ".", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count),
                  parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                  parts.count == 1 || parts[1].count <= 2,
                  let number = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")),
                  number <= 1_000_000 else { return nil }
            return number
        }
    }

    var ingredients = [Ingredient()] {
        didSet { if ingredients != oldValue { confirmed = false } }
    }
    var actualPortions = "" {
        didSet { if actualPortions != oldValue { confirmed = false } }
    }
    private(set) var confirmed = false

    var portions: Int? {
        guard actualPortions.utf8.count <= 6, actualPortions.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(actualPortions), count > 0 else { return nil }
        return count
    }

    var batchGrams: Decimal? {
        guard !ingredients.isEmpty else { return nil }
        var total: Decimal = 0
        for ingredient in ingredients {
            guard let amount = ingredient.gramsUsed else { return nil }
            total += amount
        }
        return total
    }

    mutating func confirmYield() {
        confirmed = portions != nil && batchGrams != nil
    }

    var gramsPerPortion: Decimal? {
        guard confirmed, let portions, let total = batchGrams else { return nil }
        return total / Decimal(portions)
    }

    mutating func clear() { self = Self() }
}
