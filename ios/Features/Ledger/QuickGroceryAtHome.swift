import CoreDomain
import LocalStore
import SwiftUI

struct QuickGroceryAtHome: View {
    let name: String
    let branch: String
    let ledgerWorkspaceID: UUID
    let authorize: @MainActor () -> Bool
    let addingDisabled: Bool
    let keepOnList: () -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.locale) private var locale
    @State private var evidence: Evidence?
    @State private var choice: Choice?
    @State private var expanded = false
    @State private var allBatches = false
    @State private var batch: Batch?

    private struct Basis: Equatable {
        let generation: UUID
        let origin: UUID
        let revision: Int64
        let heads: [PantryLiveStockProjection.HeadRevision]
        let branch: String
        let language: String
    }

    private struct Evidence {
        let basis: Basis
        let projection: PantryLiveStockProjection
        let aliases: [InventoryReceiptAlias]
        let holds: [UUID: [InventoryReservation]]
    }

    private struct Choice { let wording: String; let foodID: UUID }
    private struct Batch: Identifiable {
        let id: UUID
        let generation: UUID
        let model: PantryModel
        let needsReview: Bool
    }

    private var context: PantryPackStockReview.Context? {
        guard authorize() else { return nil }
        return try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: ledgerWorkspaceID)
    }

    private func basis(_ context: PantryPackStockReview.Context) -> Basis {
        Basis(generation: pickup.privatePantryGeneration, origin: context.snapshot.state.workspaceID,
              revision: context.snapshot.state.revision,
              heads: context.mapping.sourceHeads.map { .init(journeyID: $0.id, storeRevision: $0.revision) },
              branch: branch, language: locale.language.languageCode?.identifier == "es" ? "es" : "en")
    }

    var body: some View {
        let context = context
        let current = context.map(basis)
        VStack(alignment: .leading, spacing: 0) {
            if let evidence, evidence.basis == current {
                matchView(evidence)
            }
        }
        .privacySensitive()
        .task(id: current) {
            evidence = nil
            guard let current, let context, let projection = try? PantryLiveStockProjection.buildGlobal(
                snapshot: context.snapshot, mapping: context.mapping, at: context.asOf) else { return }
            let aliases = (try? await pickup.quickGroceryAliases(merchant: branch, language: current.language, origin: current.origin)) ?? []
            guard !Task.isCancelled, authorize(), self.context.map(basis) == current else { return }
            let claims = Dictionary(uniqueKeysWithValues: context.snapshot.reservations.map { ($0.id, $0) })
            let edges = Dictionary(grouping: context.snapshot.availability.allocations, by: \.lotID)
            let holds = edges.mapValues { edges in edges.compactMap { claims[$0.needID] } }
            evidence = Evidence(basis: current, projection: projection, aliases: aliases, holds: holds)
        }
        .onChange(of: name) { _, _ in choice = nil; expanded = false; allBatches = false }
        .sheet(item: $batch) { opened in
            NavigationStack {
                if authorize(), pickup.privatePantryGeneration == opened.generation {
                    PantryLotEntryView(model: opened.model, lotID: opened.id, accessAllowed: true,
                                       availabilityNeedsReview: opened.needsReview)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ledgerText("Done")) { batch = nil }.disabled(opened.model.busy || opened.model.pending != nil)
                            }
                        }
                }
            }
        }
    }

    private typealias Lot = PantryLiveStockProjection.Lot

    private struct Matches {
        let wording: String
        let byProduct: [UUID: [Lot]]
        let selected: UUID?
    }

    private func matches(in evidence: Evidence) -> Matches {
        let key = InventoryReceiptAlias.key(name)
        let aliases = evidence.aliases.filter { InventoryReceiptAlias.key($0.wording) == key }
        let lots = evidence.projection.lots
        let products = lots.map { (id: $0.current.foodID, name: $0.current.name) }
        let matches = GroceryPantryCandidates(name: key, products: products, confirmedAliases: Set(aliases.map(\.foodID)))
        let possible = lots.filter { matches.possible.contains($0.current.foodID) }
        let chosen = choice.flatMap { $0.wording == key ? $0.foodID : nil } ?? matches.unambiguous
        return Matches(wording: key, byProduct: Dictionary(grouping: possible) { $0.current.foodID }, selected: chosen)
    }

    @ViewBuilder private func matchView(_ evidence: Evidence) -> some View {
        let matches = matches(in: evidence)
        if !matches.byProduct.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let id = matches.selected, let lots = matches.byProduct[id] {
                    batchRows(lots, evidence: evidence)
                }
                if matches.selected != nil {
                    Button(quickGroceryText("Keep on list"), action: keepOnList)
                        .buttonStyle(.borderless).frame(minHeight: 44).disabled(addingDisabled)
                }
                if matches.selected == nil || matches.byProduct.count > 1 {
                    productPicker(matches)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.selection.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityIdentifier("quickGrocery.atHome")
        }
    }

    @ViewBuilder private func batchRows(_ lots: [Lot], evidence: Evidence) -> some View {
        let ordered = lots.sorted { lhs, rhs in
            if lhs.current.confirmedAt == rhs.current.confirmedAt { return lhs.id.uuidString > rhs.id.uuidString }
            return lhs.current.confirmedAt > rhs.current.confirmedAt
        }
        let visible = allBatches ? ordered : Array(ordered.prefix(1))
        Label(quickGroceryText("Already at home?"), systemImage: "cabinet")
            .font(.headline).foregroundStyle(Theme.ink)
        ForEach(visible) { lot in
            QuickGroceryBatchRow(lot: lot, holds: evidence.holds[lot.id] ?? [],
                                 open: { open(lot, reviewedBasis: evidence.basis) })
        }
        if lots.count > 1 {
            Button(quickGroceryText(allBatches ? "Show one batch" : "Show all matching batches")) {
                allBatches.toggle()
            }.buttonStyle(.borderless).frame(minHeight: 44)
        }
    }

    private func open(_ lot: Lot, reviewedBasis: Basis) {
        guard authorize(), context.map(basis) == reviewedBasis, let model = pickup.makePantryModel() else { return }
        batch = Batch(id: lot.id, generation: pickup.privatePantryGeneration, model: model, needsReview: !lot.issues.isEmpty)
    }

    private func productPicker(_ matches: Matches) -> some View {
        let productIDs = matches.byProduct.keys.sorted { $0.uuidString < $1.uuidString }
        return DisclosureGroup(quickGroceryText("Choose a pantry product"), isExpanded: $expanded) {
            ForEach(productIDs, id: \.self) { id in
                if let lot = matches.byProduct[id]?.first {
                    let title = [lot.current.name, pantryPlacePath(lot.current.location, lot.current.namedPlace), String(id.uuidString.suffix(6))]
                        .joined(separator: " · ")
                    Button(title) {
                        choice = Choice(wording: matches.wording, foodID: id)
                        expanded = false
                        allBatches = false
                    }.buttonStyle(.borderless).frame(minHeight: 44)
                }
            }
        }
    }
}

