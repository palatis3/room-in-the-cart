import SwiftUI
import CryptoKit
import CoreDomain

/// Installation-local bridge, supplied by composition. A missing bridge never
/// fabricates a second shopping workspace or claims that a list was updated.
private struct PickupLedgerKey: EnvironmentKey { static let defaultValue: LedgerModel? = nil }
extension EnvironmentValues {
    var pickupLedger: LedgerModel? {
        get { self[PickupLedgerKey.self] }
        set { self[PickupLedgerKey.self] = newValue }
    }
}

extension PickupJourney {
    var isFreshNextShopDraft: Bool {
        originShopID != nil && basket?.phase == .draft && context == nil && quote == nil && pickup == nil
    }
}

enum LedgerCheckoutError: Error, Equatable {
    case missingQuantity, emptyList, ambiguousServingGroups, staleSource, staleCheckout, placedOrder
    case changedDeferredLine(String)
}

struct LedgerCheckoutReview {
    let source: ShoppingLedger
    let workspaceRevision: Int64
    let previousJourneyRevision: Int64?
    let previousBasketRevision: UUID?
    let lines: [BasketLine]
    let needs: [AllocationNeed]
    let sourceNeeds: [AllocationNeed]
    let deferredLineIDs: Set<UUID>
    let details: [PickupNeedDetail]
    let packSelections: [LedgerPackSelection]
    let unreviewedPackLineIDs: [UUID]
    let context: CheckoutContext
    let cap: CheckoutCap?
    let proposal: BasketProposal?
    let needsApplication: Bool

    /// The general save banner can also resolve a pending change from another screen.
    /// Only follow it into the exact draft this review was going to save.
    func matchesSavedDraft(_ journey: PickupJourney?) -> Bool {
        guard let journey, journey.id == source.id, journey.basket?.phase == .draft,
              journey.ledgerSourceRevisionID == source.revisionID,
              journey.ledgerBasis == source.basis, journey.context == context,
              journey.basket?.current.lines == lines, journey.cap == cap else { return false }
        return journey.plannedNeeds == needs && journey.needDetails == details &&
            journey.ledgerPackSelections == packSelections
    }

    func assertCurrent(shop: ShoppingLedger?, workspaceRevision: Int64, journey: PickupJourney?) throws {
        guard shop == source, self.workspaceRevision == workspaceRevision else { throw LedgerCheckoutError.staleSource }
        guard journey?.id == (previousJourneyRevision == nil ? nil : source.id),
              journey?.revision == previousJourneyRevision,
              journey?.basket?.current.id == previousBasketRevision else { throw LedgerCheckoutError.staleCheckout }
    }
}

/// Only source contributions create named meal demand. Allocation edges describe
/// which part is already within a typed total; they never create a second need.
enum LedgerCheckoutAdapter {
    // A saved basket still needs a review that can remove its final purchase.
    private static func canReviewRemovals(_ shop: ShoppingLedger, previous: PickupJourney?) -> Bool {
        previous?.id == shop.id && previous?.basket != nil && !shop.lines.isEmpty
    }

    static func hasPreview(_ shop: ShoppingLedger, previous: PickupJourney?) -> Bool {
        canReviewRemovals(shop, previous: previous) || shop.purchaseReviewLines.contains(where: shop.belongsInCurrentBasket)
    }

