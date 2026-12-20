import Foundation

/// A visit is distinct from the retailer. Returning to the same store on another
/// visit never asserts that a grocery is still unavailable.
public struct ShoppingStop: Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
}

public enum ShoppingStopOutcome: String, Codable, Sendable {
    case unavailable, deferred
}

public struct ShoppingStopObservation: Codable, Equatable, Sendable {
    public let stopID: UUID
    public let outcome: ShoppingStopOutcome
}

/// A shopper counted outer packages. Their contents and usable food amount remain unknown.
public struct GroceryPackagePick: Codable, Equatable, Sendable {
    public let packages: GroceryPackageCount
    public let at: Date

    func validate(members: [LedgerContribution], physical: PhysicalGroceryPick?, checkedAt: Date?) throws {
        try ledgerDate(at)
        guard physical == nil, packages.count > 0,
              let requested = GroceryPackageCount(reviewedSources: members), requested.kind == packages.kind,
              checkedAt == (packages.count >= requested.count ? at : nil) else { throw LedgerError.invalid("tripPackagePick") }
    }
}

public struct PhysicalGroceryPick: Codable, Equatable, Sendable {
    public let amount: Quantity
    public let at: Date
    /// Pack composition at the time of the pick, before a list edit can change
    /// the labels that originally explained the purchase. Older picks omit it.
    public internal(set) var packages: [BasketPackage]? = nil
    /// A partial pick can have a known source assortment without identifying
    /// which packs were taken. An empty assortment records a loose grocery.
    var packageBasis: [BasketPackage]? = nil

    /// Projects a trusted source assortment. For saved picks, use the ledger's
    /// physicalPackages method so older rows also verify their source history.
    public func checkoutPackages(requested: Quantity?, sourcePackages: [BasketPackage]) throws -> [BasketPackage] {
        if let packages { return packages }
        guard let requested, !sourcePackages.isEmpty,
              let picked = try amount.converted(to: requested.unit),
              try Self.total(sourcePackages, in: requested.unit) == requested.amount else { return [] }
        if picked == requested.amount { return sourcePackages }
        guard picked < requested.amount, let first = sourcePackages.first,
              try sourcePackages.allSatisfy({ pack in
                  try Quantity(amount: pack.amountPerPack, unit: pack.unit, originalLiteral: "").converted(to: first.unit) == first.amountPerPack
              }),
              let converted = try amount.converted(to: first.unit) else { return [] }
        let count = try converted.divided(by: first.amountPerPack)
        guard count.denominator == 1 else { return [] }
        return [BasketPackage(count: count.numerator, amountPerPack: first.amountPerPack, unit: first.unit)]
    }

    static func total(_ packages: [BasketPackage], in unit: UnitOfMeasure) throws -> Rational? {
        var total = Rational.zero
        for pack in packages {
            let size = Quantity(amount: pack.amountPerPack, unit: pack.unit, originalLiteral: "")
            guard pack.count > 0, pack.amountPerPack > .zero, let value = try size.converted(to: unit) else { return nil }
            total = try total.adding(value.multiplied(by: Rational(pack.count)))
        }
        return total
    }
}

public enum GroceryTripAction: String, Codable, Sendable {
    case pick, unavailable, deferPick, addFind
}

public struct GroceryTripUndo: Codable, Equatable, Sendable {
    public let action: GroceryTripAction
    public let at: Date
    let pick: PhysicalGroceryPick?
    let packagePick: GroceryPackagePick?
    let checkedAt: Date?
    let observed: ShoppingStopObservation?
    let price: PickedLinePrice?

    init(_ line: ShoppingLine, action: GroceryTripAction, at: Date) {
        self.action = action
        self.at = at
        pick = line.tripPick
        packagePick = line.packagePick
        checkedAt = line.checkedAt
        observed = line.stopObservation
        price = line.pickedPrice
    }

    func previousLine(from line: ShoppingLine) -> ShoppingLine {
        var prior = line
        prior.checkedAt = checkedAt
        prior.tripPick = pick
        prior.packagePick = packagePick
        prior.stopObservation = observed
        prior.pickedPrice = price
        prior.tripUndo = nil
        return prior
    }
}

