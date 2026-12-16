import Foundation

/// A private, in-store estimate. A missing pick price remains unresolved even
/// if the confirmed part of the cart can be brought below the limit.
public struct CartBudget: Equatable, Sendable {
    public struct Item: Identifiable, Equatable, Sendable {
        public var id: UUID { line.id }
        public let line: ShoppingLine
        public let price: Money?
        public let quantity: Quantity?
        public let dinners: [String]
        public let protected: Bool

        public var canChange: Bool { !protected && (price?.minorUnits ?? 0) > 0 }
        public var canWait: Bool { canChange && dinners.isEmpty && line.isChecked }
        public var canChangePack: Bool { canChange && line.isChecked && quantity != nil }

        /// An alternative must cover the actual pick, even if the request has
        /// since shrunk. Never reduce it by historical stock or coupon estimates.
        public func change(for option: Option) throws -> Change {
            guard canChange, let price else { throw LedgerError.stalePreview }
            let total: Money?
            var packs: Int64?
            var amount = quantity
            switch option {
            case .later:
                guard canWait else { throw LedgerError.stalePreview }
                total = nil
                amount = nil
            case .sameAmount(let value):
                total = value
            case let .pack(size, rate):
                guard canChangePack, let quantity, size.unit.dimension == quantity.unit.dimension,
                      size.unit != .count || size.amount.denominator == 1 else {
                    throw LedgerError.invalid("cartPack")
                }
                let offer = PackOffer(id: "shelf", label: line.name, usableQuantity: size, price: rate)
                let result = try PackComparison.evaluate(.init(itemName: line.name, needed: quantity,
                                                               offerA: offer, currency: price.currency)).offerA
                guard result.isResolved, let count = result.packsToBuy, count > 0,
                      let purchased = result.purchasedAmount, purchased >= quantity.amount,
                      let cost = result.totalCost else { throw LedgerError.invalid("cartPack") }
                packs = count
                amount = Quantity(amount: purchased, unit: quantity.unit, originalLiteral: purchased.description)
                total = cost
            }
            if let total, total.minorUnits < 0 || !(total < price) { throw LedgerError.invalid("cartPrice") }
            let reduction = try total.map(price.subtracting) ?? price
            return Change(item: self, option: option, total: total, quantity: amount, packs: packs, reduction: reduction)
        }
    }

    /// Absence from the draft locks a pick. Each other pick has exactly one
    /// shopper-approved alternative, so it cannot be both replaced and deferred.
    public enum Option: Equatable, Sendable {
        case later
        case sameAmount(Money)
        case pack(size: Quantity, rate: Money)
    }

    public struct Change: Identifiable, Equatable, Sendable {
        public var id: UUID { item.id }
        public let item: Item
        public let option: Option
        public let total: Money?
        public let quantity: Quantity?
        public let packs: Int64?
        public let reduction: Money
    }

    public let items: [Item]
    public let subtotal: PickedCartSubtotal
    public let fees: Money?
    public let reserve: Money?
    public let savedLimit: Money?
    fileprivate let shopID: UUID
    fileprivate let revisionID: UUID

    public init(shop: ShoppingLedger) {
        shopID = shop.id
        revisionID = shop.revisionID
        subtotal = shop.pickedCartSubtotal
        fees = Self.applicableFees(in: shop)
        reserve = shop.basis.fixedReserve
        savedLimit = shop.basis.capScope == .wholeShop ? shop.basis.cap : nil
        items = shop.inStorePickedLines.map { line in
            let impact = shop.budgetDinnerImpact(for: line.id)
            return Item(line: line, price: shop.priceForCurrentPick(lineID: line.id)?.includedTotal,
                        quantity: try? shop.pickedQuantity(forLineID: line.id), dinners: impact.dinners,
                        protected: impact.protected || shop.mainTripReasonID == line.id || line.pinnedCoupon?.receipt != nil)
        }
    }

    /// Only re-use an accepted, same-revision pack from this private workspace.
    /// Offers that relied on stock need a fresh stock review and are excluded.
    public func initialOptions(in workspace: LedgerWorkspace, workspaceID: UUID) -> [UUID: Option] {
        guard workspace.selectedShopID == shopID,
              workspace.shops.contains(where: { $0.id == shopID && $0.revisionID == revisionID }) else { return [:] }
        let reviewed = Set(workspace.packSelections.lazy.filter {
            $0.shopID == shopID && $0.shopRevisionID == revisionID && $0.sourceWorkspaceID == workspaceID
        }.map(\.lineID))
        var options: [UUID: Option] = [:]
        for item in items where item.canChange {
            if item.canWait && item.line.flexiblePick == true { options[item.id] = .later }
            guard item.canChangePack, reviewed.contains(item.id),
                  let selection = try? workspace.currentPackSelection(shopID: shopID, lineID: item.id, workspaceID: workspaceID),
                  let offer = selection.selectedOffer, let size = offer.usableQuantity, let rate = offer.price else { continue }
            let option = Option.pack(size: size, rate: rate)
            if (try? item.change(for: option)) != nil { options[item.id] = option }
        }
        return options
    }

    private static func applicableFees(in shop: ShoppingLedger) -> Money? {
        shop.basis.mode == .inStore && shop.currentStop.name == shop.basis.branch ? shop.basis.knownFees : nil
    }

    public static func savedOverage(in shop: ShoppingLedger, subtotal: PickedCartSubtotal) -> Money? {
        guard subtotal.picked > 0, shop.basis.capScope == .wholeShop, let cap = shop.basis.cap,
              let gap = try? gap(subtotal.total, fees: applicableFees(in: shop), cap: cap),
              gap.minorUnits > 0 else { return nil }
        return gap
    }