    static func review(shop: ShoppingLedger, workspaceRevision: Int64, previous: PickupJourney?,
                       packSelections: [LedgerPackSelection] = [], workspaceID: UUID? = nil, pickupWorkspaceID: UUID? = nil, bindings: [DinnerPortionBinding] = [],
                       canonicalEvidence: [UUID: LedgerCanonicalPackStockEvidence] = [:], pantryIsActive: Bool = false, usedForDinner: Set<UUID> = []) throws -> LedgerCheckoutReview {
        try shop.validate()
        let handChecked = shop.handCheckedOnlyLineIDs
        let sourceNeedLines = shop.lines.filter { !$0.isTrashed && !$0.isHandled }
        let activeLines = shop.purchaseReviewLines.filter(shop.belongsInCurrentBasket)
        let activeByID = Dictionary(uniqueKeysWithValues: activeLines.map { ($0.id, $0) })
        guard !activeLines.isEmpty || canReviewRemovals(shop, previous: previous) else { throw LedgerCheckoutError.emptyList }
        let sources = try shop.checkoutSources()
        let sameBasis = previous?.ledgerBasis == shop.basis
        let itemPackages = shop.itemPackages
        var selectedPacks: [UUID: LedgerPackSelection] = [:]
        for selection in packSelections where selection.shopID == shop.id {
            try selection.validateReference(in: shop)
            guard !usedForDinner.contains(selection.lineID), let line = activeByID[selection.lineID], let workspaceID else { continue }
            if let pick = line.tripPick {
                guard let packages = try shop.physicalPackages(for: line, requested: sources[line.id]?.quantity,
                                                               sourcePackages: itemPackages[line.id] ?? []),
                      try selection.describes(pick, packages: packages) else { continue }
            }
            if pantryIsActive, selection.isGrossOnlyPurchase {
                if try selection.isCurrent(in: shop, workspaceID: workspaceID, bindings: bindings) {
                    selectedPacks[selection.lineID] = selection
                }
            } else if try LedgerPackStockReview.isCurrent(selection, shop: shop, workspaceID: workspaceID, journey: previous,
                pickupWorkspaceID: pickupWorkspaceID, bindings: bindings,
                currentCanonicalEvidence: canonicalEvidence[selection.id], pantryIsActive: pantryIsActive) {
                selectedPacks[selection.lineID] = selection
            }
        }
        let priorPackLineIDs = Set(previous?.ledgerPackSelections.map(\.lineID) ?? [])
        let reviewedPackLineIDs = Set(packSelections.filter { $0.shopID == shop.id }.map(\.lineID)).union(priorPackLineIDs)
        let previousByID = Dictionary(uniqueKeysWithValues: (previous?.basket?.current.lines ?? []).map { ($0.id, $0) })
        let itemExclusions = shop.itemExclusions
        let sourceLines = try activeLines.compactMap { line -> BasketLine? in
            if usedForDinner.contains(line.id) || selectedPacks[line.id]?.isNoPurchase == true { return nil }
            let requested = sources[line.id]?.quantity
            guard let quantity = line.tripPick?.amount ?? requested else { throw LedgerCheckoutError.missingQuantity }
            let exclusions = itemExclusions[line.id] ?? []
            if let selection = selectedPacks[line.id], let purchased = selection.purchasedQuantity, let price = selection.selectedResult.totalCost {
                guard let offer = selection.selectedOffer, let count = selection.selectedResult.packsToBuy, let size = offer.usableQuantity else { throw LedgerPackError.invalidEvidence }
                let packs = [BasketPackage(count: count, amountPerPack: size.amount, unit: size.unit)]
                return BasketLine(id: line.id, name: line.name, quantity: line.tripPick?.amount ?? purchased, expectedCost: .exact(price),
                                  itemExclusions: exclusions, packages: packs)
            }
            let sourcePacks = itemPackages[line.id] ?? []
            let packs = try line.tripPick == nil ? sourcePacks : shop.physicalPackages(for: line, requested: requested, sourcePackages: sourcePacks) ?? []
            let retainedCost = previousByID[line.id].flatMap { old -> CostEvidence? in
                guard sameBasis, !priorPackLineIDs.contains(line.id) else { return nil }
                let matchesPick = line.tripPick != nil && old.quantity.unit == quantity.unit &&
                    old.quantity.amount == quantity.amount && old.quantity.confirmedConversion == quantity.confirmedConversion
                guard old.name == line.name, old.quantity == quantity || matchesPick,
                      (old.itemExclusions ?? []) == exclusions, (old.packages ?? []) == packs else { return nil }
                return old.expectedCost
            }
            return BasketLine(id: line.id, name: line.name, quantity: quantity,
                              expectedCost: retainedCost ?? .unknown(reason: pTr("Recheck the price for this shop")),
                              itemExclusions: exclusions, packages: packs)
        }
        var needs: [AllocationNeed] = [], details: [PickupNeedDetail] = []
        for line in sourceNeedLines where !handChecked.contains(line.id) {
            guard let source = sources[line.id], let sourceQuantity = source.quantity else {
                if activeByID[line.id] == nil { continue }
                throw LedgerCheckoutError.missingQuantity
            }
            let sourceAmount = sourceQuantity.amount
            let named = try namedReservations(shop: shop, contributions: source.contributions, unit: sourceQuantity.unit, bindings: bindings)
            let namedAmount = named.amount
            needs += named.needs
            details += named.details
            guard namedAmount <= sourceAmount else { throw LedgerCheckoutError.ambiguousServingGroups }
            // Unassigned manual/import quantities remain one separate purpose.
            // Twelve typed wraps with 6 + 4 + 2 linked portions have no residual.
            let remainder = try sourceAmount.subtracting(namedAmount)
            if remainder > .zero {
                let portion: Quantity
                if remainder == sourceAmount {
                    portion = sourceQuantity
                } else {
                    let measure = GroceryCountMeasure(quantity: sourceQuantity, literal: sourceQuantity.originalLiteral, name: line.name)
                    portion = measure == .plain ? Quantity(amount: remainder, unit: sourceQuantity.unit, originalLiteral: sourceQuantity.originalLiteral)
                        : sourceQuantity.projectedBalance(remainder, named: line.name)
                }
                needs.append(AllocationNeed(id: line.id, orderLineID: line.id, name: line.name, amount: portion, priority: .required))
                details.append(PickupNeedDetail(id: line.id, mealName: line.name, exclusions: source.contributions.flatMap(\.exclusions), scheduledDay: nil, leadTimeMinutes: nil, completedSteps: []))
            }
        }
        // A checkout deferral belongs to this shop even though its source line
        // stays in the editable list. Undo is the explicit way to buy it again.
        var deferredLineIDs = Set<UUID>()
        if let previous, previous.id == shop.id, previous.basket != nil {
            let sourceIDs = Set(shop.lines.map(\.id))
            let linesByID = Dictionary(uniqueKeysWithValues: sourceLines.map { ($0.id, $0) })
            let needsByLine = Dictionary(grouping: needs, by: \.orderLineID)
            let carriedByLine = Dictionary(grouping: previous.carriedMeals, by: \.orderLineID)
            for deferred in previous.deferred where deferred.sourceShopID == shop.id && deferred.status == "review" {
                let original = deferred.line
                guard sourceIDs.contains(original.id), previousByID[original.id] == nil else { continue }
                guard let line = linesByID[original.id], line.name == original.name, line.quantity == original.quantity,
                      line.itemExclusions == original.itemExclusions, line.packages == original.packages,
                      needsByLine[line.id] == carriedByLine[line.id] else {
                    throw LedgerCheckoutError.changedDeferredLine(original.name)
                }
                deferredLineIDs.insert(line.id)
            }
        }
        let purchases = sourceLines.filter { !deferredLineIDs.contains($0.id) }
        let lines: [BasketLine]
        if let basket = previous?.basket, previous?.id == shop.id {
            // BasketPlan.apply updates existing rows in place and appends new rows.
            // A restored grocery can therefore follow groceries entered after it.
            let byID = Dictionary(uniqueKeysWithValues: purchases.map { ($0.id, $0) })
            lines = basket.current.lines.compactMap { byID[$0.id] } + purchases.filter { previousByID[$0.id] == nil }
        } else {
            lines = purchases
        }
        let plannedNeeds = needs.filter { activeByID[$0.orderLineID] != nil && !deferredLineIDs.contains($0.orderLineID) }
        let preview = shop.basis.retailerPreview
        guard let observedAt = preview?.capturedAt ?? shop.revisions.last?.createdAt else { throw LedgerCheckoutError.staleSource }
        let mode: ShoppingMode
        switch shop.basis.mode { case .pickup: mode = .pickup; case .delivery: mode = .delivery; case .inStore: mode = .inStore }
        let context = CheckoutContext(storeID: shop.basis.branch, branchID: shop.basis.branch,
            mode: mode,
            slot: shop.basis.slot.map { "\($0.ISO8601Format()) · \(shop.basis.timeZoneIdentifier)" } ?? "",
            commitmentsID: shop.id, observedAt: observedAt, source: preview?.source ?? pTr("Shopper-entered list"),
            currency: shop.basis.currency == .usd ? nil : shop.basis.currency)
        let scope: CheckoutScope
        switch shop.basis.capScope { case .wholeShop: scope = .wholeCheckout; case .dinnersOnly: scope = .dinner; case .selectedItems: scope = .item }
        let cap = shop.basis.cap.map { CheckoutCap(scope: scope, commitmentsID: shop.id, amount: $0) }
        let currentPacks = activeLines.compactMap { selectedPacks[$0.id] }
        // A later quote can refine the store, slot and cap in checkout itself.
        // Reopening the same purchased lines and source evidence retains those terms.
        let unchanged = previous?.ledgerSourceRevisionID == shop.revisionID && sameBasis && previous?.basket?.current.lines == lines && previous?.plannedNeeds == plannedNeeds && previous?.needDetails == details && previous?.ledgerPackSelections == currentPacks && previous?.context != nil
        // A retained application permits reopening its exact unchanged basket only.
        // Another checkout change requires a fresh review of its stock choices.
        let reused = Set(currentPacks.filter { selection in
            if let canonical = selection.canonicalStockEvidence { return canonicalEvidence[selection.id] != canonical }
            return selection.stockEvidence.map { $0.journeyRevision != previous?.revision } ?? false
        }.map(\.id))
        if !unchanged, !reused.isEmpty {
            return try review(shop: shop, workspaceRevision: workspaceRevision, previous: previous,
                packSelections: packSelections.filter { !reused.contains($0.id) }, workspaceID: workspaceID,
                pickupWorkspaceID: pickupWorkspaceID, bindings: bindings, canonicalEvidence: canonicalEvidence, pantryIsActive: pantryIsActive, usedForDinner: usedForDinner)
        }
        let proposal: BasketProposal?
        if let basket = previous?.basket, !unchanged {
            let lineIDs = Set(lines.map(\.id))
            var changes = lines.filter { previousByID[$0.id] != $0 }.map(BasketChange.upsert)
            changes += basket.current.lines.filter { !lineIDs.contains($0.id) }.map { .remove($0.id) }
            // Basis-only and purpose-only reviews still make a fresh revision,
            // so an old frozen snapshot cannot stand for newly reviewed terms.
            if changes.isEmpty { changes = lines.map(BasketChange.upsert) }
            proposal = changes.isEmpty ? nil : BasketProposal(id: UUID(), baseRevisionID: basket.current.id, revisionID: UUID(), changes: changes)
        } else { proposal = nil }
        return LedgerCheckoutReview(source: shop, workspaceRevision: workspaceRevision,
            previousJourneyRevision: previous?.revision, previousBasketRevision: previous?.basket?.current.id,
            lines: lines, needs: plannedNeeds, sourceNeeds: needs, deferredLineIDs: deferredLineIDs, details: details, packSelections: currentPacks,
            unreviewedPackLineIDs: activeLines.filter { line in
                !usedForDinner.contains(line.id) && selectedPacks[line.id] == nil && reviewedPackLineIDs.contains(line.id)
            }.map(\.id), context: unchanged ? previous?.context ?? context : context, cap: unchanged ? previous?.cap : cap,
            proposal: proposal, needsApplication: !unchanged)
    }

