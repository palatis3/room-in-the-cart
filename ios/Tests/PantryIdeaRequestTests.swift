import Foundation
import XCTest
@testable import RoomInTheCart

final class PantryIdeaRequestTests: XCTestCase {
    func testWholeKitchenWorksBeyondEightFoodsAndWithoutAnyBundledRecipe() throws {
        let meals = WholePantryMeals(locale: "es", names: ["Calabaza","Cebolla","Avena","Crema","Ajo","Pera",
            "Manzana","Hongos","Pimiento","Papa","Pepino"], omitted: false, recipes: [], ready: [])
        let selected = Set(meals.names.dropFirst())
        XCTAssertThrowsError(try meals.payload(selected, consent: false, now: now))
        XCTAssertThrowsError(try meals.payload(selected.union(["Personal note"]), consent: true, now: now))
        let query = try meals.payload(selected, consent: true, now: now)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(query)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version","requestID","issuedAt","consent","locale","foods"])
        XCTAssertEqual(json["foods"] as? [String], Array(meals.names.dropFirst()))
        let result = WholePantryMeals.Reply(version: 3, requestID: query.requestID, dishes: [],
            ideas: [.init(style: .skillet, foods: [0, 6, 8])])
        let suggestions = try meals.resolve(result, for: query, now: now)
        XCTAssertEqual(suggestions.ideas.first?.foods.map { suggestions.names[$0] }, ["Cebolla","Hongos","Papa"])
        XCTAssertFalse(suggestions.names.contains("Calabaza"))
        XCTAssertThrowsError(try meals.resolve(result, for: query, now: now.addingTimeInterval(301)))
        for indexes in [[-1,0],[0,10],[1,1],[1]] {
            XCTAssertThrowsError(try meals.resolve(.init(version: 3, requestID: query.requestID, dishes: [],
                ideas: [.init(style: .soup, foods: indexes)]), for: query, now: now))
        }
        for invalid in ["name@example.org","private.example","1234567","milk\nnotes","milk\u{202e}"] {
            XCTAssertFalse(WholePantryMeals.validName(invalid))
        }
        for valid in ["Piña","Chícharos","Puré de papa","2% milk","Half-and-half"] {
            XCTAssertTrue(WholePantryMeals.validName(valid))
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let foods: Set<String> = ["ground_beef", "peas", "corn"]
    private var choices: PantryIdeaRequest.Selection {
        .init(locale: "es", options: [
            .init(id: UUID(), code: "d04", title: "Carne con verduras", supported: foods),
            .init(id: UUID(), code: "d05", title: "Tacos", supported: ["ground_beef", "corn", "tortillas"])
        ])
    }

    func testOnlyPublicTermsAndAnExplicitlyApprovedEnvelopeLeaveThePhone() throws {
        let options = choices
        XCTAssertEqual(Set(PantryIdeaRequest.terms.keys), Set(DinnerPatternCatalog.publicDishes.values.joined()))
        XCTAssertEqual(DinnerPatternCatalog.publicDishes["d04"], ["ground_beef", "peas", "corn"])
        XCTAssertNil(DinnerPatternCatalog.publicToken(for: "Peas for Ana"))
        XCTAssertNil(DinnerPatternCatalog.publicToken(for: "corn syrup"))
        XCTAssertNil(DinnerPatternCatalog.publicToken(for: "carne molida"))
        XCTAssertEqual(DinnerPatternCatalog.publicToken(for: "Carne molida de res"), "ground_beef")
        XCTAssertThrowsError(try options.makePayload(foods, consent: false, now: now))
        for invalid: Set<String> in [[], ["corn"], ["corn", "peas", "Sara"], ["tortillas", "peas"]] {
            XCTAssertThrowsError(try options.makePayload(invalid, consent: true, now: now))
        }
        let payload = try options.makePayload(["ground_beef", "peas"], consent: true, now: now)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "issuedAt", "requestID", "consent", "locale", "ingredients"])
        XCTAssertEqual(json["ingredients"] as? [String], ["ground_beef", "peas"])
        XCTAssertEqual(json["locale"] as? String, "es")
        XCTAssertEqual(json["consent"] as? Bool, true)
        XCTAssertNotEqual(payload.requestID, try options.makePayload(foods, consent: true, now: now).requestID)
    }

