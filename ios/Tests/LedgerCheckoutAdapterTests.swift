import XCTest
import SQLite3
import CoreDomain
@testable import RoomInTheCart

final class LedgerCheckoutAdapterTests: XCTestCase {
    func testFiveHundredLineCheckoutReviewAndRecovery() throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        var shop = ShoppingLedger(basis: basis())
        let text = (0..<500).map { "\($0 % 5 + 1) Arroz item \($0)" }.joined(separator: "\n")
        let batch = try shop.stageImport(text: text, source: .paste)
        try shop.commitImport(batch, at: at)
        let original = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(original.lines.count, 500)
        var previous = PickupJourney(id: shop.id, savedAt: at)
        previous.basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: original.lines, createdAt: at)
        previous.ledgerBasis = shop.basis
        previous.ledgerSourceRevisionID = shop.revisionID
        previous.context = original.context
        previous.plannedNeeds = original.needs
        previous.needDetails = original.details
        let owner = UUID()
        try shop.updateContribution(contributionID: XCTUnwrap(batch.lines.last?.id), quantity: quantity(9), notes: "", at: at)

        // Time pure review and source validation separately from parsing, storage and UI.
        var timings: [[String: Double]] = []
        for _ in 0..<5 {
            let start = ProcessInfo.processInfo.systemUptime
            let fresh = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 2, previous: nil)
            let reopened = ProcessInfo.processInfo.systemUptime
            let edited = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 2, previous: previous)
            let validation = ProcessInfo.processInfo.systemUptime
            let source = PickupCheckoutMealSource(ledgerWorkspaceID: owner, shop: shop, needs: edited.sourceNeeds,
                                                  details: edited.details, bindings: [])
            try source.validate()
            let end = ProcessInfo.processInfo.systemUptime
            timings.append(["freshReviewMS": (reopened - start) * 1_000, "editedReviewMS": (validation - reopened) * 1_000,
                            "sourceValidationMS": (end - validation) * 1_000])
            XCTAssertEqual(edited.lines, fresh.lines)
            XCTAssertEqual(edited.needs, fresh.needs)
            XCTAssertEqual(edited.needs.map(\.orderLineID), original.lines.map(\.id))
            let last = try XCTUnwrap(edited.lines.last)
            XCTAssertEqual(last.quantity.amount, try Rational(9))
            XCTAssertEqual(edited.proposal?.changes, [.upsert(last)])
        }
        let data = try JSONSerialization.data(withJSONObject: timings, options: [.sortedKeys])
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "500-line-checkout-performance"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("CHECKOUT_500 " + String(decoding: data, as: UTF8.self))
    }

    func testCheckoutAmountsFindLastMissingGroceryAndRejectAnOlderDisplay() throws {
        var shop = ShoppingLedger(basis: basis())
        let workspace = UUID()
        let rows = (0..<499).map { "2 Arroz item \($0)" } + ["Limes"]
        let batch = try shop.stageImport(text: rows.joined(separator: "\n"), source: .paste)
        try shop.commitImport(batch)
        let amounts = LedgerCheckoutAmounts(shop: shop, workspaceID: workspace)
        XCTAssertEqual(amounts.lines.count, 500)
        let last = try XCTUnwrap(amounts.lines.last)
        XCTAssertEqual(amounts.firstEditable, last)
        XCTAssertEqual(amounts.firstMissing, last)
        XCTAssertNil(amounts.requested(last))
        XCTAssertEqual(amounts.lines.compactMap(amounts.editableAmount).map(\.id), [try XCTUnwrap(batch.lines.last?.id)])
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)) {
            XCTAssertEqual($0 as? LedgerCheckoutError, .missingQuantity)
        }
        XCTAssertTrue(amounts.matches(shop, workspaceID: workspace))
        XCTAssertFalse(amounts.matches(shop, workspaceID: UUID()))
        let source = try XCTUnwrap(amounts.editableAmount(last))
        try shop.updateContribution(contributionID: source.id, quantity: quantity(3), notes: "")
        XCTAssertFalse(amounts.matches(shop, workspaceID: workspace))
        let refreshed = LedgerCheckoutAmounts(shop: shop, workspaceID: workspace)
        XCTAssertNil(refreshed.firstEditable)
        XCTAssertNil(refreshed.firstMissing)
        let checkout = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 2, previous: nil)
        XCTAssertEqual(refreshed.lines.compactMap(refreshed.requested), checkout.lines.map(\.quantity))
    }

    @MainActor func testRestoringEarlierGroceryPreviewsSavedOrderAndReopensWithoutAnotherReview() async throws {
        let directory = try temporaryDirectory()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let ledgerURL = directory.appendingPathComponent("ledger.sqlite")
        let pickupURL = directory.appendingPathComponent("pickup.sqlite")
        let ledger = LedgerModel(databaseURL: ledgerURL), pickup = PickupModel(databaseURL: pickupURL)
        cleanup.track(ledger, pickup)
        await ledger.open()
        await pickup.load()
        var shop = ShoppingLedger(basis: basis())
        let milk = try shop.addManualLine(name: "Milk", quantity: quantity(1))
        let pears = try shop.addManualLine(name: "Pears", quantity: quantity(2))
        try shop.handle(lineID: milk, by: "Another shopper")
        let seeded = await ledger.change(key: "seed") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        XCTAssertTrue(seeded)
        let first = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        XCTAssertEqual(first.lines.map(\.id), [pears])
        let started = try await LedgerCheckoutAdapter.apply(first, ledger: ledger, pickup: pickup)
        XCTAssertTrue(started)
        let restored = await ledger.editShop(key: "restore", shopID: shop.id) { try $0.reopen(lineID: milk) }
        XCTAssertTrue(restored)
        let review = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(ledger.shop), workspaceRevision: ledger.revision, previous: pickup.journey)
        XCTAssertEqual(review.lines.map(\.id), [pears, milk])
        let applied = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertTrue(applied)
        XCTAssertTrue(review.matchesSavedDraft(pickup.journey))
        let quote = CheckoutQuote(scope: .wholeCheckout, context: review.context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 750))))
        let quoted = await pickup.setQuote(quote, cap: review.cap)
        XCTAssertTrue(quoted)

        let reopenedLedger = LedgerModel(databaseURL: ledgerURL), reopenedPickup = PickupModel(databaseURL: pickupURL)
        cleanup.track(reopenedLedger, reopenedPickup)
        await reopenedLedger.open()
        await reopenedPickup.load()
        let resumed = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(reopenedLedger.shop), workspaceRevision: reopenedLedger.revision,
                                                       previous: reopenedPickup.journey)
        XCTAssertEqual(resumed.lines, review.lines)
        XCTAssertFalse(resumed.needsApplication)
        XCTAssertNil(resumed.proposal)
        XCTAssertEqual(reopenedPickup.journey?.quote, quote)
    }

    func testReviewKeepsPricesByIdentityAndChecksMixedUnitMealSources() throws {
        var shop = try wrapShop()
        let rice = try shop.addManualLine(name: "Rice", quantity: .init(amount: .one, unit: .kilogram, originalLiteral: "1 kg"),
                                          exclusions: ["spice"])
        let supply = try XCTUnwrap(shop.contributions(forLineID: rice).first)
        let duplicate = try shop.stageImport(text: "1000 g Rice")
        try shop.commitImport(duplicate, decisions: [try XCTUnwrap(duplicate.lines.first?.id): .mergeDuplicate(rice)])
        let reserved = try shop.addProtectedNeed(name: "Rice",
            quantity: .init(amount: try Rational(250), unit: .gram, originalLiteral: "250 g"),
            purpose: "Lunch", within: supply.id, exclusions: ["spice"])
        let pears = try shop.addManualLine(name: "Pears", quantity: quantity(2))
        let milk = try shop.addManualLine(name: "Milk", quantity: quantity(1))
        let first = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        let priced = first.lines.enumerated().map { index, line in
            BasketLine(id: line.id, name: line.name, quantity: line.quantity, expectedCost: .exact(.init(minorUnits: Int64(200 + index))),
                       itemExclusions: line.itemExclusions ?? [])
        }
        var previous = PickupJourney(id: shop.id, savedAt: Date())
        previous.basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: Array(priced.reversed()), createdAt: Date())
        previous.ledgerBasis = shop.basis
        try shop.handle(lineID: milk, by: "Another shopper")
        let edited = try XCTUnwrap(shop.contributions(forLineID: pears).first)
        try shop.updateContribution(contributionID: edited.id, quantity: quantity(3), notes: "")
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 2, previous: previous)
        XCTAssertEqual(Array(review.lines.dropFirst()), Array(priced.prefix(2).reversed()))
        let changed = try XCTUnwrap(review.lines.first)
        XCTAssertEqual(changed.id, pears)
        guard case .unknown = changed.expectedCost else { return XCTFail("The old price covered two pears") }
        XCTAssertEqual(review.proposal?.changes, [.upsert(changed), .remove(milk)])
        let riceNeeds = review.needs.filter { $0.orderLineID == rice }
        XCTAssertEqual(riceNeeds.map(\.id), [reserved, rice])
        XCTAssertEqual(riceNeeds.map(\.amount.amount), [try Rational(1, 4), try Rational(3, 4)])
        XCTAssertEqual(review.lines.first { $0.id == rice }?.itemExclusions, ["spice"])
        XCTAssertEqual(review.details.first { $0.id == rice }?.exclusions, ["spice", "spice"])

        let source = PickupCheckoutMealSource(ledgerWorkspaceID: UUID(), shop: shop, needs: review.sourceNeeds,
                                              details: review.details, bindings: [])
        try source.validate()
        let missingMeal = PickupCheckoutMealSource(ledgerWorkspaceID: source.ledgerWorkspaceID, shop: shop, needs: source.needs,
                                                   details: source.details.filter { $0.sourceOccurrenceID == nil }, bindings: [])
        XCTAssertThrowsError(try missingMeal.validate())
    }

    @MainActor func testChosenSeasoningSurvivesCheckoutApplyAndResumeWithoutNumericDemand() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledgerURL = directory.appendingPathComponent("ledger.sqlite")
        let pickupURL = directory.appendingPathComponent("pickup.sqlite")
        let ledger = LedgerModel(databaseURL: ledgerURL), pickup = PickupModel(databaseURL: pickupURL)
        await ledger.open(); await pickup.load()

        let lentils = MealIngredient(name: "Lentils", quantity: Quantity(amount: try Rational(3, 2), unit: .cup, originalLiteral: "1 ½ cups"))
        let cilantro = MealIngredient(name: "Cilantro", quantity: nil, originalWording: "cilantro al gusto", checkedWithoutAmount: true)
        let soup = MealTemplate(title: "Sopa de lentejas", servings: try Rational(4), ingredients: [lentils, cilantro])
        let saved = await ledger.change(key: "save-reviewed-soup") { $0.mealTemplates.append(soup) }
        XCTAssertTrue(saved)
        let now = Date(), destination = ShoppingLedger(title: "Private pickup", basis: basis())
        let owner = DinnerAccessContext(scope: .local(workspaceID: try XCTUnwrap(ledger.sourceWorkspaceID)), actorID: "adult",
            shopID: destination.id, assignedShopperID: "adult", canPlan: true, canReadBudget: false, hasPaidTools: false,
            roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
        let stock = ConfirmedStockLot(id: UUID(), foodID: UUID(), name: "Lentils", usable: try XCTUnwrap(lentils.quantity), confirmedAt: now)
        let match = try PantryMealMatcher.review(recipe: soup, reviewedFoods: [lentils.id: stock.foodID], globallyFreeLots: [stock],
            unresolvedFoods: [], profile: nil)
        let choice = try TonightDinnerSelection.prepare(match: match, destination: destination, createsPickup: true,
            workspace: ledger.workspace, access: owner, phase: .draft, now: now)
        let chosen = await ledger.change(key: "choose-soup") { try choice.apply(to: &$0, access: owner, phase: .draft, now: now) }
        XCTAssertTrue(chosen)
        let shop = try XCTUnwrap(ledger.shop)
        let seasoning = try XCTUnwrap(shop.contributions.first { $0.productName == cilantro.name })
        XCTAssertEqual(seasoning.originalText, "cilantro al gusto")
        XCTAssertEqual(seasoning.checkedWithoutAmount, true)
        XCTAssertNil(seasoning.quantity)
        let measured = try XCTUnwrap(shop.contributions.first { $0.productName == lentils.name })
        let occurrence = try XCTUnwrap(shop.mealOccurrences.first)
        XCTAssertEqual(occurrence.ingredientContributionIDs, [measured.id, seasoning.id])

        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        XCTAssertEqual(review.lines.map(\.id), [measured.lineID])
        XCTAssertEqual(review.lines.first?.quantity.amount, try Rational(3, 2))
        XCTAssertEqual(review.lines.first?.quantity.unit, .cup)
        XCTAssertEqual(review.needs.map(\.id), [measured.id])
        XCTAssertEqual(review.needs.first?.amount.amount, try Rational(3, 2))
        XCTAssertEqual(review.details.map(\.sourceOccurrenceID), [occurrence.id])
        let applied = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertTrue(applied)

        let reopenedLedger = LedgerModel(databaseURL: ledgerURL), reopenedPickup = PickupModel(databaseURL: pickupURL)
        await reopenedLedger.open(); await reopenedPickup.load()
        let restoredShop = try XCTUnwrap(reopenedLedger.shop)
        XCTAssertEqual(restoredShop, shop)
        XCTAssertEqual(reopenedLedger.workspace.mealTemplates, [soup])
        let trip = try XCTUnwrap(reopenedPickup.journey)
        XCTAssertEqual(trip.basket?.current.lines, review.lines)
        XCTAssertEqual(trip.plannedNeeds, review.needs)
        XCTAssertTrue(trip.stockLots.isEmpty)
        let source = try XCTUnwrap(trip.mealSource)
        XCTAssertEqual(source.shop, shop)
        XCTAssertEqual(source.needs, review.needs)
        try source.validate()
        let resumed = try LedgerCheckoutAdapter.review(shop: restoredShop, workspaceRevision: reopenedLedger.revision, previous: trip)
        XCTAssertFalse(resumed.needsApplication)
        let reused = try await LedgerCheckoutAdapter.apply(resumed, ledger: reopenedLedger, pickup: reopenedPickup)
        XCTAssertTrue(reused)
        XCTAssertEqual(reopenedPickup.journey, trip)
    }

    func testOneGroceryKeepsMeasuredDinnerNeedsAndRejectsAnUnreviewedSibling() throws {
        var shop = ShoppingLedger(title: "Three dinners", basis: basis())
        let now = Date(timeIntervalSince1970: 1_800_000_000), zone = shop.basis.timeZoneIdentifier
        let workspaceID = UUID()
        let owner = DinnerAccessContext(scope: .local(workspaceID: workspaceID), actorID: "adult", shopID: shop.id,
            assignedShopperID: "adult", canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 0,
            verifiedAt: now, validUntil: now.addingTimeInterval(60))
        var planning = DinnerPlanningState()
        let cilantro = MealIngredient(name: "Cilantro", quantity: nil, originalWording: "cilantro al gusto", checkedWithoutAmount: true)
        let meals = [
            MealTemplate(title: "Soup", ingredients: [cilantro]),
            MealTemplate(title: "Tacos", ingredients: [.init(name: "Cilantro", quantity: quantity(2))]),
            MealTemplate(title: "Salsa", ingredients: [.init(name: "Cilantro", quantity: quantity(1))])
        ]
        var dinners: [PlannedDinner] = []
        for (index, meal) in meals.enumerated() {
            let accepted = AcceptedDinner(id: UUID(), template: meal, acceptedAt: now)
            try planning.accept(accepted, access: owner, at: now)
            let day = try MealDay(date: now.addingTimeInterval(Double(index) * 86400), timeZoneIdentifier: zone)
            var dinner = PlannedDinner(acceptedDinnerID: accepted.id, template: meal, day: day)
            if let shared = dinners.first { dinner.reviewedGroceryLines = [0: shared.lineIDs[0]] }
            dinners.append(dinner)
        }
        let plan = try DinnerPlanningEngine.preview(changes: dinners.map(DinnerLedgerChange.choose), tool: .threeDinnerBasket,
            ledger: shop, state: planning, access: owner, phase: .draft, at: now)
        _ = try DinnerPlanningEngine.apply(plan.proposal, ledger: &shop, state: &planning, access: owner, phase: .draft, at: now)
        let lineID = dinners[0].lineIDs[0]
        XCTAssertEqual(shop.lines.map(\.id), [lineID])
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.lines.map(\.id), [lineID])
        XCTAssertEqual(review.lines.first?.quantity.amount, try Rational(3))
        XCTAssertEqual(review.needs.map(\.id), [dinners[1].contributionIDs[0], dinners[2].contributionIDs[0]])
        XCTAssertEqual(review.needs.map(\.amount.amount), [try Rational(2), .one])
        XCTAssertEqual(review.details.map(\.sourceOccurrenceID), [dinners[1].occurrenceID, dinners[2].occurrenceID])
        XCTAssertEqual(shop.contributions(forLineID: lineID).first?.checkedWithoutAmount, true)

        try shop.pickPart(lineID: lineID, amount: Rational(2), expectedRevision: shop.revisionID)
        var unknown = shop
        try unknown.updateContribution(contributionID: dinners[2].contributionIDs[0], quantity: nil, notes: "Amount unknown")
        XCTAssertNil(try unknown.pickedQuantity(forLineID: lineID))
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: unknown, workspaceRevision: 2, previous: nil)) { error in
            XCTAssertEqual(error as? LedgerCheckoutError, .missingQuantity)
        }

        // The shopper still has two items in hand after removing both measured dinners.
        try shop.removeMeal(occurrenceID: dinners[1].occurrenceID)
        try shop.removeMeal(occurrenceID: dinners[2].occurrenceID)
        XCTAssertEqual(shop.lines.filter { !$0.isTrashed }.map(\.id), [lineID])
        XCTAssertEqual(shop.contributions(forLineID: lineID).map(\.id), dinners[0].contributionIDs)
        XCTAssertNil(try shop.quantity(forLineID: lineID))
        XCTAssertEqual(try shop.pickedQuantity(forLineID: lineID)?.amount, try Rational(2))
        let picked = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 3, previous: nil)
        XCTAssertEqual(picked.lines.map(\.id), [lineID])
        XCTAssertEqual(picked.lines.first?.quantity.amount, try Rational(2))
        XCTAssertTrue(picked.sourceNeeds.isEmpty)
        XCTAssertTrue(picked.needs.isEmpty)
        XCTAssertTrue(picked.details.isEmpty)
        let limeMeal = try shop.chooseMeal(.init(title: "Lime rice", ingredients: [.init(name: "Limes", quantity: quantity(1))]), at: now)
        let lime = try XCTUnwrap(shop.contributions.first { $0.source == .meal(occurrenceID: limeMeal) })
        let current = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 4, previous: nil)
        let context = current.context
        let quote = CheckoutQuote(scope: .wholeCheckout, context: context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 300))))
        var journey = PickupJourney(id: shop.id, savedAt: now)
        journey.ledgerSourceRevisionID = shop.revisionID
        journey.ledgerBasis = shop.basis
        journey.quote = quote
        journey.context = context
        for excludedID: UUID? in [nil, lineID, lime.lineID] {
            let basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: current.lines.filter { $0.id != excludedID }, createdAt: now)
            journey.basket = basket
            journey.quotedRevisionID = basket.current.id
            XCTAssertEqual(journey.reviewedGuestQuote(for: shop, selections: []), excludedID == nil ? quote : nil)
        }
        let change = DinnerLedgerChange.adjust(.init(occurrenceID: limeMeal, servings: .one, groups: [],
            quantities: [.init(contributionID: lime.id, quantity: quantity(2))]))
        let preview = try DinnerPlanningEngine.preview(changes: [change], tool: .manual, ledger: shop, state: planning,
            access: owner, phase: .draft, at: now)
        let workspace = LedgerWorkspace(shops: [shop], selectedShopID: shop.id, dinnerPlanning: planning)
        let zero = CostEvidence.exact(Money(minorUnits: 0))
        let missingPick = CheckoutQuote(scope: .wholeCheckout, context: context, pricing: .components(
            lines: [.init(id: lime.lineID, name: "Limes", cost: .exact(Money(minorUnits: 200)))],
            lineSetComplete: true, fees: [], discounts: [], tax: zero, deposits: zero))
        let incomplete = try preview.guestImpact(workspace: workspace, workspaceID: workspaceID, quote: missingPick)
        XCTAssertEqual(incomplete.beforeCheckout?.total.exact?.minorUnits, 200)
        XCTAssertNil(incomplete.afterCheckout)
        let unresolved = try shop.addManualLine(name: "More herbs", quantity: nil)
        try shop.markUnavailable(lineID: unresolved, expectedRevision: shop.revisionID)
        let stop = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 5, previous: nil)
        XCTAssertEqual(Set(stop.lines.map(\.id)), [lineID, lime.lineID])
        let stopBasket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: stop.lines, createdAt: now)
        journey.basket = stopBasket
        journey.quotedRevisionID = stopBasket.current.id
        journey.ledgerSourceRevisionID = shop.revisionID
        XCTAssertNil(journey.reviewedGuestQuote(for: shop, selections: []))
    }

    func testFrozenRetailerCopyPreservesReviewedItemExclusionsAndOmitsPrivateCapture() throws {
        var shop = ShoppingLedger(title: "Pickup", basis: basis())
        let beans = CaptureImportLine(originalText: "Private transcription", name: "beans", packCount: 2,
            amountPerPack: Quantity(amount: try Rational(15), unit: .ounce, originalLiteral: "15 oz"),
            purpose: "Private dinner", exclusions: ["added salt", "added salt", "sésamo"])
        try shop.commitImport(shop.stageCaptureImport(id: UUID(), originalText: "Private draft", source: .typed, lines: [beans]))
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        var basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: review.lines, createdAt: Date())
        // Older basket rows had no itemExclusions key. Their frozen wording must stay intact.
        let oldRow = BasketLine(id: UUID(), name: "beans", quantity: try XCTUnwrap(review.lines.first?.quantity),
                                expectedCost: .exact(.zero))
        let oldData = try JSONEncoder().encode(oldRow)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "name", "quantity", "expectedCost"])
        XCTAssertEqual(try JSONDecoder().decode(BasketLine.self, from: oldData), oldRow)
        let original = try basket.freeze(snapshotID: UUID(), expectedRevision: basket.current.id, at: Date())
        try shop.updateLine(lineID: try XCTUnwrap(shop.lines.first?.id), name: "Replacement", notes: "Private note", aisle: "Pantry")

        let stored = try JSONDecoder().decode(BasketPlan.self, from: JSONEncoder().encode(basket))
        let frozen = try XCTUnwrap(stored.snapshots.first)
        XCTAssertEqual(frozen, original)
        for language in ["en-US", "es-US"] {
            let text = HandoffCopy.retailer(frozen, language: language).fullText
            let quantity = try XCTUnwrap(review.lines.first?.quantity)
            XCTAssertTrue(text.contains("beans — " + pQuantity(quantity, language: language)))
            XCTAssertTrue(text.contains(pCook("Keep these exclusions", language: language) + ": added salt, sésamo"))
            XCTAssertTrue(text.contains("2 × " + pQuantity(try Rational(15), unit: .ounce, language: language)), text)
            XCTAssertEqual(text.components(separatedBy: "added salt").count, 2)
            for hidden in ["Private", "Replacement", "Pantry"] { XCTAssertFalse(text.contains(hidden)) }
        }
    }

    func testFrozenPackagingCountsAdditionalImportsOnceAndRequiresConsistentDuplicateLabels() throws {
        var shop = ShoppingLedger(title: "Pickup", basis: basis())
        let first = try shop.stageImport(text: "2 × 15 oz beans")
        try shop.commitImport(first)
        let line = try XCTUnwrap(shop.lines.first?.id)
        func importBeans(_ text: String, as decision: ImportResolution) throws {
            let batch = try shop.stageImport(text: text)
            try shop.commitImport(batch, decisions: [try XCTUnwrap(batch.lines.first?.id): decision])
        }
        func packs() throws -> [BasketPackage] {
            let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
            return try XCTUnwrap(review.lines.first).packages ?? []
        }
        let pair = BasketPackage(count: 2, amountPerPack: try Rational(15), unit: .ounce)
        try importBeans("2 × 15 oz beans", as: .mergeDuplicate(line))
        XCTAssertEqual(try packs(), [pair])
        let alias = try XCTUnwrap(shop.contributions.last)
        let original = try XCTUnwrap(alias.quantity)
        try shop.updateContribution(contributionID: alias.id,
                                    quantity: Quantity(amount: try Rational(33), unit: .ounce, originalLiteral: "33 oz"), notes: "")
        XCTAssertTrue(try packs().isEmpty)
        try shop.updateContribution(contributionID: alias.id, quantity: original, notes: "")
        try importBeans("1 × 8 oz beans", as: .addToLine(line))
        let small = BasketPackage(count: 1, amountPerPack: try Rational(8), unit: .ounce)
        XCTAssertEqual(try packs(), [pair, small])
        try importBeans("3 × 10 oz beans", as: .mergeDuplicate(line))
        XCTAssertEqual(try packs(), [small])
        let additive = try XCTUnwrap(shop.contributions.first { $0.originalPack?.amountPerPack?.amount == small.amountPerPack })
        try shop.updateContribution(contributionID: additive.id,
                                    quantity: Quantity(amount: try Rational(9), unit: .ounce, originalLiteral: "9 oz"), notes: "")
        XCTAssertTrue(try packs().isEmpty)
    }

    func testGuestCheckoutReviewRequiresSameLedgerBasketAndBranch() throws {
        let shop = try wrapShop()
        let source = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        let context = source.context
        let quote = CheckoutQuote(scope: .wholeCheckout, context: context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 500))))
        let basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: source.lines, createdAt: Date())
        var journey = PickupJourney(id: shop.id, savedAt: Date())
        journey.basket = basket; journey.ledgerSourceRevisionID = shop.revisionID; journey.ledgerBasis = shop.basis
        journey.quotedRevisionID = basket.current.id; journey.quote = quote; journey.context = context
        XCTAssertEqual(journey.reviewedGuestQuote(for: shop, selections: []), quote)
        journey.quotedRevisionID = UUID()
        XCTAssertNil(journey.reviewedGuestQuote(for: shop, selections: []))
        journey.quotedRevisionID = basket.current.id; journey.ledgerSourceRevisionID = UUID()
        XCTAssertNil(journey.reviewedGuestQuote(for: shop, selections: []))
        journey.ledgerSourceRevisionID = shop.revisionID
        let other = CheckoutContext(storeID: "Other", branchID: "Other", mode: context.mode, slot: context.slot, commitmentsID: shop.id, observedAt: Date(), source: "Quote")
        journey.context = other; journey.quote = .init(scope: quote.scope, context: other, pricing: quote.pricing)
        XCTAssertNil(journey.reviewedGuestQuote(for: shop, selections: []))
    }

    @MainActor func testGuestApplyCarriesFiveBoundPeppersThroughPackAndCheckoutWithoutChangingReportedPurchase() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        await ledger.open(); await pickup.load()
        let workspaceID = try XCTUnwrap(ledger.sourceWorkspaceID)
        let now = Date()
        var shop = ShoppingLedger(title: "Pickup", basis: basis())
        let family = ServingGroup(name: "Dinner", servings: try Rational(3))
        let lunch = ServingGroup(name: "Lunch", servings: .one, isProtected: true)
        let occurrence = try shop.chooseMeal(.init(title: "Rice", servings: try Rational(4),
            ingredients: [.init(name: "Peppers", quantity: quantity(8))], servingGroups: [family, lunch]))
        let source = try XCTUnwrap(shop.contributions.first)
        _ = try shop.chooseMeal(.init(title: "Seasoning", ingredients: [
            .init(name: "Cilantro", quantity: nil, originalWording: "cilantro al gusto", checkedWithoutAmount: true)
        ]))
        let auth = DinnerAccessContext(scope: .local(workspaceID: workspaceID), actorID: "adult", shopID: shop.id, assignedShopperID: "adult",
            canPlan: true, canReadBudget: true, hasPaidTools: true, roleRevision: 1,
            verifiedAt: now.addingTimeInterval(-1), validUntil: now.addingTimeInterval(3600))
        let conversion = UnitBasis(sourceUnit: .gram, targetUnit: .count, targetAmountPerSourceUnit: try Rational(1,100), sourceNote: "100 g per pepper")
        let boundLunch = DinnerPortionBinding(occurrenceID: occurrence, contributionID: source.id, groupID: lunch.id,
            quantity: Quantity(amount: try Rational(500), unit: .gram, originalLiteral: "500g", confirmedConversion: conversion), servings: .one)
        var planning = DinnerPlanningState()
        try planning.setPortionBindings([.init(occurrenceID: occurrence, contributionID: source.id, groupID: family.id, quantity: quantity(3), servings: family.servings),
            boundLunch], for: occurrence, ledger: shop, access: auth, at: now)
        _ = await ledger.change(key: "seed-portions") { $0.shops = [shop]; $0.selectedShopID = shop.id; $0.dinnerPlanning = planning }
        let model = DinnerFeatureModel(store: ledger, access: { _ in auth }, phase: { _ in pickup.journey?.basket?.phase ?? .draft })
        let pack = PackOffer(id: "eight", label: "8 peppers", usableQuantity: quantity(8), price: .init(minorUnits: 240))
        let other = PackOffer(id: "single", label: "1 pepper", usableQuantity: quantity(1), price: .init(minorUnits: 60))
        let before = try LedgerPackReview.prepare(ledger: ledger, shopID: shop.id, lineID: source.lineID, offerA: pack, offerB: other, itemCap: nil, at: now, source: "Package")
        XCTAssertEqual(before.requirement.protectedQuantity.amount, try Rational(5))
        let saved = try await before.save(offerID: pack.id, ledger: ledger)
        XCTAssertTrue(saved)
        func review() throws -> LedgerCheckoutReview {
            try LedgerCheckoutAdapter.review(shop: XCTUnwrap(ledger.shop), workspaceRevision: ledger.revision, previous: pickup.journey,
                packSelections: ledger.workspace.packSelections, workspaceID: workspaceID, bindings: ledger.workspace.dinnerPlanning.portionBindings)
        }
        let base = try review()
        XCTAssertEqual(base.lines.map(\.id), [source.lineID])
        let stagedBase = try await LedgerCheckoutAdapter.apply(base, ledger: ledger, pickup: pickup)
        XCTAssertTrue(stagedBase)
        let zero = CostEvidence.exact(Money(minorUnits: 0))
        let fee = CheckoutFee(id: "small-order", rule: .waivedAt(threshold: Money(minorUnits: 400),
            belowThreshold: .exact(Money(minorUnits: 150)), basis: .eligibleItemsAfterEligibleDiscounts))
        let quote = CheckoutQuote(scope: .wholeCheckout, context: base.context, pricing: .components(
            lines: base.lines.map { CheckoutLine(id: $0.id, name: $0.name, cost: $0.expectedCost) },
            lineSetComplete: true, fees: [fee], discounts: [], tax: zero, deposits: zero))
        let savedQuote = await pickup.setQuote(quote, cap: nil)
        XCTAssertTrue(savedQuote)
        XCTAssertTrue(model.previewGuests(occurrenceID: occurrence, servings: [family.id: try Rational(4)]))
        let guestReview = try XCTUnwrap(model.preview)
        let appliedQuote = try XCTUnwrap(pickup.journey?.reviewedGuestQuote(for: shop, selections: base.packSelections))
        let impact = try guestReview.guestImpact(workspace: ledger.workspace, workspaceID: workspaceID, quote: appliedQuote)
        XCTAssertEqual(impact.beforeCheckout?.total.exact?.minorUnits, 390)
        XCTAssertEqual(impact.afterCheckout?.total.exact?.minorUnits, 480)
        XCTAssertEqual(impact.beforeFees?.exact?.minorUnits, 150)
        XCTAssertEqual(impact.afterFees?.exact?.minorUnits, 0)
        model.cancelPreview()
        XCTAssertEqual(ledger.shop?.revisionID, shop.revisionID)
        XCTAssertTrue(model.previewGuests(occurrenceID: occurrence, servings: [family.id: try Rational(4)]))
        let applied = await model.applyPreview()
        XCTAssertTrue(applied)
        XCTAssertEqual(ledger.workspace.dinnerPlanning.portionBindings.first(where: { $0.id == boundLunch.id }), boundLunch)
        XCTAssertNil(try ledger.workspace.currentPackSelection(shopID: shop.id, lineID: source.lineID, workspaceID: workspaceID))
        let after = try LedgerPackReview.prepare(ledger: ledger, shopID: shop.id, lineID: source.lineID, offerA: pack, offerB: other, itemCap: nil, at: now, source: "Package")
        XCTAssertEqual(after.requirement.quantity.amount, try Rational(9)); XCTAssertEqual(after.requirement.protectedQuantity.amount, try Rational(5))
        XCTAssertEqual(after.result.offerA.packsToBuy, 2)
        let resaved = try await after.save(offerID: pack.id, ledger: ledger)
        XCTAssertTrue(resaved)
        let reviewed = try review()
        XCTAssertEqual(reviewed.lines.first?.quantity.amount, try Rational(16))
        XCTAssertEqual(reviewed.needs.first(where: { $0.priority == .protected })?.amount.amount, try Rational(5))
        XCTAssertEqual(reviewed.needs.first(where: { $0.priority == .required })?.amount.amount, try Rational(4))
        let staged = try await LedgerCheckoutAdapter.apply(reviewed, ledger: ledger, pickup: pickup); XCTAssertTrue(staged)
        let quoted = await pickup.setQuote(.init(scope: .wholeCheckout, context: reviewed.context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 480)))), cap: nil)
        XCTAssertTrue(quoted)
        let frozen = await pickup.freeze(); XCTAssertTrue(frozen)
        let snapshot = try XCTUnwrap(pickup.frozenSnapshot)
        XCTAssertTrue(HandoffCopy.retailer(snapshot, language: "en-US").fullText.contains("2 × 8 units"))
        let placed = await pickup.reportPlaced(); XCTAssertTrue(placed)
        let reported = try XCTUnwrap(pickup.journey)
        XCTAssertTrue(model.previewGuests(occurrenceID: occurrence, servings: [family.id: try Rational(5)]))
        XCTAssertTrue(model.preview?.needsPurchaseAmendment == true); XCTAssertFalse(model.canApply)
        do { _ = try await LedgerCheckoutAdapter.apply(review(), ledger: ledger, pickup: pickup); XCTFail("Reported purchase was editable") }
        catch { XCTAssertEqual(error as? LedgerCheckoutError, .placedOrder) }
        XCTAssertEqual(pickup.journey, reported)
        // A later quantity without a compatible unit must never fall back to a ration of servings.
        var stale = try XCTUnwrap(ledger.shop)
        try stale.updateContribution(contributionID: source.id, quantity: Quantity(amount: .one, unit: .liter, originalLiteral: "1 L"), notes: "")
        XCTAssertThrowsError(try LedgerPackRequirement.review(shop: stale, lineID: source.lineID, bindings: ledger.workspace.dinnerPlanning.portionBindings))
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: stale, workspaceRevision: ledger.revision, previous: reported, bindings: ledger.workspace.dinnerPlanning.portionBindings))
        XCTAssertEqual(pickup.journey, reported)
    }

    @MainActor func testTwelveExistingWrapsProjectSixFourTwoExactlyOnce() async throws {
        let shop = try wrapShop()
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.lines.count, 1)
        XCTAssertEqual(review.lines[0].quantity.amount, try Rational(12))
        XCTAssertEqual(review.needs.count, 3)
        XCTAssertEqual(review.needs.first(where: { $0.name == "Tacos" })?.amount.amount, try Rational(6))
        XCTAssertEqual(review.needs.first(where: { $0.name == "Quesadillas" })?.amount.amount, try Rational(4))
        let protected = try XCTUnwrap(review.needs.first(where: { $0.priority == .protected }))
        XCTAssertEqual(protected.name, "Lunch")
        XCTAssertEqual(protected.amount.amount, try Rational(2))
        XCTAssertEqual(Set(review.needs.map(\.orderLineID)), Set(review.lines.map(\.id)))
        let repeated = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.needs, repeated.needs)

        // Use the ingredient screen's actual pack-review path with the same
        // six/four/two partition, rather than a separate twelve-item fixture.
        let directory = try temporaryDirectory()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        cleanup.track(ledger, pickup)
        await ledger.open(); await pickup.load()
        let seeded = await ledger.change(key: "six-four-two-pack-review") {
            $0.shops = [shop]; $0.selectedShopID = shop.id
        }
        XCTAssertTrue(seeded)
        XCTAssertTrue(pickup.journeys.isEmpty, "No pantry, freezer or receipt stock was supplied")
        let lineID = review.lines[0].id
        let before = ledger.workspace
        let beforeRevision = ledger.revision
        let packs = try LedgerPackReview.prepare(ledger: ledger, shopID: shop.id, lineID: lineID,
            offerA: PackOffer(id: "eight", label: "Eight wraps", usableQuantity: quantity(8), price: Money(minorUnits: 300)),
            offerB: PackOffer(id: "six", label: "Six wraps", usableQuantity: quantity(6), price: Money(minorUnits: 250)),
            itemCap: nil, at: Date(timeIntervalSince1970: 1_800_000_000), source: "Reviewed shelf", pickup: pickup)
        XCTAssertEqual(packs.requirement.quantity.amount, try Rational(12))
        XCTAssertEqual(packs.requirement.protectedQuantity.amount, try Rational(2))
        XCTAssertNil(packs.stockEvidence)
        XCTAssertNil(packs.request.confirmedAtHome)
        XCTAssertEqual(packs.result.offerA.packsToBuy, 2)
        XCTAssertEqual(packs.result.offerA.purchasedAmount, try Rational(16))
        XCTAssertEqual(packs.result.offerA.leftover, try Rational(4))
        XCTAssertEqual(packs.result.offerA.totalCost, Money(minorUnits: 600))
        XCTAssertEqual(ledger.workspace, before, "Preparing packs must not change dinner or lunch demand")
        XCTAssertEqual(ledger.revision, beforeRevision)
        let saved = try await packs.save(offerID: "eight", ledger: ledger, pickup: pickup)
        XCTAssertTrue(saved)
        XCTAssertEqual(ledger.shop, shop)
        XCTAssertTrue(pickup.journeys.isEmpty, "Choosing packs must not silently apply or place a checkout")
        let checkout = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(ledger.shop), workspaceRevision: ledger.revision,
            previous: nil, packSelections: ledger.workspace.packSelections, workspaceID: ledger.sourceWorkspaceID)
        XCTAssertEqual(checkout.lines.count, 1)
        XCTAssertEqual(checkout.lines[0].quantity.amount, try Rational(16))
        XCTAssertEqual(checkout.lines[0].expectedCost, .exact(Money(minorUnits: 600)))
        XCTAssertEqual(checkout.needs, review.needs, "Whole packs supply twelve needed wraps without inventing four more meal portions")

        let reopened = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        cleanup.track(reopened)
        await reopened.open()
        XCTAssertEqual(reopened.shop, shop)
        XCTAssertEqual(reopened.workspace.packSelections, ledger.workspace.packSelections)
        let restored = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(reopened.shop), workspaceRevision: reopened.revision,
            previous: nil, packSelections: reopened.workspace.packSelections, workspaceID: reopened.sourceWorkspaceID)
        XCTAssertEqual(restored.lines, checkout.lines)
        XCTAssertEqual(restored.needs, review.needs)
    }

    @MainActor func testCalendarMoveUpdatesCookCorrectionWithoutChangingPlacedPickup() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        await ledger.open(); await pickup.load()
        pickup.bindCookLedger(ledger)
        var shop = ShoppingLedger(title: "Family pickup", basis: basis())
        let original = try MealDay(year: 2026, month: 11, day: 4, timeZoneIdentifier: shop.basis.timeZoneIdentifier)
        let moved = try MealDay(year: 2026, month: 11, day: 12, timeZoneIdentifier: original.timeZoneIdentifier)
        let occurrence = try shop.chooseMeal(.init(title: "Tacos", ingredients: [.init(name: "Wraps", quantity: quantity(6))]), on: original.date)
        _ = try shop.addProtectedNeed(name: "Lunch wraps", quantity: quantity(2), purpose: "School lunch")
        let seeded = await ledger.change(key: "seed-calendar-move") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        XCTAssertTrue(seeded)
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        let staged = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertTrue(staged)
        let quoted = await pickup.setQuote(.init(scope: .wholeCheckout, context: review.context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 600)))), cap: nil)
        XCTAssertTrue(quoted)
        let frozen = await pickup.freeze(); XCTAssertTrue(frozen)
        let placed = await pickup.reportPlaced(); XCTAssertTrue(placed)
        let initial = try XCTUnwrap(pickup.cookJourney)
        let now = Date(), zone = TimeZone.current
        let oldText = PickupCookProjection.text(journey: initial, allocation: pickup.allocation, result: nil, language: "en-US", at: now, timeZone: zone)
        XCTAssertTrue(oldText.contains(original.iso8601))
        let oldReview = CookHandoffReview(pieces: PickupCookProjection.pieces(journey: initial, allocation: pickup.allocation, language: "en-US", timeZone: zone),
                                         timeZoneID: zone.identifier, includesBudget: false, customWording: false, budget: nil)
        let note = PickupCookNote(id: UUID(), text: oldText, language: "en-US", createdAt: now, revision: initial.revision, reviewedHandoff: oldReview)
        let saved = await pickup.change { $0.notes.append(note) }; XCTAssertTrue(saved)
        let copy = try XCTUnwrap(pickup.handoffCopy(channel: .cook, versionID: note.id, language: "en-US"))
        let sent = await pickup.markRecipient(copy, recipient: "Cook", acknowledge: false, reviewedRevision: try XCTUnwrap(pickup.journey?.revision))
        XCTAssertTrue(sent)
        let checkout = try XCTUnwrap(pickup.journey)
        let workspaceID = try XCTUnwrap(ledger.sourceWorkspaceID)
        let model = DinnerFeatureModel(store: ledger, access: { id in
            .init(scope: .local(workspaceID: workspaceID), actorID: "local", shopID: id, assignedShopperID: "local",
                  canPlan: true, canReadBudget: true, hasPaidTools: false, roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(60))
        }, phase: { _ in pickup.journey?.basket?.phase ?? .draft }, clock: { now })
        XCTAssertTrue(model.prepare([.move(occurrenceID: occurrence, day: moved)]))
        let applied = await model.applyPreview(); XCTAssertTrue(applied)
        XCTAssertEqual(pickup.journey, checkout)
        XCTAssertFalse(pickup.isCurrent(copy))
        XCTAssertEqual(ledger.shop?.contributions, shop.contributions)
        let current = try XCTUnwrap(pickup.cookJourney)
        XCTAssertEqual(current.needs, checkout.needs)
        let newText = PickupCookProjection.text(journey: current, allocation: pickup.allocation, result: nil, language: "en-US", at: now, timeZone: zone)
        XCTAssertTrue(newText.contains(moved.iso8601))
        XCTAssertFalse(newText.contains(original.iso8601))
        XCTAssertEqual(pickup.handoffCopy(channel: .cook, versionID: note.id, language: "en-US")?.fullText, oldText)

        let correctionReview = CookHandoffReview(pieces: PickupCookProjection.pieces(journey: current, allocation: pickup.allocation, language: "en-US", timeZone: zone),
                                                timeZoneID: zone.identifier, includesBudget: false, customWording: false, budget: nil)
        let correctionNote = PickupCookNote(id: UUID(), text: newText, language: "en-US", createdAt: now, revision: current.revision, reviewedHandoff: correctionReview)
        let savedCorrection = await pickup.change { $0.notes.append(correctionNote) }; XCTAssertTrue(savedCorrection)
        let currentCopy = try XCTUnwrap(pickup.handoffCopy(channel: .cook, versionID: correctionNote.id, language: "en-US"))
        let correction = pickup.reviewedCorrection(currentCopy, recipient: "Cook", destinationConfirmed: true,
                                                   privateWordingConfirmed: false, paid: true, reviewedRevision: pickup.journey?.revision)
        guard case let .changes(added, removed, _) = correction else { return XCTFail("Expected the reviewed recipient correction") }
        XCTAssertEqual(added, ["Tacos: \(moved.iso8601) · \(moved.timeZoneIdentifier)"])
        XCTAssertEqual(removed, ["Tacos: \(original.iso8601) · \(original.timeZoneIdentifier)"])
        XCTAssertEqual(pickup.journey?.basket, checkout.basket)
        XCTAssertEqual(pickup.journey?.needs, checkout.needs)
        XCTAssertEqual(pickup.journey?.recipientSends, checkout.recipientSends)
    }

    func testNamedServingGroupsPartitionOneMealAndKeepStableNeedIdentities() throws {
        var shop = ShoppingLedger(basis: basis())
        let meal = MealTemplate(title: "Soup", servings: try Rational(6), ingredients: [MealIngredient(name: "Soup portions", quantity: quantity(6))], servingGroups: [ServingGroup(name: "Lunch", servings: try Rational(2), isProtected: true)])
        try shop.chooseMeal(meal)
        let first = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        let second = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(first.needs, second.needs)
        XCTAssertEqual(first.needs.first(where: { $0.priority == .protected })?.amount.amount, try Rational(2))
        XCTAssertEqual(first.needs.first(where: { $0.priority == .required })?.amount.amount, try Rational(4))
    }

    func testUnknownAmountsBlockProjectionAndMissingContextStaysMissing() throws {
        var unknown = ShoppingLedger()
        try unknown.addManualLine(name: "Milk", quantity: nil)
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: unknown, workspaceRevision: 1, previous: nil)) { error in
            XCTAssertEqual(error as? LedgerCheckoutError, .missingQuantity)
        }
        var knownQuantity = ShoppingLedger()
        try knownQuantity.addManualLine(name: "Milk", quantity: quantity(1))
        let review = try LedgerCheckoutAdapter.review(shop: knownQuantity, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.context.branchID, "")
        XCTAssertEqual(review.context.slot, "")
        XCTAssertNil(review.cap)
        XCTAssertFalse(review.lines.isEmpty)
    }

    @MainActor func testRetryOpensOnlyTheExactPrivateDraftAfterABlockedCheckoutSave() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickupURL = directory.appendingPathComponent("pickup.sqlite")
        let pickup = PickupModel(databaseURL: pickupURL)
        await ledger.open()
        await pickup.load()
        var shop = ShoppingLedger(basis: basis())
        _ = try shop.addManualLine(name: "Milk", quantity: quantity(1))
        _ = await ledger.change(key: "seed") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        var lock: OpaquePointer?
        XCTAssertEqual(sqlite3_open(pickupURL.path, &lock), SQLITE_OK)
        defer { sqlite3_exec(lock, "ROLLBACK", nil, nil, nil); sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        let saved = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertFalse(saved)
        XCTAssertTrue(pickup.hasPendingSave)
        XCTAssertNotNil(pickup.error)
        XCTAssertFalse(review.matchesSavedDraft(pickup.journey))
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        let retried = await pickup.retrySave()
        XCTAssertTrue(retried)
        XCTAssertNil(pickup.error)
        XCTAssertFalse(pickup.hasPendingSave)
        XCTAssertEqual(pickup.journeys.count, 1)
        let draft = try XCTUnwrap(pickup.journey)
        XCTAssertTrue(review.matchesSavedDraft(draft))
        XCTAssertNil(draft.pickup)
        XCTAssertNil(draft.quote)
        var changed = draft
        changed.ledgerSourceRevisionID = UUID()
        XCTAssertFalse(review.matchesSavedDraft(changed))
        changed = draft
        changed.plannedNeeds = []
        XCTAssertFalse(review.matchesSavedDraft(changed))
        XCTAssertFalse(review.matchesSavedDraft(PickupJourney(id: UUID(), savedAt: Date())))
    }

    @MainActor func testTrashingLastPurchaseClearsDraftAndPreservesFrozenHistory() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickupURL = directory.appendingPathComponent("pickup.sqlite")
        let pickup = PickupModel(databaseURL: pickupURL)
        await ledger.open(); await pickup.load()
        var shop = ShoppingLedger(basis: basis())
        let id = try shop.addManualLine(name: "Milk", quantity: quantity(1))
        _ = await ledger.change(key: "seed") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        let first = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        _ = try await LedgerCheckoutAdapter.apply(first, ledger: ledger, pickup: pickup)
        _ = await pickup.setQuote(.init(scope: .wholeCheckout, context: first.context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 400)))), cap: nil)
        _ = await pickup.freeze()
        let frozen = try XCTUnwrap(pickup.frozenSnapshot)
        _ = await ledger.editShop(key: "trash", shopID: shop.id) { try $0.trash(lineID: id) }
        let empty = try XCTUnwrap(ledger.shop)
        XCTAssertFalse(LedgerCheckoutAdapter.hasPreview(empty, previous: nil))
        XCTAssertTrue(LedgerCheckoutAdapter.hasPreview(empty, previous: pickup.journey))
        XCTAssertFalse(LedgerCheckoutAdapter.hasPreview(empty, previous: PickupJourney(id: UUID(), savedAt: Date())))
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: empty, workspaceRevision: ledger.revision, previous: nil))
        let review = try LedgerCheckoutAdapter.review(shop: empty, workspaceRevision: ledger.revision, previous: pickup.journey)
        XCTAssertEqual(review.proposal?.changes, [.remove(id)])
        let saved = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertTrue(saved)
        let reopened = PickupModel(databaseURL: pickupURL)
        await reopened.load()
        let journey = try XCTUnwrap(reopened.journey)
        XCTAssertEqual(journey.basket?.current.lines, [])
        XCTAssertEqual(journey.plannedNeeds, [])
        XCTAssertNil(journey.quote)
        XCTAssertEqual(journey.basket?.snapshots, [frozen])
    }

    @MainActor func testListReviewPreservesQuotedCheckoutAndDeferralUntilExplicitUndo() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        await ledger.open(); await pickup.load()
        var shop = ShoppingLedger(basis: basis())
        let milk = try shop.addManualLine(name: "Milk", quantity: quantity(1))
        let coffee = try shop.addManualLine(name: "Coffee", quantity: quantity(1))
        _ = await ledger.change(key: "seed") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        let first = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        _ = try await LedgerCheckoutAdapter.apply(first, ledger: ledger, pickup: pickup)
        let context = CheckoutContext(storeID: "Market", branchID: "South", mode: .pickup, slot: "Friday",
            commitmentsID: shop.id, observedAt: Date(), source: "Retailer preview")
        let cap = CheckoutCap(scope: .wholeCheckout, commitmentsID: shop.id, amount: Money(minorUnits: 3800))
        let quote = CheckoutQuote(scope: .wholeCheckout, context: context, pricing: .components(
            lines: first.lines.map { .init(id: $0.id, name: $0.name, cost: .exact(.init(minorUnits: 300))) },
            lineSetComplete: true, fees: [], discounts: [], tax: .exact(.zero), deposits: .exact(.zero)))
        _ = await pickup.setQuote(quote, cap: cap)
        _ = await pickup.change { $0.flexible.insert(coffee) }
        let preview = try pickup.deferralPreview([coffee])
        let deferred = await pickup.applyDeferral(preview)
        XCTAssertTrue(deferred)
        let before = try XCTUnwrap(pickup.journey)
        let same = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: before)
        XCTAssertFalse(same.needsApplication)
        XCTAssertEqual(same.context, context)
        XCTAssertEqual(same.cap, cap)
        XCTAssertEqual(same.lines.map(\.id), [milk])
        let saved = try await LedgerCheckoutAdapter.apply(same, ledger: ledger, pickup: pickup)
        XCTAssertTrue(saved)
        XCTAssertEqual(pickup.journey, before)

        _ = await ledger.editShop(key: "fruit", shopID: shop.id) { _ = try $0.addManualLine(name: "Pear", quantity: self.quantity(1)) }
        let changed = try XCTUnwrap(ledger.shop)
        let revised = try LedgerCheckoutAdapter.review(shop: changed, workspaceRevision: ledger.revision, previous: before)
        XCTAssertEqual(revised.lines.map(\.name), ["Milk", "Pear"])
        XCTAssertEqual(revised.deferredLineIDs, [coffee])
        let applied = try await LedgerCheckoutAdapter.apply(revised, ledger: ledger, pickup: pickup)
        XCTAssertTrue(applied)
        XCTAssertEqual(pickup.journey?.deferred, before.deferred)
        XCTAssertEqual(pickup.journey?.carriedMeals, before.carriedMeals)

        let contribution = try XCTUnwrap(changed.contributions(forLineID: coffee).first)
        _ = await ledger.editShop(key: "coffee-quantity", shopID: shop.id) {
            try $0.updateContribution(contributionID: contribution.id, quantity: self.quantity(2), notes: "")
        }
        let edited = try XCTUnwrap(ledger.shop)
        XCTAssertThrowsError(try LedgerCheckoutAdapter.review(shop: edited, workspaceRevision: ledger.revision, previous: pickup.journey)) {
            XCTAssertEqual($0 as? LedgerCheckoutError, .changedDeferredLine("Coffee"))
        }
        let undo = try XCTUnwrap(pickup.journey?.proposals.last)
        let undone = await pickup.undoDeferral(undo)
        XCTAssertTrue(undone)
        let restored = try LedgerCheckoutAdapter.review(shop: edited, workspaceRevision: ledger.revision, previous: pickup.journey)
        let restoredCoffee = try XCTUnwrap(restored.lines.first(where: { $0.id == coffee }))
        XCTAssertEqual(restoredCoffee.quantity, try edited.quantity(forLineID: coffee))
        XCTAssertEqual(restoredCoffee.quantity.amount, quantity(2).amount)
    }

    @MainActor func testBasisOnlyChangeRequiresReviewClearsQuoteAndLeavesOldSnapshotImmutable() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        await ledger.open(); await pickup.load()
        let shop = try wrapShop()
        _ = await ledger.change(key: "seed") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        let originalReview = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        let started = try await LedgerCheckoutAdapter.apply(originalReview, ledger: ledger, pickup: pickup)
        XCTAssertTrue(started)
        _ = await pickup.setQuote(CheckoutQuote(scope: .wholeCheckout, context: originalReview.context, pricing: .inclusiveTotal(.exact(Money(minorUnits: 3720)))), cap: originalReview.cap)
        _ = await pickup.freeze()
        let original = try XCTUnwrap(pickup.journey)
        let frozen = try XCTUnwrap(pickup.frozenSnapshot)
        let updated = await ledger.editShop(key: "cap", shopID: shop.id) { current in
            var changed = current.basis; changed.cap = Money(minorUnits: 3000); changed.knownFees = Money(minorUnits: 495)
            try current.updateBasis(changed)
        }
        XCTAssertTrue(updated)
        let changedShop = try XCTUnwrap(ledger.shop)
        let review = try LedgerCheckoutAdapter.review(shop: changedShop, workspaceRevision: ledger.revision, previous: original)
        XCTAssertTrue(review.needsApplication)
        XCTAssertNotNil(review.proposal)
        XCTAssertEqual(review.lines.map(\.quantity), originalReview.lines.map(\.quantity))
        let saved = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertTrue(saved)
        XCTAssertNil(pickup.journey?.quote)
        XCTAssertNil(pickup.journey?.quotedRevisionID)
        XCTAssertEqual(pickup.journey?.basket?.phase, .draft)
        XCTAssertEqual(pickup.journey?.basket?.snapshots.first, frozen)
        XCTAssertEqual(pickup.journey?.cap?.amount, Money(minorUnits: 3000))
        XCTAssertEqual(pickup.journey?.plannedNeeds.filter { $0.priority == .protected }.count, 1)
    }

    @MainActor func testSourceChangesAfterPreviewAreRejectedEvenWhenQuantitiesStayTheSame() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        await ledger.open(); await pickup.load()
        let shop = try wrapShop()
        _ = await ledger.change(key: "seed") { $0.shops = [shop]; $0.selectedShopID = shop.id }
        let stale = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: ledger.revision, previous: nil)
        _ = await ledger.editShop(key: "rename-purpose", shopID: shop.id) { current in
            try current.updateMeal(occurrenceID: current.mealOccurrences[0].id, title: "Tuesday tacos", notes: "Keep lunch protected")
        }
        do {
            _ = try await LedgerCheckoutAdapter.apply(stale, ledger: ledger, pickup: pickup)
            XCTFail("A stale source review must not create a checkout")
        } catch { XCTAssertEqual(error as? LedgerCheckoutError, .staleSource) }
        XCTAssertNil(pickup.journey)
        let changed = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(ledger.shop), workspaceRevision: ledger.revision, previous: nil)
        XCTAssertEqual(changed.lines, stale.lines)
        XCTAssertNotEqual(changed.needs, stale.needs)
    }

    @MainActor func testSameLinesStillReviewRetailerSourceAndZoneChanges() async throws {
        let shop = try wrapShop()
        let first = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        var previous = PickupJourney(id: shop.id, savedAt: Date())
        previous.basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: first.lines, createdAt: Date())
        previous.context = first.context; previous.cap = first.cap; previous.plannedNeeds = first.needs
        previous.needDetails = first.details; previous.ledgerBasis = shop.basis; previous.ledgerSourceRevisionID = shop.revisionID
        let unchanged = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: previous)
        XCTAssertFalse(unchanged.needsApplication)
        var changed = shop
        var revisedBasis = changed.basis
        revisedBasis.timeZoneIdentifier = "America/Chicago"
        revisedBasis.retailerPreview = LedgerRetailerPreview(total: Money(minorUnits: 3720), source: "New retailer preview", capturedAt: Date(), includedCharges: ["tax"])
        try changed.updateBasis(revisedBasis)
        let review = try LedgerCheckoutAdapter.review(shop: changed, workspaceRevision: 2, previous: previous)
        XCTAssertTrue(review.needsApplication)
        XCTAssertEqual(review.lines.map(\.id), unchanged.lines.map(\.id))
        XCTAssertEqual(review.context.source, "New retailer preview")
        XCTAssertTrue(review.context.slot.contains("America/Chicago"))
    }

    @MainActor func testNextShopBridgeAndRepeatedOriginActionCreateOneEditableShop() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = LedgerModel(databaseURL: directory.appendingPathComponent("ledger.sqlite"))
        let pickup = PickupModel(databaseURL: directory.appendingPathComponent("pickup.sqlite"))
        let urgent = UrgentMealNeed(id: UUID(), food: "Wraps", meal: "Dinner", required: quantity(6), available: quantity(4), due: nil, confirmedAt: Date())
        _ = await pickup.addUrgent(urgent)
        let origin = try XCTUnwrap(pickup.journey?.id)
        let deferred = DeferredPickupNeed(id: UUID(), sourceShopID: origin, line: BasketLine(id: UUID(), name: "Coffee", quantity: quantity(1), expectedCost: .exact(Money(minorUnits: 460, currency: .mxn)), itemExclusions: ["caffeine"]))
        let recorded = await pickup.change { $0.standaloneCurrency = .mxn; $0.deferred = [deferred] }
        XCTAssertTrue(recorded)
        _ = await pickup.startNextShop(accept: [deferred.id])
        let next = try XCTUnwrap(pickup.journey)
        XCTAssertTrue(next.isFreshNextShopDraft)
        XCTAssertEqual(next.currency, .mxn)
        let first = await LedgerCheckoutAdapter.openNextShop(next, ledger: ledger)
        XCTAssertTrue(first)
        let firstLineIDs = ledger.shop?.lines.map(\.id)
        let second = await LedgerCheckoutAdapter.openNextShop(next, ledger: ledger)
        XCTAssertTrue(second)
        XCTAssertEqual(ledger.workspace.shops.count, 1)
        XCTAssertEqual(ledger.shop?.id, next.id)
        XCTAssertEqual(ledger.shop?.basis.currency, .mxn)
        XCTAssertEqual(ledger.shop?.lines.map(\.id), firstLineIDs)
        let carriedShop = try XCTUnwrap(ledger.shop)
        let review = try LedgerCheckoutAdapter.review(shop: carriedShop, workspaceRevision: ledger.revision, previous: next)
        XCTAssertEqual(review.lines.first?.itemExclusions, ["caffeine"])
        XCTAssertNil(ledger.shop?.basis.retailerPreview)
        XCTAssertNil(ledger.shop?.basis.slot)
        XCTAssertEqual(ledger.shop?.basis.branch, "")
        let saved = try await LedgerCheckoutAdapter.apply(review, ledger: ledger, pickup: pickup)
        XCTAssertTrue(saved)
        pickup.selectedID = origin
        _ = await pickup.startNextShop(accept: [deferred.id])
        XCTAssertEqual(pickup.journey?.id, next.id)
        XCTAssertEqual(pickup.journeys.count, 2)
        XCTAssertFalse(try XCTUnwrap(pickup.journey).isFreshNextShopDraft)
        XCTAssertEqual(pickup.journey?.context, review.context)
        XCTAssertEqual(review.context.currency, .mxn)
    }

    @MainActor func testMonthOldMarketCoffeeBoughtByAnotherPersonDropsFromReviewedCheckoutAndOtherDeferralSurvivesRestart() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledgerURL = directory.appendingPathComponent("ledger.sqlite"), pickupURL = directory.appendingPathComponent("pickup.sqlite")
        let now = Date(), prior = now.addingTimeInterval(-32 * 86400)
        let ledger = LedgerModel(databaseURL: ledgerURL), pickup = PickupModel(databaseURL: pickupURL)
        await ledger.open(); await pickup.load()
        var old = ShoppingLedger(title: "Previous market", basis: .init(branch: "South market", slot: prior, timeZoneIdentifier: "America/New_York"))
        let coffee = try old.addManualLine(name: "Coffee", quantity: quantity(1), at: prior)
        try old.approveStaple(lineID: coffee, purpose: "After lunch", at: prior)
        try old.setChecked(lineID: coffee, checked: true, at: prior)
        let tea = try old.addManualLine(name: "Tea", quantity: quantity(8), at: prior)
        try old.approveStaple(lineID: tea, purpose: "Breakfast", at: prior)
        let seeded = await ledger.change(key: "prior-market") { workspace in
            workspace.shops = [old]; workspace.selectedShopID = old.id
        }
        XCTAssertTrue(seeded)
        let initial = try LedgerCheckoutAdapter.review(shop: old, workspaceRevision: ledger.revision, previous: nil)
        let started = try await LedgerCheckoutAdapter.apply(initial, ledger: ledger, pickup: pickup)
        XCTAssertTrue(started)
        let oldQuote = CheckoutQuote(scope: .wholeCheckout, context: initial.context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 2750))))
        let quoted = await pickup.setQuote(oldQuote, cap: nil)
        XCTAssertTrue(quoted)
        let oldCoffee = BasketLine(id: coffee, name: "Coffee", quantity: quantity(1), expectedCost: .exact(.init(minorUnits: 460)))
        let oldRice = BasketLine(id: UUID(), name: "Rice", quantity: quantity(2), expectedCost: .exact(.init(minorUnits: 330)))
        let deferrals = [oldCoffee,oldRice].map { DeferredPickupNeed(id: UUID(), sourceShopID: old.id, line: $0, status: "review") }
        let deferred = await pickup.change { $0.deferred = deferrals }
        XCTAssertTrue(deferred)
        let source = try XCTUnwrap(pickup.journey)
        let accepted = await pickup.startNextShop(accept: [deferrals[0].id], sourceID: old.id, sourceRevision: source.revision)
        XCTAssertTrue(accepted)
        let target = try XCTUnwrap(pickup.journey)
        let opened = await LedgerCheckoutAdapter.openNextShop(target, ledger: ledger)
        XCTAssertTrue(opened)
        let reviewed = try XCTUnwrap(ledger.workspace.priorStaples(for: target.id).first { $0.line.id == coffee })
        XCTAssertEqual(reviewed.approval.branch, "South market"); XCTAssertEqual(reviewed.approval.purpose, "After lunch")
        XCTAssertEqual(reviewed.line.checkedAt, prior)
        let current = try XCTUnwrap(ledger.shop?.openStapleMatches(named: "Coffee").first)
        let mark = HandledStapleLine(lineID: current.id, boughtBy: "Ana")
        let saved = await ledger.change(key: "bought-by-ana") { try $0.applyStaple(reviewed, choice: .alreadyHandled, quantity: nil, handledLine: mark, at: now) }
        XCTAssertTrue(saved)
        XCTAssertEqual(pickup.journey?.basket?.current.lines.map(\.name), ["Coffee"])
        let prices = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(ledger.shop), workspaceRevision: ledger.revision, previous: target)
        XCTAssertTrue(prices.lines.isEmpty)
        let applied = try await LedgerCheckoutAdapter.apply(prices, ledger: ledger, pickup: pickup)
        XCTAssertTrue(applied)
        let reopenedLedger = LedgerModel(databaseURL: ledgerURL), reopenedPickup = PickupModel(databaseURL: pickupURL)
        await reopenedLedger.open(); await reopenedPickup.load()
        XCTAssertEqual(reopenedLedger.workspace.shops.first, old)
        XCTAssertEqual(reopenedLedger.shop?.stapleReviews?.first?.handledLine, mark)
        XCTAssertEqual(reopenedLedger.shop?.handled.first?.handledBy, "Ana")
        XCTAssertEqual(reopenedLedger.workspace.priorStaples(for: target.id).map(\.line.id), [tea])
        let savedTrip = try XCTUnwrap(reopenedPickup.journeys.first { $0.id == target.id })
        XCTAssertEqual(savedTrip.basket?.current.lines.count, 0)
        XCTAssertNil(savedTrip.quote)
        XCTAssertEqual(savedTrip.deferred.map(\.id), [deferrals[1].id])
        XCTAssertEqual(savedTrip.deferred.first?.status, "review")
        XCTAssertEqual(reopenedPickup.journeys.first { $0.id == old.id }, source)
        XCTAssertEqual(reopenedLedger.shop?.basis.branch, "")
        XCTAssertNil(reopenedLedger.shop?.basis.slot)
        let enteredBasis = await reopenedLedger.editShop(key: "review-this-branch-and-slot", shopID: target.id) {
            try $0.updateBasis(.init(branch: "East market", slot: now, timeZoneIdentifier: "America/Chicago"))
        }
        XCTAssertTrue(enteredBasis)
        let selectedTea = try XCTUnwrap(reopenedLedger.workspace.priorStaples(for: target.id).first)
        let added = await reopenedLedger.change(key: "three-teas") {
            try $0.applyStaple(selectedTea, choice: .needed, quantity: self.quantity(3), at: now)
        }
        XCTAssertTrue(added)
        let newReview = try LedgerCheckoutAdapter.review(shop: XCTUnwrap(reopenedLedger.shop), workspaceRevision: reopenedLedger.revision, previous: savedTrip)
        XCTAssertEqual(newReview.lines.map(\.name), ["Tea"])
        XCTAssertEqual(newReview.lines.first?.quantity.amount, try Rational(3))
        guard case .unknown = try XCTUnwrap(newReview.lines.first?.expectedCost) else { return XCTFail("The new tea needs a fresh price") }
        let copied = try await LedgerCheckoutAdapter.apply(newReview, ledger: reopenedLedger, pickup: reopenedPickup)
        XCTAssertTrue(copied)
        XCTAssertNil(reopenedPickup.journey?.quote)
        let newQuote = CheckoutQuote(scope: .wholeCheckout, context: newReview.context, pricing: .inclusiveTotal(.exact(.init(minorUnits: 310))))
        let priced = await reopenedPickup.setQuote(newQuote, cap: nil)
        XCTAssertTrue(priced)
        XCTAssertEqual(reopenedPickup.journey?.quote, newQuote)
        XCTAssertEqual(reopenedPickup.journey?.deferred.map(\.id), [deferrals[1].id])
        XCTAssertEqual(reopenedPickup.journeys.first { $0.id == old.id }?.quote, oldQuote)
        let reopened = await reopenedLedger.editShop(key: "reopen-old-coffee", shopID: old.id) { try $0.reopen(lineID: coffee) }
        XCTAssertTrue(reopened)
        XCTAssertEqual(reopenedLedger.workspace.shops.first?.recentlyChecked.count, 0)
    }

    private func wrapShop() throws -> ShoppingLedger {
        var shop = ShoppingLedger(title: "Tuesday pickup", basis: basis())
        let line = try shop.addManualLine(name: "Wraps", quantity: quantity(12))
        let supply = try XCTUnwrap(shop.contributions(forLineID: line).first?.id)
        for (title, count) in [("Tacos", Int64(6)), ("Quesadillas", Int64(4))] {
            let occurrence = try shop.chooseMeal(MealTemplate(title: title, ingredients: [MealIngredient(name: "Wraps", quantity: quantity(count))]))
            let demand = try XCTUnwrap(shop.mealOccurrences.first { $0.id == occurrence }?.ingredientContributionIDs.first)
            try shop.linkContribution(contributionID: demand, within: supply, quantity: quantity(count))
        }
        try shop.addProtectedNeed(name: "Wraps", quantity: quantity(2), purpose: "Lunch", within: supply)
        return shop
    }

    func testTripDinnerOriginsResolveExactMergedContributionsAndHideRemovedMeals() throws {
        var shop = try wrapShop()
        let line = try XCTUnwrap(shop.lines.first { $0.name == "Wraps" && !$0.isTrashed })
        let before = shop
        let origins = TripDinnerOrigin.origins(in: shop, lineID: line.id)
        XCTAssertEqual(origins.map(\.meal.title), ["Tacos", "Quesadillas"])
        XCTAssertEqual(origins.map { $0.ingredients.map(\.id) }, origins.map(\.meal.ingredientContributionIDs))
        XCTAssertEqual(origins.compactMap { $0.ingredients.first?.quantity?.amount }, [try Rational(6), try Rational(4)])
        XCTAssertEqual(shop, before)
        let unrelated = try shop.addManualLine(name: "Wraps", quantity: nil)
        XCTAssertTrue(TripDinnerOrigin.origins(in: shop, lineID: unrelated).isEmpty)
        let first = try XCTUnwrap(origins.first)
        try shop.setMealHidden(occurrenceID: first.id, hidden: true)
        XCTAssertEqual(TripDinnerOrigin.origins(in: shop, lineID: line.id).map(\.id), Array(origins.dropFirst()).map(\.id))
        try shop.removeMeal(occurrenceID: try XCTUnwrap(origins.last).id)
        XCTAssertTrue(TripDinnerOrigin.origins(in: shop, lineID: line.id).isEmpty)
    }

    @MainActor func testCheckoutMealProvenanceDistinguishesSameNamedOccurrencesAndSurvivesLegacyAndSQLiteRoundTrips() async throws {
        var shop = ShoppingLedger(basis: basis())
        let lunch = ServingGroup(name: "Lunch", servings: try Rational(2), isProtected: true)
        let recipe = MealTemplate(title: "Soup", servings: try Rational(6),
            ingredients: [MealIngredient(name: "Soup portions", quantity: quantity(6))], servingGroups: [lunch])
        let first = try shop.chooseMeal(recipe)
        let second = try shop.chooseMeal(recipe)
        XCTAssertNotEqual(first, second)
        let review = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        XCTAssertEqual(review.details.count, 4)
        for occurrenceID in [first, second] {
            let occurrence = try XCTUnwrap(shop.mealOccurrences.first { $0.id == occurrenceID })
            let details = review.details.filter { $0.sourceOccurrenceID == occurrenceID }
            XCTAssertEqual(details.count, 2)
            XCTAssertEqual(Set(details.compactMap(\.sourceContributionID)), Set(occurrence.ingredientContributionIDs))
            XCTAssertTrue(details.allSatisfy { $0.sourceLedgerRevisionID == shop.revisionID })
            for detail in details {
                let need = try XCTUnwrap(review.needs.first { $0.id == detail.id })
                if need.priority == .protected {
                    XCTAssertEqual(detail.sourceGroupID, lunch.id)
                    XCTAssertEqual(need.amount.amount, try Rational(2))
                } else {
                    XCTAssertNil(detail.sourceGroupID)
                    XCTAssertEqual(need.amount.amount, try Rational(4))
                }
            }
        }
        let encoded = try JSONEncoder().encode(review.details)
        XCTAssertEqual(try JSONDecoder().decode([PickupNeedDetail].self, from: encoded), review.details)
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        let legacyObjects = objects.map { object -> [String: Any] in
            var old = object
            for key in ["sourceOccurrenceID", "sourceGroupID", "sourceLedgerRevisionID"] { old.removeValue(forKey: key) }
            return old
        }
        let legacy = try JSONDecoder().decode([PickupNeedDetail].self, from: JSONSerialization.data(withJSONObject: legacyObjects))
        var expectedLegacy = review.details
        for index in expectedLegacy.indices {
            expectedLegacy[index].sourceOccurrenceID = nil
            expectedLegacy[index].sourceGroupID = nil
            expectedLegacy[index].sourceLedgerRevisionID = nil
        }
        XCTAssertEqual(legacy, expectedLegacy, "Old details remain intact without inventing occurrence/group provenance")
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("pickup.sqlite")
        let pickup = PickupModel(databaseURL: url)
        let started = await pickup.start(from: review.lines, shopID: shop.id, context: review.context,
            plannedNeeds: review.needs, ledgerBasis: shop.basis, ledgerSourceRevisionID: shop.revisionID,
            needDetails: review.details)
        XCTAssertTrue(started)
        let stored = try XCTUnwrap(pickup.journey)
        let reopened = PickupModel(databaseURL: url)
        await reopened.load()
        XCTAssertEqual(reopened.journey, stored)
        XCTAssertEqual(reopened.journey?.needDetails, review.details)
        let partial = await reopened.change { $0.needDetails[0].sourceOccurrenceID = nil }
        XCTAssertFalse(partial, "A partially populated new provenance tuple is not a valid saved snapshot")
        XCTAssertEqual(reopened.journey, stored)
    }

    private func basis() -> ShopBasis {
        ShopBasis(branch: "Main branch", mode: .pickup, slot: Date(timeIntervalSince1970: 1_800_000_000), timeZoneIdentifier: "America/New_York", cap: Money(minorUnits: 3800))
    }
    private func quantity(_ count: Int64) -> Quantity { Quantity(amount: try! Rational(count), unit: .count, originalLiteral: String(count)) }
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}

