import XCTest
@testable import RoomInTheCart

final class RecipeClipTests: XCTestCase {
    func testFrameSelectionBoundsAndNoDuplicateMoments() throws {
        for duration in [0.25, 1.8, 13.4, 60.5, 90] {
            let points = try RecipeClip.samplePoints(for: duration)
            XCTAssertTrue((1...12).contains(points.count))
            XCTAssertEqual(points.count, Set(points.map { Int($0) }).count)
            XCTAssertTrue(points.allSatisfy { $0 >= 0 && $0 < duration })
        }
        for invalid in [Double.nan, .infinity, -1, 0, 91] {
            XCTAssertThrowsError(try RecipeClip.samplePoints(for: invalid))
        }
    }

    func testVideoTextIsOptInAndKeepsAmountsAndDishBreaksEditable() throws {
        var items = [RecipeClipExcerpt]()
        try RecipeClip.append("1 taza de arroz", second: 0, to: &items)
        try RecipeClip.append("1 taza  de arroz\n", second: 1, to: &items)
        try RecipeClip.append("Tacos\n2 tortillas", second: 4, to: &items)
        try RecipeClip.append("Tacos\n4 tortillas", second: 10, to: &items)
        XCTAssertEqual(items.count, 3)
        XCTAssertThrowsError(try RecipeClip.combined(items, with: "Arroz"))
        items[0].selected = true
        items[2].selected = true
        items[2].startsNewDish = true
        items[2].text = "Tacos\n4 tortillas\n2 huevos"
        let result = try RecipeClip.combined(items, with: "Arroz")
        XCTAssertEqual(result, "Arroz\n1 taza de arroz\n---\nTacos\n4 tortillas\n2 huevos")
        items[0].text = "   "
        XCTAssertThrowsError(try RecipeClip.combined(items, with: "Arroz"))
    }

    func testRefuseTruncatedPartialOrInvalidMaterialBeforeAppending() throws {
        var items = [RecipeClipExcerpt]()
        try RecipeClip.append("Milk", second: 1, to: &items)
        XCTAssertThrowsError(try RecipeClip.append("more", second: 1, to: &items))
        XCTAssertThrowsError(try RecipeClip.append("x\0y", second: 4, to: &items))
        items[0].selected = true
        XCTAssertThrowsError(try RecipeClip.combined(items, with: String(repeating: "é", count: 10_000)))
        XCTAssertEqual(try RecipeClip.combined(items, with: "Tea"), "Tea\nMilk")
    }

    func testTheSameRiceLineSurvivesAcrossDistinctDishes() throws {
        var items = [RecipeClipExcerpt]()
        for (index, text) in ["Bowl", "1 taza de arroz", "1 taza de arroz", "Sopa", "1 taza de arroz"].enumerated() {
            try RecipeClip.append(text, second: index, to: &items)
        }
        XCTAssertEqual(items.map(\.text), ["Bowl", "1 taza de arroz", "Sopa", "1 taza de arroz"])
    }

    func testReaderRejectsRemoteSourcesAndBadFiles() async {
        for url in [URL(string: "https://example.invalid/cook.mp4")!, URL(fileURLWithPath: #filePath)] {
            do {
                _ = try await RecipeClip.read(url)
                XCTFail("Only an actual, bounded local video can enter review.")
            } catch {}
        }
    }
}