    /// Live app entry point. A missing canonical proof makes that choice
    /// unreviewed; it never permits active pantry to reuse legacy copied stock.
    @MainActor static func review(shop: ShoppingLedger, workspaceRevision: Int64, previous: PickupJourney?,
                                  packSelections: [LedgerPackSelection] = [], workspaceID: UUID? = nil,
                                  pickupWorkspaceID: UUID? = nil, bindings: [DinnerPortionBinding] = [],
                                  pantryContext: PantryPackStockReview.Context?, pantryIsActive: Bool,
                                  dinnerWorkspace: LedgerWorkspace? = nil, dinnerActorID: UUID? = nil) throws -> LedgerCheckoutReview {
        var usedForDinner = Set<UUID>()
        var evidence: [UUID: LedgerCanonicalPackStockEvidence] = [:]
        if pantryIsActive, let pantryContext {
            guard pantryContext.snapshot.state.active,
                  pantryContext.snapshot.state.workspaceID == pickupWorkspaceID else { throw LedgerCheckoutError.staleSource }
            // The supplied journey must be the exact saved source from this read.
            // A copied basket alongside newer source heads cannot qualify for the
            // intentional already-applied-basket exception.
            if let previous {
                guard let head = pantryContext.mapping.sourceHeads.first(where: { $0.id == previous.id }),
                      try JSONDecoder().decode(PickupJourney.self, from: head.payload) == previous else { throw LedgerCheckoutError.staleCheckout }
                if let dinnerWorkspace, let workspaceID, let dinnerActorID {
                    usedForDinner = previous.usedDinnerPantryLines(in: shop, workspace: dinnerWorkspace,
                        workspaceID: workspaceID, actorID: dinnerActorID, context: pantryContext)
                }
            }
            for selection in packSelections where selection.shopID == shop.id && selection.canonicalStockEvidence != nil {
                evidence[selection.id] = try? PantryPackStockReview.currentEvidence(for: selection, shop: shop,
                    bindings: bindings, context: pantryContext)
            }
        }
        return try review(shop: shop, workspaceRevision: workspaceRevision, previous: previous, packSelections: packSelections,
            workspaceID: workspaceID, pickupWorkspaceID: pickupWorkspaceID, bindings: bindings,
            canonicalEvidence: evidence, pantryIsActive: pantryIsActive, usedForDinner: usedForDinner)
    }

    static func namedReservations(shop: ShoppingLedger, lineID: UUID, unit: UnitOfMeasure, bindings: [DinnerPortionBinding]) throws
        -> (amount: Rational, needs: [AllocationNeed], details: [PickupNeedDetail]) {
        try namedReservations(shop: shop, contributions: shop.contributions(forLineID: lineID), unit: unit, bindings: bindings)
    }

    static func namedReservations(shop: ShoppingLedger, contributions: [LedgerContribution], unit: UnitOfMeasure, bindings: [DinnerPortionBinding]) throws
        -> (amount: Rational, needs: [AllocationNeed], details: [PickupNeedDetail]) {
        var needs: [AllocationNeed] = [], details: [PickupNeedDetail] = []
        var namedAmount = Rational.zero
        for contribution in contributions {
            let lineID = contribution.lineID
            if contribution.isHandCheckedUnmeasuredIngredient { continue }
            guard contribution.source.isMeal || contribution.source.isProtected else { continue }
            guard let quantity = contribution.quantity, let amount = try quantity.converted(to: unit) else { throw LedgerCheckoutError.missingQuantity }
            namedAmount = try namedAmount.adding(amount)
            guard let normalized = contribution.checkoutPortion(amount, unit: unit) else { throw LedgerCheckoutError.missingQuantity }
            switch contribution.source {
            case let .protectedNeed(purpose):
                needs.append(AllocationNeed(id: contribution.id, orderLineID: lineID, name: purpose, amount: normalized, priority: .protected))
                details.append(PickupNeedDetail(id: contribution.id, mealName: purpose, exclusions: contribution.exclusions, scheduledDay: nil, leadTimeMinutes: nil, completedSteps: []))
            case let .meal(occurrenceID):
                guard let meal = shop.mealOccurrences.first(where: { $0.id == occurrenceID && $0.removedAt == nil }) else { throw LedgerCheckoutError.staleSource }
                let portions = try LedgerMealPortions.review(meal: meal, contribution: contribution, in: shop, unit: unit, bindings: bindings)
                for group in meal.servingGroups {
                    guard let portion = portions.groups[group.id] else { throw LedgerCheckoutError.ambiguousServingGroups }
                    guard portion > .zero else { continue }
                    guard let measured = contribution.checkoutPortion(portion, unit: unit) else { throw LedgerCheckoutError.missingQuantity }
                    let id = compositeID(contribution.id, group.id)
                    needs.append(AllocationNeed(id: id, orderLineID: lineID, name: "\(meal.title) · \(group.name)", amount: measured, priority: group.isProtected ? .protected : .required))
                    details.append(PickupNeedDetail(id: id, mealName: meal.title, exclusions: contribution.exclusions, scheduledDay: meal.scheduledDay, leadTimeMinutes: meal.leadTimeMinutes, completedSteps: meal.completedSteps, sourceContributionID: contribution.id, sourceOccurrenceID: meal.id, sourceGroupID: group.id, sourceLedgerRevisionID: shop.revisionID))
                }
                let portion = portions.unassigned
                if portion > .zero {
                    guard let measured = contribution.checkoutPortion(portion, unit: unit) else { throw LedgerCheckoutError.missingQuantity }
                    needs.append(AllocationNeed(id: contribution.id, orderLineID: lineID, name: meal.title, amount: measured, priority: .required))
                    details.append(PickupNeedDetail(id: contribution.id, mealName: meal.title, exclusions: contribution.exclusions, scheduledDay: meal.scheduledDay, leadTimeMinutes: meal.leadTimeMinutes, completedSteps: meal.completedSteps, sourceContributionID: contribution.id, sourceOccurrenceID: meal.id, sourceGroupID: nil, sourceLedgerRevisionID: shop.revisionID))
                }
            default: break
            }
        }
        return (namedAmount, needs, details)
    }

