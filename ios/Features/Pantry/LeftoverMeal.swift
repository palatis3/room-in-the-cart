import CoreDomain
import LocalStore
import SwiftUI

func leftoverMealText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "LeftoverMeal")
}

extension LeftoverLabel {
    /// A code or a matching dish name cannot stand in for a live free balance.
    /// Keep the original cook and its split containers distinct.
    func freeBatch(in snapshot: PantryRepository.Snapshot, now: Date) -> InventoryLot? {
        guard snapshot.state == basis, basis.active, cookedAt <= now, available > .zero,
              let lot = snapshot.lots.first(where: { $0.id == id }),
              lot.source == .manual(originID: basis.workspaceID, sourceID: id),
              lot.name == name, lot.location == location, lot.unit == .count,
              lot.count.quantity?.amount == portions,
              let stock = snapshot.availability.lots.first(where: { $0.id == id }),
              stock.revision == lot.revision, stock.issues.isEmpty,
              stock.held?.amount == reserved, stock.free?.amount == available,
              (try? reserved.adding(available)) == portions else { return nil }
        return lot
    }

    func freeAfterOnePortion() -> Rational? {
        guard canClaim else { return nil }
        return try? available.subtracting(.one)
    }

    static func needsDateReview(check: MealDay?, package: PrintedPackageDate?, today: MealDay) -> Bool {
        if let check, check.iso8601 <= today.iso8601 { return true }
        guard let package else { return false }
        guard let printed = package.verifiedDay else { return true }
        return package.meaning != .packedOn && printed.iso8601 <= today.iso8601
    }

    @MainActor func dinner(in meals: TonightMealModel, lot: InventoryLot) -> (title: String, use: PantryMealMatcher.BatchUse)? {
        guard lot.id == id, lot.source.originID == basis.workspaceID,
              meals.input?.basis.inventoryRevision == basis.revision,
              let selected = meals.selectedLot, selected.id == id, selected.foodID == lot.foodID,
              selected.usable.unit == .count, selected.usable.amount == available else { return nil }
        for idea in meals.discoveryIdeas where idea.readiness == .ready && meals.usesFocusedBatch(idea.review) {
            if let use = idea.review.projectedUse(from: selected), use.lotID == id {
                return (idea.review.recipe.title, use)
            }
        }
        return nil
    }
}

@MainActor struct LeftoverMealSection: View {
    @ObservedObject var model: PantryModel
    let label: LeftoverLabel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var workspace: WorkspaceAccess
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale
    @ObservedObject private var digest = PantryDigestStore.shared
    @ObservedObject private var dates = PantryDigestStore.shared.packageDates
    @ObservedObject private var products = PantryDigestStore.shared.recipeProductMemory
    @ObservedObject private var packs = PantryDigestStore.shared.packMemory

    private struct Basis: Equatable {
        let scope: PantryDigestScope
        let adult: CapturePrivateIdentity
        let stock: LedgerCanonicalPackStockEvidence.Basis
        let generation: UUID
        let ledgerID: UUID
        let ledgerRevision: Int64
        let checks: UUID
        let dates: Int
        let products: UUID
        let packs: UUID
        let language: String
        let day: MealDay
    }
    private struct Preview {
        let basis: Basis
        let lot: InventoryLot
        let check: PantryDigestDocument.HomeCheck?
        let package: PrintedPackageDate?
        let match: (title: String, use: PantryMealMatcher.BatchUse)?
        let reason: String
        let canBrowse: Bool
        let freeAfterLunch: Rational?
    }
    @State private var preview: Preview?
    @State private var failed = false
    @State private var clock = Date()