    func testNewCodesRankOnlyAfterConsentAndNeverConfusePeaForms() throws {
        let options = PantryIdeaRequest.Selection(locale: "es", options: [
            .init(id: UUID(), code: "d16", title: "Private display title", supported: ["eggs", "spinach"]),
            .init(id: UUID(), code: "d20", title: "Salad", supported: ["ready_peas", "cheese"]),
            .init(id: UUID(), code: "d29", title: "Skillet", supported: ["peas", "cheese"])
        ])
        XCTAssertThrowsError(try options.makePayload(["eggs", "spinach"], consent: false, now: now))
        let payload = try options.makePayload(["eggs", "spinach"], consent: true, now: now)
        XCTAssertEqual(payload.version, 2)
        XCTAssertEqual(payload.ingredients, ["eggs", "spinach"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(payload), as: UTF8.self).contains("Private"))
        XCTAssertEqual(try options.resolve(.init(requestID: payload.requestID, dishes: ["d16"]),
            for: payload, now: now), [options.options[0]])
        XCTAssertEqual(options.matches(["peas", "cheese"]).map(\.code), ["d29"])
        XCTAssertEqual(options.matches(["ready_peas", "cheese"]).map(\.code), ["d20"])
        XCTAssertEqual(DinnerPatternCatalog.publicDishes.count, 29)
        XCTAssertNil(DinnerPatternCatalog.publicToken(for: "Spinach for my sister"))
    }

    func testAbsentOrMisconfiguredBuildSettingNeverEnablesRequests() {
        for setting: Any? in [nil, false, true, "true", "", "$(RITC_PANTRY_IDEAS_ONLINE)", "NO"] {
            XCTAssertFalse(PantryIdeaRequest.onlineAllowed(setting: setting))
        }
        XCTAssertTrue(PantryIdeaRequest.onlineAllowed(setting: "YES"))
    }

    @MainActor func testRevocationBeforeOrDuringDeliveryAndCancellationDiscardEvenAValidReply() async throws {
        let options = choices
        let payload = try options.makePayload(foods, consent: true, now: Date())
        let reply = PantryIdeaRequest.Reply(requestID: payload.requestID, dishes: ["d04"])
        var calls = 0
        var authorized = false
        do {
            _ = try await options.rank(payload, current: { authorized }) { _ in calls += 1; return reply }
            XCTFail("A withdrawn selection reached transport")
        } catch PantryIdeaRequest.Failure.expired {}
        XCTAssertEqual(calls, 0)
        authorized = true
        do {
            _ = try await options.rank(payload, current: { authorized }) { _ in
                calls += 1
                authorized = false
                return reply
            }
            XCTFail("The prior owner’s response survived the scope change")
        } catch PantryIdeaRequest.Failure.expired {}
        XCTAssertEqual(calls, 1)
        let pending = Task { @MainActor in
            try await options.rank(payload, current: { true }) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return reply
            }
        }
        do {
            _ = try await pending.value
            XCTFail("A cancelled request published its late response")
        } catch is CancellationError {}
    }

    func testReplyMustMatchCurrentRequestAndCurrentLocalEligibility() throws {
        let options = choices
        let payload = try options.makePayload(foods, consent: true, now: now)
        let reply = PantryIdeaRequest.Reply(requestID: payload.requestID, dishes: ["d05", "d04"])
        XCTAssertEqual(try options.resolve(reply, for: payload, now: now).map(\.id), options.options.reversed().map(\.id))
        let changed = PantryIdeaRequest.Selection(locale: "es", options: [options.options[0]])
        XCTAssertEqual(try changed.resolve(reply, for: payload, now: now), [options.options[0]])
        XCTAssertThrowsError(try options.resolve(reply, for: payload, now: now.addingTimeInterval(301)))
        XCTAssertThrowsError(try options.resolve(.init(requestID: UUID(), dishes: []), for: payload, now: now))
        XCTAssertThrowsError(try options.resolve(.init(version: 1, requestID: payload.requestID, dishes: []), for: payload, now: now))
        for invalid in [["d04", "d04"], ["d01"], ["d99"], ["d04", "d03", "d05", "d06"]] {
            XCTAssertThrowsError(try options.resolve(.init(requestID: payload.requestID, dishes: invalid), for: payload, now: now))
        }
        let extra = #"{"version":2,"requestID":"\#(payload.requestID)","dishes":["d04"],"advice":"unexpected"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(PantryIdeaRequest.Reply.self, from: Data(extra.utf8)))
    }
}
