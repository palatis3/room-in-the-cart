import XCTest
import CryptoKit
import UIKit
import SwiftUI
import Combine
import CoreDomain
import LocalStore
import SQLite3
import CoreImage
@testable import RoomInTheCart

@MainActor
final class PantryModelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func database(active: Bool = true) async throws -> (URL, ComparisonStore) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try ComparisonStore(url: directory.appendingPathComponent("pickup.sqlite"), inventoryEnabled: true)
        if active {
            let token = try await store.inventorySourceToken()
            let state = try await store.inventoryState()
            _ = try await store.commitInventory(InventoryBatch(workspaceID: store.workspaceID, operationID: UUID(),
                expectedRevision: state.revision, request: Data("reviewed empty pantry".utf8), mode: .activate, sourceToken: token), at: now)
        }
        return (directory, store)
    }

    private func model(_ store: ComparisonStore) -> PantryModel {
        PantryModel(repository: PantryRepository(store: store, authorize: { true }), clock: { self.now })
    }

    private func add(_ model: PantryModel, name: String = "Wraps", amount: String = "8", foodID: UUID? = nil) async throws -> InventoryLot {
        await model.prepareNewFood(name: name, existingFoodID: foodID, location: .cupboard, amount: amount, unit: .count)
        _ = try XCTUnwrap(model.review)
        await model.confirmReview(acknowledgingReservations: true)
        return try XCTUnwrap(model.snapshot?.lots.first { $0.id == model.savedLotID })
    }

    func testRecountUsesExactMixedNumbersAndPreservesUncertainCounts() throws {
        for literal in ["2.5", "2,5", "5/2", "2 1/2"] {
            let cups = try XCTUnwrap(DinnerEntry.quantity(literal, unit: .cup))
            XCTAssertEqual(cups.amount.description, "5/2")
            XCTAssertEqual(cups.originalLiteral, literal)
            XCTAssertEqual(pantryBatchCount(.exact(cups)), "2 1/2 " + pantryText("cups"))
            XCTAssertEqual(try DinnerEntry.rational(pantryBatchAmount(cups.amount)), cups.amount)
            XCTAssertEqual(pantryQuantity(cups), "5/2 " + pantryText("cups"))
        }
        for (numerator, denominator, wording, unit) in [(1, 2, "1/2", "cup"), (1, 1, "1", "cup"),
            (0, 1, "0", "cups"), (7, 3, "2 1/3", "cups"), (8, 1, "8", "cups")] {
            let amount = try Rational(Int64(numerator), Int64(denominator))
            let quantity = Quantity(amount: amount, unit: .cup, originalLiteral: amount.description)
            XCTAssertEqual(pantryBatchQuantity(quantity), wording + " " + pantryText(unit))
            XCTAssertEqual(try DinnerEntry.rational(pantryBatchAmount(amount)), amount)
        }
        XCTAssertEqual(pantryBatchCount(.someLeft, estimate: "como media taza"), pantryFormat("%@ (estimate)", "como media taza"))
        XCTAssertEqual(pantryBatchCount(.unknown), pantryText("Amount unknown"))
        XCTAssertEqual(pantryBatchQuantity(nil), pantryText("Unknown"))
    }

    func testRepeatBatchOffersOnlyCorroboratedUnitsAndExactStorageForTheSelectedFood() throws {
        let food = UUID(), otherFood = UUID(), origin = UUID()
        let shelf = InventoryNamedPlace(storage: "Kitchen", drawer: "Top")
        func batch(_ foodID: UUID, _ unit: UnitOfMeasure = .cup, _ location: InventoryLocation = .fridge,
                   _ namedPlace: InventoryNamedPlace? = shelf, count: InventoryCount? = nil,
                   source: InventorySource? = nil) throws -> InventoryLot {
            let id = UUID()
            let quantity = Quantity(amount: try Rational(3), unit: unit, originalLiteral: "3")
            return InventoryLot(id: id, foodID: foodID, name: "Peas",
                source: source ?? .manual(originID: origin, sourceID: id), revision: 1, location: location,
                unit: unit, count: count ?? .exact(quantity), observationID: UUID(), confirmedAt: now, updatedAt: now, namedPlace: namedPlace)
        }
        func offer(_ lots: [InventoryLot], acquired: Set<UUID> = []) -> PantryRepeatBatchDetails? {
            PantryRepeatBatchDetails(foodID: food, lots: lots, receiptAcquiredLots: acquired)
        }
        let cups = Quantity(amount: try Rational(5, 2), unit: .cup, originalLiteral: "2.5")
        let measured = try batch(food, count: .exact(cups))
        XCTAssertTrue(DinnerPantrySupply.lotDetail(measured).contains(pantryBatchCount(measured.count)))
        let first = try batch(food), unrelated = try batch(otherFood, .pound, .freezer, nil)
        let result = try XCTUnwrap(offer([first, try batch(food), unrelated]))
        XCTAssertEqual(result.unit, .cup)
        XCTAssertEqual(result.place, PantryPlace(location: .fridge, namedPlace: shelf))
        XCTAssertNil(offer([unrelated]))
        XCTAssertNil(offer([first, try batch(food, .gram)]))
        XCTAssertNil(offer([first, try batch(food, .cup, .freezer)]))
        XCTAssertNil(offer([first, try batch(food, .cup, .fridge, nil)]))
        XCTAssertNil(offer([first, try batch(food, .cup, .fridge, InventoryNamedPlace(storage: "Kitchen", drawer: "Bottom"))]))
        for count in [InventoryCount.someLeft, .unknown, .haveEnough] {
            XCTAssertNil(offer([first, try batch(food, count: count)]))
        }
        XCTAssertNil(offer([try batch(food, source: .manual(originID: origin, sourceID: UUID()))]))
        let key = ReceiptKey(sourceEventID: "review", orderLineID: UUID(), branchID: "store", segmentID: "0")
        let receipt = try batch(food, source: .receipt(originID: origin, key: key))
        XCTAssertNil(offer([first, receipt]))
        XCTAssertEqual(offer([first, receipt], acquired: [receipt.id]), result)
    }

    func testCoveredDigestRemountRetainsOnlyThePreviouslyLoadedPantry() async throws {
        let (directory, store) = try await database()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        cleanup.track(store)
        var allowed = true
        let model = PantryModel(repository: PantryRepository(store: store, authorize: { allowed }))
        await model.load()
        let lot = try await add(model)
        XCTAssertEqual(model.shelfIndex?.groups(for: .all).first?.lots.first?.id, lot.id)
        allowed = false

        await model.loadOnAppearance(accessAllowed: true, holdsLoadedReview: true)
        XCTAssertEqual(model.snapshot?.lots.first?.id, lot.id)
        do {
            try await model.verifyDigestLot(lot, origin: store.workspaceID)
            XCTFail("A covered review cannot authorize a batch action.")
        } catch {}

        allowed = true
        await model.loadOnAppearance(accessAllowed: true)
        try await model.verifyDigestLot(lot, origin: store.workspaceID)

        allowed = false
        await model.loadOnAppearance(accessAllowed: false, holdsLoadedReview: true)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.shelfIndex)
        XCTAssertEqual(model.phase, .accessDenied)
        await model.loadOnAppearance(accessAllowed: true, holdsLoadedReview: true)
        XCTAssertNil(model.snapshot)
        await model.loadDigestReview { false }
        XCTAssertNil(model.snapshot)
        allowed = true
        await model.loadDigestReview { true }
        XCTAssertEqual(model.snapshot?.lots.first?.id, lot.id)
        XCTAssertEqual(model.shelfIndex?.groups(for: .all).first?.lots.first?.id, lot.id)
    }

    func testSavedBatchStartsVerificationAfterAnInitialPermissionPause() async throws {
        let (directory, store) = try await database()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        cleanup.track(store)
        let paused = expectation(description: "Saved batch destination mounted under the permission prompt")
        let prematureRead = expectation(description: "The covered destination attempted to read the pantry")
        prematureRead.isInverted = true
        let detailLoaded = expectation(description: "The verified batch detail loaded its shelf on appearance")
        var current = true
        let model = PantryModel(repository: PantryRepository(store: store, authorize: {
            if !current { prematureRead.fulfill() }
            return current
        }))
        await model.load()
        let lot = try await add(model)
        let owner = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        var mounted = false
        let access = PantryDigestAccess(scope: .init(origin: store.workspaceID, identity: owner),
            retainsPresentation: {
                if !mounted { mounted = true; paused.fulfill() }
                return !current
            }, authorized: { current })
        current = false
        // Verification reads the repository without publishing a snapshot.
        // The detail's normal appearance read publishes only after it opens.
        let observed = model.$snapshot.dropFirst().first { snapshot in
            snapshot?.lots.contains(where: { $0.id == lot.id }) == true
        }.sink { _ in detailLoaded.fulfill() }
        defer { observed.cancel() }

        struct DestinationHost: View {
            let model: PantryModel
            let access: PantryDigestAccess
            let phases: PassthroughSubject<ScenePhase, Never>
            @State var selection: PantrySavedLotRoute?
            @State var phase: ScenePhase = .inactive

            var body: some View {
                NavigationStack {
                    Text(verbatim: "Saved batches")
                        .pantrySavedLotNavigation(model: model, selection: $selection)
                }
                .environment(\.scenePhase, phase)
                .environment(\.pantryDigestAccess, access)
                .onReceive(phases) { phase = $0 }
            }
        }
        let phases = PassthroughSubject<ScenePhase, Never>()
        let controller = UIHostingController(rootView: DestinationHost(model: model, access: access, phases: phases,
            selection: PantrySavedLotRoute(lotID: lot.id, opening: access)))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal - 1
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        await fulfillment(of: [paused], timeout: 5)
        await fulfillment(of: [prematureRead], timeout: 0.2)

        current = true
        phases.send(.active)
        await fulfillment(of: [detailLoaded], timeout: 5)
    }

    private func reserve(_ lot: InventoryLot, store: ComparisonStore) async throws -> InventoryReservation {
        let state = try await store.inventoryState()
        let claim = InventoryReservation(id: UUID(), originID: store.workspaceID, revision: 1,
            foodID: lot.foodID, lotID: lot.id, name: "Tomorrow's lunch",
            amount: Quantity(amount: try Rational(2), unit: .count, originalLiteral: "2"), priority: .protected)
        _ = try await store.commitInventory(InventoryBatch(workspaceID: store.workspaceID, operationID: UUID(),
            expectedRevision: state.revision, request: Data("lunch reservation".utf8),
            writes: [InventoryWrite(record: InventoryRecord(key: .init(.reservation, claim.id), revision: 1,
                payload: try JSONEncoder().encode(claim), lotID: lot.id), expectedRevision: 0)]), at: now)
        return claim
    }

    func testRecentUsageIncludesTodayAndPrevious29LocalDaysAcrossDaylightSaving() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let formatter = ISO8601DateFormatter()
        let now = try XCTUnwrap(formatter.date(from: "2026-11-18T18:00:00Z"))
        let times = [
            "2026-10-20T03:59:59Z", // October 19 in New York
            "2026-10-20T04:00:00Z", // First included local midnight (EDT)
            "2026-11-18T05:00:00Z", // Today's local midnight (EST)
            "2026-11-18T18:00:00Z",
            "2026-11-18T18:00:01Z"
        ]
        let entries = try times.map { text in
            PantryUsageHistoryRow(id: UUID(), occurredAt: try XCTUnwrap(formatter.date(from: text)),
                                 kind: .some, remainingWording: nil)
        }
        XCTAssertEqual(PantryUsageHistoryRow.usesInLast30Days(entries, asOf: now, timeZone: zone), 3)
    }

    func testPhotoExcerptOnlyProposesCompletePackageLinesAndPreservesUnicode() throws {
        func candidate(_ label: String) throws -> PantryProductBatch.Candidate {
            var batch = PantryProductBatch(workspaceID: UUID())
            let photo = ScannedSource(originalText: label, uncertainLines: [], originalImageData: Data([1]),
                                      referenceJPEG: Data(), barcodes: [])
            XCTAssertEqual(try batch.addPhoto(photo), 1)
            return try XCTUnwrap(batch.candidates.first)
        }

        let firstLine = String(repeating: "A", count: 505) + "\n"
        let clipped = try candidate(firstLine + "1 gallon of milk")
        XCTAssertTrue(clipped.original.hasSuffix("1 g…"))
        XCTAssertEqual(clipped.original.utf8.count, 512)
        XCTAssertTrue(clipped.perPack.isEmpty)
        let oldBoundary = String(repeating: "A", count: 508) + "\n1 g"
        XCTAssertTrue(try candidate(oldBoundary + "allon").perPack.isEmpty)
        let exactLimit = try candidate(oldBoundary)
        XCTAssertEqual(exactLimit.perPack, "1")
        XCTAssertTrue(exactLimit.original.hasSuffix("1 g"))
        let complete = try candidate(firstLine + "1 g\nOther wording")
        XCTAssertEqual(complete.perPack, "1")
        XCTAssertEqual(complete.unit, .gram)

        let spanishLabel = "Café\n" + String(repeating: "x", count: 502)
        let unicode = try candidate(spanishLabel + "ñandú")
        XCTAssertEqual(unicode.original, spanishLabel + "…")
        XCTAssertEqual(unicode.name, "Café")
    }

    func testNumericQRDoesNotConsumeTheRetailTradeItemWithTheSameDigits() throws {
        var batch = PantryProductBatch(workspaceID: UUID())
        let digits = "03017620422003"
        let opaque = CapturedBarcode(symbology: "QR", value: digits)
        XCTAssertTrue(try batch.addScan(opaque))
        XCTAssertTrue(try batch.addManual(name: "Reviewed jar", code: digits))
        XCTAssertFalse(try batch.addScan(opaque))
        XCTAssertFalse(try batch.addScan(.init(symbology: "EAN13", value: "3017620422003")))
        XCTAssertEqual(batch.candidates.count, 2)
    }

    func testTwoLocalProductPhotosAndRepeatedBarcodeCommitOnlyReviewedPackagesOnce() async throws {
        let (directory, db) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pantry = model(db)
        await pantry.load()
        let reader = OnDeviceScanService()
        func photo(_ text: String) throws -> Data {
            let bounds = CGRect(x: 0, y: 0, width: 1000, height: 360)
            let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
                UIColor.white.setFill(); context.fill(bounds)
                (text as NSString).draw(in: bounds.insetBy(dx: 45, dy: 45),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 60), .foregroundColor: UIColor.black])
            }
            return try XCTUnwrap(image.jpegData(compressionQuality: 0.9))
        }
        let lentils = try await reader.scan(photo("LENTILS\n500 g"))
        let rice = try await reader.scan(photo("RICE\n1 kg"))
        XCTAssertTrue(lentils.barcodes.isEmpty && rice.barcodes.isEmpty)
        XCTAssertTrue(lentils.originalText.localizedCaseInsensitiveContains("lentils"))
        XCTAssertTrue(rice.originalText.localizedCaseInsensitiveContains("rice"))
        var batch = PantryProductBatch(workspaceID: db.workspaceID)
        XCTAssertEqual(try batch.addPhoto(lentils), 1)
        XCTAssertEqual(try batch.addPhoto(rice), 1)
        XCTAssertEqual(try batch.addPhoto(lentils), 0)
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        let encodedTradeItem = "(01)03017620422003"
        filter.setValue(Data(encodedTradeItem.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        let qr = try XCTUnwrap(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let cg = try XCTUnwrap(CIContext().createCGImage(qr, from: qr.extent))
        let codePhoto = try await reader.scan(XCTUnwrap(UIImage(cgImage: cg).pngData()))
        XCTAssertEqual(codePhoto.barcodes.map(\.value), [encodedTradeItem])
        XCTAssertEqual(codePhoto.barcodes.first?.canonicalGTIN, "03017620422003")
        XCTAssertEqual(try batch.addPhoto(codePhoto), 1)
        XCTAssertEqual(try batch.addPhoto(codePhoto), 0)
        XCTAssertFalse(try batch.addManual(name: "Repeat", code: "03017620422003"))
        var multiple = PantryProductBatch(workspaceID: db.workspaceID)
        let secondCode = CapturedBarcode(symbology: "EAN13", value: "4006381333931")
        let sharedFrame = ScannedSource(originalText: "Unassigned label", uncertainLines: [],
            originalImageData: codePhoto.originalImageData, referenceJPEG: codePhoto.referenceJPEG,
            barcodes: codePhoto.barcodes + [secondCode] + codePhoto.barcodes)
        XCTAssertEqual(try multiple.addPhoto(sharedFrame), 2)
        XCTAssertEqual(try multiple.addPhoto(sharedFrame), 0)
        XCTAssertTrue(multiple.candidates.allSatisfy { $0.name.isEmpty && $0.packages.isEmpty })
        multiple.revokePhotos()
        XCTAssertTrue(multiple.candidates.isEmpty)
        for index in 0..<11 { _ = try multiple.addManual(name: "Typed product " + String(index), code: nil) }
        XCTAssertThrowsError(try multiple.addPhoto(sharedFrame))
        XCTAssertEqual(multiple.candidates.count, 11, "An over-limit frame must leave the existing review intact")
        let package = ProductCatalogProposal(barcode: "3017620422003", name: "Proposed jar", quantity: "900 g", fetched: now, modified: nil)
        batch.candidates[2].use(package)
        XCTAssertEqual(batch.candidates[2].perPack, "900")
        XCTAssertTrue(batch.candidates[2].packages.isEmpty)
        XCTAssertThrowsError(try batch.draft(merchant: "Market", purchaseDate: now, confirmed: true))
        batch.candidates[0].name = "Green lentils"
        batch.candidates[0].perPack = "450"; batch.candidates[0].unit = .gram; batch.candidates[0].packages = "1"
        batch.candidates[1].name = "Brown rice"; batch.candidates[1].perPack = "2"
        batch.candidates[1].included = false
        batch.candidates[2].name = "Reviewed bean jar"; batch.candidates[2].perPack = "375"
        batch.candidates[2].unit = .gram; batch.candidates[2].packages = "2"
        XCTAssertThrowsError(try batch.draft(merchant: "Market", purchaseDate: now, confirmed: false))
        let initial = try await pantry.reviewReceipt(batch.draft(merchant: "Market", purchaseDate: now, confirmed: true))
        XCTAssertEqual(initial.facts.count, 2)
        XCTAssertEqual(pantry.snapshot?.lots.count, 0)
        batch.candidates[0].perPack = "400"
        batch.candidates[0].usable = "401"
        XCTAssertThrowsError(try batch.draft(merchant: "Market", purchaseDate: now, confirmed: true))
        batch.candidates[0].usable = "360"
        let draft = try batch.draft(merchant: "Market", purchaseDate: now, confirmed: true)
        let final = try await pantry.reviewReceipt(draft)
        XCTAssertEqual(final.facts.map(\.received.amount), [try Rational(400), try Rational(750)])
        XCTAssertTrue(final.facts[1].originalLine.contains("Open Food Facts"))
        try await pantry.saveReceipt(final)
        let replay = try await pantry.reviewReceipt(draft)
        XCTAssertNil(replay.batch)
        try await pantry.saveReceipt(replay)
        try await db.close()
        let reopened = try ComparisonStore(url: directory.appendingPathComponent("pickup.sqlite"), inventoryEnabled: true)
        let fresh = model(reopened); await fresh.load()
        XCTAssertEqual(Set(try XCTUnwrap(fresh.snapshot).lots.map(\.name)), ["Green lentils", "Reviewed bean jar"])
        let history = try await fresh.receiptHistory()
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history.first(where: { $0.name == "Green lentils" })?.usable.amount, try Rational(360))
        XCTAssertEqual(history.first(where: { $0.name == "Reviewed bean jar" })?.usable.amount, try Rational(750))
        try await reopened.close()
    }

    func testManualPlacesDistinguishShelvesAndKeepTheNameUntilAPhysicalMove() async throws {
        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(store)
        await model.load()
        let label = InventoryNamedPlace(storage: "Repisa", drawer: "Cajón inferior")
        for storage in [InventoryLocation.fridge, .cupboard] {
            await model.prepareNewFood(name: "Corn", location: storage, amount: "", unit: .cup, namedPlace: label)
            XCTAssertEqual(model.review?.proposedLot.namedPlace, label)
            await model.confirmReview(acknowledgingReservations: true)
        }
        let lots = try XCTUnwrap(model.snapshot?.lots)
        let places = PantryPlace.saved(in: lots)
        XCTAssertEqual(places.count, 2)
        XCTAssertEqual(Set(places.map(\.path)).count, 2)
        for place in places { XCTAssertEqual(lots.filter(place.matches).count, 1) }
        let cold = try XCTUnwrap(lots.first { $0.location == .fridge })
        XCTAssertEqual(cold.count, .unknown)
        await model.prepare(lotID: cold.id, action: .recount("1/2", .cup))
        XCTAssertEqual(model.review?.proposedLot.namedPlace, label)
        await model.confirmReview(acknowledgingReservations: true)
        await model.prepare(lotID: cold.id, action: .move(.freezer))
        let moved = try XCTUnwrap(model.review?.proposedLot)
        XCTAssertEqual(moved.location, .freezer)
        XCTAssertNil(moved.namedPlace)
        XCTAssertEqual(moved.count.quantity?.amount, try Rational(1, 2))
        try await store.close()
    }

    func testReviewCancelAndExplicitFoodIdentityNeverMergeNames() async throws {
        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(store)
        await model.load()
        await model.prepareNewFood(name: "Wraps", location: .cupboard, amount: "8", unit: .count)
        let uncommitted = try XCTUnwrap(model.review)
        XCTAssertEqual(uncommitted.proposedLot.count.quantity?.amount, try Rational(8))
        XCTAssertEqual(model.snapshot?.lots.count, 0)
        model.cancelReview()
        XCTAssertNil(model.review)
        let first = try await add(model)
        model.cancelReview() // The dismissed review sheet calls this after a successful save.
        XCTAssertEqual(model.notice, .saved)
        XCTAssertEqual(model.savedLotID, first.id)
        let second = try await add(model)
        XCTAssertNotEqual(first.foodID, second.foodID)
        let third = try await add(model, foodID: first.foodID)
        XCTAssertEqual(third.foodID, first.foodID)
        XCTAssertNotEqual(third.id, first.id)
        XCTAssertEqual(model.snapshot?.lots.count, 3)
        try await store.close()
        let reopened = try ComparisonStore(url: directory.appendingPathComponent("pickup.sqlite"), inventoryEnabled: true)
        let reopenedModel = self.model(reopened)
        await reopenedModel.load()
        XCTAssertEqual(Set(reopenedModel.snapshot?.lots.map(\.id) ?? []), Set([first.id, second.id, third.id]))
        try await reopened.close()
    }

    func testSameScopeAppearanceKeepsReviewWhileExplicitRefreshAndLossClearIt() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        var allowed = true
        let model = PantryModel(repository: PantryRepository(store: db, authorize: { allowed }))
        await model.loadOnAppearance(accessAllowed: true)
        let lot = try await add(model)
        await model.prepare(lotID: lot.id, action: .someLeft)
        let original = try XCTUnwrap(model.review?.command.id)
        await model.loadOnAppearance(accessAllowed: true)
        XCTAssertEqual(model.review?.command.id, original)
        await model.load()
        XCTAssertNil(model.review)
        await model.prepare(lotID: lot.id, action: .someLeft)
        XCTAssertNotNil(model.review)
        allowed = false
        await model.loadOnAppearance(accessAllowed: true)
        XCTAssertNil(model.review)
        XCTAssertNil(model.snapshot)
        XCTAssertEqual(model.phase, .accessDenied)
        try await db.close()
    }
    func testOversizedReviewDoesNotTrapPendingSaveAndSmallerEditStillWorks() async throws {
        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = PantryModel(repository: PantryRepository(store: store,
            limits: .init(payloadBytes: PantryRepository.ReadLimits.standard.payloadBytes, observations: 1), authorize: { true }),
            clock: { self.now })
        await model.load()
        let lot = try await add(model)
        await model.prepare(lotID: lot.id, action: .someLeft)
        XCTAssertNil(model.review)
        XCTAssertNil(model.pending)
        XCTAssertEqual(model.notice, .changeTooLarge)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(model.snapshot?.lots.first?.count, lot.count)
        await model.prepare(lotID: lot.id, action: .move(.freezer))
        XCTAssertNotNil(model.review)
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.notice, .saved)
        XCTAssertEqual(model.snapshot?.lots.first?.location, .freezer)
        XCTAssertEqual(model.snapshot?.lots.first?.count, lot.count)
        try await store.close()
    }

    func testReservationImpactRequiresAcknowledgmentAndQualitativeCountDoesNotFreeFood() async throws {
        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(store)
        await model.load()
        let lot = try await add(model)
        let claim = try await reserve(lot, store: store)
        await model.load()
        await model.prepare(lotID: lot.id, action: .someLeft)
        XCTAssertEqual(model.review?.affectedReservations.map(\.id), [claim.id])
        await model.confirmReview(acknowledgingReservations: false)
        XCTAssertEqual(model.notice, .reservationReviewRequired)
        XCTAssertNil(model.pending)
        XCTAssertEqual(model.snapshot?.lots.first?.count.quantity?.amount, try Rational(8))
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.snapshot?.lots.first?.count, .someLeft)
        XCTAssertNil(model.snapshot?.availability.lots.first?.free)
        XCTAssertEqual(model.snapshot?.reservations, [claim])
        await model.prepare(lotID: lot.id, action: .recount("3", .count))
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.snapshot?.availability.lots.first?.held?.amount, try Rational(2))
        XCTAssertEqual(model.snapshot?.availability.lots.first?.free?.amount, .one)
        await model.prepare(lotID: lot.id, action: .move(.freezer))
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.snapshot?.lots.first?.id, lot.id)
        XCTAssertEqual(model.snapshot?.lots.first?.location, .freezer)
        XCTAssertEqual(model.snapshot?.lots.first?.count.quantity?.amount, try Rational(3))
        try await store.close()
    }

    func testNewReservationMakesReviewedSaveStaleAndRequiresExplicitFreshReview() async throws {
        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(store)
        await model.load()
        let lot = try await add(model)
        await model.prepare(lotID: lot.id, action: .usedUp)
        let original = try XCTUnwrap(model.review)
        _ = try await reserve(lot, store: store)
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.pending?.command, original.command)
        XCTAssertEqual(model.pending?.reviewedInventoryRevision, original.before.state.revision)
        XCTAssertTrue(model.requiresFreshReview)
        XCTAssertFalse(model.canEdit)
        await model.load()
        XCTAssertEqual(model.pending?.command, original.command)
        XCTAssertEqual(model.pending?.reviewedInventoryRevision, original.before.state.revision)
        await model.retryPending()
        XCTAssertEqual(model.notice, .stale)
        await model.discardStaleReview()
        XCTAssertNil(model.pending)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(model.snapshot?.lots.first?.count.quantity?.amount, try Rational(8))
        await model.prepare(lotID: lot.id, action: .usedUp)
        XCTAssertNotEqual(model.review?.command.id, original.command.id)
        XCTAssertEqual(model.review?.affectedReservations.count, 1)
        try await store.close()
    }

    func testLockedDatabaseKeepsExactPendingInputAcrossRefreshAndRetry() async throws {
        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(store)
        await model.load()
        await model.prepareNewFood(name: "Milk", location: .fridge, amount: "1,5", unit: .liter)
        let review = try XCTUnwrap(model.review)
        var lock: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("pickup.sqlite").path, &lock), SQLITE_OK)
        defer { sqlite3_close(lock) }
        XCTAssertEqual(sqlite3_exec(lock, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.notice, .saveFailed)
        let pending = try XCTUnwrap(model.pending)
        XCTAssertEqual(pending.command, review.command)
        XCTAssertEqual(pending.reviewedInventoryRevision, review.before.state.revision)
        XCTAssertFalse(model.requiresFreshReview)
        model.cancelReview()
        XCTAssertEqual(model.pending, pending)
        XCTAssertEqual(sqlite3_exec(lock, "ROLLBACK", nil, nil, nil), SQLITE_OK)
        await model.load()
        XCTAssertEqual(model.pending, pending)
        await model.retryPending()
        XCTAssertNil(model.pending)
        XCTAssertEqual(model.snapshot?.lots.count, 1)
        XCTAssertEqual(model.snapshot?.lots.first?.count.quantity?.amount, try Rational(3, 2))
        await model.retryPending()
        let events = try await store.inventoryRecords(kind: .event)
        XCTAssertEqual(events.count, 1)
        try await store.close()
    }

    func testInactiveDoesNotActivateAndRevocationClearsAllPrivateState() async throws {
        let (inactiveDirectory, inactive) = try await database(active: false)
        defer { try? FileManager.default.removeItem(at: inactiveDirectory) }
        let unavailable = model(inactive)
        await unavailable.load()
        XCTAssertEqual(unavailable.phase, .migrationRequired)
        XCTAssertNil(unavailable.snapshot)
        let inactiveState = try await inactive.inventoryState()
        XCTAssertFalse(inactiveState.active)
        try await inactive.close()

        let (directory, store) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        var authorized = true
        let model = PantryModel(repository: PantryRepository(store: store, authorize: { authorized }), clock: { self.now })
        await model.load()
        let lot = try await add(model)
        await model.prepare(lotID: lot.id, action: .usedUp)
        authorized = false
        await model.confirmReview(acknowledgingReservations: true)
        XCTAssertEqual(model.phase, .accessDenied)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.review)
        XCTAssertNil(model.pending)
        XCTAssertNil(model.savedLotID)
        XCTAssertFalse(model.busy)
        authorized = true
        await model.load()
        XCTAssertEqual(model.snapshot?.lots.first?.count.quantity?.amount, try Rational(8))
        model.accessLost()
        XCTAssertNil(model.snapshot)
        try await store.close()
    }
}

