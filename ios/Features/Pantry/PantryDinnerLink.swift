import SwiftUI
import CoreDomain

/// The same entrance is available before pantry setup. A public recipe example
/// never implies that any of its ingredients are in the shopper's kitchen.
struct PantryDinnerLink: View {
    var body: some View {
        NavigationLink { TonightEntry(pantryDiscovery: true) } label: { PantryDinnerLabel() }
            .accessibilityIdentifier("pantry.discoverMeals")
    }
}

struct PantryDinnerLabel: View {
    var meal: String? = nil
    var evidence: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "fork.knife")
                .font(.headline).foregroundStyle(Theme.action).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(pantryText("What can I make?"))
                    .font(.headline).foregroundStyle(Theme.action)
                if let meal { Text(verbatim: meal).marketJournalTitle(.title2).foregroundStyle(Theme.ink) }
                Text(verbatim: evidence ?? pantryText("Browse dinner ideas"))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

@MainActor struct PantryDinnerShelfPreview: View {
    @ObservedObject var pickup: PickupModel
    @ObservedObject var ledger: LedgerModel
    let owner: CapturePrivateIdentity
    let origin: UUID
    let shelfRevision: Int64
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale
    @ObservedObject private var packMemory = PantryDigestStore.shared.packMemory
    @ObservedObject private var productMemory = PantryDigestStore.shared.recipeProductMemory

    @State private var day = Calendar.current.startOfDay(for: Date())

    private struct Basis: Equatable {
        let day: Date
        let ledgerID: UUID
        let ledgerRevision: Int64
        let scope: PantryDigestScope
        let generation: UUID
        let stock: LedgerCanonicalPackStockEvidence.Basis
        let products: UUID
        let packs: UUID
        let language: String
    }

    private struct Preview {
        let basis: Basis
        let title: String
        let reason: String
    }
    @State private var preview: Preview?

    /// Computing the key reads revisions only. Allocation and recipe matching
    /// happen once per change, outside normal SwiftUI layout.
    private var basis: Basis? {
        guard scene == .active, let access, access.authorized(),
              access.scope == PantryDigestScope(origin: origin, identity: owner),
              ledger.ready, !ledger.hasPendingLedgerDeletion, !ledger.hasPendingSave, !ledger.saving,
              let ledgerID = ledger.sourceWorkspaceID,
              let context = try? pickup.pantryReviewContext(),
              context.snapshot.state.workspaceID == origin, context.snapshot.state.revision == shelfRevision,
              !context.snapshot.lots.isEmpty else { return nil }
        let stock = LedgerCanonicalPackStockEvidence.Basis(originID: origin, inventoryRevision: shelfRevision,
            sourceHeads: context.mapping.sourceHeads.map { .init(journeyID: $0.id, revision: $0.revision) })
        return Basis(day: day, ledgerID: ledgerID, ledgerRevision: ledger.revision, scope: access.scope,
                     generation: pickup.privatePantryGeneration, stock: stock,
                     products: productMemory.generation, packs: packMemory.generation, language: locale.identifier)
    }

    var body: some View {
        let current = basis
        let shown = preview.flatMap { $0.basis == current ? $0 : nil }
        PantryDinnerLabel(meal: shown?.title, evidence: shown?.reason)
            .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in
                day = Calendar.current.startOfDay(for: Date())
            }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: UIApplication.significantTimeChangeNotification)) { _ in
                day = Date()
            }
            .task(id: current) {
                preview = nil
                guard let current, let context = try? pickup.pantryReviewContext() else { return }
                let model = TonightMealModel()
                await model.refresh(authorize: { !Task.isCancelled && current == basis }) {
                    var input = try TonightMealModel.input(workspace: ledger.workspace,
                        ledgerRevision: current.ledgerRevision, context: context, sources: [],
                        confirmedPacks: try? packMemory.recent(current.scope))
                    input.feedbackOwner = owner.mealFeedbackOwner
                    input.rememberedProducts = (try? productMemory.records(.init(ledger: current.ledgerID,
                        pantry: origin, owner: owner.mealFeedbackOwner))) ?? []
                    return input
                }
                guard !Task.isCancelled, current == basis,
                      let idea = model.discoveryIdeas.first else { return }
                let reason: String
                switch idea.readiness {
                case .ready:
                    reason = idea.review.hasHandCheckedIngredients
                        ? tonightText("Measured ingredients covered")
                        : pantryText("Your kitchen has the ingredients")
                case .needsReview:
                    reason = idea.candidateNames.isEmpty ? pantryText("Check the ingredients and amounts") : pantrySuggestionLabel(idea)
                case .missingOne: reason = pantryText("One ingredient short")
                case .missingSeveral: reason = pantryText("See which ingredients are missing")
                }
                preview = .init(basis: current, title: idea.review.recipe.title, reason: reason)
            }
            .privacySensitive()
    }
}