    @MainActor static func apply(_ review: LedgerCheckoutReview, ledger: LedgerModel, pickup: PickupModel,
                                 freshDinnerBasis: LedgerCanonicalPackStockEvidence.Basis? = nil,
                                 authorize: (@MainActor () -> Bool)? = nil) async throws -> Bool {
        guard authorize?() != false, freshDinnerBasis == nil || (pickup.pantryIsActive && review.previousJourneyRevision == nil)
        else { throw LedgerCheckoutError.staleSource }
        guard ledger.ready, !ledger.saving, !ledger.hasPendingSave, pickup.ready,
              !pickup.saving, !pickup.hasPendingSave else { throw LedgerCheckoutError.staleSource }
        try review.assertCurrent(shop: ledger.shop, workspaceRevision: ledger.revision,
            journey: pickup.journeys.first { $0.id == review.source.id })
        // Capture the original ledger preview before any suspension. Pickup's
        // atomic source submission must compare this to its actual ledger read.
        let reviewedLedger = try PickupModel.CheckoutLedgerBasis(ledger: ledger)
        if pickup.pantryIsActive {
            guard await pickup.refreshPantryStock() else { throw LedgerCheckoutError.staleSource }
        }
        let previous = pickup.journeys.first { $0.id == review.source.id }
        if let freshDinnerBasis {
            guard authorize?() == true, let id = ledger.sourceWorkspaceID, previous == nil,
                  try pickup.quickGroceryPantryContext(ledgerWorkspaceID: id)?.dinnerBasis == freshDinnerBasis
            else { throw LedgerCheckoutError.staleSource }
        }
        try review.assertCurrent(shop: ledger.shop, workspaceRevision: ledger.revision, journey: previous)
        guard ledger.ready, !ledger.saving, !ledger.hasPendingSave,
              pickup.ready, !pickup.saving, !pickup.hasPendingSave else { throw LedgerCheckoutError.staleSource }
        guard previous?.basket?.phase != .reportedPlaced else { throw LedgerCheckoutError.placedOrder }
        let pantryContext = try previous == nil ? nil : pickup.canonicalPackContext(for: review.source.id)
        let current = try self.review(shop: review.source, workspaceRevision: ledger.revision, previous: previous,
            packSelections: pickup.dinnerAuthorizedPacks(ledger.workspace.packSelections, ledger: ledger, shop: review.source), workspaceID: ledger.sourceWorkspaceID,
            pickupWorkspaceID: pickup.sourceWorkspaceID, bindings: ledger.workspace.dinnerPlanning.portionBindings,
            pantryContext: pantryContext, pantryIsActive: pickup.pantryIsActive,
                dinnerWorkspace: ledger.workspace, dinnerActorID: pickup.currentDinnerActorID)
        guard current.lines == review.lines, current.needs == review.needs, current.details == review.details,
              current.packSelections == review.packSelections, current.context == review.context, current.cap == review.cap,
              current.needsApplication == review.needsApplication else { throw LedgerCheckoutError.staleSource }
        guard let ledgerWorkspaceID = ledger.sourceWorkspaceID else { throw LedgerCheckoutError.staleSource }
        let occurrenceIDs = Set(review.source.mealOccurrences.map(\.id))
        let mealSource = PickupCheckoutMealSource(ledgerWorkspaceID: ledgerWorkspaceID, shop: review.source,
            needs: review.sourceNeeds, details: review.details,
            bindings: ledger.workspace.dinnerPlanning.portionBindings.filter { occurrenceIDs.contains($0.occurrenceID) })
        try mealSource.validate()
        if let previous {
            guard previous.basket?.phase != .reportedPlaced else { throw LedgerCheckoutError.placedOrder }
            pickup.selectedID = review.source.id
            if !review.needsApplication {
                if previous.mealSource == mealSource { return true }
                return await pickup.change(reviewedLedger: reviewedLedger) { value in
                    guard value.revision == review.previousJourneyRevision else { throw LedgerCheckoutError.staleCheckout }
                    value.mealSource = mealSource
                }
            }
            return await pickup.change(reviewedLedger: reviewedLedger) { value in
                guard value.revision == review.previousJourneyRevision, var basket = value.basket else { throw LedgerCheckoutError.staleCheckout }
                if let proposal = review.proposal { try basket.apply(proposal, at: Date()) }
                value.basketPriceTerms = .from(review.context, scope: PickupPricingTerms.scope(cap: review.cap, basis: review.source.basis))
                value.basket = basket; value.context = review.context; value.cap = review.cap
                value.plannedNeeds = review.needs; value.needDetails = review.details; value.mealSource = mealSource
                value.ledgerPackSelections = review.packSelections
                value.ledgerBasis = review.source.basis; value.ledgerSourceRevisionID = review.source.revisionID
                value.quote = nil; value.quotedRevisionID = nil
                value.flexible.subtract(review.needs.filter { $0.priority == .protected }.map(\.orderLineID))
            }
        }
        return await pickup.start(from: review.lines, shopID: review.source.id, context: review.context, cap: review.cap,
                                  plannedNeeds: review.needs, ledgerBasis: review.source.basis,
                                  ledgerSourceRevisionID: review.source.revisionID, needDetails: review.details, ledgerPackSelections: review.packSelections, mealSource: mealSource, reviewedLedger: reviewedLedger,
                                  reviewedPantryBasis: freshDinnerBasis, authorize: authorize)
    }

    /// A stable shop ID makes resuming after either store commits retry-safe.
    /// The editable list owns its own fresh contribution IDs. Its next explicit
    /// checkout review reconciles those with the provisional carried basket.
    @MainActor static func openNextShop(_ journey: PickupJourney, ledger: LedgerModel,
                                        onSelected: ((UUID) -> Void)? = nil) async -> Bool {
        guard journey.isFreshNextShopDraft, let basket = journey.basket else { return false }
        if !ledger.ready { await ledger.open() }
        guard ledger.ready else { return false }
        return await ledger.changeSelectingShop(key: nextShopSaveKey(journey.id), onSelected: onSelected) { workspace in
            if !workspace.shops.contains(where: { $0.id == journey.id }) {
                var shop = ShoppingLedger(id: journey.id, title: pTr("Next shop"), basis: ShopBasis(currency: journey.currency))
                for line in basket.current.lines { try shop.addManualLine(name: line.name, quantity: line.quantity, exclusions: line.itemExclusions ?? []) }
                workspace.shops.append(shop)
            }
            workspace.selectedShopID = journey.id
        }
    }