    // ShopBasis.cap is the amount left to spend after any reserve. The same
    // convention applies to a temporary amount entered in the cart review.
    private static func gap(_ total: Money, fees: Money?, cap: Money) throws -> Money {
        guard cap.minorUnits >= 0 else { throw LedgerError.invalid("cartLimit") }
        var value = try total.subtracting(cap)
        if let fees { value = try value.adding(fees) }
        return value
    }

    public func knownGap(limit: Money) throws -> Money {
        try Self.gap(subtotal.total, fees: fees, cap: limit)
    }

    public func plan(limit: Money, options: [UUID: Option]) throws -> CartBudgetPlan {
        let gap = try knownGap(limit: limit)
        let choices = try items.compactMap { item in try options[item.id].map(item.change) }
        guard choices.count == options.count else { throw LedgerError.stalePreview }
        let selected = Self.smallestChanges(choices, gap: gap.minorUnits)
        var lowerPrices = Money(minorUnits: 0, currency: limit.currency)
        var deferred = lowerPrices
        for change in selected {
            if change.option == .later { deferred = try deferred.adding(change.reduction) }
            else { lowerPrices = try lowerPrices.adding(change.reduction) }
        }
        let reduction = try lowerPrices.adding(deferred)
        let after = try subtotal.total.subtracting(reduction)
        return CartBudgetPlan(source: self, options: options, limit: limit, changes: selected,
                              lowerPrices: lowerPrices, deferred: deferred, after: after,
                              initialGap: gap, remainingGap: try gap.subtracting(reduction))
    }

    // The largest k reductions bound what any k lines can achieve. Once k is
    // known, use as few deferrals as possible, keeping meals and essentials.
    private static func smallestChanges(_ choices: [Change], gap: Int64) -> [Change] {
        guard gap > 0 else { return [] }
        let ranked = choices.sorted {
            $0.reduction == $1.reduction ? $0.item.line.originalOrder < $1.item.line.originalOrder
                                        : $0.reduction > $1.reduction
        }
        var count = 0
        var covered: Int64 = 0
        // Each line contributes at most its validated picked price.
        for change in ranked where covered < gap {
            count += 1
            covered += change.reduction.minorUnits
        }
        guard covered >= gap else { return ranked }
        let swaps = ranked.filter { $0.option != .later }
        let later = ranked.filter { $0.option == .later }
        var swapCount = min(count, swaps.count)
        var laterCount = count - swapCount
        var amount = swaps.prefix(swapCount).reduce(Int64(0)) { $0 + $1.reduction.minorUnits }
        amount += later.prefix(laterCount).reduce(Int64(0)) { $0 + $1.reduction.minorUnits }
        while amount < gap && swapCount > 0 && laterCount < later.count {
            swapCount -= 1
            amount += later[laterCount].reduction.minorUnits - swaps[swapCount].reduction.minorUnits
            laterCount += 1
        }
        return Array(swaps.prefix(swapCount)) + later.prefix(laterCount)
    }
}

public struct CartBudgetPlan: Equatable, Sendable {
    public let source: CartBudget
    fileprivate let options: [UUID: CartBudget.Option]
    public let limit: Money
    public let changes: [CartBudget.Change]
    public let lowerPrices: Money
    public let deferred: Money
    public let after: Money
    /// Positive amounts still need to come out of the known part of the cart.
    public let initialGap: Money
    public let remainingGap: Money

    func validate(in shop: ShoppingLedger) throws {
        guard !changes.isEmpty, shop.id == source.shopID, shop.revisionID == source.revisionID,
              try CartBudget(shop: shop).plan(limit: limit, options: options) == self else {
            throw LedgerError.stalePreview
        }
    }

    func apply(to lines: inout [ShoppingLine], stop: UUID, basis: Int, at date: Date) throws {
        let byID = Dictionary(uniqueKeysWithValues: changes.map { ($0.id, $0) })
        for index in lines.indices {
            let previous = lines[index]
            guard let change = byID[previous.id] else { continue }
            if change.option == .later {
                lines[index].tripUndo = GroceryTripUndo(previous, action: .deferPick, at: date)
                lines[index].tripPick = nil
                lines[index].packagePick = nil
                lines[index].checkedAt = nil
                lines[index].pickedPrice = nil
                lines[index].stopObservation = .init(stopID: stop, outcome: .deferred)
                continue
            }
            lines[index].tripUndo = GroceryTripUndo(previous, action: .pick, at: date)
            var shelf: PickedShelfPrice?
            if case let .pack(size, rate) = change.option, let count = change.packs, let amount = change.quantity {
                let package = BasketPackage(count: count, amountPerPack: size.amount, unit: size.unit)
                lines[index].tripPick = PhysicalGroceryPick(amount: amount, at: date, packages: [package])
                lines[index].checkedAt = date
                let measured = Quantity(amount: try Rational(count), unit: .count, originalLiteral: String(count))
                shelf = PickedShelfPrice(rate: rate, unit: .count, measured: measured)
            }
            guard let picked = lines[index].inStorePickedAt else { throw LedgerError.stalePreview }
            // The confirmed alternative is an all-in line price. Never carry
            // the prior member discount or subtract a pinned coupon again.
            lines[index].pickedPrice = PickedLinePrice(total: change.total, membership: false,
                weighted: shelf == nil && previous.pickedPrice?.weighted == true, conditionsConfirmed: true,
                checkedAt: picked, name: previous.name, quantity: change.quantity, basisRevision: basis, shelf: shelf)
        }
    }
}
