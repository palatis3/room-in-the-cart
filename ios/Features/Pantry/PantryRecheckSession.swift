import CoreDomain
import Foundation
import LocalStore

/// Pin both workspaces when the first question appears. A different account, newer stock,
/// changed list or new shared request requires a fresh review.
@MainActor struct PantryRecheckSession {
    private let access: PantryDigestAccess
    private let generation: UUID
    private let state: InventoryState
    private let ledgerID: UUID
    private let ledgerRevision: Int64
    private let sources: [LedgerCanonicalPackStockEvidence.SourceHead]
    private let lists: PantryRecheck.Lists
    private let shop: ShoppingLedger?
    private let creating: Bool
    private let store: PantryDigestStore
    private let digestGeneration: UUID
    private(set) var check: PantryRecheck
    private(set) var results: [PantryRecheck.Result] = []
    var selected: Set<UUID> = []

    var destination: String? { shop?.title }

    private static func lists(_ ledger: LedgerModel, _ pickup: PickupModel, _ household: HouseholdModel) -> PantryRecheck.Lists {
        let closed = Set(pickup.journeys.filter { $0.closedAt != nil }.map(\.id))
        let shared = PantryRestockReview.householdNeeds(household, closed: closed)
        return .init(workspace: ledger.workspace, closed: closed, requests: shared.requests, shared: shared.lines)
    }

    private static func heads(_ context: PantryPackStockReview.Context) -> [LedgerCanonicalPackStockEvidence.SourceHead] {
        context.mapping.sourceHeads.map { .init(journeyID: $0.id, revision: $0.revision) }
            .sorted { $0.journeyID.uuidString < $1.journeyID.uuidString }
    }

    init(model: PantryModel, access: PantryDigestAccess, ledger: LedgerModel, pickup: PickupModel, household: HouseholdModel,
         store: PantryDigestStore) throws {
        guard model.canEdit, access.authorized(), let snapshot = model.snapshot,
              snapshot.state.workspaceID == access.scope.origin, ledger.ready, !ledger.saving,
              !ledger.hasPendingSave, !ledger.hasPendingLedgerDeletion, let ledgerID = ledger.sourceWorkspaceID,
              let context = try pickup.quickGroceryPantryContext(ledgerWorkspaceID: ledgerID),
              context.snapshot.state == snapshot.state else { throw PantryDigestFailure.changed }
        self.access = access
        generation = model.generation
        state = snapshot.state
        self.ledgerID = ledgerID
        ledgerRevision = ledger.revision
        sources = Self.heads(context)
        lists = Self.lists(ledger, pickup, household)
        creating = ledger.workspace.shops.isEmpty
        if creating { shop = ShoppingLedger(title: ledgerText("Shopping list")) }
        else { shop = ledger.shop.flatMap { pickup.canEditPrivateShoppingList($0.id) ? $0 : nil } }
        self.store = store
        digestGeneration = store.generation
        var doc = try store.document(access.scope)
        doc.reconcile(snapshot.lots)
        let today = try MealDay(date: context.asOf, timeZoneIdentifier: TimeZone.current.identifier)
        let due = Set(doc.rules.filter { $0.day.iso8601 <= today.iso8601 }.map(\.lotID))
        let openNeeds = pickup.journeys.filter { $0.closedAt == nil }.flatMap(\.stockNeeds)
        let planned = Set(openNeeds.filter { $0.amount.amount > .zero }.map(\.foodID)).union((doc.minimums ?? []).map(\.foodID))
        let conflicts = Set(context.mapping.issues.filter {
            [.ambiguousManualCount, .conflictingSource, .receiptBranch].contains($0.kind)
        }.compactMap(\.lotID))
        check = PantryRecheck(lots: snapshot.lots, projection: snapshot.availability, reservations: snapshot.reservations,
                              lists: lists, planned: planned, conflicts: conflicts, due: due,
                              sightings: doc.presence ?? [], now: context.asOf)
    }

    mutating func answer(_ value: PantryRecheck.Answer, lots: [InventoryLot]) {
        check.answer(value)
        if check.current == nil { results = check.review(lots: lots, lists: lists, hasDestination: shop != nil) }
    }

