import CoreDomain
import XCTest
@testable import RoomInTheCart

final class PantryShelfIndexTests: XCTestCase {
    private let origin = UUID()
    private func lot(_ name: String, _ location: InventoryLocation, _ label: InventoryNamedPlace? = nil,
                     foodID: UUID = UUID(), checked: Date = .distantPast) -> InventoryLot {
        InventoryLot(id: UUID(), foodID: foodID, name: name, source: .manual(originID: origin, sourceID: UUID()),
            revision: 1, location: location, unit: .count, count: .unknown,
            observationID: UUID(), confirmedAt: checked, updatedAt: checked, namedPlace: label)
    }

    func testRepeatedSearchPreservesOrderAndFindsMatchesOutsideSelectedDrawer() throws {
        let drawer = InventoryNamedPlace(storage: "Blue bin", drawer: "Cajón alto")
        let exact = PantryShelfFilter.place(.init(location: .freezer, namedPlace: drawer))
        let first = lot("Café 2", .freezer, drawer), second = lot("Café 2", .freezer, drawer)
        let last = lot("Café 10", .freezer, drawer), other = lot("Rice", .cupboard, drawer)
        let lots = [last, other, first, second, lot("Corn", .freezer, drawer)]
        let stock = try InventoryProjection.build(originID: origin, lots: lots, reservations: [], at: .now)
        let index = PantryShelfIndex(lots: lots, availability: Array(stock.lots.reversed()))
        let expected = [first, second].sorted { $0.id.uuidString < $1.id.uuidString } + [last]
        let matches = index.groups(for: exact, matching: "  CAJON\tcafe  ")
        XCTAssertEqual(matches.flatMap(\.lots), expected)
        XCTAssertEqual(matches.first?.repeatedNames, ["café 2"])
        XCTAssertEqual(index.groups(for: exact, matching: "10").first?.repeatedNames, [])
        XCTAssertTrue(index.groups(for: exact, matching: "blue rice").isEmpty)
        XCTAssertTrue(index.hasMatch(inAnyLocation: "blue rice"))
        XCTAssertFalse(index.hasMatch(inAnyLocation: "rice cafe"))
        XCTAssertEqual(index.groups(for: .all, matching: "blue rice").flatMap(\.lots), [other])
        XCTAssertEqual(index.groups(for: .all, matching: "  ").flatMap(\.lots).count, lots.count)
        for row in stock.lots { XCTAssertEqual(index.availabilityByID[row.id], row) }
    }

    func testAnotherBatchKeepsTheLatestLotPerFoodAndDistinguishesSimilarNames() throws {
        let earlier = lot("Café", .cupboard)
        let first = lot("Café", .fridge, foodID: earlier.foodID, checked: .now)
        let second = lot("CAFE", .freezer)
        let unique = lot("Rice", .cupboard)
        let choices = PantryBatchFoodChoice.choices(in: [first, unique, earlier, second])
        XCTAssertEqual(choices.count, 3)
        for lot in [first, second] {
            let choice = try XCTUnwrap(choices.first { $0.id == lot.foodID })
            XCTAssertEqual(choice.food, lot)
            XCTAssertTrue(choice.detail.hasSuffix(lot.packageBatchLabel))
        }
        XCTAssertEqual(choices.first { $0.id == unique.foodID }?.distinguishesBatches, false)
    }

