import CoreDomain
import XCTest
@testable import RoomInTheCart

final class ThreeFoodsRecoveryTests: XCTestCase {
    private typealias Food = ThreeFoods.Food

    func testEveryOriginalTrioWithoutAPairHasAnEligibleFollowUpInBothLanguages() throws {
        let forms = [
            ("Cooked rice", "Arroz cocido"), ("Cooked beans", "Frijoles cocidos"), ("Corn kernels", "Granos de maíz"),
            ("Dry short pasta", "Pasta corta seca"), ("Tomato sauce", "Salsa de tomate"), ("Peas", "Chícharos"),
            ("Tortillas", "Tortillas"), ("Shredded cabbage", "Repollo rallado"), ("Raw ground beef", "Carne molida de res cruda"),
            ("Eggs", "Huevos"), ("Shredded cheese", "Queso rallado"), ("Prepared salsa", "Salsa preparada"),
            ("Sliced bread", "Pan rebanado"), ("Tomatoes", "Jitomates"), ("Drained canned tuna", "Atún enlatado escurrido"),
            ("Potatoes", "Papas"), ("Spinach", "Espinacas")
        ]
        var misses = 0
        for i in forms.indices {
            for j in forms.indices where j > i {
                for k in forms.indices where k > j {
                    let trio = [forms[i], forms[j], forms[k]]
                    let en = trio.map { Food(name: $0.0) }
                    guard ThreeFoods.previews(en, profile: nil, stovetop: true).isEmpty else { continue }
                    misses += 1
                    let es = trio.map { Food(name: $0.1) }
                    let choices = ThreeFoods.recoveries(en, profile: nil)
                    let first = try XCTUnwrap(choices.first)
                    XCTAssertEqual(choices.map(\.name), ThreeFoods.recoveries(es, profile: nil).map(\.name))
                    XCTAssertEqual(choices.map(\.dishes.count), choices.map(\.dishes.count).sorted(by: >))
                    XCTAssertFalse(en.contains { $0.selectionKey == Food(name: first.name).selectionKey })
                    let amount = Food(name: first.name, amount: "10")
                    let previews = ThreeFoods.previews(es, profile: nil, stovetop: true, extra: amount)
                    XCTAssertEqual(Set(previews.map(\.id)), Set(first.dishes.map(\.id)))
                    XCTAssertTrue(previews.allSatisfy { !$0.unchecked.isEmpty && $0.missing == nil })
                    XCTAssertTrue(ThreeFoods.ideas(es, profile: nil, stovetop: true, extra: amount).allSatisfy(\.needsCount))
                }
            }
        }
        XCTAssertEqual(misses, 67)
    }

    func testFirstVisitRanksEggsForTwoDishesAndKeepsAllThreeOriginalRows() throws {
        let rows = [Food(name: "Pan de caja rebanado", amount: "10", held: "1"),
                    Food(name: "Repollo rallado", amount: "4"), Food(name: "Chícharos", amount: "1/2")]
        let options = ThreeFoods.recoveries(rows, profile: nil)
        let first = try XCTUnwrap(options.first)
        XCTAssertEqual(ThreeFoods.ingredient(first.name), ThreeFoods.ingredient("Huevos"))
        XCTAssertEqual(first.dishes.count, 2)
        XCTAssertGreaterThan(options.count, 1)
        let extra = Food(name: first.name, amount: "8", held: "2")
        let initial = ThreeFoods.Search(foods: rows, extra: nil, profile: nil)
        XCTAssertTrue(initial.accepts(extra, for: first.name, current: initial))
        XCTAssertFalse(ThreeFoods.canFind(rows + [extra]))
        let result = ThreeFoods.ideas(rows, profile: nil, stovetop: true, extra: extra)
        XCTAssertEqual(Set(result.map(\.id)), Set(first.dishes.map(\.id)))
        XCTAssertTrue(result.allSatisfy { $0.gap == nil })
        XCTAssertEqual(initial.foods, rows)
        XCTAssertNil(initial.extra)
        XCTAssertTrue(ThreeFoods.ideas(rows, profile: nil, stovetop: true).isEmpty)
        XCTAssertTrue(ThreeFoods.ideas(rows, profile: nil, stovetop: false, extra: extra).isEmpty)
        XCTAssertTrue(ThreeFoods.previews(rows, profile: nil, stovetop: false, extra: extra).allSatisfy(\.needsStove))
    }