private struct QuickGroceryBatchRow: View {
    let lot: PantryLiveStockProjection.Lot
    let holds: [InventoryReservation]
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(lot.current.name + " · " + pantryPlacePath(lot.current.location, lot.current.namedPlace))
                let confirmed = lot.current.confirmedAt.formatted(date: .abbreviated, time: .shortened)
                Text(pantryText("Last quantity confirmation") + " · " + confirmed)
                Text(pantryText("Available for other meals") + " · " + pantryQuantity(lot.free))
                Text(pantryText("Reserved") + " · " + pantryQuantity(lot.availability.held))
                if lot.current.count.quantity == nil { Text(pantryCount(lot.current.count)) }
                if lot.issues.isEmpty { holdRows }
                if !lot.issues.isEmpty || lot.free == nil {
                    Text(pantryText("Availability needs review. Unknown food is not counted as free."))
                }
            }.font(.footnote).accessibilityElement(children: .combine)
            Button(quickGroceryText("View batch or check amount"), action: open)
                .buttonStyle(.borderless).frame(minHeight: 44)
        }
    }

    private var holdRows: some View {
        ForEach(holds.prefix(2)) { claim in
            let label = [claim.name, claim.personal?.day?.iso8601].compactMap { $0 }.joined(separator: " · ")
            Text(label)
        }
    }
}

/// This lookup presents individual physical batches. Similar wording is only a prompt to choose a food.
struct TripStockMatch {
    typealias Lot = PantryLiveStockProjection.Lot
    let lots: [Lot]
    let suggested: [Lot]
    var needsChoice: Bool { !suggested.isEmpty }

    init(lineID: UUID, name: String, aliases: Set<UUID>, projection: PantryLiveStockProjection) {
        let candidates = GroceryPantryCandidates(name: name, products: projection.lots.map {
            ($0.current.foodID, $0.current.name)
        }, confirmedAliases: aliases)
        let exact = projection.lots.filter { $0.current.foodID == lineID }
        if !exact.isEmpty {
            lots = exact
            suggested = []
        } else {
            let reviewed = projection.lots.filter { aliases.contains($0.current.foodID) }
            let unique = Set(reviewed.map { $0.current.foodID }).count == 1
            lots = unique ? reviewed : []
            suggested = unique ? [] : projection.lots.filter { candidates.possible.contains($0.current.foodID) }
        }
    }

    enum Balance: Equatable { case available(Quantity), unknown, incompatible(Quantity) }

    static func balance(_ lot: Lot, for need: Quantity?) -> Balance {
        guard let free = lot.free else { return .unknown }
        if let need, (try? free.converted(to: need.unit, using: need.confirmedConversion)) == nil {
            return .incompatible(free)
        }
        return .available(free)
    }
}

