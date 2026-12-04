import XCTest
@testable import CoreDomain

final class DinnerGroceryWithdrawalTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let workspaceID = UUID()

    private func access(_ shop: ShoppingLedger, actor: String = "adult", scope: UUID? = nil) -> DinnerAccessContext {
        .init(scope: .local(workspaceID: scope ?? workspaceID), actorID: actor, shopID: shop.id,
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
        _ = try data.shops[0].addManualLine(name: "Milk", quantity: nil)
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

    func testPickupEditAndChangedScopeProtectAllSources() throws {
        let (data, review, line) = try fixture()
        let shop = data.shops[0]
        let source = try XCTUnwrap(review.receipt.changes.first?.contributionID)
        for context in [access(shop, actor: "other"), access(shop, scope: UUID()), access(ShoppingLedger())] {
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
