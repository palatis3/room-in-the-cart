import Foundation
import CoreDomain

func dinnerText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "Dinners") }
func dinnerFormat(_ key: String, _ arguments: CVarArg...) -> String { String(format: dinnerText(key), locale: .current, arguments: arguments) }
func dinnerQuantity(_ quantity: Quantity?) -> String {
    guard let quantity else { return dinnerText("Quantity unresolved") }
    let unit = quantity.unit == .count && quantity.amount != .one ? dinnerText("units") : dinnerUnit(quantity.unit, singular: quantity.amount == .one)
    return "\(quantity.amount.description) \(unit)"
}
/// Only the displayed quantity can establish a count measure, never the food name alone.
func dinnerQuantity(_ quantity: Quantity?, named name: String) -> String {
    quantity?.reviewedGroceryCountLabel(named: name) ?? dinnerQuantity(quantity)
}

func dinnerProtectedServings(_ group: ServingGroup) -> String {
    dinnerFormat(group.servings == .one ? "Protected: %@ · %@ serving" : "Protected: %@ · %@ servings",
                 group.name, group.servings.description)
}

var dinnerServingGroupsWarning: String {
    dinnerText("The groups have more servings than the dinner. Increase total servings or reduce the servings for a group.")
}

func dinnerUnit(_ unit: UnitOfMeasure, singular: Bool = false) -> String {
    switch unit {
    case .count: return singular ? dinnerText("unit") : dinnerText("count")
    case .gram: return singular ? dinnerText("gram") : dinnerText("grams")
    case .kilogram: return singular ? dinnerText("kilogram") : dinnerText("kilograms")
    case .ounce: return singular ? dinnerText("ounce by weight") : dinnerText("ounces by weight")
    case .pound: return singular ? dinnerText("pound") : dinnerText("pounds")
    case .milliliter: return singular ? dinnerText("milliliter") : dinnerText("milliliters")
    case .liter: return singular ? dinnerText("liter") : dinnerText("liters")
    case .fluidOunce: return singular ? dinnerText("fluid ounce") : dinnerText("fluid ounces")
    case .cup: return singular ? dinnerText("cup") : dinnerText("cups")
    }
}
func dinnerDay(_ day: MealDay) -> String {
    guard let date = day.date else { return day.iso8601 }
    let formatter = DateFormatter(); formatter.locale = .current; formatter.timeZone = TimeZone(identifier: day.timeZoneIdentifier)
    formatter.dateStyle = .full; formatter.timeStyle = .none
    return "\(formatter.string(from: date)) · \(day.timeZoneIdentifier)"
}
/// A saved civil day is always formatted in its own zone, including when the shopper is traveling.
enum DinnerWeekDate {
    static func label(_ day: MealDay, locale: Locale) -> String {
        guard let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier) else { return day.iso8601 }
        return date.formatted(Date.FormatStyle(date: .complete, time: .omitted, locale: locale, timeZone: zone))
    }

    static func zoneLabel(_ day: MealDay, locale: Locale) -> String {
        guard let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier) else { return day.timeZoneIdentifier }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = zone
        // The location distinguishes saved zones with similar names. The offset is for this day.
        formatter.dateFormat = "VVVV (OOOO)"
        return formatter.string(from: date)
    }

    static func changesOffset(on day: MealDay, weekStart: Date) -> Bool {
        guard let date = day.date, let zone = TimeZone(identifier: day.timeZoneIdentifier) else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard !calendar.isDate(date, inSameDayAs: weekStart),
              let previous = calendar.date(byAdding: .day, value: -1, to: date) else { return false }
        return zone.secondsFromGMT(for: previous) != zone.secondsFromGMT(for: date)
    }
}

func dinnerStoreSlot(_ date: Date, zoneID: String?, locale: Locale = .current) -> String {
    let zone = zoneID.flatMap(TimeZone.init(identifier:))
    let text = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: zone ?? .current))
    guard let zone else { return text }
    return "\(text) · \(zone.identifier)"
}
func dinnerMoney(_ money: Money?) -> String {
    guard let money else { return dinnerText("Unresolved") }
    return moneyText(money)
}
func dinnerIssue(_ issue: String) -> String {
    // Domain issues are closed product strings. Unknown internal diagnostics are
    // deliberately not surfaced as untranslated or privacy-sensitive text.
    switch issue {
    case "Correct invalid or excluded ingredients", "Review ingredients", "Review unknown ingredient quantities",
         "Usable yield is unconfirmed", "Availability is unconfirmed", "Compare complete single-store plans for the same commitments and scope",
         "Some packages do not cover the required quantities", "Offer eligibility needs review", "Purchase minimum or eligible subtotal is unknown", "An option does not meet its purchase minimum",
         "Required product availability is unknown or unavailable", "Checkout terms are incomplete", "Total trip cash is unresolved": return dinnerText(issue)
    default: return dinnerText("Review the entered evidence before continuing.")
    }
}

func dinnerCap(_ assessment: CheckoutCapAssessment) -> String {
    switch assessment {
    case .notProvided: return dinnerText("No cap supplied")
    case .scopeMismatch: return dinnerText("The cap covers a different scope; no whole-shop headroom is claimed.")
    case .unresolved: return dinnerText("Cap headroom is unresolved")
    case .within(_, let headroom): return dinnerFormat("Minimum cap headroom: %@", dinnerMoney(headroom))
    case .over(_, let overage): return dinnerFormat("Minimum amount over cap: %@", dinnerMoney(overage))
    }
}

func dinnerBudgetScope(_ scope: BudgetScope) -> String {
    switch scope {
    case .wholeShop: return dinnerText("Whole pickup")
    case .dinnersOnly: return dinnerText("Dinners only")
    case .selectedItems: return dinnerText("Selected items only")
    }
}

func dinnerListCaption(_ title: String) -> String {
    title == ledgerText("Shopping list") ? title : dinnerFormat("Shopping list: %@", title)
}

/// Two private lists may have the same title and currency. Keep their menu labels distinct.
func dinnerDestinationLabel(_ shop: ShoppingLedger, in workspace: LedgerWorkspace) -> String {
    let others = workspace.shops.filter { $0.id != shop.id && $0.title == shop.title }
    guard !others.isEmpty else { return shop.title }
    let label = shop.title + " · " + shop.basis.currency.rawValue
    if others.contains(where: { $0.basis.currency == shop.basis.currency }) {
        // Extend the suffix if another list happens to share it.
        let id = shop.id.uuidString
        let duplicates = others.filter { $0.basis.currency == shop.basis.currency }
        var length = 6
        while duplicates.contains(where: { $0.id.uuidString.suffix(length) == id.suffix(length) }) {
            length += 1
        }
        return label + " · " + id.suffix(length)
    }
    return label
}
