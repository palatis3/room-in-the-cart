import XCTest
@testable import CoreDomain

final class DinnerGroceryWithdrawalTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let workspaceID = UUID()

    private func access(_ shop: ShoppingLedger, actor: String = "adult", scope: UUID? = nil, owner: String? = String(repeating: "a", count: 64)) -> DinnerAccessContext {
        .init(scope: .local(workspaceID: scope ?? workspaceID), actorID: actor, receiptOwner: owner, shopID: shop.id,
              assignedShopperID: actor, canPlan: true, canReadBudget: false, hasPaidTools: false,
              roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(30))
    }

    private func fixture() throws -> (LedgerWorkspace, SavedDinnerReview, UUID) {
        let eighth = Quantity(amount: try Rational(1, 8), unit: .cup, originalLiteral: "1/8 cup")
        let quarter = Quantity(amount: try Rational(1, 4), unit: .cup, originalLiteral: "1/4 cup")
        let friday = MealIngredient(name: "Sauce", quantity: eighth)
        let thursday = MealIngredient(name: "Sauce", quantity: quarter)
        let recipe = MealTemplate(title: "Thursday pasta", ingredients: [thursday])
        var shop = ShoppingLedger(title: "Weekly shop")
        _ = try shop.chooseMeal(MealTemplate(title: "Friday beans", ingredients: [friday]))
        let sauce = try XCTUnwrap(shop.lines.first?.id)
        _ = try shop.addManualLine(name: "Lime", quantity: nil)
        var data = LedgerWorkspace(shops: [shop], mealTemplates: [recipe], selectedShopID: shop.id)
        let initial = data
        let review = try SavedDinnerReview(recipe: recipe, action: .groceries([thursday.id]),
                                            workspace: data, access: access(shop), phase: .draft, at: now)
        XCTAssertEqual(data, initial)
        XCTAssertEqual(review.receipt.changes.first?.before?.amount, eighth.amount)
        XCTAssertEqual(review.receipt.changes.first?.before?.unit, eighth.unit)
        XCTAssertEqual(review.receipt.changes.first?.after?.amount, try Rational(3, 8))
        try review.apply(to: &data, access: access(shop), phase: .draft, at: now)
        return (data, review, sauce)
    }

    func testUndoRestoresOnlyThisAdditionAndKeepsPriorDemandOnReplay() throws {
        var (data, review, sauce) = try fixture()
        let original = data.shops[0]
        let context = access(original)
        try review.apply(to: &data, access: context, phase: .draft, at: now)
        XCTAssertEqual(data.shops[0], original)
        let milk = try XCTUnwrap(QuickGrocery.stage("Milk", in: data.shops[0]))
        try data.shops[0].commitImport(milk)
        XCTAssertEqual(data.shops[0].revisions.last?.operation, "commitImport")
        let revision = data.shops[0].revisionID
        XCTAssertThrowsError(try data.shops[0].withdrawDinnerAddition(receiptID: review.id, expectedRevision: original.revisionID,
                                                                      access: context, phase: .draft, at: now))
        try data.shops[0].withdrawDinnerAddition(receiptID: review.id, expectedRevision: revision, access: context, phase: .draft, at: now)
        let reopened = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONEncoder().encode(data))
        try reopened.validate()
        data = reopened
        XCTAssertEqual(try data.shops[0].quantity(forLineID: sauce)?.amount, try Rational(1, 8))
        XCTAssertEqual(data.shops[0].lines.filter { !$0.isTrashed }.map(\.name), ["Sauce", "Lime", "Milk"])
        XCTAssertEqual(try data.shops[0].dinnerAdditionStatus(receiptID: review.id, access: context, phase: .draft, at: now), .withdrawn)
        try data.shops[0].withdrawDinnerAddition(receiptID: review.id, expectedRevision: revision, access: context, phase: .draft, at: now)
        try review.apply(to: &data, access: context, phase: .draft, at: now)
        XCTAssertEqual(data, reopened)
    }

    func testImportIntoSharedSauceRowRequiresNewReviewButSeparateRowDoesNot() throws {
        let (data, review, line) = try fixture()
        let original = data.shops[0]
        let context = access(original)
        let preview = try original.stageImport(text: "1/4 cup Sauce", source: .typed)
        let row = try XCTUnwrap(preview.lines.first)
        for resolution: ImportResolution in [.addToLine(line), .mergeDuplicate(line), .addNew] {
            var copy = original
            try copy.commitImport(preview, decisions: [row.id: resolution], at: now)
            copy = try JSONDecoder().decode(ShoppingLedger.self, from: JSONEncoder().encode(copy))
            let revision = copy.revisionID
            let expected: ShoppingLedger.DinnerAdditionStatus = resolution == .addNew ? .available : .changed
            XCTAssertEqual(try copy.dinnerAdditionStatus(receiptID: review.id, access: context, phase: .draft, at: now), expected)
            if expected == .available {
                try copy.withdrawDinnerAddition(receiptID: review.id, expectedRevision: revision, access: context, phase: .draft, at: now)
                XCTAssertEqual(try copy.quantity(forLineID: row.proposedLineID)?.amount, try Rational(1, 4))
                XCTAssertEqual(try copy.quantity(forLineID: line)?.amount, try Rational(1, 8))
            } else {
                let unchanged = copy
                XCTAssertThrowsError(try copy.withdrawDinnerAddition(receiptID: review.id, expectedRevision: revision,
                                                                     access: context, phase: .draft, at: now))
                XCTAssertEqual(copy, unchanged)
            }
        }
    }

    func testRecipeOriginRequiresTheSameContributionAdultAndWorkspace() throws {
        let (workspace, review, _) = try fixture()
        let shop = workspace.shops[0], context = access(shop)
        let source = try XCTUnwrap(shop.contributions.first { $0.id == review.receipt.changes[0].contributionID })
        let lime = try XCTUnwrap(shop.contributions.first { $0.productName == "Lime" })
        XCTAssertEqual(shop.recipeAdditionReceipt(for: source, workspaceID: workspaceID,
            actor: context.actorID, owner: context.receiptOwner)?.id, review.id)
        XCTAssertNil(shop.recipeAdditionReceipt(for: lime, workspaceID: workspaceID, actor: context.actorID, owner: context.receiptOwner))
        XCTAssertNil(shop.recipeAdditionReceipt(for: source, workspaceID: UUID(), actor: context.actorID, owner: context.receiptOwner))
        XCTAssertNil(shop.recipeAdditionReceipt(for: source, workspaceID: workspaceID, actor: "other", owner: context.receiptOwner))
        XCTAssertNil(shop.recipeAdditionReceipt(for: source, workspaceID: workspaceID, actor: context.actorID, owner: nil))
    }

    func testUnboundLegacyReceiptKeepsLedgerButCannotAuthorizeDetailOrUndo() throws {
        let (data, review, line) = try fixture()
        let shop = data.shops[0], context = access(shop)
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as? [String: Any])
        var shops = try XCTUnwrap(archive["shops"] as? [[String: Any]])
        var revisions = try XCTUnwrap(shops[0]["revisions"] as? [[String: Any]])
        let i = try XCTUnwrap(revisions.indices.last)
        var receipt = try XCTUnwrap(revisions[i]["savedDinnerReceipt"] as? [String: Any])
        receipt.removeValue(forKey: "owner")
        revisions[i]["savedDinnerReceipt"] = receipt
        shops[0]["revisions"] = revisions
        archive["shops"] = shops
        let legacy = try JSONDecoder().decode(LedgerWorkspace.self, from: JSONSerialization.data(withJSONObject: archive))
        try legacy.validate()
        for owner in [context.receiptOwner, nil] {
            let legacyShop = legacy.shops[0]
            XCTAssertNil(legacy.dinnerGroceryDetail(shopID: shop.id, receiptID: review.id,
                ingredientID: review.ingredients[0].id, workspaceID: workspaceID, actor: context.actorID, owner: owner))
            let source = try XCTUnwrap(legacyShop.contributions.first { $0.id == review.receipt.changes[0].contributionID })
            XCTAssertNil(legacyShop.recipeAdditionReceipt(for: source, workspaceID: workspaceID, actor: context.actorID, owner: owner))
            var copy = legacyShop
            XCTAssertThrowsError(try copy.withdrawDinnerAddition(receiptID: review.id, expectedRevision: legacyShop.revisionID,
                access: access(shop, owner: owner), phase: .draft, at: now))
            XCTAssertEqual(copy, legacyShop)
        }
        XCTAssertEqual(try legacy.shops[0].quantity(forLineID: line)?.amount, try Rational(3, 8))
    }

    func testPickupEditAndChangedScopeProtectAllSources() throws {
        let (data, review, line) = try fixture()
        let shop = data.shops[0]
        let source = try XCTUnwrap(review.receipt.changes.first?.contributionID)
        for context in [access(shop, actor: "other"), access(shop, scope: UUID()), access(ShoppingLedger()),
                        access(shop, owner: String(repeating: "b", count: 64)), access(shop, owner: nil)] {
            var copy = shop
            XCTAssertThrowsError(try copy.withdrawDinnerAddition(receiptID: review.id, expectedRevision: shop.revisionID,
                                                                 access: context, phase: .draft, at: now))
            XCTAssertEqual(copy, shop)
        }
        var edited = shop
        try edited.updateContribution(contributionID: source, quantity: review.receipt.changes[0].added, notes: "Changed")
        var picked = shop
        try picked.pickPart(lineID: line, amount: Rational(1, 8), expectedRevision: shop.revisionID)
        for (baseline, status) in [(edited, ShoppingLedger.DinnerAdditionStatus.changed), (picked, .pickedUp)] {
            var copy = baseline
            XCTAssertEqual(try copy.dinnerAdditionStatus(receiptID: review.id, access: access(shop), phase: .draft, at: now), status)
            XCTAssertThrowsError(try copy.withdrawDinnerAddition(receiptID: review.id, expectedRevision: baseline.revisionID,
                                                                 access: access(shop), phase: .draft, at: now))
            XCTAssertEqual(copy, baseline)
        }
    }
}