extension ShoppingLine {
    public var inStorePickedAt: Date? { tripPick?.at ?? packagePick?.at ?? checkedAt }
    public var canUndoInStore: Bool { !isHandled && !isTrashed && (tripUndo != nil || isChecked) }

    public func eligibleForStop(named store: String) -> Bool {
        guard !store.isEmpty, let stores = preferredStores, !stores.isEmpty else { return true }
        return stores.contains { $0.caseInsensitiveCompare(store) == .orderedSame }
    }

    func validateTrip(currency: Currency) throws {
        for pick in [tripPick, tripUndo?.pick].compactMap({ $0 }) {
            try pick.amount.validate()
            try ledgerDate(pick.at)
            guard pick.amount.amount > .zero else { throw LedgerError.invalid("tripPick") }
            if let packages = pick.packages, !packages.isEmpty,
               try PhysicalGroceryPick.total(packages, in: pick.amount.unit) != pick.amount.amount {
                throw LedgerError.invalid("tripPickPackages")
            }
            if let basis = pick.packageBasis {
                let total = try PhysicalGroceryPick.total(basis, in: pick.amount.unit)
                guard pick.packages == nil, basis.isEmpty || total.map({ $0 > pick.amount.amount }) == true
                else { throw LedgerError.invalid("tripPickPackages") }
            }
        }
        try ledgerDate(tripUndo?.at)
        try ledgerDate(tripUndo?.checkedAt)
        try tripUndo?.price?.validate(currency: currency)
        try Self.validateStorePreferences(preferredStores ?? [])
    }

    static func validateStorePreferences(_ stores: [String]) throws {
        guard stores.count <= 30, Set(stores.map { $0.lowercased() }).count == stores.count else {
            throw LedgerError.invalid("preferredStores")
        }
        for store in stores {
            try ledgerText(store, nonempty: true, maximum: 512)
            guard store == store.trimmingCharacters(in: .whitespacesAndNewlines) else {
                throw LedgerError.invalid("preferredStores")
            }
        }
    }
}

extension ShoppingLedger {
    /// Nil means that historical composition cannot be established. An empty
    /// array means the observed source had no pack labels to contradict an offer.
    public func physicalPackages(for line: ShoppingLine, requested: Quantity?, sourcePackages: [BasketPackage]) throws -> [BasketPackage]? {
        guard let pick = line.tripPick else { return nil }
        if let packs = pick.packages { return packs.isEmpty ? nil : packs }
        if let basis = pick.packageBasis {
            if basis.isEmpty { return [] }
            let total = try PhysicalGroceryPick.total(basis, in: pick.amount.unit)
            let original = total.map { Quantity(amount: $0, unit: pick.amount.unit, originalLiteral: "") }
            let packs = try pick.checkoutPackages(requested: original, sourcePackages: basis)
            return packs.isEmpty ? nil : packs
        }
        // Older ledgers did not capture package observations. Reuse the source
        // of a first pick only when every later edit is independent of its labels.
        let pickActions = ["pickPart", "setChecked", "addInStoreFind"]
        let metadataActions = ["pickedPrice", "startShoppingStop", "setPreferredStores", "budgetFlexibility"]
        guard line.tripUndo?.pick == nil,
              let anchor = revisions.firstIndex(where: { $0.createdAt == pick.at && pickActions.contains($0.operation) }),
              revisions.suffix(from: anchor + 1).allSatisfy({ metadataActions.contains($0.operation) }) else { return nil }
        if sourcePackages.isEmpty { return [] }
        let packs = try pick.checkoutPackages(requested: requested, sourcePackages: sourcePackages)
        return packs.isEmpty ? nil : packs
    }