@MainActor private final class DigestSchedulerSpy: PantryDigestScheduling {
    var granted = false
    var requests = 0
    var replacementCount = 0
    var interruptNextReplacement = false
    var delivered = Set<UUID>()
    var onRequest: (() -> Void)?
    var deliveries: [PantryDigestDelivery] = []
    var removed = Set<UUID>()
    var permissionDenied = false
    func alertStatus(for handle: UUID?, enabled: Bool) async -> PantryDailyAlertStatus {
        if permissionDenied { return .denied }
        guard enabled else { return .off }
        return deliveries.first { $0.handle == handle }.map { .scheduled($0.date) } ?? .unscheduled
    }
    func permission(request: Bool, presenting: PantryNotificationPresenter?) async throws -> Bool {
        if request { requests += 1; onRequest?() }
        return granted
    }
    func replace(_ deliveries: [PantryDigestDelivery], keepingDelivered: Set<UUID>) async throws {
        replacementCount += 1
        if interruptNextReplacement {
            interruptNextReplacement = false
            throw CancellationError()
        }
        delivered.formIntersection(keepingDelivered)
        self.deliveries = deliveries
    }
    func prune(keepingPending: Set<UUID>, keepingDelivered: Set<UUID>) async {
        deliveries.removeAll { !keepingPending.contains($0.handle) }
        delivered.formIntersection(keepingDelivered)
    }
    func remove(_ handles: Set<UUID>) async {
        removed.formUnion(handles)
        delivered.subtract(handles)
        deliveries.removeAll { handles.contains($0.handle) }
    }
}

