import Foundation
import HouseholdClient
import CoreDomain

enum HistoryDraftError: Error { case invalid }
enum HistoryDate {
    static func string(_ date: Date) -> String { let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return formatter.string(from: date) }
    static func date(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter(); formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }; formatter.formatOptions = [.withInternetDateTime]; return formatter.date(from: string)
    }
}
enum HistoryMoney {
    static func minor(_ value: String, optional: Bool = false) throws -> Int? {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty && optional { return nil }
        guard value.range(of: "^[0-9]+([.,][0-9]{1,2})?$", options: .regularExpression) != nil else { throw HistoryDraftError.invalid }
        let parts = value.replacingOccurrences(of: ",", with: ".").split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = Int(parts[0]), whole <= 10_000_000_000 else { throw HistoryDraftError.invalid }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        let cents = whole * 100 + (Int(fraction.padding(toLength: 2, withPad: "0", startingAt: 0)) ?? 0)
        guard cents <= 1_000_000_000_000 else { throw HistoryDraftError.invalid }; return cents
    }
    static func text(_ minor: Int?) -> String {
        guard let minor else { return "" }; return "\(minor / 100)." + String(format: "%02d", minor % 100)
    }
}

struct HistoryObservationDraft: Equatable {
    var id = UUID().uuidString.lowercased()
    var shopID = ""
    private(set) var currency: Currency = .groceryDefault()
    mutating func selectShop(_ shop: HistoryOwnedShop?) {
        shopID = shop?.shopId ?? ""
        let next = shop.flatMap { Currency(rawValue: $0.currency) } ?? .groceryDefault()
        guard currency != next else { return }
        currency = next
        exactPrice = ""; lowerPrice = ""; upperPrice = ""
    }
    var evidenceKind: HistoryPriceKind = .shelf
    var variant = ""
    var itemName = "", packLabel = "", store = "", branch = "", eligibility = "", sourceText = ""
    var sourceLocale = Locale.current.identifier
    var channel: HistoryPriceChannel = .storeShelf
    var mode: HistoryFulfillmentMode = .inStore
    var observedAt = Date()
    var priceKind = "exact", exactPrice = "", lowerPrice = "", upperPrice = "", priceReason = ""
    var hasUsablePack = false
    var packNumerator = "", packDenominator = "1", originalPackLiteral = ""
    var packUnit: HistoryUnit = .count
    func dto() throws -> HistoryPriceObservation {
        let price: HistoryCostEvidence
        switch priceKind {
        case "exact": price = .exact(minor: try HistoryMoney.minor(exactPrice)!)
        case "bounded": price = .bounded(lowerMinor: try HistoryMoney.minor(lowerPrice)!, upperMinor: try HistoryMoney.minor(upperPrice)!, reason: priceReason)
        case "unknown": price = .unknown(reason: priceReason)
        default: throw HistoryDraftError.invalid
        }
        var pack: HistoryUsablePack?
        if hasUsablePack {
            guard let numerator = Int(packNumerator), let denominator = Int(packDenominator) else { throw HistoryDraftError.invalid }
            pack = try .init(amount: .init(numerator: numerator, denominator: denominator), unit: packUnit, originalLiteral: originalPackLiteral)
        }
        return try .init(id: id, shopId: shopID, itemName: itemName, packLabel: packLabel, usablePack: pack, price: price,
                         store: store, branch: branch, channel: channel, mode: mode, eligibility: eligibility,
                         observedAt: HistoryDate.string(observedAt), sourceText: sourceText, sourceLocale: sourceLocale,
                         evidenceKind: evidenceKind, variant: variant.isEmpty ? nil : variant, currency: currency.rawValue)
    }
}
struct HistoryReservationDraft: Equatable, Identifiable {
    var id = UUID().uuidString.lowercased()
    var originalText = "", amount = ""
    var plannedAt = Date()
    var state = "reserved", shopID = ""
    var isFinal = false
    init() {}
    init(_ value: HistoryFutureReservation) {
        id = value.id; originalText = value.originalText; amount = HistoryMoney.text(value.amountMinor)
        plannedAt = HistoryDate.date(value.plannedAt) ?? .distantPast
        switch value.state { case .reserved: state = "reserved"; case .released: state = "released"; case .applied(let id): state = "applied"; shopID = id }
        isFinal = state != "reserved"
    }
    func dto() throws -> HistoryFutureReservation {
        let disposition: HistoryReservationState
        switch state { case "reserved": disposition = .reserved; case "released": disposition = .released
        case "applied": disposition = .applied(shopID: shopID); default: throw HistoryDraftError.invalid }
        return try .init(id: id, originalText: originalText, amountMinor: HistoryMoney.minor(amount)!, plannedAt: HistoryDate.string(plannedAt), state: disposition)
    }
}
struct HistoryPeriodDraft: Equatable {
    var id = UUID().uuidString.lowercased()
    var baseRevision = 0
    private(set) var currency: Currency

