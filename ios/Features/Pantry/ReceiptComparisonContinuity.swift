import CoreDomain
import Foundation
import LocalStore

func receiptJourneyText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ReceiptContinuity")
}

extension ReviewedReceiptDecision {
    /// A receipt-only item still has a reviewed name. Stock and paid amounts remain on the original record.
    var selectableItemName: String? {
        switch kind {
        case .chargeOrReturn: return nil
        case .stored, .keptSome, .linked, .eaten, .missing, .receiptOnly:
            let normalized = PantryRestockReview.foodName(name)
            return normalized.isEmpty ? nil : normalized
        }
    }
}

/// The first chosen line receives the positive remainder. Each other destination is explicit.
struct ReceiptAdditionalPortion: Identifiable, Equatable {
    let id = UUID()
    var lineID: UUID?
    var amount: String

    static func allocations(total: Quantity, primary: UUID, others: [Self], planned: [BasketLine]) -> [UUID: Quantity]? {
        guard total.amount > .zero, others.count < 50,
              let first = planned.first(where: { $0.id == primary }),
              (try? total.converted(to: first.quantity.unit)) != nil else { return nil }
        var portions: [UUID: Quantity] = [:]
        var remainder = total.amount
        for selection in others {
            guard let id = selection.lineID, id != primary, portions[id] == nil,
                  let line = planned.first(where: { $0.id == id }),
                  let part = try? ComparisonModel.quantity(selection.amount, total.unit), part.amount > .zero,
                  (try? part.converted(to: line.quantity.unit)) != nil,
                  let next = try? remainder.subtracting(part.amount), next > .zero else { return nil }
            portions[id] = part
            remainder = next
        }
        portions[primary] = Quantity(amount: remainder, unit: total.unit, originalLiteral: remainder.description)
        return portions
    }
}