    static func nextShopSaveKey(_ id: UUID) -> String { "open-next-shop-\(id.uuidString)" }

    private static func compositeID(_ contribution: UUID, _ group: UUID) -> UUID {
        let digest = SHA256.hash(data: Data("pickup-need:\(contribution.uuidString):\(group.uuidString)".utf8))
        var bytes = Array(digest.prefix(16)); bytes[6] = (bytes[6] & 0x0f) | 0x80; bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

private struct CheckoutListSelectionKey: EnvironmentKey {
    static var defaultValue: ((UUID) -> Void)? { nil }
}

extension EnvironmentValues {
    var checkoutListSelection: ((UUID) -> Void)? {
        get { self[CheckoutListSelectionKey.self] }
        set { self[CheckoutListSelectionKey.self] = newValue }
    }
}

/// Pickup selection is independent of the private list picker. Keep the link
/// mounted if the shopper deliberately switches lists after opening it.
struct PickupIngredientListLink: View {
    @ObservedObject var ledger: LedgerModel
    let journeyID: UUID
    @Environment(\.checkoutListSelection) private var onListSelected

    var body: some View {
        NavigationLink(ledgerText("Review ingredient and purchase needs")) {
            LedgerHomeView(model: ledger, onShopSelected: onListSelected)
        }
        .disabled(ledger.shop?.id != journeyID)
    }
}

/// One display pass over the current private list. Eligibility here is only a presentation hint.
struct LedgerCheckoutAmounts {
    let shop: ShoppingLedger
    let workspaceID: UUID?
    let lines: [ShoppingLine]
    let handChecked: Set<UUID>
    private let inputs: ShoppingLedger.QuantityInputs
    private let directBatches: Set<UUID>

    init(shop: ShoppingLedger, workspaceID: UUID?) {
        self.shop = shop
        self.workspaceID = workspaceID
        lines = shop.lines.filter { !$0.isTrashed && !$0.isHandled }
        handChecked = shop.handCheckedOnlyLineIDs
        inputs = shop.quantityInputsByLine()
        directBatches = shop.directEntryBatchIDs
    }

    func matches(_ current: ShoppingLedger?, workspaceID: UUID?) -> Bool {
        self.workspaceID == workspaceID && current == shop
    }

    func requested(_ line: ShoppingLine) -> Quantity? { try? inputs.quantity(for: line) }

    /// Never replace a merged, measured, checked, allocated or package-only request with one number.
    func editableAmount(_ line: ShoppingLine) -> LedgerContribution? {
        guard let members = inputs.members[line.id], members.count == 1,
              members[0].quantity == nil, members[0].reviewedPackages == nil,
              shop.belongsInCurrentBasket(line) else { return nil }
        return shop.ordinaryQuantitySource(for: line, contributions: members, typedItemBatches: directBatches)
    }

    var firstEditable: ShoppingLine? { lines.first { editableAmount($0) != nil } }

    var firstMissing: ShoppingLine? {
        lines.first { !handChecked.contains($0.id) && shop.belongsInCurrentBasket($0) && requested($0) == nil }
    }
}

struct LedgerCheckoutEntry: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    var originatingShopID: UUID? = nil
    @State private var opened = false
    @State private var error: String?
    @State private var review: LedgerCheckoutReview?
    @State private var processingReview = false
    @State private var editingFacts = false
    @State private var correcting: LedgerContribution?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var missingLineID: UUID?
    private var sourceIsCurrent: Bool {
        guard let originatingShopID else { return true }
        return ledger.shop?.id == originatingShopID && canReviewPrivateCheckout(ledger: ledger, pickup: pickup)
    }

    var body: some View {
        Group {
            if opened {
                if pickup.journey?.isAtHomeOnlyPlan == true { LedgerAtHomePlanView(model: pickup) }
                else { PickupHomeView(model: pickup) }
            } else if !sourceIsCurrent {
                ContentUnavailableView(tr("Shopping list unavailable"), systemImage: "cart",
                                       description: Text(tr("Return to Shop and choose a list on this iPhone.")))
            } else if let shop = ledger.shop {
                WorkingForm {
                    // Keep a failed save and its recovery actions together, even when
                    // the shopper used the fixed action at the top of a long review.
                    if let error, error != pickup.error { Text(error).foregroundStyle(Theme.error) }
                    PickupSaveStatus(model: pickup) {
                        guard let review else { return }
                        self.review = nil
                        error = nil
                        if sourceIsCurrent, ledger.shop == review.source,
                           ledger.revision == review.workspaceRevision, review.matchesSavedDraft(pickup.journey) {
                            opened = true
                        }
                    }
                    if let review {
                        reviewSections(review)
                    } else {
                        checkoutList(shop)
                    }
                }
                .id(review != nil)
                .id(error ?? pickup.error)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let review, pinNewDraft(review) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(shopText("No order will be placed."))
                                .font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            applyButton(review, saved: false)
                        }
                        .padding(.horizontal).padding(.vertical, 10)
                        .background(Theme.surface)
                        .overlay(alignment: .top) { Divider() }
                    }
                }
                .disabled(processingReview || pickup.saving || ledger.saving)
                .sheet(isPresented: $editingFacts) { NavigationStack { LedgerFactsView(model: ledger, shop: shop) } }
                .sheet(item: $correcting) { source in
                    NavigationStack {
                        LedgerContributionEditor(model: ledger, shopID: shop.id, contribution: source, forCheckout: true,
                            authorize: { sourceIsCurrent && !ledger.isRecoveredCopy && ledger.shop?.id == shop.id &&
                                pickup.canEditPrivateShoppingList(shop.id) })
                    }
                }
                .onChange(of: ledger.revision) { _, revision in
                    // Returning from edits must not leave the old quantities beside a new list.
                    missingLineID = nil
                    if review == nil { error = nil }
                    guard let review, review.workspaceRevision != revision else { return }
                    self.review = nil
                    error = pTr("The shopping list or its store, budget or purposes changed after this review. Review the current source again.")
                }
            } else { LedgerHomeView(model: ledger) }
        }.navigationTitle(pTr("Review checkout")).navigationBarTitleDisplayMode(.inline)
            .environment(\.pickupLedger, ledger)
    }

    @ViewBuilder private func checkoutList(_ shop: ShoppingLedger) -> some View {
        let saved = pickup.journeys.first(where: { $0.id == shop.id })
        let hasPreview = LedgerCheckoutAdapter.hasPreview(shop, previous: saved)
        let amounts = LedgerCheckoutAmounts(shop: shop, workspaceID: ledger.sourceWorkspaceID)
        let canEdit = canEditAmount(in: shop)
        checkoutSource(shop, saved: saved, hasPreview: hasPreview, firstMissing: canEdit ? amounts.firstEditable : nil)
        if let proof = shop.initialCheckoutChange {
            NavigationLink(SavedCheckoutChangeView.title) {
                SavedCheckoutChangeView(proof: proof, shopID: shop.id)
            }.accessibilityIdentifier("oneChange.savedReview")
        }
        editableLines(amounts, canEdit: canEdit)
        if hasPreview {
            Button(shopText("Preview checkout")) { Task { await prepare(amounts) } }
                .buttonStyle(PrimaryAction()).accessibilityIdentifier("checkoutReview.prepare")
        }
        if let missingLineID,
           let line = shop.lines.first(where: { $0.id == missingLineID && !$0.isTrashed && !$0.isHandled }) {
            Section {
                NavigationLink {
                    LedgerIngredientView(model: ledger, shopID: shop.id, lineID: line.id)
                } label: {
                    ShopActionLabel(shopFormat("Check the quantity for %@", line.name),
                        detail: shopText("Add an amount, then return to review checkout."), systemImage: "number")
                }
                .accessibilityIdentifier("checkoutReview.correctQuantity")
            }
        }
    }

    private func canEditAmount(in shop: ShoppingLedger) -> Bool {
        sourceIsCurrent && !ledger.isRecoveredCopy && !ledger.hasPendingSave && pickup.canEditPrivateShoppingList(shop.id)
    }

    private func currentCorrection(_ line: ShoppingLine, amounts: LedgerCheckoutAmounts) -> LedgerContribution? {
        guard let shop = ledger.shop, canEditAmount(in: shop), !ledger.saving,
              amounts.matches(shop, workspaceID: ledger.sourceWorkspaceID) else { return nil }
        return amounts.editableAmount(line)
    }

    @ViewBuilder private func checkoutSource(_ shop: ShoppingLedger, saved: PickupJourney?, hasPreview: Bool,
                                             firstMissing: ShoppingLine?) -> some View {
        let basis = shop.basis
        let branch = basis.branch.isEmpty ? ledgerText("Store not set") : basis.branch
        let cue = firstMissing.map { shopFormat("%@ needs an amount. Tap Set amount to update the list.", $0.name) }
        let detail = hasPreview ? (cue ?? shopText("Check the amounts below. Previewing won’t save a draft or place an order."))
            : shopText("There are no groceries to copy for this stop.")
        Section {
            ShopHeading(privateListLabel(shop, among: ledger.workspace.shops), detail: detail, pose: .list)
                .privacySensitive()
            Button { editingFacts = true } label: {
                ShopActionLabel(pTr("Review store, slot and budget"),
                                detail: [basis.mode.ledgerLabel, branch, basis.slot.map { ledgerDate($0, zone: basis.timeZoneIdentifier) }]
                                    .compactMap { $0 }.joined(separator: " · "),
                                systemImage: "calendar")
            }
            .accessibilityLabel(pTr("Review store, slot and budget"))
            .accessibilityValue([basis.mode.ledgerLabel, branch, basis.slot.map { ledgerDate($0, zone: basis.timeZoneIdentifier) }]
                .compactMap { $0 }.joined(separator: ", "))
            if let saved {
                Button {
                    guard sourceIsCurrent, ledger.shop?.id == shop.id else { return }
                    pickup.selectedID = shop.id
                    opened = true
                } label: {
                    ShopActionLabel(pTr("Open saved checkout"), detail: saved.pickupPhaseLabel ?? saved.pickupSavedLabel,
                                    systemImage: "clock.arrow.circlepath")
                }
                .accessibilityLabel(pTr("Open saved checkout"))
                .accessibilityValue(saved.pickupPhaseLabel ?? saved.pickupSavedLabel)
            }
        } footer: {
            if saved != nil {
                Text(pTr("An earlier checkout copy exists. Placed orders retain their original terms."))
            } else if firstMissing != nil {
                Text(shopText("Check the amounts below. Previewing won’t save a draft or place an order."))
            }
        }
    }

    @ViewBuilder private func editableLines(_ amounts: LedgerCheckoutAmounts, canEdit: Bool) -> some View {
        let shop = amounts.shop
        let restrictions = shop.listExclusions
        if !amounts.lines.isEmpty {
            Section(shopText("List quantities")) {
                ForEach(amounts.lines) { line in
                    if canEdit, amounts.editableAmount(line) != nil {
                        let restriction = restrictions[line.id]
                        Button { correcting = currentCorrection(line, amounts: amounts) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ShopActionLabel(line.name, detail: quickGroceryText("Set amount"), systemImage: "number")
                                checkoutExclusion(restriction)
                            }
                        }
                        .accessibilityLabel(shopFormat("Set amount for %@", line.name))
                        .accessibilityValue([restriction, shopText("Saving updates this grocery on your shopping list.")]
                            .compactMap { $0 }.joined(separator: ". "))
                        .accessibilityIdentifier("checkoutReview.amount." + line.id.uuidString)
                    } else {
                        NavigationLink { LedgerIngredientView(model: ledger, shopID: shop.id, lineID: line.id) } label: {
                            let requested = amounts.requested(line)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: line.name).font(.headline).foregroundStyle(Theme.ink)
                                if let exclusion = restrictions[line.id] { Text(verbatim: exclusion) }
                                if amounts.handChecked.contains(line.id) {
                                    Text(tonightText("Checked by hand · unmeasured"))
                                    if let pick = line.tripPick {
                                        Text(shelfFormat("Picked · %@", pQuantity(pick.amount)))
                                    }
                                } else if let summary = shop.packagePickSummary(line) {
                                    Text(summary)
                                    Text(pTr("Quantity unresolved")).foregroundStyle(Theme.warning)
                                } else if let requested, let pick = line.tripPick,
                                          (try? pick.amount.converted(to: requested.unit)) != requested.amount {
                                    Text(shelfFormat("Requested · %@", pQuantity(requested)))
                                    Text(shelfFormat("Picked · %@", pQuantity(pick.amount))).fontWeight(.semibold)
                                } else if let requested {
                                    Text(pQuantity(requested))
                                } else {
                                    Text(pTr("Quantity unresolved")).foregroundStyle(Theme.warning)
                                }
                            }
                            .font(.subheadline).foregroundStyle(Theme.secondary).monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }.accessibilityIdentifier("checkoutReview.line.\(line.id)")
                    }
                }
            }
        }
    }

    @ViewBuilder private func checkoutExclusion(_ restriction: String?) -> some View {
        if let restriction {
            Text(verbatim: restriction)
                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink)
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func reviewSections(_ review: LedgerCheckoutReview) -> some View {
        let restrictions = review.source.listExclusions
        let saved = pickup.journeys.first(where: { $0.id == review.source.id })
        let names = Dictionary(review.source.lines.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let isDraft = !review.lines.isEmpty
        let missingDetails = review.source.basis.branch.isEmpty || review.source.basis.slot == nil
        if isDraft {
            Section {
                ShopHeading(shopText("Your private draft"),
                            detail: missingDetails
                                ? shopText("You can add the store and time later, before checking the total.")
                                : shopText("Check the quantities before saving. No order will be placed."),
                            pose: .basket)
            }.listRowInsets(EdgeInsets())
        }
        if !review.deferredLineIDs.isEmpty {
            Section(ledgerText("Deferred to a later shop")) {
                ForEach(review.source.lines.filter { review.deferredLineIDs.contains($0.id) }) { line in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: line.name)
                        checkoutExclusion(restrictions[line.id])
                    }
                }
            }
        }
        if let previous = saved?.ledgerBasis {
            Section(pTr("Previously reviewed basis")) { basisSummary(previous) }
        }
        Section(shopText("Store and budget")) {
            let basis = review.source.basis
            if saved == nil && basis.branch.isEmpty && basis.slot == nil && basis.cap == nil &&
                basis.knownFees == nil && basis.fixedReserve == nil && basis.retailerPreview == nil {
                DisclosureGroup {
                    basisSummary(basis)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(shopFormat("%@ · Store and time not set", basis.mode.ledgerLabel)).font(.headline)
                        Text(shopText("No spending cap · Fees unknown"))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("checkoutReview.optionalDetails")
            } else {
                basisSummary(basis)
            }
        }
        if !review.unreviewedPackLineIDs.isEmpty {
            Section {
                Text(ledgerText("Earlier pack choices need a new review. Their purchased quantities and prices have not been reused."))
                    .foregroundStyle(Theme.warning)
                ForEach(review.unreviewedPackLineIDs, id: \.self) { id in
                    if let name = names[id] {
                        NavigationLink(ledgerFormat("Review whole packs for %@", name)) {
                            LedgerIngredientView(model: ledger, shopID: review.source.id, lineID: id)
                        }
                    }
                }
            }
        }
        let purchases = Set(review.lines.map(\.id))
        let homeNeeds = review.needs.filter { !purchases.contains($0.orderLineID) }
        if !homeNeeds.isEmpty {
            Section(shopText("Quantities needed at home")) {
                ForEach(homeNeeds) { need in
                    VStack(alignment: .leading, spacing: 4) {
                        if let name = names[need.orderLineID], name != need.name {
                            Text(verbatim: name).font(.headline)
                        }
                        needSummary(need)
                        checkoutExclusion(restrictions[need.orderLineID])
                    }
                }
            }
        }
        if !review.packSelections.isEmpty {
            Section {
                ForEach(review.packSelections) { selection in
                    packReview(selection, name: names[selection.lineID])
                }
            } header: {
                Text(shopText("Packs and food at home"))
            } footer: {
                Text(ledgerText("Pack choices supply whole purchased amounts. The named meal needs stay unchanged, and the whole checkout still needs its complete charges."))
            }
        }
        if !review.lines.isEmpty {
            let byItem = Dictionary(grouping: review.needs, by: \.orderLineID)
            Section(shopText("In this checkout copy")) {
                ForEach(review.lines) { line in
                    let needs = byItem[line.id] ?? []
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(line.name, value: pQuantity(line.quantity))
                            .font(.headline).monospacedDigit()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: line.name))
                            .accessibilityValue(Text(verbatim: pQuantity(line.quantity)))
                            .accessibilityIdentifier("checkoutReview.purchase." + line.id.uuidString)
                        checkoutExclusion(restrictions[line.id])
                        if needs.count == 1, let only = needs.first, only.name == line.name,
                           only.amount == line.quantity, only.priority == .required {
                            Text(pTr("Required")).font(.subheadline).foregroundStyle(Theme.secondary)
                        } else {
                            ForEach(needs) { need in needSummary(need) }
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Section {
            if saved != nil {
                Text(pTr("Review the quantities, protected purposes, store and budget together. Applying clears previous checkout prices."))
                    .font(.subheadline).foregroundStyle(Theme.warning)
            }
            if review.lines.isEmpty && !review.needs.isEmpty {
                Text(ledgerText("All list needs are covered by confirmed food at home. Save the plan, then review instructions for the cook."))
                Button(ledgerText("Save use-at-home plan")) { Task { await apply(review) } }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("ledgerSaveAtHomePlan")
            } else if !pinNewDraft(review) {
                if review.lines.isEmpty {
                    Text(ledgerText("Your list has no items to buy. Apply this review to clear the checkout copy."))
                } else {
                    Text(shopText("Save a private copy, then check retailer prices. You place the order with the store."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                applyButton(review, saved: saved != nil)
            }
            Button(pTr("Cancel preview")) { self.review = nil }.frame(minHeight: 44)
        }
    }

    /// Keep warnings next to the action for changes to an existing checkout, an empty
    /// basket, or an earlier pack choice that requires review.
    private func pinNewDraft(_ review: LedgerCheckoutReview) -> Bool {
        verticalSizeClass != .compact && typeSize < .accessibility3 && review.previousJourneyRevision == nil &&
        !review.lines.isEmpty && review.unreviewedPackLineIDs.isEmpty &&
        !pickup.journeys.contains(where: { $0.id == review.source.id })
    }

    private func applyButton(_ review: LedgerCheckoutReview, saved: Bool) -> some View {
        let title = review.lines.isEmpty ? shopText("Clear checkout copy") :
            (saved ? shopText("Update checkout copy") : shopText("Save private draft"))
        return Button(title) { Task { await apply(review) } }
            .buttonStyle(PrimaryAction(journal: true))
            .disabled(pickup.hasPendingSave || ledger.hasPendingSave)
            .accessibilityIdentifier("checkoutReview.save")
    }

    private func needSummary(_ need: AllocationNeed) -> some View {
        Text("\(need.name): \(pQuantity(need.amount)) · \(pTr(need.priority == .protected ? "Protected" : "Required"))")
            .font(.subheadline).fontWeight(need.priority == .protected ? .semibold : .regular)
            .monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    private func packReview(_ selection: LedgerPackSelection, name: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let name { Text(verbatim: name).font(.headline) }
            if selection.isNoPurchase { Text(ledgerText("Use confirmed food at home · no purchase needed")) }
            else if let offer = selection.selectedOffer {
                Text(ledgerFormat("Reviewed pack choice: %@", offer.label))
                if let basis = offer.confirmedConversion {
                    DisclosureGroup(tr("Ingredient conversion")) {
                        Text(ComparisonConversion.readableText(for: basis))
                    }
                }
            }
            if let stock = selection.request.confirmedAtHome { Text(ledgerFormat("Confirmed at home for this need: %@", ledgerQuantity(stock))) }
            if let quantity = selection.purchasedQuantity { Text(ledgerFormat("Purchased usable amount: %@", ledgerQuantity(quantity))) }
            if !selection.isNoPurchase, let cost = selection.selectedResult.totalCost {
                Text(ledgerFormat("Item cost: %@", moneyText(cost))).fontWeight(.semibold)
            }
            Text("\(selection.source) · \(selection.reviewedAt.formatted())").font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }

    private func basisSummary(_ basis: ShopBasis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(basis.branch.isEmpty ? ledgerText("Store not set") : basis.branch)
                .font(.headline)
            Text(basis.mode.ledgerLabel)
            if let slot = basis.slot {
                Text(ledgerDate(slot, zone: basis.timeZoneIdentifier))
            } else {
                Text(shopText("Time not set"))
                let zone = TimeZone(identifier: basis.timeZoneIdentifier)
                LabeledContent(pTr("Time zone"), value: zone?.localizedName(for: .generic, locale: .current) ?? basis.timeZoneIdentifier)
            }
            Divider()
            LabeledContent(pTr("Spending cap"), value: basis.cap.map(pMoney) ?? pTr("Not provided"))
                .fontWeight(.semibold)
            if basis.cap != nil {
                Text(basis.capScope.ledgerLabel + " · " + pTr(basis.capFirmness == .firm ? "Firm limit" : "Flexible limit"))
                    .foregroundStyle(Theme.secondary)
            }
            LabeledContent(pTr("Known fees from the list"), value: basis.knownFees.map(pMoney) ?? pTr("Unresolved"))
            LabeledContent(pTr("Fixed reserve from the list"), value: basis.fixedReserve.map(pMoney) ?? pTr("Not provided"))
            if let preview = basis.retailerPreview {
                Divider()
                LabeledContent(pTr("Retailer preview total"), value: preview.total.map(pMoney) ?? pTr("Unresolved"))
                    .fontWeight(.semibold)
                Text("\(preview.source) · \(preview.capturedAt.formatted())").foregroundStyle(Theme.secondary)
                LabeledContent(pTr("Charges marked included"),
                               value: preview.includedCharges.isEmpty ? pTr("Not provided") : preview.includedCharges.joined(separator: ", "))
            }
        }
        .font(.subheadline).monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .shopPaper()
    }

    @MainActor private func prepare(_ amounts: LedgerCheckoutAmounts) async {
        guard !processingReview else { return }
        processingReview = true
        defer { processingReview = false }
        await pickup.load()
        guard sourceIsCurrent, let shop = ledger.shop, amounts.matches(shop, workspaceID: ledger.sourceWorkspaceID) else { return }
        missingLineID = nil
        do {
            if pickup.pantryIsActive {
                guard await pickup.refreshPantryStock() else { throw LedgerCheckoutError.staleSource }
            }
            guard sourceIsCurrent, ledger.ready, !ledger.saving, !ledger.hasPendingSave,
                  amounts.matches(ledger.shop, workspaceID: ledger.sourceWorkspaceID) else {
                throw LedgerCheckoutError.staleSource
            }
            let previous = pickup.journeys.first { $0.id == shop.id }
            let pantryContext = try previous == nil ? nil : pickup.canonicalPackContext(for: shop.id)
            let value = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: previous,
                packSelections: pickup.dinnerAuthorizedPacks(ledger.workspace.packSelections, ledger: ledger, shop: shop), workspaceID: ledger.sourceWorkspaceID,
                pickupWorkspaceID: pickup.sourceWorkspaceID, bindings: ledger.workspace.dinnerPlanning.portionBindings,
                pantryContext: pantryContext, pantryIsActive: pickup.pantryIsActive,
                dinnerWorkspace: ledger.workspace, dinnerActorID: pickup.currentDinnerActorID)
            if !value.needsApplication { pickup.selectedID = shop.id; opened = true }
            else if pickup.journeys.first(where: { $0.id == shop.id })?.basket?.phase == .reportedPlaced {
                error = pTr("This order was reported placed. Its original lines and terms remain locked; review retailer-confirmed amendments separately.")
            } else { review = value; error = nil }
        } catch LedgerCheckoutError.changedDeferredLine(let name) {
            self.error = ledgerFormat("%@ changed on the list after it was deferred. Open the saved checkout and undo its deferral before reviewing these changes.", name)
        } catch LedgerCheckoutError.missingQuantity {
            if let line = amounts.firstMissing {
                if let source = currentCorrection(line, amounts: amounts) { correcting = source }
                else { missingLineID = line.id }
                error = nil
            } else {
                error = pTr("Review quantities, units and named portions. Unknown or overallocated amounts have not been replaced with zero.")
            }
        } catch LedgerCheckoutError.emptyList {
            self.error = ledgerText("Your list has no items to buy.")
        } catch { self.error = pTr("Review quantities, units and named portions. Unknown or overallocated amounts have not been replaced with zero.") }
    }
    @MainActor private func apply(_ review: LedgerCheckoutReview) async {
        guard !processingReview, sourceIsCurrent else { return }
        processingReview = true
        defer { processingReview = false }
        do {
            if try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup), sourceIsCurrent {
                self.review = nil
                opened = true
                error = nil
            } else {
                // PickupSaveStatus owns retry and discard. Do not leave its error
                // copied in local state after either action.
                error = pickup.error == nil ? pTr("Check the amounts and units. Your saved pickup has not changed.") : nil
            }
        } catch LedgerCheckoutError.staleSource {
            self.review = nil; self.error = pTr("The shopping list or its store, budget or purposes changed after this review. Review the current source again.")
        } catch {
            self.review = nil; self.error = pTr("The saved checkout changed after this review. Reopen it and review the current version.")
        }
    }
}


struct PickupListBridgeView: View {
    @ObservedObject var model: PickupModel
    @ObservedObject var ledger: LedgerModel
    let journeyID: UUID
    var reviewStaples = false
    @State private var opened = false
    @Environment(\.checkoutListSelection) private var onListSelected
    var body: some View {
        Group {
            if opened {
                if reviewStaples { StapleRecallView(ledger: ledger, targetID: journeyID) }
                else { LedgerHomeView(model: ledger, onShopSelected: onListSelected) }
            }
            else {
                WorkingForm {
                    let retrying = ledger.pendingSaveKey == LedgerCheckoutAdapter.nextShopSaveKey(journeyID)
                    LedgerSaveStatus(model: ledger, onRetried: {
                        if retrying, ledger.shop?.id == journeyID { opened = true }
                    })
                    Text(pTr("The next-shop draft is saved. Open its editable shopping list; old prices and order status will not carry over."))
                    Button(pTr("Open saved next shopping list")) { Task { await open() } }
                        .disabled(ledger.saving || ledger.hasPendingSave)
                }
            }
        }.navigationTitle(pTr("Next shop"))
            .task { await open() }
    }
    private func open() async {
        guard let journey = model.journeys.first(where: { $0.id == journeyID }) else { return }
        let saved = await LedgerCheckoutAdapter.openNextShop(journey, ledger: ledger, onSelected: onListSelected)
        opened = saved && ledger.shop?.id == journeyID
    }
}