    func cumulativePick(for line: ShoppingLine, total: Quantity, requested: Quantity, at: Date,
                        sourcePackages: [BasketPackage]? = nil) throws -> PhysicalGroceryPick {
        let labels = sourcePackages ?? itemPackages[line.id] ?? []
        var pick = PhysicalGroceryPick(amount: total, at: at)
        if let previous = line.tripPick, previous.packageBasis != labels {
            guard let before = try previous.amount.converted(to: total.unit), total.amount > before else { return previous }
            let delta = Quantity(amount: try total.amount.subtracting(before), unit: total.unit, originalLiteral: "")
            let added = try PhysicalGroceryPick(amount: delta, at: at).checkoutPackages(requested: requested, sourcePackages: labels)
            let earlier = try physicalPackages(for: line, requested: requested, sourcePackages: labels)
            if earlier?.isEmpty == true && labels.isEmpty {
                pick.packageBasis = []
                return pick
            }
            guard var packs = earlier, !packs.isEmpty, !added.isEmpty else {
                pick.packages = []
                return pick
            }
            for pack in added {
                if let index = packs.firstIndex(where: { $0.unit == pack.unit && $0.amountPerPack == pack.amountPerPack }) {
                    let count = packs[index].count.addingReportingOverflow(pack.count)
                    guard !count.overflow else { throw LedgerError.invalid("tripPickPackages") }
                    packs[index] = BasketPackage(count: count.partialValue, amountPerPack: pack.amountPerPack, unit: pack.unit)
                } else { packs.append(pack) }
            }
            pick.packages = packs
            return pick
        }
        let packs = try pick.checkoutPackages(requested: requested, sourcePackages: labels)
        if !packs.isEmpty { pick.packages = packs }
        else if try labels.isEmpty || PhysicalGroceryPick.total(labels, in: requested.unit) == requested.amount { pick.packageBasis = labels }
        else { pick.packages = [] }
        return pick
    }

    public var currentStop: ShoppingStop { shoppingStop ?? ShoppingStop(id: id, name: basis.branch) }

    public func outcomeAtCurrentStop(_ line: ShoppingLine) -> ShoppingStopOutcome? {
        guard let observation = line.stopObservation else { return nil }
        if observation.outcome == .deferred { return .deferred }
        return observation.stopID == currentStop.id ? observation.outcome : nil
    }

    public func belongsInCurrentBasket(_ line: ShoppingLine) -> Bool {
        guard !line.isTrashed, !line.isHandled else { return false }
        return line.inStorePickedAt != nil || (outcomeAtCurrentStop(line) == nil && line.eligibleForStop(named: currentStop.name))
    }

    public func isLeftForNextTrip(_ line: ShoppingLine) -> Bool { outcomeAtCurrentStop(line) == .deferred }

    public var inStorePickedLines: [ShoppingLine] {
        lines.filter { !$0.isHandled && !$0.isTrashed && $0.inStorePickedAt != nil }
            .sorted { ($0.inStorePickedAt ?? .distantPast) > ($1.inStorePickedAt ?? .distantPast) }
    }

    /// For old full checkoffs, the original line was the picked amount. An
    /// unresolved name-only item can still be checked without inventing a unit.
    public func pickedQuantity(forLineID id: UUID) throws -> Quantity? {
        guard let line = lines.first(where: { $0.id == id }) else { throw LedgerError.notFound(id) }
        if let actual = line.tripPick?.amount { return actual }
        return line.isChecked ? try quantity(forLineID: id) : nil
    }

    public func outstandingQuantity(forLineID id: UUID) throws -> Quantity? {
        guard let line = lines.first(where: { $0.id == id }) else { throw LedgerError.notFound(id) }
        guard let need = try quantity(forLineID: id) else { return nil }
        if line.isChecked { return Quantity(amount: .zero, unit: need.unit, originalLiteral: "") }
        guard let pick = line.tripPick else { return need }
        guard let bought = try pick.amount.converted(to: need.unit) else { return nil }
        return Quantity(amount: try need.amount.subtractingClampedToZero(bought), unit: need.unit, originalLiteral: "")
    }

    public mutating func pickPart(lineID: UUID, amount: Rational, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision, let remaining = try outstandingQuantity(forLineID: lineID),
              amount > .zero, amount <= remaining.amount, let need = try quantity(forLineID: lineID) else {
            throw LedgerError.stalePreview
        }
        let actual = try need.amount.subtracting(remaining.amount).adding(amount)
        guard let source = lines.first(where: { $0.id == lineID }) else { throw LedgerError.notFound(lineID) }
        let pick = try cumulativePick(for: source, total: Quantity(amount: actual, unit: need.unit, originalLiteral: ""), requested: need, at: at)
        try savePartialPick(lineID: lineID, completed: amount == remaining.amount, at: at) { $0.tripPick = pick }
    }