    func testSearchCombinesFoodAndPlaceWithoutCrossingFiltersOrLosingBatchIdentity() {
        let name = InventoryNamedPlace(storage: "Blue bin", drawer: "Cajón alto")
        let first = lot("Café molido", .freezer, name)
        let second = lot("café molido", .freezer, name)
        let other = lot("Café molido", .cupboard, name)
        let plain = lot("Peas", .freezer)
        let lots = [plain, first, second, other]
        let filter = PantryShelfFilter.storage(.freezer)
        let results = filter.groups(in: lots, matching: "  CAjON   cafe  ")
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(Set(results.flatMap(\.lots).map(\.id)), [first.id, second.id])
        XCTAssertEqual(results.first?.repeatedNames, ["café molido"])
        XCTAssertEqual(PantryShelfFilter.all.groups(in: lots, matching: "Blue").flatMap(\.lots).count, 3)
        XCTAssertTrue(filter.groups(in: lots, matching: "peas alto").isEmpty)
        XCTAssertEqual(filter.groups(in: lots, matching: "   ").flatMap(\.lots), filter.groups(in: lots).flatMap(\.lots))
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

    func testNamedCountKeepsExactDrawerAcrossResumeAndExcludesChangedDestinations() throws {
        let top = PantryPlace(location: .cupboard, namedPlace: .init(storage: "Repisa", drawer: "A"))
        let bottom = InventoryNamedPlace(storage: "Repisa", drawer: "B")
        let original = lot("Elote", .cupboard, top.namedPlace)
        let options = PantryShelfCountOptions(filter: .place(top), lots: [original], origin: origin)
        let count = try options.start(name: "Lunes", selected: [original.id])
        let restored = try JSONDecoder().decode(PantryShelfCount.self, from: JSONEncoder().encode(count))
        XCTAssertEqual(restored.name, "Lunes")
        XCTAssertEqual(restored.exactPlace, top)
        XCTAssertEqual(restored.defaultPlace, top)
        let found = lot("Frijoles", .cupboard, top.namedPlace)
        let elsewhere = [lot("Arroz", .cupboard, bottom), lot("Avena", .cupboard), lot("Uvas", .fridge, top.namedPlace)]
        var next = restored
        for other in elsewhere {
            XCTAssertFalse(next.markSaved(other, from: restored, adding: true))
        }
        XCTAssertEqual(restored.scanProgress(for: elsewhere, current: restored), .noneNeeded)
        XCTAssertTrue(next.markSaved(found, from: restored, adding: true))
        XCTAssertEqual(restored.scanProgress(for: [found] + elsewhere, current: restored), .update(next))
        XCTAssertEqual(restored.scanProgress(for: [found], current: next), .alreadyMarked)
        XCTAssertEqual(restored.scanProgress(for: [found], current: nil), .changed)
        XCTAssertEqual(next.answer(for: found), .recounted)
        for label in [bottom, nil] {
            let moved = InventoryLot(id: found.id, foodID: found.foodID, name: found.name, source: found.source,
                revision: found.revision + 1, location: .cupboard, unit: found.unit, count: found.count,
                observationID: found.observationID, confirmedAt: found.confirmedAt, updatedAt: .now, namedPlace: label)
            XCTAssertFalse(next.includes(moved))
            XCTAssertNil(next.answer(for: moved))
            var changed = next
            XCTAssertFalse(changed.markSaved(moved, from: next, adding: false))
        }
        var different = next
        different.exactPlace = nil
        XCTAssertEqual(restored.scanProgress(for: [found], current: different), .changed)
        XCTAssertFalse(different.markSaved(found, from: next, adding: false))
    }

    func testLegacyCountsNeverInferAPlaceFromTitleAndBareCupboardStaysExact() throws {
        let bytes = Data(#"{"id":"83BA2F16-EFD5-4ADE-B254-28EF16498560","name":"Repisa","location":"cupboard","batches":[]}"#.utf8)
        let legacy = try JSONDecoder().decode(PantryShelfCount.self, from: bytes)
        let bare = PantryPlace(location: .cupboard)
        let labeled = lot("Avena", .cupboard, .init(storage: "Repisa"))
        XCTAssertNil(legacy.exactPlace)
        XCTAssertEqual(legacy.defaultPlace, bare)
        XCTAssertTrue(legacy.includes(labeled))
        let beans = lot("Frijoles", .cupboard)
        let options = PantryShelfCountOptions(filter: .place(bare), lots: [beans, labeled], origin: origin)
        let count = try options.start(name: "Repisa", selected: [beans.id])
        XCTAssertEqual(count.exactPlace, bare)
        XCTAssertTrue(count.includes(beans))
        XCTAssertFalse(count.includes(labeled))
        var malformed = count
        malformed.exactPlace = .init(location: .freezer)
        XCTAssertThrowsError(try malformed.validate())
        malformed.exactPlace = .init(location: .cupboard, namedPlace: .init(storage: ""))
        XCTAssertThrowsError(try malformed.validate())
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
