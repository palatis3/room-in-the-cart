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
    var evidenceKind: HistoryPriceKind = .shelf {
        didSet {
            guard evidenceKind.isPaid else { return }
            // An exact price hidden behind a range or unknown price was never confirmed as paid.
            if priceKind != "exact" { exactPrice = "" }
            priceKind = "exact"
            lowerPrice = ""
            upperPrice = ""
            priceReason = ""
        }
    }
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
    // Only the reviewed amount and date go into the period. These controls are
    // local to one preview, and never change the stored wording of a reservation.
    var protectedLimit = false
    var dinnerNights: Int?
    mutating func protectLimit(_ locked: Bool, suggestedMinor: Int?) {
        protectedLimit = locked
        if locked { amount = HistoryMoney.text(suggestedMinor) }
    }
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
    var isPayday = false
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
struct HistoryPaydayEvidence: Equatable {
    let spending: HistoryPermittedSubtotal
    let dinnerDays: Set<String>
    var unverifiedDinnerShops: Set<String> = []

    func matches(_ draft: HistoryPeriodDraft) -> Bool {
        let ids = Set(draft.shopIDs.map { $0.lowercased() })
        return spending.currency == draft.currency.rawValue && spending.shops.count == ids.count &&
            ids == Set(spending.shops.map { $0.shopId.lowercased() }) &&
            spending.shops.allSatisfy { $0.currency == spending.currency }
    }
}

extension HistoryPeriodDraft {
    var paydayCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        return calendar
    }

    mutating func planToPayday(now: Date = Date()) {
        isPayday = true
        if baseRevision == 0 { title = HistoryCopy.text("Groceries until payday") }
        let trips = reservations.indices.filter { reservations[$0].state == "reserved" }
            .sorted { reservations[$0].plannedAt < reservations[$1].plannedAt }
        // On reopening, suggest an adjustment to the next trip. Preserve every
        // later reservation until the shopper explicitly opens it to changes.
        for index in trips.dropFirst() { reservations[index].protectedLimit = true }
        if trips.isEmpty {
            addPaydayTrip(now: now)
            if paydayCalendar.dateComponents([.day], from: paydayCalendar.startOfDay(for: max(startsAt, now)),
                                            to: paydayCalendar.startOfDay(for: endsAt)).day ?? 0 > 1 {
                addPaydayTrip(now: now)
            }
        }
    }

    mutating func addPaydayTrip(now: Date = Date()) {
        guard reservations.count < 1000 else { return }
        let trips = reservations.filter { $0.state == "reserved" }
        let calendar = paydayCalendar
        let first = max(startsAt, now)
        let last = max(first, trips.map(\.plannedAt).max() ?? first)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: last), to: calendar.startOfDay(for: endsAt)).day ?? 0
        var row = HistoryReservationDraft()
        row.originalText = String(format: HistoryCopy.text("Grocery trip %lld"), Int64(trips.count + 1))
        row.plannedAt = trips.isEmpty ? first : calendar.date(byAdding: .day, value: max(days / 2, 0), to: last) ?? last
        reservations.append(row)
    }
}

/// A trip covers dinner dates up to the next trip, excluding payday. All math
/// uses the period currency. Posted spending is already part of the projection.
struct HistoryPaydayAllocation {
    enum Issue: Equatable { case refresh, budget, dates, trips, unknown, protectedAmount, shortfall, limit }
    private(set) var issue: Issue?
    private(set) var availableMinor: Int?
    private(set) var limits: [String: Int] = [:]
    private(set) var nights: [String: Int] = [:]
    private(set) var maxNights: [String: Int] = [:]
    private(set) var flexibleNights = 0
    private(set) var flexibleTrips = 0

    init(_ draft: HistoryPeriodDraft, evidence: HistoryPaydayEvidence?, now: Date = Date()) {
        guard let evidence, evidence.matches(draft) else { issue = .refresh; return }
        let calendar = draft.paydayCalendar
        let first = calendar.startOfDay(for: max(now, draft.startsAt))
        let end = calendar.startOfDay(for: draft.endsAt)
        let rows = draft.reservations.filter { $0.state == "reserved" }.sorted {
            ($0.plannedAt, $0.id) < ($1.plannedAt, $1.id)
        }
        guard !rows.isEmpty, rows.count <= 1000 else { issue = .trips; return }
        guard !draft.reviewedComplete, first < end,
              rows.allSatisfy({ $0.plannedAt >= first && $0.plannedAt < end }) else { issue = .dates; return }
        let days = evidence.dinnerDays.compactMap { MealDay(iso8601: $0, timeZoneIdentifier: draft.timeZoneID)?.date }.sorted()
        var cursor = 0
        for (index, row) in rows.enumerated() {
            let start = calendar.startOfDay(for: row.plannedAt)
            let until = index + 1 < rows.count ? calendar.startOfDay(for: rows[index + 1].plannedAt) : end
            while cursor < days.count && days[cursor] < start { cursor += 1 }
            let before = cursor
            while cursor < days.count && days[cursor] < until { cursor += 1 }
            let count = row.dinnerNights ?? (cursor - before)
            let span = max(0, calendar.dateComponents([.day], from: start, to: until).day ?? 0)
            maxNights[row.id] = span
            guard (0...span).contains(count) else {
                issue = .dates; return
            }
            nights[row.id] = count
            if !row.protectedLimit { flexibleNights += count; flexibleTrips += 1 }
        }
        guard let budget = try? HistoryMoney.minor(draft.budget) else { issue = .budget; return }
        guard let commitment = evidence.spending.projectedCommitment.upperMinor else { issue = .unknown; return }
        var pool = budget - commitment
        for row in rows where row.protectedLimit {
            guard let amount = try? HistoryMoney.minor(row.amount) else { issue = .protectedAmount; return }
            pool -= amount
            limits[row.id] = amount
        }
        availableMinor = pool
        guard pool >= 0 else { issue = .shortfall; return }
        var weightLeft = flexibleNights == 0 ? flexibleTrips : flexibleNights
        for row in rows where !row.protectedLimit {
            let weight = flexibleNights == 0 ? 1 : nights[row.id, default: 0]
            // Carry the residual cents into the next allocation. Split the
            // multiplication so a large valid service subtotal stays exact.
            let share = weight == 0 ? 0 : (pool / weightLeft) * weight + (pool % weightLeft) * weight / weightLeft
            guard share <= 1_000_000_000_000 else { issue = .limit; return }
            limits[row.id] = share
            weightLeft -= weight
            pool -= share
        }
    }

    func period(from draft: HistoryPeriodDraft) throws -> HistoryBudgetPeriod {
        guard draft.isPayday, issue == nil else { throw HistoryDraftError.invalid }
        var copy = draft
        for index in copy.reservations.indices where copy.reservations[index].state == "reserved" {
            guard let amount = limits[copy.reservations[index].id] else { throw HistoryDraftError.invalid }
            copy.reservations[index].amount = HistoryMoney.text(amount)
        }
        return try copy.dto()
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