struct TripGroceryStock: View {
    @ObservedObject var model: LedgerModel
    let workspaceID: UUID
    let shopID: UUID
    let lineID: UUID
    let shopRevision: UUID
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale
    @State private var refresh = UUID()
    @State private var displayed: Result?
    @State private var failed: Request?
    @State private var selection: UUID?

    private struct Request: Equatable {
        let generation: UUID
        let shopRevision: UUID
        let pantryRevision: Int64?
        let name: String
        let branch: String
        let language: String
        let refresh: UUID
    }

    private struct Result {
        let request: Request
        let match: TripStockMatch
        let readAt: Date
    }

    private var request: Request? {
        guard scene == .active, authorize(), model.sourceWorkspaceID == workspaceID,
              !model.saving, !model.hasPendingSave, let shop = model.shop,
              shop.id == shopID, shop.revisionID == shopRevision,
              let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }),
              let generation = pickup.groceryStockGeneration(ledgerWorkspaceID: workspaceID) else { return nil }
        return .init(generation: generation, shopRevision: shop.revisionID, pantryRevision: pickup.pantrySnapshot?.state.revision,
                     name: line.name, branch: shop.currentStop.name,
                     language: locale.language.languageCode?.identifier == "es" ? "es" : "en", refresh: refresh)
    }

    var body: some View {
        let current = request
        WorkingForm {
            if let current, let displayed, displayed.request == current {
                Section {
                    Text(verbatim: current.name).font(.headline)
                    Text(quickGroceryText("Pantry checked") + " · " + displayed.readAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.footnote)
                }
                let match = displayed.match
                if match.needsChoice {
                    Section(quickGroceryText("Choose a pantry batch to inspect")) {
                        ForEach(match.suggested) { lot in
                            Button {
                                selection = lot.id
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(verbatim: lot.current.name)
                                    Text(pantryPlacePath(lot.current.location, lot.current.namedPlace) + " · " + lot.current.packageBatchLabel)
                                }
                            }
                            .accessibilityIdentifier("trip.stock.choose." + lot.id.uuidString)
                        }
                    }
                }
                let lots = match.needsChoice ? match.suggested.filter { $0.id == selection } : match.lots
                if lots.isEmpty && !match.needsChoice {
                    Text(quickGroceryText("No matching pantry batch was found for this grocery."))
                        .accessibilityIdentifier("trip.stock.noMatch")
                }
                ForEach(lots) { lot in
                    Section {
                        PantryBatchHeading(lot: lot.current)
                        LabeledContent(pantryText("Last quantity confirmation"),
                                       value: pantryCount(lot.current.count, estimate: lot.current.countWording) + " · "
                                           + lot.current.confirmedAt.formatted(date: .abbreviated, time: .shortened))
                        let need = try? model.shop?.quantity(forLineID: lineID)
                        switch TripStockMatch.balance(lot, for: need) {
                        case .available(let free):
                            LabeledContent(pantryText("Available for other meals"), value: pantryQuantity(free))
                        case .incompatible(let free):
                            LabeledContent(pantryText("Available for other meals"), value: pantryQuantity(free))
                            Text(quickGroceryText("The grocery and pantry units cannot be compared."))
                        case .unknown:
                            Text(pantryText("Availability needs review. Unknown food is not counted as free."))
                        }
                        LabeledContent(pantryText("Reserved"), value: pantryQuantity(lot.availability.held))
                    }.accessibilityIdentifier("trip.stock.batch." + lot.id.uuidString)
                }
            } else if current == nil || failed == current {
                Text(quickGroceryText("Pantry stock is unavailable for this grocery."))
                    .accessibilityIdentifier("trip.stock.unavailable")
            } else {
                ProgressView(pantryText("Working…"))
            }
            if current != nil {
                Button(pantryText("Refresh pantry")) { refresh = UUID() }
            }
        }
        .privacySensitive()
        .navigationTitle(quickGroceryText("Check pantry stock"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: current) {
            displayed = nil; failed = nil; selection = nil
            guard let current else { return }
            do {
                let projection = try await pickup.groceryStock(ledgerWorkspaceID: workspaceID, generation: current.generation)
                let aliases = try await pickup.quickGroceryAliases(merchant: current.branch, language: current.language,
                                                                   origin: projection.basis.originID)
                guard !Task.isCancelled, request == current else { return }
                let name = InventoryReceiptAlias.key(current.name)
                let reviewed = Set(aliases.filter { InventoryReceiptAlias.key($0.wording) == name }.map(\.foodID))
                displayed = Result(request: current, match: TripStockMatch(lineID: lineID, name: current.name,
                    aliases: reviewed, projection: projection), readAt: projection.asOf)
            } catch {
                if !Task.isCancelled, request == current { failed = current }
            }
        }
    }
}
