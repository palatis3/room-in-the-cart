import CoreDomain
import XCTest
@testable import RoomInTheCart

final class BakeryBatchTests: XCTestCase {
    private func example() throws -> BakeryBatch {
        let amount = Quantity(amount: try Rational(100), unit: .gram, originalLiteral: "100 g")
        let recipe = MealTemplate(title: "Secret recipe", servings: try Rational(18), ingredients: [
            MealIngredient(name: "Flour", quantity: amount, notes: "family note"),
            MealIngredient(name: "Sugar", quantity: amount)
        ])
        var batch = BakeryBatch(recipe: recipe, currency: .mxn)
        batch.pieces = "3"
        batch.confirmed = true
        for index in batch.ingredients.indices {
            batch.ingredients[index].byPack = true
            batch.ingredients[index].packSize = "300"
            batch.ingredients[index].price = "1,00"
        }
        batch.individualPacks = true
        batch.packaging = "0.05"
        batch.askingPrice = "10"
        batch.product = "Conchas"
        return batch
    }

    func testProratesBeforeRoundingAndUsesSellablePiecesInsteadOfServings() throws {
        var batch = try example()
        let cost = try batch.costs()
        XCTAssertEqual(batch.usedCost(batch.ingredients[0])?.minorUnits, 33)
        XCTAssertEqual(cost.ingredients, Money(minorUnits: 67, currency: .mxn))
        XCTAssertEqual(cost.packaging.minorUnits, 15)
        XCTAssertEqual(cost.batch.minorUnits, 82)
        XCTAssertEqual(cost.average.minorUnits, 27)
        XCTAssertEqual(batch.sale()?.total.minorUnits, 3000)
        batch.pieces = "2"
        XCTAssertFalse(batch.confirmed)
        XCTAssertNil(batch.quote())
        batch.confirmed = true
        XCTAssertEqual(try batch.costs().packaging.minorUnits, 10)
        batch.individualPacks = false
        XCTAssertThrowsError(try batch.costs())
        batch.packaging = "0.05"
        XCTAssertEqual(try batch.costs().packaging.minorUnits, 5)
    }

    func testUnknownCostsInvalidYieldAndFractionalPricesCannotBecomeQuotes() throws {
        for invalid in ["", "0", "1.5", "-7", "9e2"] {
            var batch = try example()
            batch.pieces = invalid
            batch.confirmed = true
            XCTAssertNil(batch.quote())
        }
        for invalid in ["", "-1", "1.005", "1,000", "oops"] {
            var batch = try example()
            batch.ingredients[0].price = invalid
            XCTAssertThrowsError(try batch.costs())
            XCTAssertNil(batch.quote())
        }
        var batch = try example()
        batch.ingredients[0].packSize = "0"
        XCTAssertNil(batch.quote())
        batch.ingredients[0].byPack = false
        XCTAssertTrue(batch.ingredients[0].price.isEmpty)
        batch.ingredients[0].price = "0"
        XCTAssertNotNil(batch.quote())
        batch.pieces = String(Int64.max)
        batch.confirmed = true
        XCTAssertThrowsError(try batch.costs())
        XCTAssertNil(batch.sale())
    }

    func testCurrencySwitchClearsPricesAndApprovalWithoutConverting() throws {
        var batch = try example()
        let preview = try XCTUnwrap(batch.quote())
        batch.changeCurrency(.usd)
        XCTAssertFalse(batch.hasPrices)
        XCTAssertNil(batch.approvedQuote(preview))
        XCTAssertEqual(batch.ingredients[0].packSize, "300")
        XCTAssertThrowsError(try batch.costs())
        batch.ingredients[0].price = "3"
        batch.ingredients[1].price = "6"
        batch.packaging = "0"
        batch.askingPrice = "2.50"
        XCTAssertEqual(try batch.costs().batch, Money(minorUnits: 300, currency: .usd))
        XCTAssertEqual(batch.quote()?.total, Money(minorUnits: 750, currency: .usd))
        XCTAssertNil(batch.approvedQuote(preview))
    }