    func testStaleFormOrPreferencesAndUnconfirmedAmountsCannotBecomeSupply() throws {
        let rows = [Food(name: "Jitomates", amount: "3"), Food(name: "Cilantro"), Food()]
        let offered = try XCTUnwrap(ThreeFoods.recoveries(rows, profile: nil).first)
        let initial = ThreeFoods.Search(foods: rows, extra: nil, profile: nil)
        let answer = Food(name: offered.name, amount: "4")
        var edited = rows
        edited[0].held = "3"
        XCTAssertFalse(initial.accepts(answer, for: offered.name, current: .init(foods: edited, extra: nil, profile: nil)))
        XCTAssertTrue(ThreeFoods.recoveries(edited, profile: nil).isEmpty)
        XCTAssertFalse(initial.accepts(Food(name: "Arroz", amount: "1"), for: offered.name, current: initial))
        for invalid in [Food(name: offered.name), Food(name: offered.name, amount: "4", held: "4"),
                        Food(name: offered.name, amount: "2", held: "3"), rows[0]] {
            XCTAssertFalse(initial.accepts(invalid, for: offered.name, current: initial))
            XCTAssertTrue(ThreeFoods.ideas(rows, profile: nil, stovetop: true, extra: invalid).isEmpty)
        }
        var settings = MealPreferenceSettings()
        settings.exclusions = ["Eggs"]
        let restricted = MealPreferenceProfile(settings: settings)
        XCTAssertFalse(initial.accepts(answer, for: offered.name, current: .init(foods: rows, extra: nil, profile: restricted)))
        XCTAssertTrue(ThreeFoods.recoveries(rows, profile: restricted).isEmpty)
        XCTAssertTrue(ThreeFoods.ideas(rows, profile: restricted, stovetop: true, extra: answer).isEmpty)
        XCTAssertTrue(ThreeFoods.previews(rows, profile: restricted, stovetop: true, extra: answer).isEmpty)
    }

    func testEquivalentFormsAndHintsNeverTriggerAnotherQuestionAboutTheSameFood() throws {
        for (label, exact) in [("Pasta seca corta", "Dry short pasta"), ("Res molida cruda", "Raw ground beef"),
                               ("Salsa de jitomate", "Tomato sauce"), ("Finely shredded cheese", "Queso rallado")] {
            XCTAssertEqual(try XCTUnwrap(ThreeFoods.ingredient(label)), ThreeFoods.ingredient(exact))
        }
        for ambiguous in ["Canned tuna", "Atún en lata", "Canned tuna drained", "Atun enlatado escurrido"] {
            let rows = [Food(name: "Pan rebanado"), Food(name: ambiguous)]
            let tuna = try XCTUnwrap(ThreeFoods.ingredient("Drained canned tuna"))
            XCTAssertFalse(ThreeFoods.recoveries(rows, profile: nil).contains { $0.name == tuna.name })
        }
        XCTAssertTrue(ThreeFoods.recoveries([Food(name: "Egg"), Food(name: "Huevo")], profile: nil).isEmpty)
        XCTAssertTrue(ThreeFoods.recoveries([Food(name: "Atún"), Food(name: "Pan")], profile: nil).isEmpty)
        XCTAssertNil(ThreeFoods.ingredient("Pasta seca"))
        XCTAssertNil(ThreeFoods.ingredient("Carne molida"))
    }
}