    mutating func back() {
        selected.removeAll()
        results.removeAll()
        check.back()
    }

    func isOwned(by model: PantryModel, digest: PantryDigestAccess?) -> Bool {
        digest?.scope == access.scope && access.authorized() && model.generation == generation &&
            model.snapshot?.state.workspaceID == state.workspaceID
    }

    func isCurrent(model: PantryModel, ledger: LedgerModel, pickup: PickupModel) -> Bool {
        guard model.canEdit, model.snapshot?.state == state, !ledger.saving, !ledger.hasPendingSave,
              store.generation == digestGeneration else { return false }
        return matches(ledger, pickup, revision: state.revision)
    }

    private func matches(_ ledger: LedgerModel, _ pickup: PickupModel, revision: Int64) -> Bool {
        guard access.authorized(), ledger.ready, !ledger.hasPendingLedgerDeletion, ledger.sourceWorkspaceID == ledgerID,
              ledger.revision == ledgerRevision, let context = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: ledgerID),
              context.snapshot.state.workspaceID == state.workspaceID, context.snapshot.state.revision == revision,
              Self.heads(context) == sources else { return false }
        return true
    }

    enum Outcome { case saved, added, stockUnconfirmed, stockOnly, listUnconfirmed, changed }

    /// The inventory journal, private sightings and shopping ledger each own their writes.
    /// A later failure must never cause an earlier confirmed correction to run a second time.
    func save(model: PantryModel, ledger: LedgerModel, pickup: PickupModel, household: HouseholdModel) async -> Outcome {
        func current() -> Bool {
            model.generation == generation && isCurrent(model: model, ledger: ledger, pickup: pickup) &&
                Self.lists(ledger, pickup, household) == lists
        }
        guard current(), check.current == nil, !results.isEmpty,
              selected.isSubset(of: Set(results.filter { $0.shopping == .add }.map(\.id))) else { return .changed }
        var addition: PantryRecheck.Addition?
        if !selected.isEmpty {
            let names = results.filter { selected.contains($0.id) }.map(\.name)
            guard let shop, let draft = try? PantryRecheck.Addition(names: names, shop: shop, creating: creating) else {
                return .changed
            }
            addition = draft
        }

        var revision = state.revision
        do {
            if !check.corrections.isEmpty {
                let review = try await model.reviewConsumption(check.corrections, basis: state)
                guard current() else { return .changed }
                try await model.saveConsumption(review)
                revision += 1
            } else if let first = results.first(where: { $0.answer == .stillHere }) {
                // A verified inventory revision fences every batch in the same snapshot.
                try await model.verifyDigestLot(first.item.lot, origin: state.workspaceID, inventoryRevision: revision)
                guard current() else { return .changed }
            }
        } catch { return model.pending == nil ? .changed : .stockUnconfirmed }

        if !check.sightings.isEmpty {
            guard model.generation == generation, model.canEdit, model.snapshot?.state.revision == revision,
                  access.authorized(), pickup.pantrySnapshot?.state == model.snapshot?.state,
                  (try? store.recordRecheckSightings(check.sightings, access: access)) != nil
            else { return check.corrections.isEmpty ? .changed : .stockOnly }
        }

        guard let addition else { return .saved }
        let basis = LedgerCanonicalPackStockEvidence.Basis(originID: state.workspaceID, inventoryRevision: revision, sourceHeads: sources)
        let authorize: @MainActor () -> Bool = { [weak ledger, weak pickup, weak household] in
            guard let ledger, let pickup, let household else { return false }
            return matches(ledger, pickup, revision: basis.inventoryRevision) &&
                (creating || pickup.canEditPrivateShoppingList(addition.shop.id)) &&
                Self.lists(ledger, pickup, household) == lists
        }
        guard authorize(), !ledger.saving, !ledger.hasPendingSave else { return .listUnconfirmed }
        let saved = await ledger.change(key: "pantry-recheck-\(addition.shop.id)", reviewedPantryBasis: basis,
                                        authorize: authorize) { workspace in
            try addition.apply(to: &workspace)
        }
        return saved ? .added : .listUnconfirmed
    }
}
