import XCTest
@testable import RoomInTheCart

final class ThreeFoodsPhotoTests: XCTestCase {
    func testMalformedDataCannotProduceAReview() async {
        do {
            _ = try await PhotoFoodVision.read(Data())
            XCTFail("Missing photo data must fail before Vision runs.")
        } catch {
            XCTAssertEqual(error as? CaptureFailure, .imageUnavailable)
        }
    }

    func testCancelledReadDoesNotProcessTheSelectedBytes() async {
        let reading = Task {
            try? await Task.sleep(for: .seconds(5))
            return try await PhotoFoodVision.read(Data())
        }
        reading.cancel()
        do {
            _ = try await reading.value
            XCTFail("Cancelled photo must never produce names.")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testBilingualLabelsTakePriorityAndDiscardSizesBeforeTheReview() {
        let names = PhotoFood.suggestions(text: [
            .init("12 HUEVOS", 0.98), .init("eggs", 0.98), .init("Espinacas 250 g", 0.95),
            .init("Tortillas", 0.94), .init("Leche 1 L", 0.98)
        ], objects: [.init("tomato", 0.99)])
        XCTAssertEqual(names.map(\.food), [.eggs, .spinach, .tortillas])
        XCTAssertTrue(names.allSatisfy(\.fromLabel))
        XCTAssertTrue(names.allSatisfy { !$0.food.name.contains(where: \.isNumber) })
    }

    func testIgnoreNonfoodTextSubstitutesAllergiesAndUnsupportedClasses() {
        let names = PhotoFood.suggestions(text: [
            .init("SIN HUEVO", 1), .init("Milk-free", 1), .init("Egg substitute", 1),
            .init("Contains milk, eggs", 1), .init("NO\nEGGS", 1), .init("Eggs 12/28", 1),
            .init("Use by 12/28", 1), .init("Apple juice", 0.99), .init("Eggs", 0.25),
            .init("Apartment 22", 1), .init("Queso de soya", 1), .init("Queso", .nan)
        ], objects: [
            .init("Food", 1), .init("person", 1), .init("kitchen", 1), .init("banana", 0.5),
            .init("cooked rice", 1), .init("milk", 1), .init("ready-to-eat peas", 1)
        ])
        XCTAssertTrue(names.isEmpty)
    }

    func testVisualMatchesFillOnlyRemainingPlacesAndNeverAssumePreparation() {
        let names = PhotoFood.suggestions(text: [.init("arroz", 0.97), .init("JITOMATES", 0.92)],
                                           objects: [.init("tomato", 1), .init("avocado", 0.98), .init("carrot", 0.96)])
        XCTAssertEqual(names, [.init(food: .rice, fromLabel: true), .init(food: .tomatoes, fromLabel: true),
                               .init(food: .avocado, fromLabel: false)])
        XCTAssertNil(ThreeFoods.ingredient(PhotoFood.rice.name))
        XCTAssertNil(ThreeFoods.ingredient(PhotoFood.beans.name))
        let explicit = PhotoFood.suggestions(text: [.init("Arroz cocido", 1), .init("Cooked beans", 1)], objects: [])
        XCTAssertEqual(explicit.map(\.food), [.cookedRice, .cookedBeans])
    }

    func testCorrectionRequiresFreshConfirmationAndRejectsDuplicateOrNumericalEdits() {
        var eggs = PhotoFoodReview(.init(food: .eggs, fromLabel: false))
        var second = PhotoFoodReview(.init(food: .tomatoes, fromLabel: true))
        XCTAssertNil(PhotoFoodReview.approved([eggs, second], slots: 2))
        eggs.confirmed = true
        second.confirmed = true
        XCTAssertNil(PhotoFoodReview.approved([eggs, second], slots: 1))
        second.name = "Huevo"
        XCTAssertFalse(second.confirmed)
        XCTAssertEqual(PhotoFoodReview.approved([eggs, second], slots: 1), [PhotoFood.eggs.name])
        second.confirmed = true
        XCTAssertNil(PhotoFoodReview.approved([eggs, second], slots: 2))
        XCTAssertEqual(PhotoFood.reviewKey("Milk"), PhotoFood.reviewKey("LECHE"))
        for invalid in ["", "   ", "2 kg", "2026-12-01", "leche\nhuevos", "Drink 2 L"] {
            second.name = invalid
            second.confirmed = true
            XCTAssertNil(PhotoFoodReview.approved([second], slots: 1))
        }
        second.name = "  Frijoles negros  "
        second.confirmed = true
        XCTAssertEqual(PhotoFoodReview.approved([second], slots: 1), ["Frijoles negros"])
    }

    func testOnlyConfirmedNamesReachEmptySlotsAndExistingHoldsStayUntouched() throws {
        let existing = ThreeFoods.Food(name: "Tortillas", amount: "5", held: "2")
        let foods = [existing, .init(), .init()]
        var rows = PhotoFood.suggestions(text: [.init("Huevos", 1), .init("Espinacas", 1)], objects: [])
            .map(PhotoFoodReview.init)
        rows[0].confirmed = true
        let approved = try XCTUnwrap(PhotoFoodReview.approved(rows, slots: 2))
        let result = ThreeFoods.addingReviewedNames(approved, to: foods)
        XCTAssertEqual(result[0], existing)
        XCTAssertEqual(result[1], ThreeFoods.Food(name: PhotoFood.eggs.name))
        XCTAssertNil(result[1].free)
        XCTAssertTrue(result[2].isBlank)
        XCTAssertNil(PhotoFoodReview.approved(rows, slots: 0))
    }
}
