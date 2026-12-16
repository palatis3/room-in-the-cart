import HouseholdClient
import SwiftUI
import XCTest
@testable import RoomInTheCart

final class HomeItemCheckCardTests: XCTestCase {
    @MainActor func testCountAndTimeRenderAtNarrowWidthWithLargeText() throws {
        let record = """
        {"id":"\(UUID())","adult":{"id":"\(UUID())","label":"Sam"},"item":"Black beans",
        "askedAt":"2026-12-15T18:00:00.000Z","expiresAt":"2026-12-15T20:00:00.000Z",
        "answer":"low","count":1,"answeredAt":"2026-12-15T18:04:00.000Z"}
        """
        let check = try JSONDecoder().decode(HomeItemChecks.Check.self, from: Data(record.utf8))
        XCTAssertEqual(check.count, 1)
        XCTAssertEqual(try XCTUnwrap(check.answered).timeIntervalSince(try XCTUnwrap(check.asked)), 240)
        var height: CGFloat = 0
        for size in [DynamicTypeSize.large, .accessibility3] {
            let card = HomeItemCheckCard(check: check, shopper: true, adult: check.adult.label)
                .padding().frame(width: 320).fixedSize(horizontal: false, vertical: true)
                .background(DinnerTint.sage)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size.width, 320)
            XCTAssertGreaterThan(image.size.height, height)
            height = image.size.height
            let attachment = XCTAttachment(image: image, quality: .original)
            attachment.name = size.isAccessibilitySize ? "Home reply at accessibility size" : "Home reply with count"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