    private var basis: Basis? {
        guard scene == .active, let access, access.authorized(),
              let adult = CapturePrivateIdentity.current(access: workspace, household: household),
              access.scope == PantryDigestScope(origin: label.basis.workspaceID, identity: adult),
              model.canEdit, model.snapshot?.state == label.basis, model.permitsLeftoverLabels(in: access.scope.origin),
              ledger.ready, let ledgerID = ledger.sourceWorkspaceID,
              !ledger.hasPendingLedgerDeletion, !ledger.hasPendingSave, !ledger.saving, !ledger.hasPendingPantryProjection,
              let context = try? pickup.pantryReviewContext(), context.snapshot.state == label.basis,
              let today = try? MealDay(date: clock, timeZoneIdentifier: TimeZone.current.identifier) else { return nil }
        return Basis(scope: access.scope, adult: adult, stock: context.dinnerBasis, generation: pickup.privatePantryGeneration,
                     ledgerID: ledgerID, ledgerRevision: ledger.revision, checks: digest.generation, dates: dates.generation,
                     products: products.generation, packs: packs.generation, language: locale.identifier, day: today)
    }

    var body: some View {
        let current = basis
        Section {
            if let preview, current == preview.basis {
                if let check = preview.check { Text(verbatim: check.caption).font(.subheadline) }
                if let date = preview.package {
                    if let day = date.verifiedDay {
                        LabeledContent(date.sourceLabel + " · " + date.meaning.label, value: dinnerDay(day))
                    } else {
                        Text(leftoverMealText("Check the original package date."))
                    }
                }
                Text(leftoverMealText("Check storage and dates before serving. A portion count can’t tell you whether food is safe."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if preview.lot.location == .freezer {
                    Text(pantryMealText("Check the frozen ingredient before cooking."))
                }
                if let match = preview.match {
                    Text(verbatim: match.title).marketJournalTitle(.title3)
                    LabeledContent(leftoverMealText("Portions this dinner would use"), value: pantryBatchAmount(match.use.used.amount))
                    LabeledContent(leftoverMealText("Unreserved portions afterward"), value: pantryBatchAmount(match.use.remaining.amount))
                } else {
                    if let balance = preview.freeAfterLunch {
                        LabeledContent(leftoverMealText("Free after one portion for lunch"), value: pantryBatchAmount(balance))
                    }
                    Text(verbatim: preview.reason)
                }
                if preview.canBrowse {
                    NavigationLink {
                        checkedDestination(preview, meals: true)
                    } label: {
                        PantryRouteLabel(tonightText("Find meals that use this batch"), systemImage: "fork.knife")
                    }
                    .accessibilityIdentifier("leftovers.meals")
                }
                NavigationLink {
                    checkedDestination(preview, meals: false)
                } label: {
                    PantryRouteLabel(leftoverMealText("Record an amount you used"),
                                     detail: leftoverMealText("Review the amount before changing this batch."), systemImage: "pencil")
                }
                .accessibilityIdentifier("leftovers.recordUse")
            } else if current == nil || failed {
                Text(leftoverLabelText("Close this label and refresh My Pantry to check the latest count and reservations."))
            } else {
                ProgressView(pantryText("Working…"))
            }
        } header: {
            Text(leftoverMealText("Next meal")).marketJournalTitle(.title3)
        }
        .task(id: current) { await refresh(current) }
        .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in clock = Date() }
        .onReceive(NotificationCenter.default.pantryClockChanges(for: UIApplication.significantTimeChangeNotification)) { _ in clock = Date() }
    }

    @ViewBuilder private func checkedDestination(_ preview: Preview, meals: Bool) -> some View {
        LeftoverMealDestination(model: model, label: label, lot: preview.lot, authorized: { basis == preview.basis }) {
            if meals {
                TonightEntry(batch: .init(originID: label.basis.workspaceID, lotID: label.id), pantryDiscovery: true)
            } else {
                PantryVoiceView(model: model, household: household, origin: label.basis.workspaceID, startingLot: preview.lot)
            }
        }
    }

    private func refresh(_ requested: Basis?) async {
        preview = nil
        failed = false
        guard let requested, requested == basis else { return }
        do {
            let labels = try await model.leftoverLabels()
            guard !Task.isCancelled, requested == basis else { return }
            guard labels.contains(label), let context = try pickup.pantryReviewContext(),
                  let lot = label.freeBatch(in: context.snapshot, now: context.asOf) else { failed = true; return }
            var document = try digest.document(requested.scope)
            document.reconcile(context.snapshot.lots)
            let check = document.rules.first { $0.lotID == lot.id }.map { PantryDigestDocument.HomeCheck(lot: lot, rule: $0) }
            let package = try dates.load(requested.scope, lot: lot.id) ??
                dates.inherited(requested.scope, lot: lot, among: context.snapshot.lots)
            let meals = TonightMealModel(batch: .init(originID: requested.scope.origin, lotID: lot.id))
            await meals.refresh(authorize: { !Task.isCancelled && basis == requested }) {
                var input = try TonightMealModel.input(workspace: ledger.workspace, ledgerRevision: requested.ledgerRevision,
                    context: context, sources: [], confirmedPacks: try packs.recent(requested.scope))
                input.feedbackOwner = requested.adult.mealFeedbackOwner
                input.rememberedProducts = try products.records(.init(ledger: requested.ledgerID, pantry: requested.scope.origin,
                    owner: requested.adult.mealFeedbackOwner))
                return input
            }
            guard requested == basis, !Task.isCancelled else { return }
            guard let selected = meals.selectedLot, selected.foodID == lot.foodID, selected.usable.amount == label.available,
                  selected.usable.unit == .count else { failed = true; return }
            let eligible = MealEligibilityPolicy.evaluateFood(profile: ledger.workspace.dinnerPlanning.privateMealPreferences,
                                                               labels: [lot.name], evidence: nil).eligible
            let dateReview = LeftoverLabel.needsDateReview(check: check?.rule.day, package: package, today: requested.day)
            let canSuggest = eligible && !dateReview
            let match = canSuggest ? label.dinner(in: meals, lot: lot) : nil
            let candidate = meals.discoveryIdeas.first { $0.review.eligibility.eligible }
            let reason: String
            if !eligible {
                reason = pantryMealText("Check meal preferences")
            } else if dateReview {
                reason = leftoverMealText("Review the dates for this batch before choosing a meal.")
            } else if let candidate {
                reason = candidate.review.recipe.title + " · " + pantryMealStatus(candidate, showPossibleNames: true)
            } else {
                reason = leftoverMealText("No recipe match yet. Check the ingredients and how much you want to use.")
            }
            preview = Preview(basis: requested, lot: lot, check: check, package: package, match: match,
                              reason: reason, canBrowse: canSuggest && candidate != nil,
                              freeAfterLunch: canSuggest ? label.freeAfterOnePortion() : nil)
        } catch {
            if !Task.isCancelled, requested == basis { failed = true }
        }
    }
}

/// Re-resolve the active cook at handoff, even when the in-memory lot is unchanged.
/// Once open, each native destination owns its save, retry and access checks.
@MainActor private struct LeftoverMealDestination<Content: View>: View {
    @ObservedObject var model: PantryModel
    let label: LeftoverLabel
    let lot: InventoryLot
    let authorized: () -> Bool
    @ViewBuilder let content: () -> Content
    @State private var verified: Bool?

    var body: some View {
        Group {
            if verified == true {
                content()
            } else if verified == false {
                Text(leftoverLabelText("Close this label and refresh My Pantry to check the latest count and reservations."))
            } else {
                ProgressView(pantryText("Working…"))
            }
        }.task {
            guard verified == nil else { return }
            guard authorized() else { verified = false; return }
            let labels = try? await model.leftoverLabels()
            guard !Task.isCancelled else { return }
            verified = authorized() && labels?.contains(label) == true &&
                model.snapshot.flatMap { label.freeBatch(in: $0, now: Date()) } == lot
        }
    }
}
