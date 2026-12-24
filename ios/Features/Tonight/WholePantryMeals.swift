import CoreDomain
import Foundation
import SwiftUI

/// A review snapshot for a single, explicit request. Only Payload crosses the wire.
/// Membership, reservations, food evidence and amounts stay on the phone.
struct WholePantryMeals: Equatable {
    static let purpose = "pantry-meals"

    struct Payload: Encodable, Sendable {
        let version = 3
        let requestID = UUID()
        let issuedAt: Int64
        let consent = true
        let locale: String
        let foods: [String]
    }

    enum Style: String, Codable, Sendable, CaseIterable {
        case skillet, soup, stew, bake, bowl, tacos, sandwich, pasta, omelet, toast, wrap, rice, patties
        case stirFry = "stir_fry"
        var title: String {
            switch self {
            case .skillet: pantryText("Skillet dinner")
            case .soup: pantryText("Soup")
            case .stew: pantryText("Stew")
            case .bake: pantryText("Oven bake")
            case .bowl: pantryText("Dinner bowl")
            case .tacos: pantryText("Tacos")
            case .sandwich: pantryText("Sandwich")
            case .pasta: pantryText("Pasta")
            case .omelet: pantryText("Omelet")
            case .toast: pantryText("Topped toast")
            case .wrap: pantryText("Wrap")
            case .rice: pantryText("Rice dish")
            case .patties: pantryText("Patties")
            case .stirFry: pantryText("Stir-fry")
            }
        }
    }
    struct Idea: Decodable, Sendable, Equatable {
        let style: Style
        let foods: [Int]
    }
    struct Reply: Decodable, Sendable {
        let version: Int
        let requestID: UUID
        let dishes: [String]
        let ideas: [Idea]
    }
    struct Suggestions {
        let recipes: [PantryIdeaRequest.Option]
        let ideas: [Idea]
        let names: [String]
    }
    let locale: String
    let names: [String]
    let omitted: Bool
    let recipes: [PantryIdeaRequest.Option]
    let ready: Set<UUID>

