import Foundation

/// No free-form prompt, personal titles, dates, device identifiers or batch data.
enum PantryIdeaRequest {
    static func onlineAllowed(setting: Any?) -> Bool { setting as? String == "YES" }
    static let purpose = "pantry-ideas"
    static let terms = [
        "cooked_rice": "Cooked rice", "cooked_beans": "Cooked beans", "corn": "Corn",
        "dry_pasta": "Dry pasta", "tomato_sauce": "Tomato sauce", "peas": "Peas",
        "tortillas": "Tortillas", "cabbage": "Cabbage", "ground_beef": "Ground beef",
        "eggs": "Eggs", "cheese": "Cheese", "salsa": "Salsa", "bread": "Bread",
        "tomato": "Tomato", "tuna": "Tuna", "potatoes": "Potatoes",
        "spinach": "Spinach", "ready_peas": "Ready-to-eat peas"
    ]

    static let catalogVersion = 2

    struct Payload: Encodable, Sendable {
        let version = PantryIdeaRequest.catalogVersion
        let requestID: UUID
        let issuedAt: Int64
        let consent = true
        let locale: String
        let ingredients: [String]
    }

    struct Reply: Decodable, Sendable {
        let version: Int
        let requestID: UUID
        let dishes: [String]

        private struct Key: CodingKey {
            let stringValue: String
            init?(stringValue: String) { self.stringValue = stringValue }
            var intValue: Int? { nil }
            init?(intValue: Int) { return nil }
        }
        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: Key.self)
            guard Set(keys.allKeys.map(\.stringValue)) == ["version", "requestID", "dishes"] else { throw Failure.invalid }
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decode(Int.self, forKey: .version)
            requestID = try values.decode(UUID.self, forKey: .requestID)
            dishes = try values.decode([String].self, forKey: .dishes)
        }
        private enum CodingKeys: CodingKey { case version, requestID, dishes }
        init(version: Int = PantryIdeaRequest.catalogVersion, requestID: UUID, dishes: [String]) {
            self.version = version
            self.requestID = requestID
            self.dishes = dishes
        }
    }
    enum Failure: Error { case invalid, expired }

    struct Option: Equatable, Identifiable {
        let id: UUID
        let code: String
        let title: String
        let supported: Set<String>
    }
    struct Selection: Equatable {
        let locale: String
        let options: [Option]
        var offered: Set<String> { Set(options.flatMap(\.supported)).intersection(terms.keys) }

        func matches(_ tokens: Set<String>) -> [Option] {
            guard (2...8).contains(tokens.count), tokens.isSubset(of: offered) else { return [] }
            return options.filter { option in
                guard let tokensForDish = DinnerPatternCatalog.publicDishes[option.code] else { return false }
                return tokens.intersection(option.supported).intersection(tokensForDish).count >= 2
            }
        }

        func makePayload(_ tokens: Set<String>, consent: Bool, now: Date) throws -> Payload {
            guard consent, ["en", "es"].contains(locale), !matches(tokens).isEmpty else { throw Failure.invalid }
            return Payload(requestID: UUID(), issuedAt: Int64(now.timeIntervalSince1970 * 1000),
                           locale: locale, ingredients: tokens.sorted())
        }

        @MainActor func rank(_ payload: Payload, current: () -> Bool,
                             send: (Payload) async throws -> Reply) async throws -> [Option] {
            try Task.checkCancellation()
            guard current() else { throw Failure.expired }
            let reply = try await send(payload)
            try Task.checkCancellation()
            guard current() else { throw Failure.expired }
            return try resolve(reply, for: payload, now: Date())
        }

        /// An irrelevant code invalidates the reply. A real, matching dish may
        /// still be unavailable locally because the service never sees preferences.
        func resolve(_ reply: Reply, for payload: Payload, now: Date) throws -> [Option] {
            let elapsed = Int64(now.timeIntervalSince1970 * 1000) - payload.issuedAt
            guard (0...300_000).contains(elapsed) else { throw Failure.expired }
            let tokens = Set(payload.ingredients)
            guard payload.locale == locale, tokens.count == payload.ingredients.count,
                  tokens.isSubset(of: offered), (2...8).contains(tokens.count),
                  reply.requestID == payload.requestID, reply.version == payload.version, reply.dishes.count <= 3,
                  Set(reply.dishes).count == reply.dishes.count,
                  reply.dishes.allSatisfy({ code in
                      guard let names = DinnerPatternCatalog.publicDishes[code] else { return false }
                      return tokens.intersection(names).count >= 2
                  }) else { throw Failure.invalid }
            let eligible = matches(tokens)
            return reply.dishes.compactMap { code in eligible.first { $0.code == code } }
        }
    }

    @MainActor static func selection(_ model: TonightMealModel, locale: String) -> Selection? {
        guard !model.busy, !model.failed, model.batch == nil, model.input != nil else { return nil }
        let options: [Option] = model.pantryIdeas.compactMap { idea in
            let recipe = idea.review.recipe
            guard model.isBundledRecipe(recipe), idea.review.eligibility.eligible,
                  let code = DinnerPatternCatalog.publicCode(for: recipe) else { return nil }
            let supported = model.publicTokens(for: idea)
            guard supported.count >= 2 else { return nil }
            return Option(id: recipe.id, code: code, title: recipe.title, supported: supported)
        }
        return options.isEmpty ? nil : Selection(locale: locale, options: options)
    }
}