extension LedgerCheckoutAdapterTests {
    func testReducedRequestKeepsThreePickedPeppersAndTwoDinnerPeppersWithoutReusingTheTwoPackPrice() throws {
        var shop = ShoppingLedger(title: "Dinner pickup", basis: basis())
        let pack = CaptureImportLine(originalText: "2-pack peppers", name: "Peppers", packCount: 1, amountPerPack: quantity(2))
        try shop.commitImport(shop.stageCaptureImport(id: UUID(), originalText: pack.originalText, source: .typed, lines: [pack]))
        let supply = try XCTUnwrap(shop.contributions.first)
        let dinner = try shop.chooseMeal(.init(title: "Stuffed peppers", ingredients: [.init(name: "Peppers", quantity: quantity(2))]))
        let mealSource = try XCTUnwrap(shop.mealOccurrences.first { $0.id == dinner }?.ingredientContributionIDs.first)
        try shop.linkContribution(contributionID: mealSource, within: supply.id, quantity: quantity(2))

        let original = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        let two = try XCTUnwrap(original.lines.first)
        XCTAssertEqual(two.packages, [.init(count: 1, amountPerPack: try Rational(2), unit: .count)])
        let priced = BasketLine(id: two.id, name: two.name, quantity: two.quantity, expectedCost: .exact(.init(minorUnits: 400)),
                                packages: try XCTUnwrap(two.packages))
        var prior = PickupJourney(id: shop.id, savedAt: Date())
        prior.ledgerBasis = shop.basis
        prior.basket = try BasketPlan(id: shop.id, revisionID: UUID(), lines: [priced], createdAt: Date())

        try shop.updateContribution(contributionID: supply.id, quantity: quantity(3), notes: "")
        try shop.setChecked(lineID: supply.lineID, checked: true)
        try shop.updateContribution(contributionID: supply.id, quantity: quantity(2), notes: "")
        XCTAssertTrue(try XCTUnwrap(shop.lines.first { $0.id == supply.lineID }).isChecked)
        XCTAssertEqual(try shop.pickedQuantity(forLineID: supply.lineID)?.amount, try Rational(3))

        let reviewed = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 4, previous: prior)
        XCTAssertEqual(reviewed.lines.count, 1)
        let purchased = try XCTUnwrap(reviewed.lines.first)
        XCTAssertEqual(purchased.quantity.amount, try Rational(3))
        XCTAssertNil(purchased.packages, "Three peppers cannot be described as whole two-packs")
        guard case .unknown = purchased.expectedCost else { return XCTFail("The previous $4 price covered two peppers") }
        XCTAssertEqual(reviewed.needs, original.needs)
        XCTAssertEqual(reviewed.needs.map(\.amount.amount), [try Rational(2)])
        XCTAssertEqual(reviewed.details.first?.sourceOccurrenceID, dinner)
    }

    func testCurrentPackPriceMustDescribeTheObservedPurchaseWhileAnUnpickedRequestCanRoundUp() throws {
        var shop = ShoppingLedger(basis: basis())
        let id = try shop.addManualLine(name: "Peppers", quantity: quantity(2))
        let workspace = UUID()
        func review(_ source: ShoppingLedger, choosing offerID: String) throws -> LedgerCheckoutReview {
            let requirement = try LedgerPackRequirement.review(shop: source, lineID: id)
            let request = ComparisonRequest(itemName: requirement.name, needed: requirement.quantity, protectedAmount: requirement.protectedQuantity,
                offerA: PackOffer(id: "pair", label: "Two peppers", usableQuantity: quantity(2), price: .init(minorUnits: 400)),
                offerB: PackOffer(id: "trio", label: "Three peppers", usableQuantity: quantity(3), price: .init(minorUnits: 550)))
            let selection = try LedgerPackSelection(workspaceID: workspace, shop: source, lineID: id, request: request,
                                                    selectedOfferID: offerID, at: Date(), source: "Shelf label")
            return try LedgerCheckoutAdapter.review(shop: source, workspaceRevision: 1, previous: nil, packSelections: [selection], workspaceID: workspace)
        }
        let planned = try review(shop, choosing: "trio")
        XCTAssertEqual(planned.lines.first?.quantity.amount, try Rational(3))
        XCTAssertEqual(planned.lines.first?.expectedCost, .exact(.init(minorUnits: 550)))
        let contribution = try XCTUnwrap(shop.contributions(forLineID: id).first)
        try shop.updateContribution(contributionID: contribution.id, quantity: quantity(3), notes: "")
        try shop.pickPart(lineID: id, amount: Rational(3), expectedRevision: shop.revisionID)
        try shop.updateContribution(contributionID: contribution.id, quantity: quantity(2), notes: "")

        let matched = try review(shop, choosing: "trio")
        XCTAssertEqual(matched.lines.first?.quantity.amount, try Rational(3))
        XCTAssertEqual(matched.lines.first?.packages, [.init(count: 1, amountPerPack: try Rational(3), unit: .count)])
        XCTAssertEqual(matched.lines.first?.expectedCost, .exact(.init(minorUnits: 550)))
        XCTAssertEqual(matched.packSelections.count, 1)
        XCTAssertEqual(matched.needs.map(\.amount.amount), [try Rational(2)])
        let retained = try XCTUnwrap(matched.packSelections.first)
        let basketLine = try XCTUnwrap(matched.lines.first)
        XCTAssertEqual(basketLine.quantity, try shop.pickedQuantity(forLineID: id))
        XCTAssertTrue(retained.matchesAppliedPurchase(basketLine, shop: shop), "Retained evidence must recognize the recorded pick with its original wording")

        let mismatch = try review(shop, choosing: "pair")
        XCTAssertEqual(mismatch.lines.first?.quantity.amount, try Rational(3))
        XCTAssertNil(mismatch.lines.first?.packages)
        XCTAssertTrue(mismatch.packSelections.isEmpty)
        XCTAssertEqual(mismatch.unreviewedPackLineIDs, [id])
        guard case .unknown = try XCTUnwrap(mismatch.lines.first).expectedCost else { return XCTFail("The two-pack price cannot cover three peppers") }
    }

    func testPartialMeasuredPickOmitsMixedPackagingWhileFullPickKeepsBothRecordedSizes() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "2 × 15 oz beans"))
        let id = try XCTUnwrap(shop.lines.first?.id)
        let second = try shop.stageImport(text: "1 × 8 oz beans")
        try shop.commitImport(second, decisions: [try XCTUnwrap(second.lines.first?.id): .addToLine(id)])
        let planned = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 1, previous: nil)
        let packages = try XCTUnwrap(planned.lines.first?.packages)
        XCTAssertEqual(packages.count, 2)
        try shop.pickPart(lineID: id, amount: Rational(19), expectedRevision: shop.revisionID)
        let partial = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 2, previous: nil)
        XCTAssertEqual(partial.lines.first?.quantity.amount, try Rational(19))
        XCTAssertEqual(partial.lines.first?.quantity.unit, .ounce)
        XCTAssertNil(partial.lines.first?.packages)
        try shop.pickPart(lineID: id, amount: Rational(19), expectedRevision: shop.revisionID)
        let full = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 3, previous: nil)
        XCTAssertEqual(full.lines.first?.quantity.amount, try Rational(38))
        XCTAssertEqual(full.lines.first?.packages, packages)
        XCTAssertEqual(full.needs, planned.needs)
    }

    func testReopenedPickKeepsHistoricalPacksAndLegacyPickNeverAcquiresTodaysPackSize() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "2 × 8 oz beans"))
        let originalSource = try XCTUnwrap(shop.contributions.first)
        let id = originalSource.lineID
        let small = try shop.stageImport(text: "1 × 4 oz beans")
        try shop.commitImport(small, decisions: [try XCTUnwrap(small.lines.first?.id): .addToLine(id)])
        let pickedPacks = try XCTUnwrap(shop.itemPackages[id])
        try shop.setChecked(lineID: id, checked: true)
        try shop.removeContribution(contributionID: originalSource.id)
        XCTAssertEqual(try shop.quantity(forLineID: id)?.amount, try Rational(4))

        let encoded = try JSONEncoder().encode(shop)
        let reopened = try JSONDecoder().decode(ShoppingLedger.self, from: encoded)
        let saved = try LedgerCheckoutAdapter.review(shop: reopened, workspaceRevision: 4, previous: nil)
        XCTAssertEqual(saved.lines.first?.quantity.amount, try Rational(20))
        XCTAssertEqual(saved.lines.first?.packages, pickedPacks)
        XCTAssertEqual(saved.needs.map(\.amount.amount), [try Rational(4)])

        let workspace = UUID()
        let demand = try LedgerPackRequirement.review(shop: reopened, lineID: id)
        let offeredSize = Quantity(amount: try Rational(20), unit: .ounce, originalLiteral: "20 oz")
        let request = ComparisonRequest(itemName: demand.name, needed: demand.quantity, protectedAmount: demand.protectedQuantity,
            offerA: PackOffer(id: "large", label: "One 20 oz tin", usableQuantity: offeredSize, price: .init(minorUnits: 600)),
            offerB: PackOffer(id: "small", label: "One 4 oz tin", usableQuantity: demand.quantity, price: .init(minorUnits: 150)))
        let large = try LedgerPackSelection(workspaceID: workspace, shop: reopened, lineID: id, request: request,
                                            selectedOfferID: "large", at: Date(), source: "Shelf label")
        XCTAssertEqual(large.purchasedQuantity?.amount, saved.lines.first?.quantity.amount)
        let competing = try LedgerCheckoutAdapter.review(shop: reopened, workspaceRevision: 4, previous: nil, packSelections: [large], workspaceID: workspace)
        XCTAssertEqual(competing.lines, saved.lines, "A single 20 oz tin has the same weight but different packaging and price")
        XCTAssertEqual(competing.unreviewedPackLineIDs, [id])

        let legacyShop = try reopeningWithoutSavedPickPackages(encoded, lineID: id)
        let legacy = try LedgerCheckoutAdapter.review(shop: legacyShop, workspaceRevision: 4, previous: nil)
        XCTAssertEqual(legacy.lines.first?.quantity.amount, try Rational(20))
        XCTAssertEqual(legacy.needs, saved.needs)
        XCTAssertNil(legacy.lines.first?.packages, "A remaining four-ounce request cannot prove which packages made up the twenty ounces already picked")
    }

    func testFinishingAnEditedPickKeepsBothPackageSizesAndUndoRestoresTheFirstPick() throws {
        var shop = ShoppingLedger()
        try shop.commitImport(shop.stageImport(text: "2 × 8 oz beans"))
        let original = try XCTUnwrap(shop.contributions.first)
        let id = original.lineID
        let eight = try Rational(8), four = try Rational(4)
        let firstPack = BasketPackage(count: 1, amountPerPack: eight, unit: .ounce)
        let workspace = UUID()
        func priceWithShelfOffer(_ ledger: ShoppingLedger, offer: String) throws -> LedgerCheckoutReview {
            let demand = try LedgerPackRequirement.review(shop: ledger, lineID: id)
            let small = Quantity(amount: four, unit: .ounce, originalLiteral: "4 oz")
            let large = Quantity(amount: eight, unit: .ounce, originalLiteral: "8 oz")
            let request = ComparisonRequest(itemName: demand.name, needed: demand.quantity, protectedAmount: demand.protectedQuantity,
                offerA: PackOffer(id: "small", label: "4 oz tin", usableQuantity: small, price: .init(minorUnits: 150)),
                offerB: PackOffer(id: "large", label: "8 oz tin", usableQuantity: large, price: .init(minorUnits: 250)))
            let selection = try LedgerPackSelection(workspaceID: workspace, shop: ledger, lineID: id, request: request,
                                                    selectedOfferID: offer, at: Date(), source: "Shelf label")
            return try LedgerCheckoutAdapter.review(shop: ledger, workspaceRevision: 5, previous: nil,
                                                    packSelections: [selection], workspaceID: workspace)
        }
        var samePacks = shop
        try samePacks.setChecked(lineID: id, checked: true)
        let exact = try priceWithShelfOffer(samePacks, offer: "large")
        XCTAssertEqual(exact.lines.first?.packages, [.init(count: 2, amountPerPack: eight, unit: .ounce)])
        XCTAssertEqual(exact.lines.first?.expectedCost, .exact(.init(minorUnits: 500)))
        XCTAssertTrue(exact.unreviewedPackLineIDs.isEmpty)

        try shop.pickPart(lineID: id, amount: eight, expectedRevision: shop.revisionID)
        let newLabel = try shop.stageImport(text: "4 × 4 oz beans")
        try shop.commitImport(newLabel, decisions: [try XCTUnwrap(newLabel.lines.first?.id): .addToLine(id)])
        try shop.removeContribution(contributionID: original.id)
        let remaining = try XCTUnwrap(shop.outstandingQuantity(forLineID: id))
        XCTAssertEqual(remaining.amount, eight)
        let before = try LedgerCheckoutAdapter.review(shop: shop, workspaceRevision: 4, previous: nil)
        XCTAssertEqual(before.lines.first?.packages, [firstPack])
        let legacyShop = try reopeningWithoutSavedPickPackages(JSONEncoder().encode(shop), lineID: id)
        let legacy = try LedgerCheckoutAdapter.review(shop: legacyShop, workspaceRevision: 4, previous: nil)
        XCTAssertEqual(legacy.lines.first?.quantity.amount, eight)
        XCTAssertEqual(legacy.needs.map(\.amount.amount), [try Rational(16)])
        XCTAssertNil(legacy.lines.first?.packages, "Today's four-ounce label cannot establish which tins an older eight-ounce pick contained")

        for checkAll in [false, true] {
            var completed = shop
            if checkAll { try completed.setChecked(lineID: id, checked: true) }
            else { try completed.pickPart(lineID: id, amount: remaining.amount, expectedRevision: completed.revisionID) }
            var reopened = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(completed))
            let review = try priceWithShelfOffer(reopened, offer: "small")
            let purchase = try XCTUnwrap(review.lines.first)
            XCTAssertEqual(purchase.quantity.amount, try Rational(16))
            XCTAssertEqual(purchase.packages, [firstPack, BasketPackage(count: 2, amountPerPack: four, unit: .ounce)])
            XCTAssertEqual(review.unreviewedPackLineIDs, [id])
            guard case .unknown = purchase.expectedCost else { return XCTFail("The $6.00 price applies to four small tins") }

            try reopened.undoInStore(lineID: id, expectedRevision: reopened.revisionID)
            let undone = try LedgerCheckoutAdapter.review(shop: reopened, workspaceRevision: 6, previous: nil)
            XCTAssertEqual(undone.lines, before.lines)
            XCTAssertEqual(try reopened.outstandingQuantity(forLineID: id), remaining)
        }
    }

    private func reopeningWithoutSavedPickPackages(_ encoded: Data, lineID: UUID) throws -> ShoppingLedger {
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var lines = try XCTUnwrap(document["lines"] as? [[String: Any]])
        let index = try XCTUnwrap(lines.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == lineID })
        var pick = try XCTUnwrap(lines[index]["tripPick"] as? [String: Any])
        XCTAssertNotNil(pick.removeValue(forKey: "packages"))
        pick.removeValue(forKey: "packageBasis")
        lines[index]["tripPick"] = pick
        document["lines"] = lines
        return try JSONDecoder().decode(ShoppingLedger.self, from: JSONSerialization.data(withJSONObject: document))
    }
}