    func testOneHundredGramsFromFiveDollarKiloRequiresUnambiguousPackSize() throws {
        let flour = Quantity(amount: try Rational(100), unit: .gram, originalLiteral: "100 g")
        let recipe = MealTemplate(title: "Bread", ingredients: [MealIngredient(name: "Flour", quantity: flour)])
        var batch = BakeryBatch(recipe: recipe, currency: .usd)
        batch.pieces = "1"
        batch.confirmed = true
        batch.packaging = "0"
        batch.product = "Roll"
        batch.askingPrice = "2.00"
        batch.ingredients[0].byPack = true
        batch.ingredients[0].price = "5.00"
        for ambiguous in ["1,000", "1.000", "1,250", "12.345", "1,000.00", "1 000"] {
            batch.ingredients[0].packSize = ambiguous
            XCTAssertNil(batch.ingredients[0].usablePackSize)
            XCTAssertThrowsError(try batch.costs())
            XCTAssertNil(batch.quote())
        }
        batch.ingredients[0].packSize = "0,125"
        XCTAssertEqual(batch.ingredients[0].usablePackSize, try Rational(1, 8))
        batch.ingredients[0].packSize = "1000"
        XCTAssertEqual(try batch.costs().ingredients, Money(minorUnits: 50, currency: .usd))
        XCTAssertNotNil(batch.quote())
    }

    func testNamedOrUnknownCountsRequireDirectUsedCostEvenWithAPlainEditedAmount() throws {
        let cases: [(String, String?, String?)] = [
            ("2 bunches", nil, "2 bunches"),
            ("2 manojos", nil, "2 manojos"),
            ("2", "2 bunches of cilantro", "2 bunches"),
            ("2 scoops", nil, nil),
            ("2", "2 scoops", nil)
        ]
        for (literal, original, expectedLabel) in cases {
            let amount = Quantity(amount: try Rational(2), unit: .count, originalLiteral: literal)
            var row = BakeryBatch.Ingredient(MealIngredient(name: "Cilantro", quantity: amount, originalWording: original))
            XCTAssertNil(row.packQuantity)
            XCTAssertEqual(row.namedCountLabel, expectedLabel)
            row.byPack = true
            row.price = "5"
            row.packSize = "10"
            XCTAssertThrowsError(try row.cost())
            row.byPack = false
            row.price = "1.75"
            XCTAssertEqual(try row.cost(), try Rational(175))
        }
        let eggs = Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2 eggs")
        var plain = BakeryBatch.Ingredient(MealIngredient(name: "Eggs", quantity: eggs))
        XCTAssertEqual(plain.packQuantity, eggs)
        plain.byPack = true
        plain.price = "3"
        plain.packSize = "12"
        XCTAssertEqual(try plain.cost(), try Rational(50))
    }

    func testBuyerCopyExcludesAllSourcesAndNeedsCurrentApproval() throws {
        var batch = try example()
        let preview = try XCTUnwrap(batch.quote())
        let text = try XCTUnwrap(batch.approvedQuote(preview)).text
        XCTAssertTrue(text.contains("Conchas"))
        XCTAssertTrue(text.contains("MXN"))
        XCTAssertEqual(text.split(separator: "\n").count, 4)
        for item in ["Secret recipe", "family note", "Flour", "Sugar", batch.ingredients[0].id.uuidString] {
            XCTAssertFalse(text.contains(item))
        }
        batch.askingPrice = "12"
        XCTAssertNil(batch.approvedQuote(preview))
        batch.product = "Product\nOther"
        XCTAssertNil(batch.quote())
    }

    func testManualWorksheetRequiresEveryIngredientAndExplicitZeroPackaging() throws {
        var batch = BakeryBatch(recipe: nil, currency: .usd)
        batch.pieces = "2"
        batch.confirmed = true
        batch.ingredients[0].price = "1.01"
        XCTAssertThrowsError(try batch.costs())
        batch.ingredients[0].name = "Butter"
        XCTAssertThrowsError(try batch.costs())
        batch.packaging = "0"
        XCTAssertEqual(try batch.costs().average.minorUnits, 51)
        XCTAssertNil(batch.quote())
    }
}