    public mutating func pickPackages(lineID: UUID, packages: GroceryPackageCount, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision, let line = lines.first(where: { $0.id == lineID }),
              outcomeAtCurrentStop(line) == nil, let need = GroceryPackageCount(reviewedSources: contributions(forLineID: lineID)),
              need.kind == packages.kind, packages.count > 0 else { throw LedgerError.stalePreview }
        guard let remaining = need.remaining(after: line.packagePick), packages.count <= remaining.count else { throw LedgerError.stalePreview }
        let picked = GroceryPackageCount(count: need.count - remaining.count + packages.count, kind: need.kind)
        try savePartialPick(lineID: lineID, completed: packages.count == remaining.count, at: at) {
            $0.packagePick = GroceryPackagePick(packages: picked, at: at)
        }
    }

    private mutating func savePartialPick(lineID: UUID, completed: Bool, at: Date, apply: (inout ShoppingLine) -> Void) throws {
        try editTripLine(lineID: lineID, operation: "pickPart", at: at) { line in
            guard !line.isChecked else { throw LedgerError.stalePreview }
            line.tripUndo = GroceryTripUndo(line, action: .pick, at: at)
            apply(&line)
            line.checkedAt = completed ? at : nil
            line.stopObservation = nil
            line.pickedPrice = nil
        }
    }

    public mutating func markUnavailable(lineID: UUID, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        let stop = currentStop
        try editTripLine(lineID: lineID, operation: "markUnavailable", at: at) { line in
            guard !line.isChecked, line.stopObservation?.stopID != stop.id else { throw LedgerError.stalePreview }
            line.tripUndo = GroceryTripUndo(line, action: .unavailable, at: at)
            line.stopObservation = .init(stopID: stop.id, outcome: .unavailable)
        }
    }

    public mutating func leaveForNextTrip(lineID: UUID, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        _ = try previewBudgetDeferral(lineID: lineID)
        let stop = currentStop
        try editTripLine(lineID: lineID, operation: "deferTripPick", at: at) { line in
            line.tripUndo = GroceryTripUndo(line, action: .deferPick, at: at)
            line.tripPick = nil
            line.packagePick = nil
            line.checkedAt = nil
            line.pickedPrice = nil
            line.stopObservation = .init(stopID: stop.id, outcome: .deferred)
        }
    }

    /// An older observation can survive undoing a later change without its own undo snapshot.
    public mutating func resumePicking(lineID: UUID, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision, let line = lines.first(where: { $0.id == lineID }),
              !line.isChecked, line.tripUndo == nil, outcomeAtCurrentStop(line) != nil else { throw LedgerError.stalePreview }
        try editTripLine(lineID: lineID, operation: "resumePicking", at: at) { $0.stopObservation = nil }
    }

    public mutating func undoInStore(lineID: UUID, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision, let line = lines.first(where: { $0.id == lineID }), line.canUndoInStore
        else { throw LedgerError.stalePreview }
        if line.tripUndo != nil { try undoTripChange(lineID: lineID, expectedRevision: expectedRevision, at: at) }
        else { try setChecked(lineID: lineID, checked: false, at: at) }
    }

    public mutating func undoTripChange(lineID: UUID, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        try editTripLine(lineID: lineID, operation: "undoTripPick", at: at) { line in
            guard let undo = line.tripUndo else { throw LedgerError.stalePreview }
            let currentPrice = line.pickedPrice
            line = undo.previousLine(from: line)
            if undo.action == .unavailable { line.pickedPrice = currentPrice }
            if undo.action == .addFind { line.trashedAt = at }
        }
    }

    public mutating func setPreferredStores(_ stores: [String], lineID: UUID, expectedRevision: UUID, at: Date = Date()) throws {
        guard revisionID == expectedRevision else { throw LedgerError.stalePreview }
        try ShoppingLine.validateStorePreferences(stores)
        try editTripLine(lineID: lineID, operation: "setPreferredStores", at: at) { line in
            line.preferredStores = stores.isEmpty ? nil : stores
        }
    }
}
