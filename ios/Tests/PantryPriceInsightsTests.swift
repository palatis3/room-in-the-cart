import CoreDomain
import LocalStore
import XCTest
@testable import RoomInTheCart

@MainActor
final class PantryPriceInsightsTests: XCTestCase {
    private typealias Price = PrivatePriceEvidence
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = .gmt
        return result
    }

    private func price(_ kind: Price.Source = .paidManual, id: UUID = UUID(), revision: Int64 = 1,
                       offset: TimeInterval = 0, amount: Int64? = 350, name: String = "Oats",
                       variant: String? = "Plain", quantity: Int64 = 500, count: Int64 = 1,
                       unit: UnitOfMeasure = .gram, currency: String = "USD", terms: String? = nil,
                       tax: Price.TaxTreatment? = .included, mode: FulfillmentMode? = .inStore) throws -> Price {
        let pack = Price.Pack(count: count, perPackage: .init(amount: try Rational(quantity), unit: unit,
                                                             originalLiteral: String(quantity)))
        return Price(id: id, revision: revision, source: kind, name: name, variant: variant,
                     store: "Market", mode: mode, date: now.addingTimeInterval(offset), currencyCode: currency,
                     amountMinor: amount, pack: pack, eligibility: terms, sourceText: "Oats", taxTreatment: tax)
    }

    private func report(_ prices: [Price], discards: [PantryDiscardRow] = []) throws -> PantryPriceInsights {
        try .init(prices: prices, discards: discards, now: now, calendar: calendar)
    }

    func testChangesApplyOnlyCurrentAllocatedCreditsAndExcludeShelfAndQuote() throws {
        let first = try price(offset: -86_400, amount: 400)
        let last = try price(revision: 2, amount: 425)
        func credit(_ kind: Price.AdjustmentKind, revision: Int64 = 2) -> Price {
            .init(id: UUID(), source: .adjustment(target: last.id, revision: revision, kind: kind),
                  name: last.name, store: last.store, date: now, currencyCode: "USD", amountMinor: 50,
                  pack: nil, sourceText: "Credit")
        }
        let refund = credit(.refund)
        let result = try report([first, last, price(.shelf, amount: 20), price(.currentQuote, amount: 30),
                                 credit(.discount), refund, refund, credit(.unallocatedCredit), credit(.refund, revision: 1)])
        XCTAssertEqual(result.changes.count, 1)
        XCTAssertEqual(result.changes.first?.first.id, first.id)
        XCTAssertEqual(result.changes.first?.last.net, 325)
        XCTAssertEqual(result.changes.first?.difference, -75)
        let target = try PantryPriceTarget(row: first, minor: 325)
        let paidOnly = try report([first, last, refund, credit(.discount)])
        XCTAssertEqual(paidOnly.matches(for: [target])[target.id]?.id, last.id)
    }

    func testReportAndWatchRequireSamePackProductCurrencyAndTerms() throws {
        let previous = try price(offset: -86_400)
        let target = try PantryPriceTarget(row: previous, minor: 350)
        let incompatible = try [price(variant: nil), price(variant: "Salted"), price(name: "Rice"),
                                price(count: 2), price(quantity: 499), price(unit: .liter), price(currency: "CAD"),
                                price(terms: "Members"), price(tax: .excluded), price(tax: nil), price(mode: .pickup),
                                price(offset: 1), price(.shelf, amount: nil)]
        let result = try report([previous] + incompatible)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertTrue(result.matches(for: [target]).isEmpty)
        XCTAssertThrowsError(try PantryPriceTarget(row: price(variant: nil), minor: 350))
        XCTAssertThrowsError(try PantryPriceTarget(row: previous, minor: -1))
        XCTAssertTrue(try report([price(), price(amount: 100)]).changes.isEmpty)
        XCTAssertTrue(try report([price(offset: -30 * 86_400), price()]).changes.isEmpty)
        XCTAssertTrue(try report([]).changes.isEmpty)
    }

    func testTargetsRequireTodayAndAnActiveSourceAndIncludeExactThresholdOnce() throws {
        let yesterday = try price(offset: -86_400, amount: 200)
        let target = try PantryPriceTarget(row: yesterday, minor: 350)
        let equal = try price(.shelf, offset: -3)
        let duplicate = try report([yesterday, equal, equal])
        XCTAssertEqual(duplicate.matches(for: [target, target]).count, 1)
        XCTAssertEqual(duplicate.matches(for: [target])[target.id]?.id, equal.id)
        let below = try PantryPriceTarget(row: yesterday, minor: 349)
        XCTAssertTrue(duplicate.matches(for: [below]).isEmpty)
        XCTAssertTrue(try report([yesterday]).matches(for: [target]).isEmpty)
        XCTAssertTrue(try report([equal]).matches(for: [target]).isEmpty)
        let revised = try price(.shelf, id: equal.id, revision: 2, amount: 351)
        XCTAssertTrue(try report([yesterday, revised, equal]).matches(for: [target]).isEmpty)
        let later = try price(.shelf, amount: 351)
        XCTAssertTrue(try report([yesterday, equal, later]).matches(for: [target]).isEmpty)
        let tied = try price(.shelf, offset: -3, amount: 351)
        XCTAssertTrue(try report([yesterday, equal, tied]).matches(for: [target]).isEmpty)
        let corrected = try price(id: yesterday.id, revision: 2, offset: -86_400)
        XCTAssertTrue(try report([yesterday, equal, corrected]).matches(for: [target]).isEmpty)
    }

    func testReceiptUsesPurchasedQuantityAndRequiresKnownPurchaseDay() throws {
        let food = UUID()
        func receipt(_ offset: TimeInterval, usable: Int64, dated: Bool = true) throws -> Price {
            let date = now.addingTimeInterval(offset)
            let day = dated ? try MealDay(date: date, timeZoneIdentifier: "UTC") : nil
            return try Price(receipt: .init(receiptID: UUID(), ordinal: 0, lotID: UUID(), foodID: food,
                merchant: "Market", purchaseDate: date, transactionReference: nil, imageDigest: nil,
                originalLine: "Oats 500g", name: "Oats",
                received: .init(amount: Rational(500), unit: .gram, originalLiteral: "500"),
                usable: .init(amount: Rational(usable), unit: .gram, originalLiteral: String(usable)),
                paidLineTotal: Money(minorUnits: 400), stock: .added(location: .cupboard), purchaseDay: day))
        }
        let earlier = try receipt(-86_400, usable: 500)
        let latest = try receipt(0, usable: 200)
        XCTAssertEqual(try report([earlier, latest]).changes.first?.difference, 0)
        XCTAssertTrue(try report([earlier, receipt(0, usable: 200, dated: false)]).changes.isEmpty)
    }

    func testDiscardWindowKeepsUnmeasuredEventsWithoutEstimatingAmounts() throws {
        let start = try XCTUnwrap(calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)))
        func discard(_ date: Date, amount: Quantity? = nil) -> PantryDiscardRow {
            .init(id: UUID(), lotID: UUID(), date: date, amount: amount, reason: nil)
        }
        let partial = Quantity(amount: try Rational(1, 2), unit: .cup, originalLiteral: "1/2")
        let rows = [discard(now, amount: partial), discard(start), discard(start.addingTimeInterval(-1)),
                    discard(now.addingTimeInterval(1))]
        let summary = try report([], discards: rows)
        XCTAssertEqual(summary.discards.map(\.id), rows.prefix(2).map(\.id))
        XCTAssertEqual(summary.discards.first?.amount, partial)
        XCTAssertNil(summary.discards.last?.amount)
    }

    func testPausedTargetsHaveDistinctRemovalLabelsWithoutPersistingDeletedNames() async throws {
        let first = try price(name: "Former product one", currency: "MXN")
        let second = try price(name: "Former product two", currency: "MXN")
        let a = try PantryPriceTarget(row: first, minor: 350)
        let b = try PantryPriceTarget(row: second, minor: 350)
        let bytes = try JSONEncoder().encode(a)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains(first.name))
        let reloaded = try JSONDecoder().decode(PantryPriceTarget.self, from: bytes)
        let unavailable = PriceTargetReviewLabel(target: reloaded, evidence: nil)
        let other = PriceTargetReviewLabel(target: b, evidence: nil)
        XCTAssertEqual(a.reviewCode, reloaded.reviewCode)
        XCTAssertNotEqual(unavailable.removal, other.removal)
        XCTAssertTrue(unavailable.removal.contains(a.reviewCode))
        XCTAssertTrue(unavailable.removal.contains("MXN"))
        XCTAssertTrue(unavailable.removal.contains(unavailable.amount))
        XCTAssertFalse(unavailable.removal.contains(first.name))

        let changed = try price(id: first.id, revision: 2, name: "Different product", currency: "MXN")
        let confirmed = try price(id: second.id, revision: 2, name: second.name, currency: "MXN")
        let current = try report([changed, confirmed])
        let identities = try await current.pausedIdentities(for: [a, b])
        XCTAssertNil(identities[a.id])
        XCTAssertEqual(PriceTargetReviewLabel(target: a, evidence: current.byID[changed.id]).summary, unavailable.summary)
        XCTAssertTrue(PriceTargetReviewLabel(target: b, evidence: identities[b.id]).removal.contains(second.name))
        XCTAssertTrue(current.matches(for: [a, b]).isEmpty)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        legacy.removeValue(forKey: "currencyCode")
        let decoded = try JSONDecoder().decode(PantryPriceTarget.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.currencyCode)
        XCTAssertFalse(PriceTargetReviewLabel(target: decoded, evidence: nil).amount.contains("MXN"))
    }

    func testProtectedTargetsSurviveRelaunchRejectStaleEditsAndEraseByOrigin() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PantryPriceTargetStore(folder: folder)
        func scope(_ origin: UUID) -> PantryDigestScope {
            PantryDigestScope(origin: origin, identity: .init(actorID: UUID(), subject: nil, householdID: nil,
                                                              memberID: nil, role: nil))
        }
        let me = scope(UUID()), other = scope(me.origin), elsewhere = scope(UUID())
        let row = try price()
        let original = try PantryPriceTarget(row: row, minor: 350)
        let updated = try PantryPriceTarget(row: row, minor: 300)
        XCTAssertThrowsError(try store.replace(nil, with: original, scope: me, authorized: { false }))
        try store.replace(nil, with: original, scope: me, authorized: { true })
        XCTAssertEqual(try PantryPriceTargetStore(folder: folder).load(me), [original])
        XCTAssertTrue(try store.load(other).isEmpty)
        XCTAssertTrue(try store.load(elsewhere).isEmpty)
        XCTAssertThrowsError(try store.replace(nil, with: updated, scope: me, authorized: { true }))
        try store.replace(original, with: updated, scope: me, authorized: { true })
        XCTAssertThrowsError(try store.replace(original, with: nil, scope: me, authorized: { true }))
        try store.replace(updated, with: nil, scope: me, authorized: { true })
        XCTAssertTrue(try store.load(me).isEmpty)
        for actor in [me, other, elsewhere] {
            try store.replace(nil, with: original, scope: actor, authorized: { true })
        }
        try store.erase(origin: me.origin)
        XCTAssertTrue(try store.load(me).isEmpty)
        XCTAssertTrue(try store.load(other).isEmpty)
        XCTAssertEqual(try store.load(elsewhere), [original])
    }

    func testCompletePriceWalkRejectsRevocationDuringRead() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cleanup = SQLiteFixtureDirectory(root, test: self)
        let store = try ComparisonStore(url: root.appendingPathComponent("prices.sqlite"), inventoryEnabled: true)
        cleanup.track(store)
        let token = try await store.inventorySourceToken()
        let initial = try await store.inventoryState()
        let started = Date().addingTimeInterval(-120)
        _ = try await store.commitInventory(InventoryBatch(workspaceID: store.workspaceID, operationID: UUID(),
            expectedRevision: initial.revision, request: Data("Prices".utf8), mode: .activate, sourceToken: token), at: started)
        let repository = PantryRepository(store: store, authorize: { true })
        cleanup.track(repository)
        for _ in 0..<26 {
            let row = Price(id: UUID(), source: .paidManual, name: "Oats", variant: "Plain", store: "Market",
                            date: Date().addingTimeInterval(-60), currencyCode: "USD", amountMinor: 300,
                            pack: try price().pack, sourceText: "Oats")
            try await repository.savePrice(row, expected: store.inventoryState(), at: Date())
        }
        let model = PantryModel(repository: repository)
        await model.load()
        let state = try await store.inventoryState()
        let read = try await model.priceInsights(expected: state, includeDiscards: true, authorized: { true })
        XCTAssertEqual(read.observations.count, 26)
        var checks = 0
        do {
            _ = try await model.priceInsights(expected: state, includeDiscards: true) { checks += 1; return checks < 4 }
            XCTFail("Revoked access can’t publish partial results")
        } catch PantryReceiptError.stale {}
    }
}