    // Reject controls, contact info, receipt codes, hidden characters and long
    // labels instead of silently transforming private text into a different food.
    static func validName(_ name: String) -> Bool {
        !name.isEmpty && name.utf16.count <= 80 &&
        name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        name.range(of: #"^[\p{L}\p{M}0-9 .,'’&()%-]+$"#, options: .regularExpression) != nil &&
        name.range(of: #"\p{L}"#, options: .regularExpression) != nil &&
        name.range(of: #"[0-9]{5}|\.[A-Za-z]{2,}\b"#, options: .regularExpression) == nil
    }

    @MainActor static func snapshot(_ model: TonightMealModel, locale: String,
                                    recipes: [PantryIdeaRequest.Option]) -> Self? {
        guard !model.busy, !model.failed, model.batch == nil, let input = model.input else { return nil }
        let measured = Set(input.freeLots.filter { $0.usable.amount > .zero }.map(\.foodID))
        let present = Set(input.reviewLots.filter {
            $0.count.quantity == nil && !input.reservedFoods.contains($0.foodID)
        }.map(\.foodID))
        let candidates = measured.union(present).subtracting(input.confirmedZeroFoods)
        var found: [String: String] = [:]
        var omitted = false
        for food in input.foods where candidates.contains(food.id) {
            let name = food.name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard food.nameKeys.count == 1, !input.unresolvedFoods.contains(food.id) || present.contains(food.id),
                  validName(name), MealEligibilityPolicy.evaluateFood(
                    profile: input.workspace.dinnerPlanning.privateMealPreferences,
                    labels: [name], evidence: model.foodEvidence[food.id]).eligible
            else { omitted = true; continue }
            found[TonightMealModel.Food.nameKey(name)] = name
        }
        guard found.count >= 2 else { return nil }
        return .init(locale: locale, names: found.keys.sorted().compactMap { found[$0] }, omitted: omitted,
                     recipes: recipes, ready: Set(model.pantryIdeas.filter { $0.readiness == .ready }.map(\.id)))
    }

    func payload(_ selected: Set<String>, consent: Bool, now: Date) throws -> Payload {
        let approved = names.filter(selected.contains)
        guard consent, ["en","es"].contains(locale), (2...200).contains(approved.count),
              approved.count == selected.count, approved.allSatisfy(Self.validName),
              Set(approved.map { $0.lowercased() }).count == approved.count,
              try JSONEncoder().encode(approved).count <= 8192 else { throw PantryIdeaRequest.Failure.invalid }
        return Payload(issuedAt: Int64(now.timeIntervalSince1970 * 1000), locale: locale, foods: approved)
    }

    func matches(_ foods: [String]) -> [PantryIdeaRequest.Option] {
        let tokens = Set(foods.compactMap(DinnerPatternCatalog.publicToken(for:)))
        return recipes.filter { option in
            guard let publicNames = DinnerPatternCatalog.publicDishes[option.code] else { return false }
            return tokens.intersection(publicNames).intersection(option.supported).count >= 2
        }
    }

    func resolve(_ reply: Reply, for request: Payload, now: Date) throws -> Suggestions {
        let elapsed = Int64(now.timeIntervalSince1970 * 1000) - request.issuedAt
        guard (0...300_000).contains(elapsed) else { throw PantryIdeaRequest.Failure.expired }
        guard reply.version == 3, request.locale == locale, request.requestID == reply.requestID,
              request.foods == names.filter(Set(request.foods).contains),
              reply.dishes.count <= 3, Set(reply.dishes).count == reply.dishes.count,
              reply.dishes.allSatisfy({ DinnerPatternCatalog.publicDishes[$0] != nil }),
              reply.ideas.count <= 3,
              Set(reply.ideas.map { $0.foods.sorted() }).count == reply.ideas.count,
              reply.ideas.allSatisfy({ idea in
                  (2...6).contains(idea.foods.count) && Set(idea.foods).count == idea.foods.count &&
                  idea.foods.allSatisfy(request.foods.indices.contains)
              }) else { throw PantryIdeaRequest.Failure.invalid }
        let eligible = matches(request.foods)
        let ranked = reply.dishes.compactMap { code in eligible.first { $0.code == code } }
        return Suggestions(recipes: ranked.filter { ready.contains($0.id) } + ranked.filter { !ready.contains($0.id) },
                           ideas: reply.ideas, names: request.foods)
    }
}

@MainActor struct WholePantryReview: View {
    let snapshot: WholePantryMeals
    let preview: Bool
    let authorized: () -> Bool
    let send: (WholePantryMeals.Payload) async throws -> WholePantryMeals.Reply
    let open: (PantryIdeaRequest.Option) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var excluded = Set<String>()
    @State private var results: WholePantryMeals.Suggestions?
    @State private var sending: Task<Void, Never>?
    @State private var failed = false
    @State private var closed = false
    private var active: Bool { !closed && scene == .active && authorized() }

    var body: some View {
        NavigationStack {
            WorkingForm {
                if !active {
                    Text(pantryText("Your pantry changed. Return to the latest dinner ideas."))
                } else if let results {
                    suggestions(results)
                } else if failed {
                    Text(pantryText("Couldn’t get suggestions. Your on-device dinner ideas are still available."))
                } else {
                    review
                }
                Button(pantryText("Back to on-device ideas")) { close() }.accessibilityIdentifier("wholePantry.back")
            }
            .navigationTitle(pantryText(results == nil ? "Review your foods" : "Ideas from your kitchen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel")) { close() } }
            }
            .privacySensitive()
        }
        .onChange(of: scene) { _, next in if next != .active { close() } }
        .onDisappear { clear() }
    }

    @ViewBuilder private var review: some View {
        let approved = Set(snapshot.names).subtracting(excluded)
        let tooMany = approved.count > 200 || ((try? JSONEncoder().encode(Array(approved)).count) ?? .max) > 8192
        Section {
            Text(pantryText(preview ? "This example stays on this iPhone. No request will be sent." :
                "OpenAI can suggest new meals and rank recipes. Only the checked names and language go to OpenAI this time. Remove anything personal."))
            LabeledContent(pantryText("Language"), value: snapshot.locale == "es" ? "Español" : "English")
            LabeledContent(pantryText("Foods selected"), value: "\(approved.count) / \(snapshot.names.count)")
            if snapshot.omitted {
                Text(pantryText("Some foods need review or don’t match your food settings. We left them out."))
            }
            if tooMany { Text(pantryText("Choose up to 200 foods. Long names may need a smaller selection.")) }
            if approved.count < 2 { Text(pantryText("Select at least two foods.")) }
            if sending != nil {
                ProgressView(pantryText("Finding dinner ideas…"))
            } else {
                Button(pantryText(preview ? "Run local example" : "Send to OpenAI")) { submit(approved) }
                    .buttonStyle(PrimaryAction()).disabled(approved.count < 2 || tooMany)
                    .accessibilityIdentifier("wholePantry.send")
            }
        }
        Section {
            Button(pantryText(excluded.isEmpty ? "Clear selection" : "Select all foods")) {
                excluded = excluded.isEmpty ? Set(snapshot.names) : []
            }
            ForEach(Array(snapshot.names.enumerated()), id: \.offset) { index, name in
                Toggle(isOn: Binding(get: { !excluded.contains(name) }, set: { include in
                    if include { excluded.remove(name) } else { excluded.insert(name) }
                })) { Text(verbatim: name) }
                .accessibilityIdentifier("wholePantry.food.\(index)")
            }
        } header: { Text(pantryText("Foods from all storage areas")) }
        .disabled(sending != nil)
    }

    @ViewBuilder private func suggestions(_ result: WholePantryMeals.Suggestions) -> some View {
        if result.recipes.isEmpty && result.ideas.isEmpty {
            Text(pantryText("No match for that combination. Your other dinner ideas are still here."))
        } else {
            if !result.recipes.isEmpty {
                Section(pantryText("Recipes on this iPhone")) {
                    ForEach(result.recipes) { recipe in
                        Button { if active { open(recipe) } } label: {
                            WorkingRouteLabel(recipe.title,
                                detail: pantryText(snapshot.ready.contains(recipe.id) ? "Ready from your pantry" : "Check what’s missing"),
                                systemImage: "fork.knife")
                        }.accessibilityIdentifier("wholePantry.recipe." + recipe.code)
                    }
                }
            }
            if !result.ideas.isEmpty {
                Section(pantryText("New combinations")) {
                    Text(pantryText("Check amounts, allergies and preparation before you try a new combination."))
                        .foregroundStyle(Theme.secondary)
                    ForEach(Array(result.ideas.enumerated()), id: \.offset) { index, idea in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(idea.style.title).font(.headline)
                            Text(verbatim: idea.foods.map { result.names[$0] }.joined(separator: " · "))
                                .foregroundStyle(Theme.secondary)
                        }.fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("wholePantry.idea.\(index)")
                    }
                }
            }
        }
    }

    private func submit(_ approved: Set<String>) {
        guard active, sending == nil,
              let request = try? snapshot.payload(approved, consent: true, now: Date()) else { return }
        sending = Task { @MainActor in
            defer { sending = nil }
            guard active, !Task.isCancelled else { return }
            do {
                let reply = try await send(request)
                guard active, !Task.isCancelled else { return }
                results = try snapshot.resolve(reply, for: request, now: Date())
            } catch {
                if active, !Task.isCancelled { failed = true }
            }
        }
    }
    private func clear() {
        closed = true
        sending?.cancel()
        sending = nil
        excluded.removeAll()
        results = nil
    }
    private func close() { clear(); dismiss() }
}
