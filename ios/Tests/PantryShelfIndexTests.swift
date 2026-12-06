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

    func testShelfCountFiltersPrivateBatchesByTypePlaceAndDrawerWithoutChangingStock() throws {
        let high = InventoryNamedPlace(storage: "Alacena azul", drawer: "Estante alto")
        let low = InventoryNamedPlace(storage: "Alacena azul", drawer: "Estante bajo")
        let corn = lot("Elote en lata", .cupboard, low)
        let beans = lot("Frijoles", .cupboard, high)
        let cold = lot("Chícharos", .freezer, low)
        let empty = InventoryLot(id: UUID(), foodID: UUID(), name: "Vacío",
            source: .manual(originID: origin, sourceID: UUID()), revision: 2, location: .cupboard,
            unit: .count, count: .exact(.init(amount: .zero, unit: .count, originalLiteral: "0")),
            observationID: UUID(), confirmedAt: .distantPast, updatedAt: .distantPast, namedPlace: low)
        let other = InventoryLot(id: UUID(), foodID: UUID(), name: "Private",
            source: .manual(originID: UUID(), sourceID: UUID()), revision: 1, location: .cupboard,
            unit: .count, count: .unknown, observationID: UUID(), confirmedAt: .distantPast,
            updatedAt: .distantPast, namedPlace: .init(storage: "Other home"))
        let lots = [corn, beans, cold, empty, other]
        let selected = PantryShelfFilter.place(.init(location: .cupboard, namedPlace: low))
        let options = PantryShelfCountOptions(filter: selected, lots: lots, origin: origin)
        XCTAssertEqual(options.available, [corn, beans, cold])
        XCTAssertEqual(options.candidates, [corn])
        XCTAssertFalse(options.placeUnavailable)
        let count = try options.start(name: "Recuento del lunes", selected: [corn.id])
        XCTAssertEqual(count.name, "Recuento del lunes")
        XCTAssertEqual(count.location, .cupboard)
        XCTAssertEqual(count.batches, [.init(id: corn.id, revision: corn.revision)])
        XCTAssertNil(count.answer(for: corn))
        XCTAssertTrue(options.candidates.allSatisfy { $0.namedPlace == low && $0.count == .unknown })
        for hidden in [beans, cold, empty, other] {
            XCTAssertThrowsError(try options.start(name: "", selected: [corn.id, hidden.id]))
        }
        let stale = PantryShelfCountOptions(filter: selected, lots: [beans, cold, empty, other], origin: origin)
        XCTAssertTrue(stale.placeUnavailable)
        XCTAssertThrowsError(try stale.start(name: "", selected: [corn.id]))
        XCTAssertThrowsError(try stale.start(name: "", selected: []))
        let broad = PantryShelfCountOptions(filter: .storage(.cupboard), lots: lots, origin: origin)
        XCTAssertEqual(broad.candidates, [corn, beans])
        XCTAssertEqual(try broad.start(name: "", selected: [beans.id]).batches.map(\.id), [beans.id])
    }

    func testEmptyPhysicalShelfStillSupportsFoundFoodAndCannotSpanStorageTypes() throws {
        let empty = PantryShelfCountOptions(filter: .storage(.fridge), lots: [], origin: origin)
        XCTAssertFalse(empty.placeUnavailable)
        let count = try empty.start(name: "Estante alto", selected: [])
        XCTAssertEqual(count.location, .fridge)
        XCTAssertTrue(count.batches.isEmpty)
        XCTAssertEqual(count.name, "Estante alto")
        let mixed = PantryShelfCountOptions(filter: .all, lots: [lot("Corn", .cupboard), lot("Corn", .freezer)], origin: origin)
        XCTAssertTrue(mixed.placeUnavailable)
        XCTAssertThrowsError(try mixed.start(name: "", selected: Set(mixed.candidates.map(\.id))))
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
