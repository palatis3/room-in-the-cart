import SwiftUI
import CoreDomain

/// Embedded in the source review and reused from the favorite dinner shelf.
/// The preview is read-only until the shopper confirms the named destination.
@MainActor struct RecipeShoppingReview: View {
    let recipe: MealTemplate
    @ObservedObject var ledger: LedgerModel
    var saved = false
    var wholeBatch = false
    var requiredShopID: UUID?
    var authorize: @MainActor () -> Bool = { true }
    var verifySource: @MainActor () async throws -> Void = {}
    var didAdd: @MainActor (LedgerWorkspace) -> Void = { _ in }

    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var admitted: Origin?
    @State private var draft: RecipeShoppingDraft?
    @State private var submitted: SavedDinnerReview?
    @State private var editingPack: RecipePackEntry?
    @State private var notified = false
    @State private var busy = false
    @State private var failed = false
    @State private var loading = false
    @AccessibilityFocusState private var receiptFocused: Bool

    private struct Origin: Equatable {
        let adult: CapturePrivateIdentity
        let workspace: UUID
        let generation: UUID
    }

    private var origin: Origin? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, !household.guardianChildOnly,
              child?.presented != true, household.projection?.grantId == nil, authorize(),
              let adult = CapturePrivateIdentity.current(access: access, household: household),
              ledger.ready, !ledger.hasPendingLedgerDeletion, !ledger.hasPendingPantryProjection,
              let workspace = ledger.sourceWorkspaceID else { return nil }
        return Origin(adult: adult, workspace: workspace, generation: access.generation)
    }

    private func context(_ origin: Origin, for shop: UUID, at now: Date) -> DinnerAccessContext {
        let actor = origin.adult.actorID.uuidString
        return .init(scope: .local(workspaceID: origin.workspace), actorID: actor, receiptOwner: origin.adult.mealFeedbackOwner,
                     shopID: shop, assignedShopperID: actor, canPlan: true, canReadBudget: false,
                     hasPaidTools: membership.model?.hasPaidAccess == true, roleRevision: 0, verifiedAt: now,
                     validUntil: now.addingTimeInterval(30))
    }

    private func isCurrent(_ draft: RecipeShoppingDraft, _ source: Origin) -> Bool {
        guard origin == source, admitted == source, recipe == draft.original,
              ledger.revision == draft.ledgerRevision, requiredShopID == nil || ledger.shop?.id == requiredShopID,
              ledger.shop?.id == (draft.createsList ? nil : draft.destination.id) else { return false }
        guard let input = draft.input else { return draft.matches.isEmpty }
        guard pickup.privatePantryGeneration == draft.generation,
              let live = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: source.workspace) else { return false }
        return input.basis == live.dinnerBasis
    }

    var body: some View {
        Group {
            if let admitted, admitted == origin {
                if let submitted, submitted.isApplied(in: ledger.workspace) {
                    receipt(submitted)
                } else if loading {
                    ProgressView(tonightText("Check this recipe against My Pantry"))
                } else if let draft, isCurrent(draft, admitted) {
                    review(draft, origin: admitted)
                } else {
                    Section {
                        Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
                            .foregroundStyle(Theme.warning)
                        Button(recipeShopText("Refresh the list and pantry")) { Task { await load(admitted, refresh: true) } }
                    }
                }
                if saved && (ledger.error != nil || ledger.hasPendingSave || ledger.saving) {
                    LedgerSaveStatus(model: ledger, showsLastSave: false)
                }
            } else {
                Text(tonightText("Unlock your private workspace to review tonight’s meals."))
            }
        }
        .privacySensitive()
        .task(id: origin) {
            guard let origin else { editingPack = nil; return }
            if admitted == nil { admitted = origin }
            guard admitted == origin, draft == nil else { return }
            await load(origin, refresh: false)
        }
        .interactiveDismissDisabled(busy)
    }

    private func load(_ source: Origin, refresh: Bool) async {
        guard !loading, origin == source, requiredShopID == nil || ledger.shop?.id == requiredShopID else { return }
        loading = true
        defer { loading = false }
        func loadInput() -> TonightMealModel.Input? {
            guard pickup.pantryRouteAvailable, let current = try? pickup.quickGroceryPantryContext(ledgerWorkspaceID: source.workspace)
            else { return nil }
            return try? TonightMealModel.input(workspace: ledger.workspace, ledgerRevision: ledger.revision,
                                               context: current, sources: [])
        }
        var input = loadInput()
        if pickup.pantryIsActive, pickup.pantryRouteAvailable, refresh || input == nil {
            _ = await pickup.refreshPantryStock(waitForShelf: true)
            input = loadInput()
        }
        guard !Task.isCancelled, origin == source, requiredShopID == nil || ledger.shop?.id == requiredShopID else { return }
        var review = RecipeShoppingDraft(recipe: recipe, saved: saved, destination: ledger.shop, input: input,
                                         ledgerRevision: ledger.revision, generation: pickup.privatePantryGeneration)
        if let list = ledger.shop {
            review.alreadyListed = RecipeShoppingPlan.alreadyListed(recipe, in: list, access: context(source, for: list.id, at: Date()))
        }
        draft = review
        failed = false
    }

    @ViewBuilder private func review(_ value: RecipeShoppingDraft, origin: Origin) -> some View {
        let now = Date()
        let plan = try? value.plan(workspace: ledger.workspace)
        let destination = value.destination
        let estimate = plan.flatMap { try? value.estimate(for: $0, workspace: ledger.workspace, ledgerID: origin.workspace, now: now) }
        let phase = TonightPlanChoice.phase(pickup, shopID: destination.id)
        let proposal = plan.flatMap { plan in
            try? value.proposal(for: plan, workspace: ledger.workspace, access: context(origin, for: destination.id, at: now),
                                phase: phase, now: now)
        }

        Section {
            DinnerBanner(saved || wholeBatch ? recipe.title : recipeShopText("Tonight’s groceries"),
                         detail: recipeShopText("Choose the food you have. Unmatched ingredients go on the list in full."),
                         pose: .basket, acknowledgement: value.matches.count)
                .listRowInsets(EdgeInsets())
            if !wholeBatch {
                Stepper {
                    Text(recipeShopText(saved ? "Servings · %@" : "Servings tonight · %@", value.servings.description)).font(.headline).monospacedDigit()
                } onIncrement: {
                    if let more = try? value.servings.adding(.one) { draft?.servings = more }
                } onDecrement: {
                    if value.servings > .one, let fewer = try? value.servings.subtracting(.one) { draft?.servings = fewer }
                }
                .disabled(!recipe.servingGroups.isEmpty || busy || ledger.hasPendingSave)
                .accessibilityIdentifier("recipeShopping.servings")
            }
            if value.servings != recipe.servings {
                Button(recipeShopText("Use the original yield · %@", recipe.servings.description)) { draft?.servings = recipe.servings }
            }
            if value.input == nil {
                Text(recipeShopText("Pantry unavailable. You can still choose what to buy.")).foregroundStyle(Theme.secondary)
            }
            ForEach(recipe.ingredients) { ingredient in
                HStack(spacing: 6) {
                    if value.matches[ingredient.id] == nil && !value.alreadyListed.contains(ingredient.id) {
                        let include = !value.skipped.contains(ingredient.id)
                        Button {
                            if include { draft?.skip(ingredient.id) }
                            else { draft?.select(nil, for: ingredient.id) }
                        } label: {
                            Image(systemName: include ? "checkmark.circle.fill" : "circle")
                                .font(.title2).foregroundStyle(include ? Theme.action : Theme.secondary)
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(recipeShopText(include ? "Skip %@" : "Include %@", ingredient.name))
                        .accessibilityIdentifier("recipeShopping.include." + ingredient.id.uuidString)
                    }
                    matchMenu(ingredient, draft: value, plan: plan)
                }
            }
        }
        .disabled(busy || ledger.hasPendingSave)
        if !recipe.ingredients.isEmpty, value.omitted.count == recipe.ingredients.count {
            nothingToAdd
        } else if let plan {
            if !plan.missing.isEmpty {
                Section {
                    ForEach(plan.missing) { ingredient in
                        missingRow(ingredient, draft: value, estimate: estimate, proposal: proposal)
                    }
                    cost(estimate)
                } header: {
                    DinnerSectionTitle(recipeShopText("What to buy"), symbol: "basket")
                }
                .disabled(busy || ledger.hasPendingSave)
            }
            Section {
                if !plan.unresolved.isEmpty {
                    Text(recipeShopText("Check the highlighted amounts, skip those items or choose the full amount."))
                        .foregroundStyle(Theme.warning)
                } else if plan.missing.isEmpty {
                    nothingToAdd
                } else if let proposal {
                    let title = addTitle(count: plan.missing.count, list: destination.title, creating: value.createsList)
                    Button(title) { Task { await add(proposal, plan: plan, draft: value, origin: origin) } }
                        .buttonStyle(PrimaryAction(journal: true))
                        .accessibilityIdentifier("recipeShopping.add")
                        .disabled(busy || ledger.saving || ledger.hasPendingSave)
                    Text(recipeShopText("Adds the amounts shown. Your pantry and dinner plan stay the same."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                } else {
                    Text(phase == .draft ? dinnerText("The pickup or dinner plan changed. Make a new preview before applying.")
                                         : dinnerText("This basket is locked. Save a proposal for a purchase amendment."))
                        .foregroundStyle(Theme.warning)
                }
                if failed { Text(tonightText("The saved source or private workspace changed. Open the review again.")).foregroundStyle(Theme.error) }
            }
        } else {
            Text(recipeShopText("Check the serving count, pantry matches and meal preferences before adding groceries."))
                .foregroundStyle(Theme.warning)
        }
    }

    private var nothingToAdd: some View {
        let message = recipeShopText("Nothing to add for these servings.")
        // This is a status. The decorative checkmark must not announce a separate selection.
        return Label(message, systemImage: "checkmark.circle.fill")
            .foregroundStyle(Theme.action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: message))
            .accessibilityIdentifier("recipeShopping.nothingToAdd")
    }

    private func addTitle(count: Int, list: String, creating: Bool) -> String {
        if count == 1 {
            return creating ? recipeShopText("Create “%@” with 1 item", list) : recipeShopText("Add 1 item to “%@”", list)
        }
        return creating ? recipeShopText("Create “%@” with %lld items", list, Int64(count))
                        : recipeShopText("Add %lld items to “%@”", Int64(count), list)
    }

    private func matchMenu(_ item: MealIngredient, draft value: RecipeShoppingDraft, plan: RecipeShoppingPlan?) -> some View {
        let foods = value.input?.foods ?? []
        let suggested = foods.filter { $0.hasRecordedName(item.name) }
        let linked = foods.first { value.matches[item.id] == $0.id }
        let row = plan?.match.ingredients.first { $0.id == item.id }
        let skipped = value.omitted.contains(item.id)
        let listed = value.alreadyListed.contains(item.id) && value.servings == recipe.servings
        let unresolved = plan?.unresolved.contains(item.id) == true
        let label = listed ? recipeShopText("Already on this list · %@", item.reviewedAmountLabel) :
            skipped ? recipeShopText("Skip this item") : linked?.name ?? recipeShopText("Buy the full amount")
        return Menu {
            if item.quantity != nil {
                ForEach(suggested) { food in
                    Button(recipeShopText("Use %@ · %@", food.name, food.detail)) { draft?.select(food.id, for: item.id) }
                }
                if !foods.isEmpty {
                    Menu(recipeShopText("Choose from My Pantry")) {
                        ForEach(foods) { food in
                            Button(food.name + " · " + food.detail) { draft?.select(food.id, for: item.id) }
                        }
                    }
                }
            }
            Button(listed ? recipeShopText("Add another full amount") : recipeShopText("Buy the full amount")) {
                draft?.select(nil, for: item.id)
            }
            if linked != nil || listed {
                Button(recipeShopText("Skip this item")) { draft?.skip(item.id) }
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: item.name + (row.map { " · " + $0.ingredient.reviewedAmountLabel } ?? ""))
                        .font(.headline).foregroundStyle(Theme.ink)
                    Text(verbatim: label).font(.subheadline)
                    if let linked {
                        Text(verbatim: linked.detail).font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    if unresolved {
                        Text(recipeShopText("Amount available is unclear")).foregroundStyle(Theme.warning)
                    } else if row?.covered == true {
                        Label(recipeShopText("Covered by My Pantry"), systemImage: "checkmark.circle.fill")
                    } else if linked == nil, !skipped, item.quantity != nil, let first = suggested.first {
                        Text(recipeShopText("Possible match · %@", first.name)).foregroundStyle(Theme.secondary)
                    } else if let row, row.hasConfirmedStock, let shortage = row.confirmedShoppingShortfall {
                        Text(recipeShopText("Still needed · %@", dinnerQuantity(shortage, named: item.name)))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
            }
            .frame(minHeight: 44).multilineTextAlignment(.leading).contentShape(Rectangle())
        }
        .font(.subheadline)
        .accessibilityIdentifier("recipeShopping.match." + item.id.uuidString)
    }

    private func missingRow(_ item: MealIngredient, draft value: RecipeShoppingDraft,
                            estimate: TonightPurchaseEstimate?, proposal: SavedDinnerReview?) -> some View {
        let key = value.matches[item.id] ?? item.id
        let pack = value.packs[key]
        let change = proposal?.receipt.changes.first { $0.id == item.id }
        return VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: item.name).font(.headline)
            if let change, let before = change.before, before.amount > .zero, let totals = change.dinnerAmountSummary(saved: false) {
                Text(verbatim: totals)
            } else {
                Text(verbatim: item.reviewedAmountLabel).foregroundStyle(Theme.secondary)
            }
            if let amount = item.quantity {
                if estimate?.packages.contains(where: { $0.id == key }) != true {
                    Text(recipeShopText("Pack price unknown")).font(.subheadline).foregroundStyle(Theme.warning)
                }
                Button {
                    editingPack = RecipePackEntry(id: item.id, pricingKey: key, ingredient: item.name, amount: amount,
                                                  currency: value.destination.basis.currency, pack: pack)
                } label: {
                    Label(recipeShopText(pack == nil ? "Enter a pack price" : "Edit pack price"), systemImage: "tag")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("recipeShopping.pack." + item.id.uuidString)
                // A Group of lazy Form sections can create several presenters for one
                // binding. Only the tapped ingredient should present its own editor.
                .sheet(item: Binding(get: { editingPack?.id == item.id ? editingPack : nil },
                                     set: { if editingPack?.id == item.id { editingPack = $0 } })) { entry in
                    if let admitted, isCurrent(value, admitted) {
                        RecipePackEditor(entry: entry) { replacement in
                            guard isCurrent(value, admitted) else { return }
                            draft?.packs[entry.pricingKey] = replacement
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func cost(_ estimate: TonightPurchaseEstimate?) -> some View {
        if let estimate, let subtotal = estimate.subtotal {
            VStack(alignment: .leading, spacing: 8) {
                Text(tonightText(estimate.complete ? "Estimated additional groceries" : "Priced groceries so far"))
                Text(verbatim: dinnerMoney(subtotal)).marketJournalTitle(.title).monospacedDigit()
                ForEach(estimate.packages) { pack in
                    Text(verbatim: "\(pack.package) × \(pack.count.formatted()) · \(dinnerMoney(pack.cost))")
                        .font(.headline).monospacedDigit()
                    Text(verbatim: "\(pack.source) · \(pack.observedAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                if !estimate.complete { Text(recipeShopText("Items without a price are excluded.")).foregroundStyle(Theme.warning) }
                Text(tonightText("Based on observed package prices. Check current prices, fees and taxes at checkout."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .dinnerPaper(DinnerTint.honey).listRowInsets(EdgeInsets())
            .accessibilityIdentifier("recipeShopping.cost")
        } else {
            Label(tonightText("No cost estimate yet"), systemImage: "tag")
                .foregroundStyle(Theme.warning).accessibilityIdentifier("recipeShopping.unknown")
        }
    }

    private func receipt(_ proposal: SavedDinnerReview) -> some View {
        Section {
            DinnerBanner(recipeShopText("Added to “%@”", proposal.destinationTitle),
                         detail: proposal.destinationTitle == recipe.title ? nil : recipe.title, pose: .checked)
                .listRowInsets(EdgeInsets()).accessibilityFocused($receiptFocused)
                .accessibilityIdentifier("recipeShopping.receipt")
            ForEach(proposal.ingredients) { item in
                Text(verbatim: item.name + " · " + item.reviewedAmountLabel)
            }
            if ledger.shop?.id == proposal.shopID {
                NavigationLink(recipeShopText("View %@", proposal.destinationTitle)) {
                    if admitted != nil, admitted == origin, ledger.shop?.id == proposal.shopID { LedgerHomeView(model: ledger) }
                }.accessibilityIdentifier("recipeShopping.openList")
            }
        }
        .onAppear {
            receiptFocused = true
            confirmAddition(proposal)
        }
    }

    private func confirmAddition(_ proposal: SavedDinnerReview) {
        guard !notified, proposal.isApplied(in: ledger.workspace), admitted != nil, admitted == origin else { return }
        notified = true
        didAdd(ledger.workspace)
    }

    private func add(_ proposal: SavedDinnerReview, plan: RecipeShoppingPlan, draft value: RecipeShoppingDraft, origin: Origin) async {
        guard !busy, !ledger.saving, !ledger.hasPendingSave, isCurrent(value, origin) else { return }
        busy = true
        defer { busy = false }
        do {
            try await verifySource()
            let valid = {
                let now = Date()
                guard isCurrent(value, origin) else { return false }
                return (try? proposal.validateDestination(in: ledger.workspace, access: context(origin, for: proposal.shopID, at: now),
                    phase: TonightPlanChoice.phase(pickup, shopID: proposal.shopID), at: now, pantryBasis: plan.basis)) != nil
            }
            guard valid() else { throw DinnerPlanningError.stalePreview }
            submitted = proposal
            let success = await ledger.change(key: "recipe-shopping-\(proposal.id)", reviewedPantryBasis: plan.basis,
                                              authorize: valid) { workspace in
                let now = Date()
                guard try value.plan(workspace: workspace).match == plan.match else { throw DinnerPlanningError.stalePreview }
                try proposal.apply(to: &workspace, access: context(origin, for: proposal.shopID, at: now),
                    phase: TonightPlanChoice.phase(pickup, shopID: proposal.shopID), at: now, pantryBasis: plan.basis)
            }
            if success { confirmAddition(proposal) }
            failed = !success && !ledger.hasPendingSave
        } catch { failed = true }
    }
}