extension PantryModelTests {
    func testReviewedFoodKeeperRangeReopensAndSourceChangesRetireOnlyDerivedDates() async throws {
        let (directory, db) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pantry = model(db)
        await pantry.load()
        await pantry.prepareNewFood(name: "Pollo enlatado", location: .fridge, amount: "2", unit: .count)
        await pantry.confirmReview(acknowledgingReservations: true)
        let lot = try XCTUnwrap(pantry.snapshot?.lots.first)
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let folder = directory.appendingPathComponent("ranges")
        let scheduler = DigestSchedulerSpy()
        scheduler.granted = true
        let digest = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
        let today = try MealDay(date: now, timeZoneIdentifier: "America/New_York")
        let yesterday = try MealDay(date: now.addingTimeInterval(-86_400), timeZoneIdentifier: today.timeZoneIdentifier)
        let reference = try FoodKeeperReference.bundled()
        func reviewed(_ start: MealDay) throws -> FoodKeeperReviewedRange {
            try XCTUnwrap(reference.reviewedRange(productID: 142, condition: .refrigeratedOpened, storage: .refrigerator,
                                                  event: .opened, start: start, asOf: today, historyConfirmed: true))
        }
        let original = try reviewed(yesterday)
        try await digest.saveRange(original, scope: scope, lot: lot, authorized: { true })
        try await digest.setAlerts(scope, enabled: true, minute: 600, authorized: { true })
        XCTAssertEqual(scheduler.deliveries.count, 1)
        let reopened = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
        let saved = try XCTUnwrap(reopened.document(scope).currentGuideRange(for: lot))
        XCTAssertEqual(saved, original)
        let matches = reference.search("chicken", language: .english)
        XCTAssertGreaterThan(matches.count, 1)
        XCTAssertTrue(matches.contains { $0.id == saved.productID })
        let lookup = FoodKeeperLookupContext(foodName: "Chicken", storage: .refrigerator, openedDay: nil, reviewedRange: saved)
        XCTAssertEqual(lookup.recordedStart(productID: 142, condition: .refrigeratedOpened), yesterday)
        XCTAssertNil(lookup.recordedStart(productID: 142, condition: .refrigeratedPurchased))
        XCTAssertNil(lookup.recordedStart(productID: 17, condition: .refrigeratedOpened))
        let other = PantryDigestScope(origin: scope.origin, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        XCTAssertNil(try reopened.document(other).currentGuideRange(for: lot))
        XCTAssertEqual(try reopened.document(scope).rules.first?.day, original.earliest)
        let corrected = try reviewed(today)
        try await reopened.saveRange(corrected, scope: scope, lot: lot, authorized: { true })
        XCTAssertEqual(try reopened.document(scope).rules.first?.day, corrected.earliest)
        await pantry.prepare(lotID: lot.id, action: .opened)
        await pantry.confirmReview(acknowledgingReservations: true)
        let openedLot = try XCTUnwrap(pantry.snapshot?.lots.first)
        try await reopened.reconcile(scope, lots: [openedLot])
        XCTAssertTrue(scheduler.deliveries.isEmpty)
        XCTAssertTrue(try reopened.document(scope).rules.isEmpty)
        XCTAssertFalse(try XCTUnwrap(reopened.document(scope).selections.first).applies(to: openedLot))
        XCTAssertNil(try reopened.document(scope).currentGuideRange(for: openedLot))
        try await reopened.saveDay(scope, lot: openedLot, day: original.latest, authorized: { true })
        try await reopened.saveRange(corrected, scope: scope, lot: openedLot, authorized: { true })
        XCTAssertNil(try reopened.document(scope).rules.first?.source)
        await pantry.prepare(lotID: lot.id, action: .move(.freezer))
        await pantry.confirmReview(acknowledgingReservations: true)
        let frozen = try XCTUnwrap(pantry.snapshot?.lots.first)
        try await reopened.reconcile(scope, lots: [frozen])
        XCTAssertEqual(try reopened.document(scope).rules.first?.day, original.latest)
        XCTAssertFalse(try XCTUnwrap(reopened.document(scope).selections.first).applies(to: frozen))
        XCTAssertNil(try reopened.document(scope).currentGuideRange(for: frozen))
        do {
            try await reopened.saveRange(corrected, scope: scope, lot: frozen, authorized: { true })
            XCTFail("A refrigerated range cannot be saved for a frozen lot")
        } catch PantryDigestFailure.changed {}
        try await reopened.saveRange(nil, scope: scope, lot: frozen, authorized: { true })
        XCTAssertTrue(try reopened.document(scope).selections.isEmpty)
        XCTAssertEqual(try reopened.document(scope).rules.first?.day, original.latest)
        try await reopened.erase(origin: db.workspaceID, whole: true, inventory: db)
        XCTAssertTrue(try reopened.document(scope).rules.isEmpty)
        try await db.close()
    }

    func testPrintedPackageDateRecognizesSelectedSpanishLabelAndPreservesCorrectionAcrossReopen() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 890, height: 250)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            UIColor.white.setFill()
            UIRectFill(bounds)
            for (index, text) in ["CONSUMO PREFERENTE", "2027-11-25", "LOTE 25840"].enumerated() {
                (text as NSString).draw(at: CGPoint(x: 25, y: 12 + index * 72),
                    withAttributes: [.font: UIFont.systemFont(ofSize: 40), .foregroundColor: UIColor.black])
            }
        }
        let bytes = try XCTUnwrap(image.pngData())
        let recognized = try await OnDeviceTextCapture().recognize(bytes)
        let selected = recognized.text.components(separatedBy: .newlines).prefix(2).joined(separator: "\n")
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let zone = "Europe/Madrid"
        let draft = try PrintedPackageDate.reviewingPhoto(selected, digest: digest, zone: zone)
        XCTAssertEqual(draft.meaning, .bestBefore)
        XCTAssertEqual(draft.day?.iso8601, "2027-11-25")
        XCTAssertFalse(try XCTUnwrap(draft.selectedPhotoText).contains("25840"))
        XCTAssertEqual(PrintedPackageDate.proposedDay(in: "25 de noviembre de 2027", zone: zone), draft.day)
        for wording in ["03/04/27", "JAN 2027", "2027-02-29", "2027-11-24 2027-11-25"] {
            XCTAssertNil(PrintedPackageDate.proposedDay(in: wording, zone: zone))
        }
        XCTAssertEqual(PrintedDateMeaning.suggested(for: "Packed on / best before"), .other)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let lot = UUID()
        let scope = PantryDigestScope(origin: UUID(), identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let store = PantryPackageDateStore(folder: folder)
        let corrected = PrintedPackageDate(wording: "Consumo preferente: 26 NOV 2027", meaning: .bestBefore,
            day: try MealDay(year: 2027, month: 11, day: 26, timeZoneIdentifier: zone),
            selectedPhotoText: draft.selectedPhotoText, photoDigest: digest)
        try store.replace(nil, with: corrected, scope: scope, lot: lot, authorized: { true })
        let reopened = PantryPackageDateStore(folder: folder)
        XCTAssertEqual(try reopened.load(scope, lot: lot), corrected)
        XCTAssertThrowsError(try reopened.replace(nil, with: draft, scope: scope, lot: lot, authorized: { true }))
        XCTAssertThrowsError(try reopened.replace(corrected, with: nil, scope: scope, lot: lot, authorized: { false }))
        try reopened.replace(corrected, with: nil, scope: scope, lot: lot, authorized: { true })
        XCTAssertNil(try reopened.load(scope, lot: lot))
    }

    func testPrivatePrintedLabelKeepsManualCheckAcrossMoveAndFollowsLotAndOriginErasure() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = model(db)
        await model.load()
        let lot = try await add(model)
        let origin = db.workspaceID
        func scope(_ origin: UUID) -> PantryDigestScope {
            .init(origin: origin, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        }
        let adult = scope(origin), anotherAdult = scope(origin), otherWorkspace = scope(UUID())
        let folder = dir.appendingPathComponent("labels")
        let digest = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let store = digest.packageDates
        let printed = PrintedPackageDate(wording: "BEST BY 03/04", meaning: .bestBefore, day: nil, selectedPhotoText: nil, photoDigest: nil)
        let check = try MealDay(year: 2027, month: 8, day: 5, timeZoneIdentifier: "America/New_York")
        try await digest.saveDay(adult, lot: lot, day: check, authorized: { true })
        try store.replace(nil, with: printed, scope: adult, lot: lot.id, authorized: { true })
        XCTAssertNil(try store.load(anotherAdult, lot: lot.id))
        XCTAssertNil(try store.load(otherWorkspace, lot: lot.id))
        let removedLot = UUID()
        for owner in [adult, anotherAdult, otherWorkspace] {
            try store.replace(nil, with: printed, scope: owner, lot: removedLot, authorized: { true })
        }
        XCTAssertEqual(try digest.document(adult).rules.first?.day, check)
        XCTAssertTrue(try digest.document(adult).selections.isEmpty)
        await model.prepare(lotID: lot.id, action: .move(.freezer))
        await model.confirmReview(acknowledgingReservations: true)
        try await digest.reconcile(adult, lots: try XCTUnwrap(model.snapshot?.lots))
        try await digest.erase(origin: origin, whole: false, inventory: db)
        XCTAssertEqual(try store.load(adult, lot: lot.id), printed)
        XCTAssertNil(try store.load(adult, lot: removedLot))
        XCTAssertNil(try store.load(anotherAdult, lot: removedLot))
        XCTAssertEqual(try digest.document(adult).rules.first?.day, check)
        try await digest.erase(origin: origin, whole: true, inventory: db)
        XCTAssertNil(try store.load(adult, lot: lot.id))
        XCTAssertEqual(try store.load(otherWorkspace, lot: removedLot), printed)
        try await db.close()
    }

    func testColdPantryOpensWithManualDateWhileSystemNotificationCleanupIsBlocked() async throws {
        let (directory, db) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = model(db)
        await original.load()
        let lot = try await add(original, name: "Cranberry beans")
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let folder = directory.appendingPathComponent("digest")
        let saved = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let day = try MealDay(year: 2027, month: 3, day: 14, timeZoneIdentifier: "America/New_York")
        try await saved.saveDay(scope, lot: lot, day: day, authorized: { true })
        let handle = try XCTUnwrap(saved.document(scope).rules.first?.handle)
        let identifier = PantryDigestNotifications.prefix + handle.uuidString
        let started = expectation(description: "Notification cleanup started")
        let release = DispatchSemaphore(value: 0)
        let system = PantryDigestNotifications(isolated: false) { pending, delivered in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertEqual(pending, [identifier])
            XCTAssertEqual(delivered, [identifier])
            started.fulfill()
            XCTAssertEqual(release.wait(timeout: .now() + 10), .success)
        }
        let reopened = PantryDigestStore(folder: folder, scheduler: system)
        let cleanup = Task { try await reopened.reconcile(scope, lots: [lot]) }
        await fulfillment(of: [started], timeout: 5)

        let coldPantry = model(db)
        await coldPantry.loadOnAppearance(accessAllowed: true)
        XCTAssertEqual(coldPantry.snapshot?.lots.map(\.id), [lot.id])
        XCTAssertEqual(try reopened.document(scope).rules.map(\.day), [day])
        release.signal()
        try await cleanup.value
        try await db.close()
    }

    func testDigestDenialKeepsManualDatesAndConfirmedDailyGroupSurvivesReopen() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = model(db)
        await model.load()
        let first = try await add(model), second = try await add(model, name: "Lentils")
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil))
        let day = try MealDay(year: 2027, month: 3, day: 14, timeZoneIdentifier: "America/New_York")
        let spy = DigestSchedulerSpy(), folder = dir.appendingPathComponent("digest")
        let digest = PantryDigestStore(folder: folder, scheduler: spy, now: { self.now })
        try await digest.saveDay(scope, lot: first, day: day, authorized: { true })
        let travelDay = try MealDay(year: day.year, month: day.month, day: day.day, timeZoneIdentifier: "Europe/Madrid")
        try await digest.saveDay(scope, lot: second, day: travelDay, authorized: { true })
        let access = PantryDigestAccess(scope: scope, authorized: { true })
        let off = try await digest.alertStatus(for: first.id, access: access)
        XCTAssertEqual(off, .off)
        spy.permissionDenied = true
        let denied = try await digest.alertStatus(for: first.id, access: access)
        XCTAssertEqual(denied, .denied)
        XCTAssertEqual(spy.requests, 0)
        XCTAssertEqual(spy.replacementCount, 0)
        XCTAssertTrue(spy.deliveries.isEmpty)
        do {
            try await digest.setAlerts(scope, enabled: true, minute: 570, timeZone: try XCTUnwrap(TimeZone(identifier: day.timeZoneIdentifier)), authorized: { true })
            XCTFail("Denied permission enabled this digest")
        } catch PantryDigestFailure.denied {}
        XCTAssertFalse(try digest.document(scope).enabled)
        XCTAssertEqual(try digest.document(scope).rules.count, 2)
        spy.permissionDenied = false
        spy.granted = true
        try await digest.setAlerts(scope, enabled: true, minute: 570, timeZone: try XCTUnwrap(TimeZone(identifier: day.timeZoneIdentifier)), authorized: { true })
        XCTAssertEqual(spy.deliveries.count, 1)
        let fire = try XCTUnwrap(spy.deliveries.first)
        let scheduled = try await digest.alertStatus(for: second.id, access: access)
        XCTAssertEqual(scheduled, .scheduled(fire.date))
        spy.deliveries = []
        let unscheduled = try await digest.alertStatus(for: first.id, access: access)
        XCTAssertEqual(unscheduled, .unscheduled)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = try XCTUnwrap(TimeZone(identifier: day.timeZoneIdentifier))
        XCTAssertEqual(cal.component(.hour, from: fire.date), 9)
        XCTAssertEqual(cal.component(.minute, from: fire.date), 30)
        let reopened = PantryDigestStore(folder: folder, scheduler: spy, now: { self.now })
        try await reopened.reconcile(scope, lots: try XCTUnwrap(model.snapshot).lots)
        XCTAssertEqual(spy.deliveries, [fire])
        XCTAssertEqual(spy.requests, 2)
        await model.prepare(lotID: first.id, action: .usedUp)
        await model.confirmReview(acknowledgingReservations: true)
        try await reopened.reconcile(scope, lots: try XCTUnwrap(model.snapshot).lots)
        XCTAssertEqual(try reopened.document(scope).rules.map(\.lotID), [second.id])
        XCTAssertEqual(spy.deliveries, [fire])
        try await reopened.saveDay(scope, lot: second, day: nil, authorized: { true })
        XCTAssertTrue(spy.deliveries.isEmpty)
        try await db.close()
    }

    func testFullDiscardUndoRestoresManualDateAndSingleAlertAfterReopen() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pantry = model(db)
        await pantry.load()
        let first = try await add(pantry, name: "Huevos", amount: "2")
        let other = try await add(pantry, name: "Arroz")
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        let spy = DigestSchedulerSpy()
        spy.granted = true
        let folder = dir.appendingPathComponent("digest")
        let digest = PantryDigestStore(folder: folder, scheduler: spy, now: { self.now })
        let day = try MealDay(date: now.addingTimeInterval(86_400), timeZoneIdentifier: "UTC")
        try await digest.saveDay(scope, lot: first, day: day, authorized: { true })
        try await digest.setAlerts(scope, enabled: true, minute: 540, timeZone: .gmt, authorized: { true })
        let alert = try XCTUnwrap(spy.deliveries.first)
        spy.delivered.insert(alert.handle)

        await pantry.preparePortion(.discard(amount: first.count.quantity, reason: nil), from: first)
        await pantry.confirmReview(acknowledgingReservations: true)
        let discarded = try XCTUnwrap(pantry.snapshot?.lots)
        try await digest.reconcile(scope, lots: discarded)
        XCTAssertTrue(try digest.document(scope).rules.isEmpty)
        XCTAssertTrue(spy.deliveries.isEmpty)
        XCTAssertTrue(spy.delivered.isEmpty)

        let reopened = PantryDigestStore(folder: folder, scheduler: spy, now: { self.now })
        let reloaded = model(db)
        await reloaded.load()
        let lots = try XCTUnwrap(reloaded.snapshot?.lots)
        let empty = try XCTUnwrap(lots.first { $0.id == first.id })
        XCTAssertEqual(empty.count.quantity?.amount, .zero)
        let undo = try XCTUnwrap(empty.discardUndo)
        try await reopened.reconcile(scope, lots: lots)
        XCTAssertTrue(try reopened.document(scope).earliestHomeChecks(lots: lots, now: now, zone: .gmt).isEmpty)
        XCTAssertTrue(spy.deliveries.isEmpty)
        // A new batch on this day must share the same notification when the first returns.
        try await reopened.saveDay(scope, lot: other, day: day, authorized: { true })
        XCTAssertEqual(try reopened.document(scope).rules.map(\.lotID), [other.id])
        await reloaded.preparePortion(.undoDiscard(eventID: undo.eventID), from: empty)
        await reloaded.confirmReview(acknowledgingReservations: true)
        let restored = try XCTUnwrap(reloaded.snapshot?.lots)
        try await reopened.reconcile(scope, lots: restored)
        let checks = try reopened.document(scope).rules
        XCTAssertEqual(Set(checks.map(\.lotID)), [first.id, other.id])
        XCTAssertEqual(checks.first(where: { $0.lotID == first.id })?.day, day)
        XCTAssertEqual(spy.deliveries, [alert])
        try await reopened.saveDay(scope, lot: other, day: nil, authorized: { true })
        XCTAssertEqual(spy.deliveries, [alert])
        XCTAssertEqual(spy.requests, 1)
        try await db.close()
    }

    func testDiscardedDateCannotReturnAfterRecountOrErasure() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pantry = model(db)
        await pantry.load()
        let original = try await add(pantry)
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        let digest = PantryDigestStore(folder: dir.appendingPathComponent("digest"), scheduler: DigestSchedulerSpy())
        let day = try MealDay(date: now.addingTimeInterval(86_400), timeZoneIdentifier: "UTC")
        let noChecks = try digest.document(scope)
        func discard(_ lot: InventoryLot) async throws {
            try await digest.saveDay(scope, lot: lot, day: day, authorized: { true })
            await pantry.preparePortion(.discard(amount: lot.count.quantity, reason: nil), from: lot)
            await pantry.confirmReview(acknowledgingReservations: true)
            try await digest.reconcile(scope, lots: try XCTUnwrap(pantry.snapshot?.lots))
            let paused = try digest.document(scope)
            XCTAssertTrue(paused.rules.isEmpty)
            XCTAssertNotEqual(paused, noChecks)
        }
        try await discard(original)
        await pantry.prepare(lotID: original.id, action: .recount("8", .count))
        await pantry.confirmReview(acknowledgingReservations: true)
        let replenished = try XCTUnwrap(pantry.snapshot?.lots.first)
        XCTAssertEqual(replenished.count, original.count)
        try await digest.reconcile(scope, lots: [replenished])
        XCTAssertEqual(try digest.document(scope), noChecks)

        try await discard(replenished)
        var entries: [InventoryErasureEntry] = []
        for kind in [InventoryRecordKind.lot, .observation, .event, .sourceLink] {
            let records = try await db.inventoryRecords(kind: kind)
            entries += records.map { .record(.init(key: $0.key, expectedRevision: $0.revision)) }
        }
        let state = try await db.inventoryState()
        let token = try await db.inventorySourceToken()
        _ = try await db.eraseInventory(workspaceID: db.workspaceID, operationID: UUID(),
            expectedRevision: state.revision, sourceToken: token, entries: entries, at: now)
        try await digest.erase(origin: db.workspaceID, whole: false, inventory: db)
        XCTAssertEqual(try digest.document(scope), noChecks)
        try await db.close()
    }

    func testEarliestCheckGroupsExactBatchesByCivilDayAcrossTimeZones() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pantry = model(db)
        await pantry.load()
        let first = try await add(pantry, name: "Lentejas")
        await pantry.prepareNewFood(name: first.name, existingFoodID: first.foodID, location: .fridge, amount: "2", unit: .count)
        await pantry.confirmReview(acknowledgingReservations: true)
        let second = try XCTUnwrap(pantry.snapshot?.lots.first { $0.id != first.id })
        let later = try await add(pantry, name: "Arroz")
        let owner = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        var doc = PantryDigestDocument(.init(origin: db.workspaceID, identity: owner))
        let newYork = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let today = try MealDay(year: 2027, month: 3, day: 14, timeZoneIdentifier: newYork.identifier)
        let mexico = try MealDay(year: 2027, month: 3, day: 14, timeZoneIdentifier: "America/Mexico_City")
        let tomorrow = try MealDay(year: 2027, month: 3, day: 15, timeZoneIdentifier: newYork.identifier)
        try doc.set(lot: first, day: today)
        try doc.set(lot: second, day: mexico)
        try doc.set(lot: later, day: tomorrow)
        let beforeMidnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-14T04:30:00Z"))
        let checks = doc.earliestHomeChecks(lots: [later, second, first], now: beforeMidnight, zone: newYork)
        let shelfChecks = doc.earliestHomeChecks(lots: [later, second, first], now: beforeMidnight, zone: newYork, location: .fridge)
        XCTAssertEqual(shelfChecks.map(\.lot.id), [second.id])
        XCTAssertTrue(doc.earliestHomeChecks(lots: [first, second], now: beforeMidnight, zone: newYork, location: .freezer).isEmpty)

        XCTAssertEqual(Set(checks.map(\.lot.id)), [first.id, second.id])
        XCTAssertEqual(Set(checks.map(\.lot.location)), [.fridge, .cupboard])
        XCTAssertEqual(Set(checks.map(\.sourceTitle)), [pantryText("Your check date")])
        XCTAssertEqual(checks[0].checkTitle(now: beforeMidnight, zone: newYork), pantryFormat("Check on %@", checks[0].dateLabel))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnightUTC = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-14T00:00:00Z"))
        for now in [midnightUTC.addingTimeInterval(-1), midnightUTC] {
            XCTAssertEqual(Set(doc.earliestHomeChecks(lots: [first, second, later], now: now, zone: utc).map(\.lot.id)),
                           [first.id, second.id])
        }
        XCTAssertEqual(checks[0].checkTitle(now: midnightUTC, zone: utc), pantryText("Check today"))
        XCTAssertEqual(checks[0].checkTitle(now: midnightUTC, zone: newYork), pantryFormat("Check on %@", checks[0].dateLabel))
        let afternoon = beforeMidnight.addingTimeInterval(36_000)
        XCTAssertEqual(checks[0].checkTitle(now: afternoon, zone: newYork), pantryText("Check today"))
        XCTAssertEqual(checks[0].checkTitle(now: afternoon.addingTimeInterval(86_400), zone: newYork),
                       pantryFormat("Check from %@", checks[0].dateLabel))
        XCTAssertEqual(doc.earliestHomeChecks(lots: [first, later], now: afternoon, zone: newYork).map(\.lot.id), [first.id])
        var otherScope = PantryDigestDocument(.init(origin: UUID(), identity: owner))
        otherScope.rules = doc.rules
        XCTAssertTrue(otherScope.earliestHomeChecks(lots: [first, second, later], now: afternoon, zone: newYork).isEmpty)
        try await db.close()
    }

    func testDigestPermissionScopeAndDateChangesReplaceAlertsWhileKeepingInAppChoices() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = model(db); await model.load()
        let lot = try await add(model)
        let owner = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let scope = PantryDigestScope(origin: db.workspaceID, identity: owner)
        let scheduler = DigestSchedulerSpy(); scheduler.granted = true
        let folder = dir.appendingPathComponent("digest")
        let digest = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let first = try MealDay(year: 2027, month: 12, day: 11, timeZoneIdentifier: zone.identifier)
        let later = try MealDay(year: 2027, month: 12, day: 12, timeZoneIdentifier: zone.identifier)
        try await digest.saveDay(scope, lot: lot, day: first, authorized: { true })
        let document = try digest.document(scope)
        let checkDay = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-12-11T05:00:00Z"))
        XCTAssertEqual(try document.homeSummaryCount(lots: [lot], now: checkDay, zone: zone), 1)
        XCTAssertEqual(try document.homeSummaryCount(lots: [lot], now: checkDay.addingTimeInterval(-1), zone: zone), 0)
        XCTAssertEqual(try document.homeSummaryCount(lots: [], now: checkDay, zone: zone), 0)
        let preview = try XCTUnwrap(document.earliestHomeChecks(lots: [lot], now: checkDay, zone: zone).first)
        XCTAssertEqual(preview.lot, lot)
        XCTAssertNil(preview.rule.source, "A personal check must stay distinct from estimated storage guidance")
        let firstShown = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-12-09T05:00:00Z"))
        XCTAssertEqual(document.earliestHomeChecks(lots: [lot], now: firstShown, zone: zone).first?.rule.day, first)
        XCTAssertNil(document.earliestHomeChecks(lots: [lot], now: firstShown.addingTimeInterval(-1), zone: zone).first)
        XCTAssertNil(document.earliestHomeChecks(lots: [], now: checkDay, zone: zone).first)
        var unverifiedGuide = document
        unverifiedGuide.rules[0].source = .foodKeeper
        XCTAssertNil(unverifiedGuide.earliestHomeChecks(lots: [lot], now: checkDay, zone: zone).first)
        XCTAssertFalse(document.enabled, "Reviewed dates can be summarized independently of notification permission")
        var allowed = true
        scheduler.onRequest = { allowed = false }
        do {
            try await digest.setAlerts(scope, enabled: true, minute: 600, timeZone: zone, authorized: { allowed })
            XCTFail("A late system grant cannot enable another session")
        } catch PantryDigestFailure.changed {}
        XCTAssertFalse(try digest.document(scope).enabled)
        XCTAssertTrue(scheduler.deliveries.isEmpty)
        scheduler.onRequest = nil
        try await digest.setAlerts(scope, enabled: true, minute: 600, timeZone: zone, authorized: { true })
        let before = try XCTUnwrap(scheduler.deliveries.first)
        // A notification already shown for this date must still open the digest after saving the same day.
        scheduler.delivered.insert(before.handle)
        let afterDelivery = PantryDigestStore(folder: folder, scheduler: scheduler, now: { before.date.addingTimeInterval(1) })
        try await afterDelivery.saveDay(scope, lot: lot, day: first, authorized: { true })
        XCTAssertTrue(scheduler.deliveries.isEmpty)
        XCTAssertEqual(try digest.document(scope).rules.first?.handle, before.handle)
        XCTAssertTrue(scheduler.delivered.contains(before.handle))
        try await afterDelivery.saveDay(scope, lot: lot, day: later, authorized: { true })
        XCTAssertFalse(scheduler.delivered.contains(before.handle))
        let replacement = try XCTUnwrap(scheduler.deliveries.first)
        XCTAssertEqual(scheduler.deliveries.count, 1)
        XCTAssertNotEqual(before.handle, replacement.handle)
        XCTAssertEqual(replacement.date.timeIntervalSince(before.date), 86_400)
        scheduler.granted = false
        try await digest.reconcile(scope, lots: [lot])
        XCTAssertTrue(scheduler.deliveries.isEmpty)
        XCTAssertTrue(digest.notificationsUnavailable)
        XCTAssertEqual(try digest.document(scope).rules.first?.day, later)
        let travelZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        try await digest.setAlerts(scope, enabled: false, minute: 240, timeZone: travelZone, authorized: { true })
        let disabled = try digest.document(scope)
        XCTAssertFalse(disabled.enabled)
        XCTAssertEqual(disabled.minute, 600)
        XCTAssertEqual(disabled.digestZone, zone.identifier)
        XCTAssertEqual(try digest.document(scope).rules.first?.day, later)
        try await db.close()
    }

    func testScopeChangeCancelsOrphanedDigestAfterInterruptedDateCorrection() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pantry = model(db)
        await pantry.load()
        let lot = try await add(pantry)
        let original = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        let other = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        let day = try MealDay(year: 2027, month: 6, day: 1, timeZoneIdentifier: "America/New_York")
        let corrected = try MealDay(year: 2027, month: 6, day: 2, timeZoneIdentifier: day.timeZoneIdentifier)
        let folder = dir.appendingPathComponent("digest")
        let scheduler = DigestSchedulerSpy()
        scheduler.granted = true
        for alreadyDelivered in [false, true] {
            let store = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
            try await store.saveDay(original, lot: lot, day: day, authorized: { true })
            try await store.setAlerts(original, enabled: true, minute: 600, authorized: { true })
            let oldHandle = try XCTUnwrap(scheduler.deliveries.first?.handle)
            if alreadyDelivered {
                scheduler.deliveries.removeAll()
                scheduler.delivered.insert(oldHandle)
            }
            // Stop between the atomic date write and the notification center's replacement.
            scheduler.interruptNextReplacement = true
            do {
                try await store.saveDay(original, lot: lot, day: corrected, authorized: { true })
                XCTFail("The interrupted replacement unexpectedly completed")
            } catch is CancellationError {}

            let reopened = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
            let rule = try XCTUnwrap(reopened.document(original).rules.first)
            XCTAssertEqual(rule.day, corrected)
            XCTAssertNotEqual(rule.handle, oldHandle)
            XCTAssertTrue(try reopened.document(other).rules.isEmpty)
            try await reopened.reconcile(other, lots: [lot])
            XCTAssertTrue(scheduler.deliveries.isEmpty, "The previous shopper's pending alert survived")
            XCTAssertTrue(scheduler.delivered.isEmpty, "The previous shopper's delivered alert survived")
            XCTAssertEqual(try reopened.document(original).rules.first?.day, corrected)
        }
        try await db.close()
    }

    func testDisableAndWholeErasurePruneUnlistedDigestRequestsAndPreserveAnotherOrigin() async throws {
        try await verifyInterruptedDigestCleanup(corruptUnrelated: false)
    }

    func testCorruptUnrelatedDigestDoesNotBlockOptOutOrWholeOriginErasure() async throws {
        try await verifyInterruptedDigestCleanup(corruptUnrelated: true)
    }

    private func verifyInterruptedDigestCleanup(corruptUnrelated: Bool) async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let pantry = model(db)
        await pantry.load()
        let lot = try await add(pantry)
        let owner = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let original = PantryDigestScope(origin: db.workspaceID, identity: owner)
        let (otherDir, otherDB) = try await database()
        defer { try? FileManager.default.removeItem(at: otherDir) }
        let otherPantry = model(otherDB)
        await otherPantry.load()
        let otherLot = try await add(otherPantry, name: "Rice")
        let other = PantryDigestScope(origin: otherDB.workspaceID, identity: owner)
        let day = try MealDay(year: 2027, month: 6, day: 1, timeZoneIdentifier: "America/New_York")
        let corrected = try MealDay(year: 2027, month: 6, day: 2, timeZoneIdentifier: day.timeZoneIdentifier)
        for (erase, keepOther) in [(false, true), (true, true), (true, false)] {
            let folder = dir.appendingPathComponent(UUID().uuidString)
            let scheduler = DigestSchedulerSpy()
            scheduler.granted = true
            let store = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
            var surviving: [PantryDigestDelivery] = []
            if keepOther {
                try await store.saveDay(other, lot: otherLot, day: day, authorized: { true })
                try await store.setAlerts(other, enabled: true, minute: 600, authorized: { true })
                surviving = [try XCTUnwrap(scheduler.deliveries.first)]
            }
            try await store.saveDay(original, lot: lot, day: day, authorized: { true })
            try await store.setAlerts(original, enabled: true, minute: 600, authorized: { true })
            let oldHandle = try XCTUnwrap(scheduler.deliveries.first?.handle)
            scheduler.interruptNextReplacement = true
            do {
                try await store.saveDay(original, lot: lot, day: corrected, authorized: { true })
                XCTFail("The interrupted replacement unexpectedly completed")
            } catch is CancellationError {}

            // Include an independent, still-valid registration in both OS inventories.
            scheduler.deliveries.append(contentsOf: surviving)
            let survivingHandles = Set(surviving.map(\.handle))
            scheduler.delivered = survivingHandles.union([oldHandle])
            let corruptURL = folder.appendingPathComponent(UUID().uuidString + "-" + original.owner + ".json")
            let unreadable = Data("incomplete private digest".utf8)
            if corruptUnrelated {
                try unreadable.write(to: corruptURL)
                let unknown = UUID()
                scheduler.deliveries.append(.init(handle: unknown, date: now, zone: .current))
                scheduler.delivered.insert(unknown)
            }
            let reopened = PantryDigestStore(folder: folder, scheduler: scheduler, now: { self.now })
            if erase {
                try await reopened.erase(origin: original.origin, whole: true, inventory: db)
                XCTAssertTrue(try reopened.document(original).rules.isEmpty)
            } else {
                try await reopened.setAlerts(original, enabled: false, minute: 600, authorized: { true })
                XCTAssertEqual(try reopened.document(original).rules.first?.day, corrected)
            }
            XCTAssertFalse(try reopened.document(original).enabled)
            XCTAssertEqual(scheduler.deliveries, surviving)
            XCTAssertEqual(scheduler.delivered, survivingHandles)
            XCTAssertEqual(try reopened.document(other).enabled, keepOther)
            if corruptUnrelated { XCTAssertEqual(try Data(contentsOf: corruptURL), unreadable) }
        }
        try await otherDB.close()
        try await db.close()
    }

    func testOpenShelfSaveSurvivesItsOwnSnapshotRefreshAndRejectsAChangedOwner() async throws {
        let (directory, store) = try await database()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        cleanup.track(store)
        let owner = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let scope = PantryDigestScope(origin: store.workspaceID, identity: owner)
        var current = true, sameOwner = true
        let opened = PantryDigestAccess(scope: scope, snapshotIsCurrent: { current }, authorized: { sameOwner })
        weak var savingModel: PantryModel?
        let model = PantryModel(repository: PantryRepository(store: store, authorize: { sameOwner }), clock: { self.now },
            willMutateOrRecover: {
                current = false
                guard let savingModel else { return XCTFail("The shelf editor lost its model.") }
                let retained = PantryShelfView.editorAccess(opened: opened, current: nil, scene: .active,
                    workspace: savingModel.snapshot?.state.workspaceID, saving: savingModel.busy)
                if retained == nil { savingModel.accessLost() }
                XCTAssertEqual(retained?.scope, scope)
                XCTAssertEqual(retained?.authorized(), false)
            }, didSave: { current = true })
        savingModel = model
        await model.load()
        let token = model.generation
        var batch = PantryProductBatch(workspaceID: scope.origin)
        XCTAssertTrue(try batch.addManual(name: "Milk", code: nil))
        batch.candidates[0].onePackageUnknown = true
        let review = try await model.reviewHomePacks(batch)
        try await model.saveReceipt(review)
        XCTAssertEqual(model.generation, token)
        XCTAssertEqual(model.snapshot?.lots.map(\.id), [batch.candidates[0].id])
        XCTAssertTrue(opened.authorized())
        current = false
        XCTAssertNil(PantryShelfView.editorAccess(opened: opened, current: nil, scene: .active, workspace: scope.origin, saving: false))
        XCTAssertNil(PantryShelfView.editorAccess(opened: opened, current: nil, scene: .background, workspace: scope.origin, saving: true))
        XCTAssertNil(PantryShelfView.editorAccess(opened: opened, current: nil, scene: .active, workspace: UUID(), saving: true))
        sameOwner = false
        XCTAssertNil(PantryShelfView.editorAccess(opened: opened, current: nil, scene: .active, workspace: scope.origin, saving: true))
    }

    func testShelfRecountWaitsForAuthorizedRefreshThenMarksOnlyTheReviewedObservation() async throws {
        let (directory, db) = try await database()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        cleanup.track(db)
        let originalModel = model(db)
        await originalModel.load()
        let original = try await add(originalModel, name: "Jitomates", amount: "4")
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        var current = true
        let access = PantryDigestAccess(scope: scope, snapshotIsCurrent: { current }, authorized: { true })
        let folder = directory.appendingPathComponent("shelf")
        let digest = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let session = PantryShelfCount(id: UUID(), name: "Estante alto", location: original.location,
                                       batches: [.init(id: original.id, revision: original.revision)])
        try digest.updateShelf(nil, next: session, access: access)

        weak var saving: PantryModel?
        var edit: PantryShelfEdit?
        var observedRefresh = false
        let editor = PantryModel(repository: PantryRepository(store: db, authorize: { true }), clock: { self.now },
            willMutateOrRecover: { current = false }, didSave: {
                guard let saving, let edit else { return XCTFail("Missing the reviewed shelf edit.") }
                XCTAssertEqual(saving.savedLotID, original.id)
                XCTAssertFalse(edit.ready(model: saving, access: nil))
                XCTAssertFalse(edit.ready(model: saving, access: access))
                observedRefresh = true
                await Task.yield()
                current = true
            })
        saving = editor
        await editor.load()
        await editor.prepare(lotID: original.id, action: .recount("3", .count))
        let proposed = try XCTUnwrap(editor.review?.proposedLot)
        let pending = PantryShelfEdit(session: session, adding: false, scope: scope, proposed: proposed)
        edit = pending
        await editor.confirmReview(acknowledgingReservations: false)
        XCTAssertTrue(observedRefresh)
        XCTAssertEqual(try digest.document(scope).shelf, session)
        XCTAssertTrue(pending.ready(model: editor, access: access))
        let other = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        let changedOwner = PantryDigestAccess(scope: other, authorized: { true })
        XCTAssertFalse(pending.ready(model: editor, access: changedOwner))
        XCTAssertThrowsError(try pending.record(model: editor, access: changedOwner, store: digest))
        try pending.record(model: editor, access: access, store: digest)
        let reopened = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let complete = try XCTUnwrap(reopened.document(scope).shelf)
        XCTAssertEqual(complete.answer(for: proposed), .recounted)
        XCTAssertEqual(proposed.count.quantity?.amount.description, "3")
        XCTAssertNil(complete.answer(for: original))

        // A later recount of the very same lot must still be flagged for the shelf.
        await editor.prepare(lotID: original.id, action: .recount("2", .count))
        await editor.confirmReview(acknowledgingReservations: false)
        let newer = try XCTUnwrap(editor.snapshot?.lots.first { $0.id == original.id })
        try pending.record(model: editor, access: access, store: reopened)
        XCTAssertNil(try reopened.document(scope).shelf?.answer(for: newer))
        XCTAssertEqual(try reopened.document(scope).shelf, complete)
    }

    func testFoundFoodUsesActivePrivatePlaceAndOnlyCreditsTheReviewedShelf() async throws {
        let (dir, db) = try await database()
        let cleanup = SQLiteFixtureDirectory(dir, test: self)
        cleanup.track(db)
        let editor = model(db)
        await editor.load()
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        var unlocked = true
        let access = PantryDigestAccess(scope: scope, authorized: { unlocked })
        let folder = dir.appendingPathComponent("counts")
        let store = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let exact = PantryPlace(location: .cupboard, namedPlace: .init(storage: "Repisa", drawer: "A"))
        let other = PantryPlace(location: .cupboard, namedPlace: .init(storage: "Repisa", drawer: "B"))
        let session = PantryShelfCount(id: UUID(), name: "Monday", location: .cupboard, batches: [], exactPlace: exact)
        try store.updateShelf(nil, next: session, access: access)
        let reopened = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        XCTAssertFalse(session.isActive(in: reopened, access: access, workspace: UUID()))
        unlocked = false
        XCTAssertFalse(session.isActive(in: reopened, access: access, workspace: db.workspaceID))
        unlocked = true
        XCTAssertTrue(session.isActive(in: reopened, access: access, workspace: db.workspaceID))
        for (food, place) in [("Rice", other), ("Corn", session.defaultPlace)] {
            await editor.prepareNewFood(name: food, location: place.location, amount: "2", unit: .count, namedPlace: place.namedPlace)
            let proposed = try XCTUnwrap(editor.review?.proposedLot)
            XCTAssertTrue(place.matches(proposed))
            let change = PantryShelfEdit(session: session, adding: true, scope: scope, proposed: proposed)
            await editor.confirmReview(acknowledgingReservations: false)
            let progress = try change.record(model: editor, access: access, store: reopened)
            XCTAssertEqual(progress, place == exact ? .recorded : .elsewhere)
            let saved = try XCTUnwrap(editor.snapshot?.lots.first { $0.id == proposed.id })
            XCTAssertTrue(place.matches(saved))
            let current = try XCTUnwrap(reopened.document(scope).shelf)
            XCTAssertEqual(current.answer(for: saved), place == exact ? .recounted : nil)
        }
        let marked = try XCTUnwrap(reopened.document(scope).shelf)
        XCTAssertEqual(marked.batches.count, 1)
        XCTAssertFalse(session.isActive(in: reopened, access: access, workspace: db.workspaceID))
        let id = try XCTUnwrap(marked.batches.first?.id)
        var batch = PantryProductBatch(workspaceID: db.workspaceID, sourceShelf: marked)
        XCTAssertTrue(try batch.addManual(name: "Beans", code: nil))
        batch.locateNewRows(from: 0, on: marked)
        let draft = PantryScanDraft(batch: batch, atHome: true, merchant: "", retailer: "", purchaseDate: now, purchaseZone: .gmt)
        try reopened.packMemory.updateDraft(draft, replacing: nil, access: access)
        XCTAssertEqual(try store.packMemory.scanDraft(scope)?.value.batch.sourceShelf, marked)
        await editor.prepare(lotID: id, action: .move(.freezer))
        await editor.confirmReview(acknowledgingReservations: false)
        let moved = try XCTUnwrap(editor.snapshot?.lots.first { $0.id == id })
        XCTAssertFalse(marked.includes(moved))
        try await reopened.erase(origin: db.workspaceID, whole: false, inventory: db)
        XCTAssertNil(try store.document(scope).shelf)
        XCTAssertNil(try store.packMemory.scanDraft(scope))
        XCTAssertFalse(marked.isActive(in: store, access: access, workspace: db.workspaceID))
        XCTAssertEqual(editor.snapshot?.lots.count, 2)
    }

    func testFoundFoodRetryAfterCountWriteFailureCannotAddAnotherLotOrCreditStaleStock() async throws {
        let (dir, db) = try await database()
        let cleanup = SQLiteFixtureDirectory(dir, test: self)
        cleanup.track(db)
        let editor = model(db)
        await editor.load()
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
            householdID: nil, memberID: nil, role: nil))
        let access = PantryDigestAccess(scope: scope, authorized: { true })
        let folder = dir.appendingPathComponent("counts")
        var failWrite = false
        let digest = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy(), invalidateHome: { _, _, _ in
            if failWrite { throw CocoaError(.fileWriteUnknown) }
        })
        let place = PantryPlace(location: .cupboard, namedPlace: .init(storage: "Repisa", drawer: "A"))
        let session = PantryShelfCount(id: UUID(), name: "Monday", location: .cupboard, batches: [], exactPlace: place)
        try digest.updateShelf(nil, next: session, access: access)
        await editor.prepareNewFood(name: "Elote", location: place.location, amount: "2", unit: .count, namedPlace: place.namedPlace)
        let proposed = try XCTUnwrap(editor.review?.proposedLot)
        let edit = PantryShelfEdit(session: session, adding: true, scope: scope, proposed: proposed)
        await editor.confirmReview(acknowledgingReservations: false)
        let committed = try XCTUnwrap(editor.snapshot)
        XCTAssertEqual(committed.lots, [proposed])
        failWrite = true
        XCTAssertThrowsError(try edit.record(model: editor, access: access, store: digest))
        XCTAssertEqual(try digest.document(scope).shelf, session)
        do {
            _ = try await edit.retryCount(model: editor, access: access, store: digest)
            XCTFail("A second failed count write must leave the same edit available.")
        } catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteUnknown) }
        failWrite = false
        let reopened = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let denied = PantryDigestAccess(scope: scope, authorized: { false })
        let blocked = try await edit.retryCount(model: editor, access: denied, store: reopened)
        XCTAssertEqual(blocked, .changed)
        XCTAssertEqual(try reopened.document(scope).shelf, session)
        for _ in 0..<2 {
            let result = try await edit.retryCount(model: editor, access: access, store: reopened)
            XCTAssertEqual(result, .recorded)
            let shelf = try XCTUnwrap(reopened.document(scope).shelf)
            XCTAssertEqual(shelf.batches.map(\.id), [proposed.id])
            XCTAssertEqual(shelf.answer(for: proposed), .recounted)
        }
        let otherWindow = model(db)
        await otherWindow.load()
        XCTAssertEqual(otherWindow.snapshot?.lots, committed.lots)
        XCTAssertEqual(otherWindow.snapshot?.state, committed.state)
        let marked = try XCTUnwrap(reopened.document(scope).shelf)
        let replacement = PantryShelfCount(id: UUID(), name: session.name, location: .cupboard, batches: [], exactPlace: place)
        try reopened.updateShelf(marked, next: replacement, access: access)
        let changed = try await edit.retryCount(model: editor, access: access, store: reopened)
        XCTAssertEqual(changed, .changed)
        XCTAssertEqual(try reopened.document(scope).shelf, replacement)

        // The count can reach capacity in another window while the editor is still open.
        var full = session
        full.batches = (0..<128).map { _ in .init(id: UUID(), revision: 1) }
        XCTAssertTrue(full.isFull)
        try reopened.updateShelf(replacement, next: full, access: access)
        XCTAssertEqual(try edit.record(model: editor, access: access, store: reopened), .full)
        XCTAssertEqual(try reopened.document(scope).shelf, full)
        try reopened.updateShelf(full, next: session, access: access)
        await otherWindow.prepare(lotID: proposed.id, action: .recount("1", .count))
        await otherWindow.confirmReview(acknowledgingReservations: false)
        XCTAssertNotEqual(otherWindow.snapshot?.lots.first?.revision, proposed.revision)
        XCTAssertEqual(editor.snapshot?.lots, [proposed])
        let stale = try await edit.retryCount(model: editor, access: access, store: reopened)
        XCTAssertEqual(stale, .changed)
        XCTAssertEqual(try reopened.document(scope).shelf, session)
        XCTAssertEqual(otherWindow.snapshot?.lots.map(\.id), [proposed.id])
    }

    func testShelfScanReconcilesDurableExactRowsAfterPhysicalCommitAndWriteFailure() async throws {
        let (directory, db) = try await database()
        let cleanup = SQLiteFixtureDirectory(directory, test: self)
        cleanup.track(db)
        let model = model(db)
        await model.load()
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
                                                                             householdID: nil, memberID: nil, role: nil))
        let access = PantryDigestAccess(scope: scope, authorized: { true })
        let folder = directory.appendingPathComponent("checks")
        var failWrite = false
        let originalStore = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy(), invalidateHome: { _, _, _ in
            if failWrite { throw CocoaError(.fileWriteUnknown) }
        })
        let place = PantryPlace(location: .fridge, namedPlace: .init(storage: "Door", drawer: "Top"))
        let shelf = PantryShelfCount(id: UUID(), name: "Friday", location: .fridge, batches: [], exactPlace: place)
        try originalStore.updateShelf(nil, next: shelf, access: access)
        var intake = PantryProductBatch(workspaceID: db.workspaceID, sourceShelf: shelf)
        let firstCode = CapturedBarcode(symbology: "manual", value: "(01)04006381333931(10)A12(17)261202")
        let secondCode = CapturedBarcode(symbology: "manual", value: "(01)04006381333931(10)A19(17)261206")
        XCTAssertTrue(try intake.addScan(firstCode))
        intake.candidates[0].name = "Oat milk"
        intake.locateNewRows(from: 0, on: shelf)
        XCTAssertEqual(intake.candidates[0].place, place)
        try intake.separate(intake.candidates[0].id, scanned: secondCode)
        intake.candidates[1].place = .init(location: .freezer)
        for index in intake.candidates.indices {
            intake.candidates[index].onePackageUnknown = true
        }
        let review = try await model.reviewHomePacks(intake)
        let exact = try XCTUnwrap(try ReviewedPackSave(review: review, intake: intake, scope: scope, atHome: true))
        try originalStore.packMemory.stage(exact, scope: scope, authorized: access.authorized)
        try await model.saveReceipt(review)
        let lots = try XCTUnwrap(model.snapshot?.lots)
        XCTAssertEqual(Set(lots.map(\.id)), exact.newLotIDs)
        XCTAssertEqual(lots.filter(place.matches).map(\.id), [intake.candidates[0].id])
        XCTAssertEqual(lots.first { $0.id == intake.candidates[1].id }?.location, .freezer)
        failWrite = true
        XCTAssertThrowsError(try exact.reconcileShelf(in: originalStore, lots: lots, access: access))
        XCTAssertEqual(try originalStore.document(scope).shelf, shelf)
        let reopened = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let pending = try XCTUnwrap(reopened.packMemory.pending(scope))
        XCTAssertEqual(pending, exact)
        XCTAssertEqual(pending.rows.map(\.ordinal), [0, 1])
        XCTAssertEqual(pending.rows.map(\.barcode), [firstCode, secondCode])
        let applied = try await model.packSaveAlreadyApplied(pending)
        XCTAssertTrue(applied)
        let denied = PantryDigestAccess(scope: scope, authorized: { false })
        XCTAssertThrowsError(try pending.reconcileShelf(in: reopened, lots: lots, access: denied))
        let other = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
                                                                             householdID: nil, memberID: nil, role: nil))
        XCTAssertThrowsError(try pending.reconcileShelf(in: reopened, lots: lots, access: .init(scope: other, authorized: { true })))
        XCTAssertEqual(try pending.reconcileShelf(in: reopened, lots: [], access: access), .changed)
        guard case .update(let next) = try pending.reconcileShelf(in: reopened, lots: lots, access: access) else {
            return XCTFail("Expected the original fridge count to record only the fridge lot.")
        }
        XCTAssertEqual(next.batches.map(\.id), [intake.candidates[0].id])
        let replay = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        XCTAssertEqual(try pending.reconcileShelf(in: replay, lots: lots, access: access), .alreadyMarked)
        XCTAssertEqual(try replay.document(scope).shelf, next)
        try replay.updateShelf(next, next: nil, access: access)
        XCTAssertEqual(try pending.reconcileShelf(in: replay, lots: lots, access: access), .changed)
        try replay.packMemory.clear(pending, scope: scope, authorized: access.authorized)
        XCTAssertNil(try replay.packMemory.pending(scope))
        await model.load()
        XCTAssertEqual(Set(model.snapshot?.lots.map(\.id) ?? []), exact.newLotIDs)
    }

    func testShelfAndMinimumReopenUnderOriginalOwnerAndEraseWithOrigin() async throws {
        let (directory, db) = try await database()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(db)
        await model.load()
        let lot = try await add(model)
        let scope = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
                                                                             householdID: nil, memberID: nil, role: nil))
        var unlocked = true
        let access = PantryDigestAccess(scope: scope, authorized: { unlocked })
        let folder = directory.appendingPathComponent("checks")
        let first = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let shelf = PantryShelfCount(id: UUID(), name: "Top shelf", location: lot.location,
                                    batches: [.init(id: lot.id, revision: lot.revision, answer: .present)])
        let target = PantryStapleMinimum(foodID: lot.foodID, anchorLotID: lot.id,
                                        target: Quantity(amount: .one, unit: .count, originalLiteral: "1"), afterHolds: true)
        let legacy = try JSONEncoder().encode(PantryDigestDocument(scope))
        XCTAssertNil(try JSONDecoder().decode(PantryDigestDocument.self, from: legacy).shelf)
        try first.updateShelf(nil, next: shelf, sighting: lot.id, access: access)
        try first.updateMinimum(nil, next: target, foodID: lot.foodID, access: access)
        let reopened = PantryDigestStore(folder: folder, scheduler: DigestSchedulerSpy())
        let doc = try reopened.document(scope)
        XCTAssertEqual(doc.shelf, shelf)
        XCTAssertEqual(doc.minimums, [target])
        XCTAssertEqual(doc.presence?.map(\.lotID), [lot.id])
        XCTAssertThrowsError(try reopened.updateShelf(nil, next: nil, access: access))
        unlocked = false
        XCTAssertThrowsError(try reopened.updateMinimum(target, next: nil, foodID: lot.foodID, access: access))
        let other = PantryDigestScope(origin: db.workspaceID, identity: .init(actorID: UUID(), subject: nil,
                                                                             householdID: nil, memberID: nil, role: nil))
        XCTAssertNil(try reopened.document(other).shelf)
        XCTAssertNil(try reopened.document(other).minimums)
        try await reopened.erase(origin: db.workspaceID, whole: true, inventory: db)
        XCTAssertNil(try reopened.document(scope).shelf)
        XCTAssertNil(try reopened.document(scope).minimums)
        XCTAssertNil(try reopened.document(scope).presence)
        try await db.close()
    }

    func testDigestErasureRemovesOnlyAffectedHandlesAndWholeOriginRevokesSavedConsent() async throws {
        let (dir, db) = try await database()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = model(db); await model.load()
        let first = try await add(model), second = try await add(model, name: "Rice")
        let owner = CapturePrivateIdentity(actorID: UUID(), subject: nil, householdID: nil, memberID: nil, role: nil)
        let scope = PantryDigestScope(origin: db.workspaceID, identity: owner)
        let spy = DigestSchedulerSpy(); spy.granted = true
        let digest = PantryDigestStore(folder: dir.appendingPathComponent("digest"), scheduler: spy, now: { self.now })
        let day = try MealDay(year: 2027, month: 5, day: 3, timeZoneIdentifier: "America/New_York")
        let next = try MealDay(year: 2027, month: 5, day: 4, timeZoneIdentifier: "America/New_York")
        try await digest.saveDay(scope, lot: first, day: day, authorized: { true })
        try await digest.saveDay(scope, lot: second, day: next, authorized: { true })
        try await digest.setAlerts(scope, enabled: true, minute: 600, authorized: { true })
        let handles = try digest.document(scope).rules.map(\.handle)
        await model.prepare(lotID: first.id, action: .move(.freezer))
        await model.confirmReview(acknowledgingReservations: true)
        try await digest.erase(origin: db.workspaceID, whole: false, inventory: db)
        XCTAssertEqual(spy.removed, [handles[0]])
        XCTAssertEqual(spy.deliveries.map(\.handle), [handles[1]])
        XCTAssertEqual(try digest.document(scope).rules.map(\.lotID), [second.id])
        try await digest.erase(origin: db.workspaceID, whole: true, inventory: db)
        XCTAssertEqual(spy.removed, Set(handles))
        XCTAssertFalse(try digest.document(scope).enabled)
        XCTAssertTrue(try digest.document(scope).rules.isEmpty)
        try await db.close()
    }
}