    mutating func changeCurrency(_ next: Currency) {
        guard baseRevision == 0, currency != next else { return }
        currency = next
        budget = ""; excludedReserve = ""
        shopIDs.removeAll(); reservations.removeAll()
    }
    var title = "", timeZoneID: String
    var startsAt: Date, endsAt: Date
    var budget = "", excludedReserve = ""
    var shopIDs: [String] = []
    var reservations: [HistoryReservationDraft] = []
    var reviewedComplete = false
    var reviewedCompleteAt = Date()
    private var terminalReservations: [HistoryFutureReservation] = []
    init(start: Date = Date(), calendar: Calendar = .current, currency: Currency = .groceryDefault()) {
        self.currency = currency
        timeZoneID = calendar.timeZone.identifier
        startsAt = start
        endsAt = calendar.date(byAdding: .day, value: 14, to: start) ?? start
    }
    init(_ value: HistorySavedBudgetPeriod) {
        let period = value.period
        currency = Currency(rawValue: period.currency)!
        id = period.id; baseRevision = value.revision; title = period.title; timeZoneID = period.timeZoneId
        startsAt = HistoryDate.date(period.startsAt) ?? .distantPast; endsAt = HistoryDate.date(period.endsAt) ?? .distantPast
        budget = HistoryMoney.text(period.shopBudgetMinor); excludedReserve = HistoryMoney.text(period.alreadyExcludedReserveMinor)
        shopIDs = period.shopIds; reservations = period.reservations.map(HistoryReservationDraft.init)
        terminalReservations = period.reservations.filter { $0.state != .reserved }
        reviewedComplete = period.reviewedCompleteAt != nil
        reviewedCompleteAt = period.reviewedCompleteAt.flatMap(HistoryDate.date) ?? Date()
    }
    func dto() throws -> HistoryBudgetPeriod {
        let values = try reservations.map { draft -> HistoryFutureReservation in
            if let original = terminalReservations.first(where: { $0.id == draft.id }) {
                guard draft == HistoryReservationDraft(original) else { throw HistoryDraftError.invalid }
                return original
            }
            return try draft.dto()
        }
        guard terminalReservations.allSatisfy({ original in values.contains(original) }) else { throw HistoryDraftError.invalid }
        return try .init(id: id, title: title, startsAt: HistoryDate.string(startsAt), endsAt: HistoryDate.string(endsAt), timeZoneId: timeZoneID,
                         shopBudgetMinor: HistoryMoney.minor(budget)!, alreadyExcludedReserveMinor: HistoryMoney.minor(excludedReserve, optional: true),
                         shopIds: shopIDs, reservations: values, reviewedCompleteAt: reviewedComplete ? HistoryDate.string(reviewedCompleteAt) : nil, currency: currency.rawValue)
    }
}
struct HistoryPriceFilter: Equatable {
    var paidOnly = false
    var store = "", branch = "", channel = "", mode = ""
    var from: Date?, through: Date?
    var lastStartDate: Date?, lastEndDate: Date?
    var isActive: Bool {
        paidOnly || !store.isEmpty || !branch.isEmpty || !channel.isEmpty || !mode.isEmpty || from != nil || through != nil
    }
    func matches(_ value: HistoryPriceObservation) -> Bool {
        guard !paidOnly || value.evidenceKind?.isPaid == true,
              store.isEmpty || value.store.localizedCaseInsensitiveContains(store),
              branch.isEmpty || value.branch.localizedCaseInsensitiveContains(branch),
              channel.isEmpty || value.channel.rawValue == channel,
              mode.isEmpty || value.mode.rawValue == mode,
              let date = HistoryDate.date(value.observedAt) else { return false }
        return (from == nil || date >= from!) && (through == nil || date <= through!)
    }
}

/// Entry amounts apply to a whole observed pack. Round whole packs up before
/// comparing merchandise subtotals for the same requested usable quantity.
enum HistoryBasketComparison {
    struct Store: Hashable, Comparable {
        let name: String
        let branch: String
        init(_ row: HistoryPriceObservation) { name = row.store; branch = row.branch }
        var label: String { name == branch ? name : name + " · " + branch }
        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.name, lhs.branch) < (rhs.name, rhs.branch) }
    }
    struct Cost {
        let first: Money
        let second: Money
        let packs: Int64
    }
    static func cost(_ first: HistoryPriceObservation, _ second: HistoryPriceObservation, count: Int) -> Cost? {
        guard (1...100).contains(count), Store(first) != Store(second),
              ShelfPriceOffer.normalized(first.itemName) == ShelfPriceOffer.normalized(second.itemName),
              first.currency == second.currency, let currency = Currency(rawValue: first.currency),
              first.channel == second.channel, first.mode == second.mode, first.eligibility == second.eligibility,
              first.variant == second.variant, let a = first.usablePack, let b = second.usablePack,
              let unitA = UnitOfMeasure(rawValue: a.unit.rawValue), let unitB = UnitOfMeasure(rawValue: b.unit.rawValue),
              case .exact(let centsA) = first.price, case .exact(let centsB) = second.price else { return nil }
        do {
            let amountA = try Rational(Int64(a.amount.numerator), Int64(a.amount.denominator))
            let amountB = try Rational(Int64(b.amount.numerator), Int64(b.amount.denominator))
            let total = try amountA.multiplied(by: Rational(Int64(count)))
            let pack = Quantity(amount: amountB, unit: unitB, originalLiteral: b.originalLiteral)
            guard let available = try pack.converted(to: unitA) else { return nil }
            let packs = try total.divided(by: available).roundedUp()
            return try Cost(first: Money(minorUnits: Int64(centsA), currency: currency).multiplied(by: Int64(count)),
                            second: Money(minorUnits: Int64(centsB), currency: currency).multiplied(by: packs), packs: packs)
        } catch { return nil }
    }
}
