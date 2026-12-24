import XCTest
@testable import RoomInTheCart

final class ProteinPerPortionTests: XCTestCase {
    private func ingredient(_ measure: ProteinPerPortion.Measure, label: String, used: String, grams: String)
        -> ProteinPerPortion.Ingredient {
        var item = ProteinPerPortion.Ingredient()
        item.measure = measure
        item.labelAmount = label
        item.amountUsed = used
        item.proteinGrams = grams
        return item
    }

    func testCommuterUsesSeveralLabelsAndConfirmsActualYield() {
        var worksheet = ProteinPerPortion()
        worksheet.ingredients = [
            ingredient(.grams, label: "100", used: "150", grams: "8"),
            ingredient(.pieces, label: "2", used: "3", grams: "12"),
            ingredient(.milliliters, label: "250", used: "125", grams: "6,5")
        ]
        XCTAssertEqual(worksheet.batchGrams, Decimal(3325) / 100)
        XCTAssertNil(worksheet.gramsPerPortion)
        worksheet.actualPortions = "4"
        XCTAssertNil(worksheet.gramsPerPortion)
        worksheet.confirmYield()
        XCTAssertEqual(worksheet.gramsPerPortion, Decimal(83125) / 10000)
        worksheet.actualPortions = "2"
        XCTAssertNil(worksheet.gramsPerPortion)
        worksheet.confirmYield()
        XCTAssertEqual(worksheet.gramsPerPortion, Decimal(16625) / 1000)
    }

    func testUnknownIngredientNeverProducesAPartialBatchAndZeroNeedsAnExplicitEntry() {
        var worksheet = ProteinPerPortion()
        worksheet.actualPortions = "3"
        worksheet.ingredients = [
            ingredient(.cups, label: "0.5", used: "1,5", grams: "4"),
            ingredient(.grams, label: "100", used: "10", grams: "")
        ]
        worksheet.confirmYield()
        XCTAssertNil(worksheet.batchGrams)
        XCTAssertNil(worksheet.gramsPerPortion)
        worksheet.ingredients[1].proteinGrams = "0"
        worksheet.confirmYield()
        XCTAssertEqual(worksheet.gramsPerPortion, 4)
        worksheet.ingredients[0].amountUsed = ""
        XCTAssertNil(worksheet.batchGrams)
        XCTAssertNil(worksheet.gramsPerPortion)
        worksheet.ingredients.removeAll()
        XCTAssertNil(worksheet.batchGrams)
    }

    func testStrictValuesRejectPrefixesGroupingInconsistentMassAndFractionalYield() {
        for text in ["-1", "1,000", "1.2.3", "5 g", "NaN", "1e3", "0.", "2/3", "1000001"] {
            XCTAssertNil(ingredient(.pieces, label: "1", used: "1", grams: text).gramsUsed, text)
        }
        XCTAssertNil(ingredient(.grams, label: "100", used: "50", grams: "101").gramsUsed)
        XCTAssertNil(ingredient(.grams, label: "0", used: "50", grams: "1").gramsUsed)
        XCTAssertNil(ingredient(.cups, label: "1", used: "0", grams: "2").gramsUsed)
        var worksheet = ProteinPerPortion()
        worksheet.ingredients = [ingredient(.pieces, label: "1", used: "2", grams: "5")]
        for text in ["", "-1", "0", "2.5", "3 bowls", "١.٥"] {
            worksheet.actualPortions = text
            worksheet.confirmYield()
            XCTAssertNil(worksheet.gramsPerPortion, text)
        }
    }

    func testUnitChangesEraseOldQuantitiesAndClearingDropsPrivateFields() {
        var worksheet = ProteinPerPortion()
        worksheet.ingredients = [ingredient(.grams, label: "100", used: "150", grams: "8")]
        worksheet.ingredients[0].name = "Kitchen notes"
        worksheet.actualPortions = "2"
        worksheet.confirmYield()
        XCTAssertEqual(worksheet.gramsPerPortion, 6)
        worksheet.ingredients[0].measure = .pieces
        XCTAssertEqual(worksheet.ingredients[0].labelAmount, "")
        XCTAssertEqual(worksheet.ingredients[0].amountUsed, "")
        XCTAssertEqual(worksheet.ingredients[0].proteinGrams, "")
        XCTAssertNil(worksheet.gramsPerPortion)
        let id = worksheet.ingredients[0].id
        worksheet.clear()
        XCTAssertNotEqual(worksheet.ingredients[0].id, id)
        XCTAssertNil(worksheet.ingredients[0].measure)
        XCTAssertEqual(worksheet.ingredients[0].name, "")
        XCTAssertEqual(worksheet.actualPortions, "")
        XCTAssertFalse(worksheet.confirmed)
    }

    func testEditsAndIngredientRemovalRequireFreshConfirmation() throws {
        var worksheet = ProteinPerPortion()
        worksheet.ingredients = [ingredient(.pieces, label: "3", used: "1", grams: "1")]
        worksheet.actualPortions = "2"
        worksheet.confirmYield()
        XCTAssertNotNil(worksheet.gramsPerPortion)
        worksheet.ingredients.append(ingredient(.pieces, label: "3", used: "2", grams: "1"))
        XCTAssertNil(worksheet.gramsPerPortion)
        worksheet.confirmYield()
        let result = try XCTUnwrap(worksheet.gramsPerPortion)
        XCTAssertEqual(NSDecimalNumber(decimal: result).doubleValue, 0.5, accuracy: 0.000001)
        worksheet.ingredients.removeLast()
        XCTAssertNil(worksheet.gramsPerPortion)
    }
}
