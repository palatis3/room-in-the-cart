import XCTest
@testable import RoomInTheCart

final class DinnerDiscoveryCoverageTests: XCTestCase {
    /// Fixed original vocabulary, deliberately excluding ready-to-eat peas.
    /// Each trio is unordered and contains three distinct ingredients.
    func testEveryOriginalTrioFindsTheSameDinnerWithEitherLanguageBeforeAmounts() throws {
        let languages = [
            ["Cooked rice", "Cooked beans", "Corn kernels", "Dry short pasta", "Tomato sauce", "Peas", "Tortillas", "Shredded cabbage", "Raw ground beef", "Eggs", "Shredded cheese", "Prepared salsa", "Sliced bread", "Tomatoes", "Drained canned tuna", "Potatoes", "Spinach"],
            ["Arroz cocido", "Frijoles cocidos", "Granos de maíz", "Pasta corta seca", "Salsa de tomate", "Chícharos", "Tortillas", "Repollo rallado", "Carne molida de res cruda", "Huevos", "Queso rallado", "Salsa preparada", "Pan rebanado", "Jitomates", "Atún enlatado escurrido", "Papas", "Espinacas"]
        ]
        var results = [[String]]()
        for names in languages {
            var counts = [0, 0, 0]
            var firstChoices = [String]()
            for i in 0..<(names.count - 2) {
                for j in (i + 1)..<(names.count - 1) {
                    for k in (j + 1)..<names.count {
                        let trio = [names[i], names[j], names[k]].map { ThreeFoods.Food(name: $0) }
                        let preview = ThreeFoods.previews(trio, profile: nil, stovetop: true)
                        if let best = preview.first {
                            XCTAssertGreaterThanOrEqual(best.unchecked.count, 2)
                            counts[best.missing == nil ? 0 : 1] += 1
                            firstChoices.append(try XCTUnwrap(DinnerPatternCatalog.shareCode(for: best.recipe)))
                        } else {
                            counts[2] += 1
                            firstChoices.append("")
                        }
                        XCTAssertTrue(ThreeFoods.ideas(trio, profile: nil, stovetop: true).isEmpty,
                                      "Blank amounts cannot support cooking or an automatic purchase.")
                    }
                }
            }
            XCTAssertEqual(firstChoices.count, 680)
            XCTAssertEqual(counts, [80, 460, 140])
            results.append(firstChoices)
        }
        XCTAssertEqual(results.first, results.last)
    }

    func testOrdinaryPeasNeverStandInForReadyToEatPeas() {
        let foods = ["Cooked beans", "Peas", "Shredded cheese"].map { ThreeFoods.Food(name: $0, amount: "2") }
        let stove = ThreeFoods.ideas(foods, profile: nil, stovetop: true).filter { $0.gap == nil }
        XCTAssertEqual(stove.compactMap { DinnerPatternCatalog.shareCode(for: $0.recipe) }, ["d29"])
        XCTAssertFalse(ThreeFoods.ideas(foods, profile: nil, stovetop: false).contains { $0.gap == nil })
    }
}
