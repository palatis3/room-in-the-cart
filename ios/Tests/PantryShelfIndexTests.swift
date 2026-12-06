import CoreDomain
import XCTest
@testable import RoomInTheCart

final class PantryShelfIndexTests: XCTestCase {
    private let origin = UUID()
    private func lot(_ name: String, _ location: InventoryLocation, _ label: InventoryNamedPlace? = nil) -> InventoryLot {
        InventoryLot(id: UUID(), foodID: UUID(), name: name, source: .manual(originID: origin, sourceID: UUID()),
            revision: 1, location: location, unit: .count, count: .unknown,
            observationID: UUID(), confirmedAt: .distantPast, updatedAt: .distantPast, namedPlace: label)
    }

    func testPhysicalFilterContainsSubplacesAndExactFilterNeverCrossesStorageOrDrawer() throws {
        let name = InventoryNamedPlace(storage: "Repisa", drawer: "Cajón A")
        let other = InventoryNamedPlace(storage: "Repisa", drawer: "Cajón B")
        let beef = lot("Res", .fridge, name)
        let peas = lot("Chícharos", .freezer, name)
        let corn = lot("Elote", .cupboard, name)
        let second = lot("Chícharos", .freezer, other)
        let lots = [corn, peas, beef, second, lot("Beans", .cupboard)]
        let exact = PantryShelfFilter.place(PantryPlace(location: .freezer, namedPlace: name))
        XCTAssertEqual(lots.filter(exact.includes).map(\.id), [peas.id])
        XCTAssertEqual(lots.filter(PantryShelfFilter.storage(.freezer).includes).map(\.id), [peas.id, second.id])
        XCTAssertEqual(PantryShelfFilter.all.groups(in: lots).map(\.id.location), [.fridge, .freezer, .freezer, .cupboard, .cupboard])
        XCTAssertEqual(PantryShelfFilter.all.groups(in: lots).flatMap(\.lots).count, 5)
        XCTAssertTrue(exact.groups(in: [beef, corn, second]).isEmpty)
        XCTAssertEqual(PantryPlace.saved(in: lots).count, 4)
    }

    func testOnlyDuplicateNamesInTheSamePlaceNeedBatchIdentifiers() throws {
        let first = lot("Peas", .freezer)
        let second = lot("peas", .freezer)
        let named = lot("Peas", .freezer, .init(storage: "Basket"))
        let groups = PantryShelfFilter.all.groups(in: [second, named, first])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.repeatedNames, ["peas"])
        XCTAssertEqual(groups.last?.repeatedNames, [])
    }
}
