import SwiftUI
import CoreDomain

@MainActor enum TonightPlanChoice {
    struct Review {
        fileprivate let selection: TonightDinnerSelection
        fileprivate let identity: CapturePrivateIdentity
        fileprivate let ledgerID: UUID
        fileprivate let pantryGeneration: UUID
        fileprivate let destinationCurrency: Currency
        fileprivate let isCatalog: Bool
        fileprivate let match: PantryMealMatcher.Review
        let estimate: TonightPurchaseEstimate?
        let pantryBasis: LedgerCanonicalPackStockEvidence.Basis
        var plannedDay: MealDay { selection.plannedDay }
        var recipe: MealTemplate { selection.recipe }
        var destinationTitle: String { selection.destinationTitle }
        var createsPickup: Bool { selection.createsPickup }
        var preview: DinnerPreview { selection.preview }
        var purchaseReview: (matched: [MealIngredient], remaining: [MealIngredient])? {
            guard case .choose(let meal) = preview.proposal.changes.first, let products = meal.pantryProducts else { return nil }
            return (meal.template.ingredients.filter { products.matches[$0.id] != nil },
                    meal.template.ingredients.filter { products.matches[$0.id] == nil })
        }
    }

    static func canLinkProducts(match: PantryMealMatcher.Review, basis: LedgerCanonicalPackStockEvidence.Basis,
                                destination: UUID?, workspace: LedgerWorkspace, pickup: PickupModel,
                                identity: CapturePrivateIdentity, reservedFoods: Set<UUID>) -> Bool {
        guard identity.subject == nil, identity.householdID == nil, pickup.currentDinnerActorID == identity.actorID,
              pickup.sourceWorkspaceID == basis.originID, !basis.sourceHeads.contains(where: { $0.journeyID == destination }),
              !pickup.journeys.contains(where: { $0.id == destination }) else { return false }
        return (try? DinnerPantryProducts(review: match, workspace: workspace, originID: basis.originID,
            destinationShopID: destination, reservedFoods: reservedFoods)) != nil
    }

    static func prepare(match: PantryMealMatcher.Review, pantryBasis: LedgerCanonicalPackStockEvidence.Basis,
                        destinationShopID: UUID?, newShopTitle: String, newShopCurrency: Currency = .groceryDefault(),
                        ledger: LedgerModel, pickup: PickupModel,
                        plannedDate: Date? = nil, includeMatchedProducts: Bool = true, isCatalog: Bool = false, hasPaidTools: Bool = false, currentIdentity: () -> CapturePrivateIdentity?) throws -> Review {
        guard let identity = currentIdentity(), ledger.ready, !ledger.saving, !ledger.hasPendingSave,
              let ledgerID = ledger.sourceWorkspaceID, let current = try pickup.pantryReviewContext() else {
            throw DinnerPlanningError.forbidden
        }
        let basis = current.dinnerBasis
        guard pantryBasis == basis else { throw DinnerPlanningError.stalePreview }

        let linkPantryProducts = includeMatchedProducts && canLinkProducts(match: match, basis: basis,
            destination: destinationShopID, workspace: ledger.workspace, pickup: pickup,
            identity: identity, reservedFoods: current.reservedFoods)
        let destination: ShoppingLedger
        if let destinationShopID {
            guard let shop = ledger.workspace.shops.first(where: { $0.id == destinationShopID }) else { throw DinnerPlanningError.stalePreview }
            destination = shop
        } else {
            let title = newShopTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw DinnerPlanningError.invalid("shopTitle") }
            destination = ShoppingLedger(title: title, basis: ShopBasis(currency: newShopCurrency))
        }
        let now = Date()
        let context = access(identity, ledgerID: ledgerID, shopID: destination.id, now: now, hasPaidTools: hasPaidTools)
        let selection = try TonightDinnerSelection.prepare(match: match, destination: destination, createsPickup: destinationShopID == nil,
            workspace: ledger.workspace, access: context, phase: phase(pickup, shopID: destination.id), now: now, plannedDate: plannedDate, pantryProductOrigin: linkPantryProducts ? basis.originID : nil,
            reservedFoods: linkPantryProducts ? current.reservedFoods : [], catalog: isCatalog ? DinnerPatternCatalog.patterns : nil)
        let estimate = try? TonightPurchaseEstimate.estimate(match, workspace: ledger.workspace,
            workspaceID: ledgerID, shopID: destinationShopID, at: now, currency: destination.basis.currency)
        return Review(selection: selection, identity: identity, ledgerID: ledgerID,
                      pantryGeneration: pickup.privatePantryGeneration, destinationCurrency: destination.basis.currency,
                      isCatalog: isCatalog, match: match, estimate: estimate, pantryBasis: basis)
    }

    static func apply(_ review: Review, ledger: LedgerModel, pickup: PickupModel,
                      currentPaidAccess: @escaping @MainActor () -> Bool = { false },
                      currentIdentity: @escaping @MainActor () -> CapturePrivateIdentity?) async -> Bool {
        let proposal = review.preview.proposal
        let catalog = review.isCatalog ? DinnerPatternCatalog.patterns : nil
        let authorized = {
            (try? review.selection.validateSource(in: ledger.workspace, hasPaidTools: currentPaidAccess(), catalog: catalog)) != nil &&
                currentIdentity() == review.identity && ledger.sourceWorkspaceID == review.ledgerID &&
                pickup.privatePantryGeneration == review.pantryGeneration && pickup.sourceWorkspaceID == review.pantryBasis.originID &&
                (review.selection.pantryProducts == nil || pickup.currentDinnerActorID == review.identity.actorID)
        }
        guard authorized() else { return false }
        return await ledger.change(key: "tonight-\(proposal.id)", reviewedPantryBasis: review.pantryBasis, authorize: authorized) { workspace in
            let now = Date()
            if !workspace.dinnerPlanning.applyReceipts.contains(where: { $0.id == proposal.id }) {
                let estimate = try? TonightPurchaseEstimate.estimate(review.match, workspace: workspace, workspaceID: review.ledgerID,
                    shopID: review.createsPickup ? nil : proposal.shopID, at: now, currency: review.destinationCurrency)
                guard estimate == review.estimate else { throw DinnerPlanningError.stalePreview }
            }
            try review.selection.apply(to: &workspace,
                access: access(review.identity, ledgerID: review.ledgerID, shopID: proposal.shopID, now: now, hasPaidTools: currentPaidAccess()),
                phase: phase(pickup, shopID: proposal.shopID), now: now, catalog: catalog)
        }
    }

    private static func access(_ identity: CapturePrivateIdentity, ledgerID: UUID, shopID: UUID, now: Date, hasPaidTools: Bool) -> DinnerAccessContext {
        let actor = identity.actorID.uuidString
        return DinnerAccessContext(scope: .local(workspaceID: ledgerID), actorID: actor, shopID: shopID,
            assignedShopperID: actor, canPlan: true, canReadBudget: false, hasPaidTools: hasPaidTools, roleRevision: 0,
            verifiedAt: now, validUntil: now.addingTimeInterval(30))
    }

    static func phase(_ pickup: PickupModel, shopID: UUID) -> BasketPhase {
        guard pickup.ready, !pickup.saving, !pickup.hasPendingSave else { return .frozen }
        let journey = pickup.journeys.first { $0.id == shopID }
        guard journey?.closedAt == nil else { return .frozen }
        return journey?.basket?.phase ?? .draft
    }
}

extension SavedDinnerReview {
    var omitsAllRecipeIngredients: Bool {
        plansDinner && ingredients.isEmpty && !recipe.ingredients.isEmpty
    }

    /// A change represents one ingredient. Its contribution may join an existing shopping row.
    func plannedGroceryEffect(creatingList: Bool) -> String {
        let count = receipt.changes.count
        if count == 0 {
            return dinnerFormat(creatingList ? "Create %@ with no groceries." : "No groceries will be added to %@.", destinationTitle)
        }
        if count < recipe.ingredients.count {
            if count == 1 {
                return creatingList
                    ? dinnerFormat("Create %@ and add 1 of %lld ingredients.", destinationTitle, Int64(recipe.ingredients.count))
                    : dinnerFormat("Add 1 of %lld ingredients to %@.", Int64(recipe.ingredients.count), destinationTitle)
            }
            if creatingList {
                return dinnerFormat("Create %@ and add %lld of %lld ingredients.", destinationTitle, Int64(count), Int64(recipe.ingredients.count))
            }
            return dinnerFormat("Add %lld of %lld ingredients to %@.", Int64(count), Int64(recipe.ingredients.count), destinationTitle)
        }
        if count == 1 {
            return dinnerFormat(creatingList ? "Create %@ and add 1 ingredient." : "Add 1 ingredient to %@.", destinationTitle)
        }
        if creatingList { return dinnerFormat("Create %@ and add all %lld ingredients.", destinationTitle, Int64(count)) }
        return dinnerFormat("Add all %lld ingredients to %@.", Int64(count), destinationTitle)
    }
}

struct SavedDinnerHandoffLink: View {
    let recipe: MealTemplate
    enum Destination: Int, Identifiable { case plan, groceries; var id: Int { rawValue } }
    @State private var destination: Destination?

    var body: some View {
        Self.actions { destination = $0 }
            .sheet(item: $destination) { Self.screen(recipe, $0) }
    }

    static func actions(select: @escaping (Destination) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(dinnerText("Plan this dinner")) { select(.plan) }
                .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.planSaved")
            Button { select(.groceries) } label: {
                Label(dinnerText("Shop without planning a dinner"), systemImage: "checklist")
                    .frame(minHeight: 44, alignment: .leading)
            }.buttonStyle(.borderless).accessibilityIdentifier("dinner.shopSaved")
        }
    }

    static func screen(_ recipe: MealTemplate, _ destination: Destination) -> some View {
        NavigationStack { SavedDinnerHandoffView(recipe: recipe, selectingGroceries: destination == .groceries) }
    }
}

struct SavedDinnerHandoffView: View {
    struct Shortfall {
        let match: PantryMealMatcher.Review
        let basis: LedgerCanonicalPackStockEvidence.Basis
        let generation: UUID
        var confirmedAbsent: Set<UUID> = []
        var receiptShopID: UUID? = nil
    }

    let recipe: MealTemplate
    private let shortfall: Shortfall?
    private let shortfallEvidence: DinnerShoppingShortfall?
    private let isCatalog: Bool
    private let shortfallIsCurrent: (String?) -> Bool
    private var catalog: [MealTemplate]? { isCatalog ? DinnerPatternCatalog.patterns : nil }
    @Environment(\.currentDinnerPlanner) private var planner
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss

    @State private var originalIdentity: CapturePrivateIdentity?
    @State private var ledgerID: UUID?
    @State private var destinationID: UUID?
    @State private var startingSelection: UUID?
    @State private var stagedList: ShoppingLedger?
    @State private var startingPickup = false
    // Only a detour from the plan can return to it. Shopping has its own selection
    // and can even target a different list without replacing the plan's destination.
    private struct PausedPlan {
        let shopID: UUID
        let newList: ShoppingLedger?
        let day: MealDay
    }
    @State private var pausedPlan: PausedPlan?
    @State private var needsRematch = false
    @State private var selectingGroceries = false
    @State private var selected: Set<UUID> = []
    @State private var omitted = Set<UUID>()
    @State private var rememberChoices = false
    @State private var selectedPriorID: UUID?
    @State private var startingAnotherAddition = false
    @State private var plannedDate: Date?
    @State private var plannedServings: Rational
    @State private var editingPlan = false
    @State private var choosingProducts = false
    @State private var productChoice: SavedDinnerProductChoice?
    private struct AllocationTarget {
        let shopID: UUID
        let occurrenceID: UUID
    }
    @State private var allocationTarget: AllocationTarget?
    @State private var review: SavedDinnerReview?
    @State private var error: String?
    @State private var busy = false

    init(recipe: MealTemplate, selectingGroceries: Bool = false, initialIngredientID: UUID? = nil,
         shortfall: Shortfall? = nil, isCatalog: Bool = false, shortfallIsCurrent: @escaping (String?) -> Bool = { _ in false }) {
        self.recipe = recipe
        self.shortfall = shortfall
        let reviewedIDs: Set<UUID> = initialIngredientID.map { [$0] } ?? []
        shortfallEvidence = shortfall.map {
            DinnerShoppingShortfall(match: $0.match, basis: $0.basis, reviewedIngredientIDs: reviewedIDs,
                                    confirmedAbsent: $0.confirmedAbsent)
        }
        self.isCatalog = isCatalog
        self.shortfallIsCurrent = shortfallIsCurrent
        _plannedServings = State(initialValue: recipe.servings)
        _selectingGroceries = State(initialValue: selectingGroceries)
        if selectingGroceries, let initialIngredientID, recipe.ingredients.contains(where: { $0.id == initialIngredientID }) {
            _selected = State(initialValue: [initialIngredientID])
        }
    }

    private var identity: CapturePrivateIdentity? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
              child?.presented != true, household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }
    private var authorized: Bool {
        ledger.ready && !ledger.hasPendingLedgerDeletion && !ledger.hasPendingPantryProjection &&
            originalIdentity != nil && originalIdentity == identity && ledgerID != nil && ledger.sourceWorkspaceID == ledgerID
    }
    private var sourceIsCurrent: Bool {
        if isCatalog {
            return BundledDinnerRegistry.contains(recipe, in: DinnerPatternCatalog.patterns, workspace: ledger.workspace)
        }
        return ledger.workspace.mealTemplates.contains(recipe) ||
            ledger.workspace.dinnerPlanning.acceptedDinners.contains { $0.template == recipe }
    }

    private var eligibleGroceries: [MealIngredient] {
        guard let shortfallEvidence else { return recipe.ingredients }
        return recipe.ingredients.compactMap { shortfallEvidence.ingredient(for: $0.id) }
    }

    private func saveKey(_ review: SavedDinnerReview) -> String { "saved-dinner-\(review.id)" }

    private func hasCurrentShortfall(committing key: String? = nil) -> Bool {
        guard let shortfall else { return true }
        guard authorized, shortfallIsCurrent(key), pickup.pantryRouteAvailable, pickup.pantryIsActive,
              shortfall.generation == pickup.privatePantryGeneration,
              shortfall.basis.originID == pickup.sourceWorkspaceID,
              let context = try? pickup.pantryReviewContext() else { return false }
        return shortfall.basis == context.dinnerBasis
    }

    private var destination: ShoppingLedger? {
        ledger.workspace.shops.first { $0.id == destinationID } ?? stagedList
    }
    private var newList: ShoppingLedger? {
        ledger.workspace.shops.contains { $0.id == destinationID } ? nil : stagedList
    }
    private var savedReceipt: DinnerGroceryReceipt? {
        guard authorized, let review, let originalIdentity, let ledgerID, let shop = destination, shop.id == review.shopID,
              review.isApplied(in: ledger.workspace) else { return nil }
        return shop.revisions.lazy.compactMap(\.savedDinnerReceipt).first {
            $0 == review.receipt && $0.belongs(to: originalIdentity.actorID.uuidString, owner: originalIdentity.mealFeedbackOwner, workspaceID: ledgerID)
        }
    }
    private func context(at now: Date) throws -> DinnerAccessContext {
        guard authorized, let ledgerID, let originalIdentity, let destinationID,
              ledger.ready, destination?.id == destinationID else { throw DinnerPlanningError.forbidden }
        let actor = originalIdentity.actorID.uuidString
        return .init(scope: .local(workspaceID: ledgerID), actorID: actor, receiptOwner: originalIdentity.mealFeedbackOwner, shopID: destinationID,
            assignedShopperID: actor, canPlan: true, canReadBudget: false, hasPaidTools: membership.model?.hasPaidAccess == true,
            roleRevision: 0, verifiedAt: now, validUntil: now.addingTimeInterval(30))
    }
    var body: some View {
        if let target = allocationTarget {
            if authorized, target.shopID == destinationID, ledger.shop?.id == target.shopID {
                DinnerShoppingCheckView(shopID: target.shopID, occurrenceID: target.occurrenceID,
                                        returnToPlan: { allocationTarget = nil })
            } else {
                Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Done")) { dismiss() } } }
            }
        } else {
            planForm
        }
    }

    private var planForm: some View {
        WorkingForm {
            if authorized, let receipt = displayedShortfallReceipt, let shop = destination {
                shortfallReceipt(receipt, shop: shop)
            } else if !authorized || (shortfall != nil && !sourceIsCurrent) || (savedReceipt == nil && (!hasCurrentShortfall(committing: review.map(saveKey)) || startingSelection != ledger.workspace.selectedShopID || (destinationID != nil && destination == nil))) {
                Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
            } else if let row = shortfall?.match.ingredients.first(where: {
                shortfallEvidence?.reviewedIngredientIDs.contains($0.id) == true && $0.needsShoppingCountReview
            }) {
                Text(groceryReceiptText("Check how %1$@ is counted at home and in the recipe before adding a shortage.", row.ingredient.name))
            } else if let review, let savedReceipt {
                Section {
                    Label(review.plansDinner ? dinnerText(isTonight(review) ? "Dinner planned for tonight" : "Dinner planned") : dinnerText("Groceries added"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Theme.onSelection).font(.headline).accessibilityIdentifier("dinner.handoff.saved")
                    Text(verbatim: recipe.title).font(Theme.editorialFont(.title2))
                    if let day = review.plannedDay, let count = review.plannedServings {
                        Text(planSummary(day, count))
                    }
                    if review.omitsAllRecipeIngredients {
                        Text(dinnerText("This dinner has no planned ingredients."))
                    }
                    Text(countLabel(review, saved: true))
                    receiptRows(savedReceipt, saved: true)
                    if review.plansDinner {
                        Button(dinnerText("Plan another night")) {
                            var calendar = Calendar(identifier: .gregorian)
                            calendar.timeZone = planZone
                            plannedDate = calendar.date(byAdding: .day, value: 1, to: plannedDate ?? Date())
                            startingSelection = ledger.workspace.selectedShopID
                            stagedList = nil
                            productChoice = nil
                            needsRematch = false
                            restoreOptionalChoices()
                            prepare(.planTonight)
                            editingPlan = true
                        }.accessibilityIdentifier("dinner.handoff.anotherNight")
                    }
                    if let occurrenceID = review.occurrenceID, let planner, planner.store === ledger,
                       planner.shop?.id == review.shopID, planner.accessAvailable {
                        NavigationLink(dinnerText("View planned dinner")) {
                            DinnerOccurrenceView(model: planner, occurrenceID: occurrenceID)
                        }.accessibilityIdentifier("dinner.handoff.openPlan")
                    }
                    if let occurrenceID = review.occurrenceID, review.shopID == ledger.shop?.id {
                        Button {
                            allocationTarget = AllocationTarget(shopID: review.shopID, occurrenceID: occurrenceID)
                        } label: {
                            Label(dinnerText(review.pantryProducts != nil ? "Review pantry purchases" : "Check what to buy"), systemImage: "checklist")
                        }.accessibilityIdentifier("dinner.checkShopping")
                    }
                    if ledger.shop?.id == review.shopID {
                        NavigationLink(ledgerText("Shopping list")) {
                            if authorized, ledger.shop?.id == review.shopID {
                                LedgerHomeView(model: ledger).navigationTitle(ledgerText("Shopping list")).navigationBarTitleDisplayMode(.inline)
                            }
                        }.accessibilityIdentifier("dinner.handoff.openList")
                    } else {
                        Button(dinnerFormat("Switch active shopping list to %@", review.destinationTitle)) {
                            Task { await ledger.selectShop(review.shopID, authorize: { self.savedReceipt?.id == review.id }) }
                        }
                    }
                }
            } else if !sourceIsCurrent {
                Text(bookmarkText("The original recipe is unavailable. No dinner or groceries were added."))
            } else if let review, review.isApplied(in: ledger.workspace) {
                Text(dinnerText("This grocery detail is unavailable."))
            } else {
                Section {
                    Text(verbatim: recipe.title).font(Theme.editorialFont(.title2))
                    if selectingGroceries {
                        Text(dinnerFormat(pausedPlan == nil ? "Servings: %@" : "Original recipe servings: %@", amountText(recipe.servings)))
                        if let pausedPlan { backToPlan(pausedPlan) }
                    } else {
                        Button { editingPlan = true } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(dinnerText("Change day and servings"), systemImage: "calendar")
                                if let day = try? MealDay(date: plannedDate ?? Date(), timeZoneIdentifier: planZone.identifier) {
                                    Text(planSummary(day, plannedServings)).foregroundStyle(Theme.secondary)
                                }
                            }
                        }.accessibilityIdentifier("dinner.handoff.editPlan").disabled(changesBlocked)
                    }
                    if let minutes = recipe.leadTimeMinutes {
                        Label(Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes])), systemImage: "clock")
                    }
                    if let shop = destination {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(ledgerText("Shopping list"), systemImage: "cart").foregroundStyle(Theme.secondary)
                            Text(verbatim: dinnerDestinationLabel(shop, in: ledger.workspace)).font(.headline)
                            if newList != nil { Text(dinnerText("This list will be created when you confirm the dinner or groceries.")) }
                        }.accessibilityElement(children: .combine).accessibilityIdentifier("dinner.handoff.destination")
                    }
                    if destination != nil || !ledger.workspace.shops.isEmpty { pickupMenu }
                    if !priorReceipts.isEmpty {
                        DisclosureGroup(dinnerText("Previous recipe addition")) { receiptHistory }
                            .accessibilityIdentifier("dinner.handoff.previousReceipt")
                    }
                }
                if destinationID == nil {
                    Section {
                        Text(dinnerText(selectingGroceries ? "Name your shopping list, then choose the ingredients to add." : "Name the shopping list for this dinner’s ingredients."))
                        Button(dinnerText("Name your shopping list")) { startingPickup = true }.buttonStyle(PrimaryAction())
                            .accessibilityIdentifier("dinner.handoff.startPickup")
                    }
                } else if let review {
                    if review.plansDinner && !recipe.ingredients.isEmpty {
                        Section {
                            if privateProductAccess() && recipe.ingredients.contains(where: { ($0.quantity?.amount ?? .zero) > .zero }) {
                                if needsRematch {
                                    Text(dinnerText("Pantry matches were cleared. Match food again to link it to this dinner."))
                                        .foregroundStyle(Theme.secondary)
                                }
                                Button(dinnerText("Match food at home")) { choosingProducts = true }
                                    .accessibilityIdentifier("dinner.handoff.matchPantry")
                                    .disabled(!review.ingredients.contains(where: { ($0.quantity?.amount ?? .zero) > .zero }))
                                if productChoice != nil {
                                    Button(dinnerText("Clear product matches")) { productChoice = nil; prepare(.planTonight) }
                                }
                                Text(dinnerText("Keep ingredients you have at home selected and match them to pantry products. After saving the dinner, confirm which covered purchases to remove."))
                                    .font(.subheadline).foregroundStyle(Theme.secondary)
                                    .accessibilityIdentifier("dinner.handoff.pantryGuidance")
                            }
                            ingredientChoices
                        }.disabled(changesBlocked)
                    }
                    if !review.receipt.changes.isEmpty {
                        Section(review.plansDinner ? dinnerFormat("Shopping list quantities for %@", review.destinationTitle) : dinnerText("Selected groceries")) {
                            if shortfall != nil, let row = review.receipt.changes.first, let shop = destination {
                                shortfallReview(row, shop: shop)
                            } else {
                                receiptRows(review.receipt)
                            }
                        }.disabled(changesBlocked)
                    }
                    Section {
                        if let day = review.plannedDay, let count = review.plannedServings {
                            Text(planSummary(day, count)).font(.headline)
                            Text(review.plannedGroceryEffect(creatingList: newList != nil))
                                .accessibilityIdentifier("dinner.handoff.effect")
                            if review.omitsAllRecipeIngredients {
                                Text(dinnerText("Every ingredient is off. This dinner will have no ingredients to cook with."))
                                    .foregroundStyle(Theme.warning)
                                    .accessibilityIdentifier("dinner.handoff.emptyPlan")
                                Button(dinnerText("Include all recipe ingredients")) {
                                    omitted.removeAll()
                                    prepare(.planTonight)
                                }.accessibilityIdentifier("dinner.handoff.includeAll")
                            } else if !showIngredientChoices && review.ingredients.count < recipe.ingredients.count {
                                omissionExplanation
                            }
                        } else {
                            Text(dinnerText("Only the selected groceries go on this list. Your dinner schedule stays as it is."))
                        }
                        Button(confirmationLabel(review)) {
                            Task { await apply(review) }
                        }.buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.handoff.confirm")
                        if review.plansDinner { shopInstead }
                        else { Button(tonightText("Keep editing")) { self.review = nil; error = nil } }
                    }.disabled(changesBlocked)
                } else if selectingGroceries {
                    Section {
                        Text(dinnerText("Select the ingredients you need to buy."))
                        ForEach(eligibleGroceries) { ingredient in
                            Toggle(isOn: Binding(get: { selected.contains(ingredient.id) }, set: { included in
                                if included { selected.insert(ingredient.id) } else { selected.remove(ingredient.id) }
                            })) { ingredientRow(ingredient) }
                                .toggleStyle(LabeledRowToggleStyle())
                                .accessibilityIdentifier("dinner.handoff.ingredient." + ingredient.id.uuidString)
                        }
                        Button(dinnerText("Review selected groceries")) { prepare(.groceries(selected)) }
                            .buttonStyle(PrimaryAction()).disabled(selected.isEmpty)
                            .accessibilityIdentifier("dinner.handoff.review")
                    }.disabled(changesBlocked)
                } else if error != nil {
                    Section {
                        ingredientChoices
                        Button(dinnerText("Review dinner again")) { prepare(.planTonight) }
                        shopInstead
                    }.disabled(changesBlocked)
                } else {
                    ProgressView()
                }
                if let error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(Theme.warning) }
                if ledger.saving || ledger.hasPendingSave || ledger.error != nil {
                    LedgerSaveStatus(model: ledger, showsLastSave: false)
                }
            }
        }.workingSurface().navigationTitle(shortfall == nil ? dinnerText(selectingGroceries ? "Shop for ingredients only" : "Plan this dinner") :
                groceryReceiptText(displayedShortfallReceipt == nil ? "Grocery review" : "Grocery receipt")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) {
                Button(ledgerText(savedReceipt == nil && displayedShortfallReceipt == nil ? "Cancel" : "Done")) { dismiss() }
                    .disabled(busy || ledger.saving).accessibilityIdentifier("dinner.handoff.done")
            } }
            .interactiveDismissDisabled(busy || ledger.saving)
            .onAppear {
                guard originalIdentity == nil else { return }
                originalIdentity = identity
                ledgerID = ledger.sourceWorkspaceID
                startingSelection = ledger.workspace.selectedShopID
                // A reviewed shortfall may have been sent to a different list.
                // Reopen that receipt without changing the active grocery list.
                destinationID = shortfall?.receiptShopID ?? startingSelection
                restoreOptionalChoices()
            }
            .onChange(of: savedReceipt?.id) { _, id in
                if id != nil {
                    if startingSelection == nil, stagedList?.id == ledger.workspace.selectedShopID {
                        startingSelection = ledger.workspace.selectedShopID
                    }
                    stagedList = nil
                }
            }
            .task(id: destinationID) {
                if shortfall != nil, authorized, review == nil, displayedShortfallReceipt == nil,
                   destination != nil, sourceIsCurrent, hasCurrentShortfall() { prepare(.groceries(selected)) }
            }
            .task(id: readyPlanDestination) {
                if readyPlanDestination != nil, review == nil { prepare(.planTonight) }
            }
            .sheet(isPresented: $editingPlan) {
                NavigationStack {
                    DinnerPlanFactsEditor(date: plannedDate ?? Date(), servings: plannedServings, zone: planZone) { date, count in
                        plannedDate = date
                        plannedServings = count
                        review = nil
                        if readyPlanDestination != nil { prepare(.planTonight) }
                        editingPlan = false
                    }
                }
            }
            .sheet(isPresented: $choosingProducts) {
                NavigationStack {
                    SavedDinnerProductPicker(recipe: recipe, omitted: omitted, destinationShopID: destinationID, ledger: ledger, pickup: pickup, authorize: privateProductAccess) { choice in
                        productChoice = choice
                        needsRematch = false
                        prepare(.planTonight)
                    }
                }
            }
            .sheet(isPresented: $startingPickup) {
                NavigationStack {
                    LedgerNewShopView(model: ledger, title: suggestedListName, namingShoppingList: true, proposeList: { name, currency in
                        let list = ShoppingLedger(title: name, basis: ShopBasis(currency: currency))
                        stagedList = list
                        didSelectPickup(list.id)
                    }, authorize: canChangePickup)
                }
            }
    }

    private func privateProductAccess() -> Bool {
        authorized && originalIdentity?.subject == nil && originalIdentity?.householdID == nil &&
            pickup.currentDinnerActorID == originalIdentity?.actorID &&
            !household.guardianChildOnly && !ledger.hasPendingLedgerDeletion && !ledger.hasPendingPantryProjection &&
            destinationID != nil && destination?.id == destinationID && pickup.pantryIsActive && pickup.pantryRouteAvailable &&
            !pickup.journeys.contains { $0.id == destinationID }
    }

    private var planZone: TimeZone {
        destination.flatMap { TimeZone(identifier: $0.basis.timeZoneIdentifier) } ?? .current
    }
    private func isTonight(_ review: SavedDinnerReview) -> Bool {
        review.plannedDay == (try? MealDay(date: Date(), timeZoneIdentifier: planZone.identifier))
    }
    private func planSummary(_ day: MealDay, _ count: Rational) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeZone = TimeZone(identifier: day.timeZoneIdentifier)
        return dinnerFormat("%@ · %@ servings", day.date.map(formatter.string(from:)) ?? day.iso8601, amountText(count))
    }

    private var suggestedListName: String {
        let title = dinnerFormat("Groceries for %@", recipe.title)
        return title.utf8.count <= 512 ? title : ledgerText("Shopping list")
    }

    /// Preparing the exact recipe version is read-only. The confirm button owns the sole write.
    private var readyPlanDestination: UUID? {
        guard !selectingGroceries, authorized, ledger.ready, pickup.ready, !ledger.saving, !ledger.hasPendingSave,
              !pickup.saving, !pickup.hasPendingSave, ledger.workspace.selectedShopID == startingSelection else { return nil }
        return destinationID
    }

    private var changesBlocked: Bool {
        busy || ledger.saving || ledger.hasPendingSave || !pickup.ready || pickup.saving || pickup.hasPendingSave
    }

    private func invalidateProductChoice() {
        if productChoice != nil { needsRematch = true }
        productChoice = nil
    }

    private var shopInstead: some View {
        Button {
            guard !changesBlocked, let destinationID, canChangePickup(),
                  let day = review?.plannedDay ?? (try? MealDay(date: plannedDate ?? Date(), timeZoneIdentifier: planZone.identifier))
            else { return }
            pausedPlan = PausedPlan(shopID: destinationID, newList: newList, day: day)
            selectingGroceries = true
            invalidateProductChoice()
            review = nil
            error = nil
        } label: {
            Label(dinnerText("Shop without planning a dinner"), systemImage: "checklist")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("dinner.handoff.select")
    }

    private func backToPlan(_ plan: PausedPlan) -> some View {
        Button {
            guard !changesBlocked, canChangePickup(), let date = plan.day.date else { return }
            // Never restore an old review or pantry basis. Rebuild against the original
            // list, keeping the date and the plan's own ingredient and remember toggles.
            destinationID = plan.shopID
            stagedList = plan.newList
            plannedDate = date
            selectedPriorID = nil
            review = nil
            error = nil
            pausedPlan = nil
            selectingGroceries = false
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label(dinnerText("Back to dinner plan"), systemImage: "chevron.backward")
                Text(planSummary(plan.day, plannedServings)).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(changesBlocked)
        .accessibilityIdentifier("dinner.handoff.backToPlan")
    }

    private var pickupMenu: some View {
        Menu {
            ForEach(ledger.workspace.shops.filter { $0.id != destinationID && TonightPlanChoice.phase(pickup, shopID: $0.id) == .draft }) { shop in
                Button(dinnerDestinationLabel(shop, in: ledger.workspace)) {
                    guard canChangePickup() else { return }
                    stagedList = nil
                    didSelectPickup(shop.id)
                }
            }
            Button(dinnerText("Create shopping list")) { startingPickup = true }
        } label: {
            Label(dinnerText(destination == nil ? "Choose a shopping list" : "Change list"),
                  systemImage: "chevron.up.chevron.down")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .disabled(changesBlocked)
        .accessibilityIdentifier("dinner.handoff.pickup")
    }

    private func canChangePickup() -> Bool {
        authorized && ledger.workspace.selectedShopID == startingSelection &&
            sourceIsCurrent && hasCurrentShortfall()
    }

    private func didSelectPickup(_ id: UUID) {
        if authorized {
            invalidateProductChoice()
            destinationID = id; review = nil; error = nil; startingAnotherAddition = false
            selectedPriorID = nil
            if !selectingGroceries { restoreOptionalChoices() }
        }
    }

    @ViewBuilder private var receiptHistory: some View {
        let history = priorReceipts
        if let prior = history.first(where: { $0.1.id == selectedPriorID }) ?? history.first {
            if history.count > 1 {
                Picker(dinnerText("Previous recipe addition"), selection: Binding(get: { prior.1.id }, set: { selectedPriorID = $0 })) {
                    ForEach(history, id: \.1.id) { date, receipt in
                        Text(receipt.plannedDay.map(dinnerDay) ?? date.formatted(date: .abbreviated, time: .shortened))
                            .tag(receipt.id)
                    }
                }
            } else { Text(prior.0, style: .date) }
            receiptRows(prior.1, saved: true)
        }
    }
    private func restoreOptionalChoices() {
        omitted = Set(recipe.ingredients.filter(\.suggestedShoppingExtra).map(\.id))
        if let remembered = priorReceipts.compactMap({ $0.1.rememberedOmissions }).first {
            omitted = Set(remembered).intersection(recipe.ingredients.map(\.id))
        }
        rememberChoices = false
        selectedPriorID = nil
        showIngredientChoices = !omitted.isEmpty
    }
    private var priorReceipts: [(Date, DinnerGroceryReceipt)] {
        guard authorized, let originalIdentity, let ledgerID, let shop = destination, shop.id == destinationID else { return [] }
        return shop.revisions.reversed().compactMap { revision in
            guard let value = revision.savedDinnerReceipt,
                  value.belongs(to: originalIdentity.actorID.uuidString, owner: originalIdentity.mealFeedbackOwner, workspaceID: ledgerID), value.recipeID == recipe.id,
                  value.recipeRevision == recipe.revision, value.fromCatalog == (isCatalog ? true : nil) else { return nil }
            return (revision.createdAt, value)
        }
    }
    private func missingAmountLabel(_ row: DinnerGroceryReceipt.Change) -> String {
        let checked = recipe.ingredients.first { $0.id == row.id }?.checkedWithoutAmount == true
        return dinnerText(checked ? "Unmeasured item · listed separately" : "Check amount")
    }

    @ViewBuilder private func receiptRows(_ receipt: DinnerGroceryReceipt, saved: Bool = false) -> some View {
        ForEach(receipt.changes) { row in
            if saved, let destinationID, let ledgerID, let originalIdentity {
                NavigationLink {
                    SavedDinnerGroceryDetail(ledger: ledger, shopID: destinationID, receiptID: receipt.id,
                        ingredientID: row.id, workspaceID: ledgerID, owner: originalIdentity)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: row.name).font(.headline)
                        Text(row.dinnerAmountSummary(saved: true) ?? missingAmountLabel(row))
                    }
                }.accessibilityIdentifier("dinner.handoff.amount." + row.id.uuidString)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.name).font(.headline)
                    if let summary = row.dinnerAmountSummary(saved: false) {
                        if let id = row.lineID {
                            Text(dinnerText(destination?.lines.contains(where: { $0.id == id }) == true ? "Adds to an existing item" : "New shopping item"))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        Text(summary)
                    } else { Text(missingAmountLabel(row)) }
                }.accessibilityElement(children: .combine).accessibilityIdentifier("dinner.handoff.amount." + row.id.uuidString)
            }
        }
    }
    private var omissionExplanation: some View {
        Text(dinnerText("Unchecked ingredients and their links in the steps are left out of this dinner. The original recipe stays the same."))
            .font(.subheadline).foregroundStyle(Theme.secondary)
    }

    private var ingredientChoices: some View {
        let title = dinnerText("Change which ingredients go in this dinner")
        return DisclosureGroup(title, isExpanded: $showIngredientChoices) {
            omissionExplanation
            ForEach(recipe.ingredients) { ingredient in
                Toggle(isOn: Binding(get: { !omitted.contains(ingredient.id) }, set: { included in
                    if included { omitted.remove(ingredient.id) } else { omitted.insert(ingredient.id) }
                    if !included, productChoice?.match.ingredients.contains(where: { $0.id == ingredient.id && $0.foodID != nil }) == true {
                        invalidateProductChoice()
                    }
                    prepare(.planTonight)
                })) {
                    VStack(alignment: .leading) {
                        Text(verbatim: ingredient.name)
                        if ingredient.suggestedShoppingExtra { Text(dinnerText("Optional in the source recipe")).font(.caption) }
                    }
                }.accessibilityIdentifier("dinner.handoff.planIngredient." + ingredient.id.uuidString)
            }
            Toggle(dinnerText("Use these choices next time on this list"), isOn: Binding(get: { rememberChoices }, set: {
                rememberChoices = $0; prepare(.planTonight)
            }))
        }.disclosureGroupStyle(LabeledFormDisclosureStyle(label: title, identifier: "dinner.handoff.chooseIngredients"))
    }
    @State private var showIngredientChoices = false

    private func ingredientRow(_ ingredient: MealIngredient) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: ingredient.name).font(.headline)
            Text(ingredient.reviewedAmountLabel).foregroundStyle(Theme.secondary)
        }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }
    private func confirmationLabel(_ review: SavedDinnerReview) -> String {
        guard review.plansDinner else { return countLabel(review) }
        if review.omitsAllRecipeIngredients {
            return dinnerText("Plan dinner without ingredients")
        }
        let count = review.receipt.changes.count
        guard isCatalog, count > 0 else { return dinnerText(isTonight(review) ? "Plan for tonight" : "Plan for this day") }
        if count == 1 { return bookmarkText("Plan and add 1 ingredient") }
        return String(format: bookmarkText("Plan and add %lld ingredients"), locale: .current, Int64(count))
    }

    private func countLabel(_ review: SavedDinnerReview, saved: Bool = false) -> String {
        if shortfall != nil, let row = review.receipt.changes.first, let added = row.added {
            return groceryReceiptText(saved ? "Added %1$@ of %2$@ to %3$@" : "Add %1$@ of %2$@ to %3$@",
                                      groceryReceiptAmount(added, named: row.name), row.name, review.destinationTitle)
        }
        let count = review.receipt.changes.count
        if count == 0 { return dinnerFormat("No groceries added to %@.", review.destinationTitle) }
        if count == 1 {
            return dinnerFormat(saved ? "1 ingredient added to %@" : "Add 1 ingredient to %@", review.destinationTitle)
        }
        return dinnerFormat(saved ? "%lld ingredients added to %@" : "Add %lld ingredients to %@", Int64(count), review.destinationTitle)
    }
    private var displayedShortfallReceipt: DinnerGroceryReceipt? {
        guard shortfall != nil, authorized, sourceIsCurrent else { return nil }
        if let savedReceipt { return savedReceipt }
        guard !startingAnotherAddition, let reviewed = shortfallEvidence?.reviewedIngredientIDs else { return nil }
        return priorReceipts.first { _, receipt in
            receipt.reviewedShortfall == true && Set(receipt.changes.map(\.id)) == reviewed
        }?.1
    }

    @ViewBuilder private func shortfallReview(_ row: DinnerGroceryReceipt.Change, shop: ShoppingLedger) -> some View {
        Text(verbatim: row.name).font(.headline)
        Text(groceryReceiptText("Needed for this recipe · %@", groceryReceiptAmount(row.added, named: row.name)))
            .accessibilityIdentifier("dinner.handoff.amount." + row.id.uuidString)
        // Read existing demand from the actual list. These rows can have
        // independent owners or unknown units, so they never reduce this deficit.
        let lines = shop.lines.filter {
            !$0.isChecked && !$0.isTrashed && !$0.isHandled && $0.name.localizedCaseInsensitiveCompare(row.name) == .orderedSame
        }
        ForEach(lines) { line in
            ForEach(shop.contributions(forLineID: line.id)) { source in
                Text(groceryReceiptText("Already listed · %1$@ · %2$@", existingSource(source, in: shop),
                                        groceryReceiptSourceAmount(source)))
                    .foregroundStyle(Theme.secondary)
            }
        }
        if let after = row.after {
            Text(groceryReceiptText("This grocery row after adding · %@", row.reviewedTotalCountLabel ?? groceryReceiptAmount(after)))
        }
    }

    private func existingSource(_ source: LedgerContribution, in shop: ShoppingLedger) -> String {
        if case .meal(let id) = source.source,
           let meal = shop.mealOccurrences.first(where: { $0.id == id && !$0.isHidden && $0.removedAt == nil }),
           let day = meal.scheduledDay {
            return meal.title + " · " + DinnerWeekDate.label(day, locale: .current)
        }
        return dinnerGroceryOrigin(source, in: shop, identity: authorized ? originalIdentity : nil,
                                  workspaceID: ledgerID, recipe: recipe)
    }

    @ViewBuilder private func shortfallReceipt(_ receipt: DinnerGroceryReceipt, shop: ShoppingLedger) -> some View {
        if let row = receipt.changes.first, let amount = row.added {
            let now = Date()
            let status = startingSelection == ledger.workspace.selectedShopID
                ? try? shop.dinnerAdditionStatus(receiptID: receipt.id, access: context(at: now),
                                                 phase: TonightPlanChoice.phase(pickup, shopID: shop.id), at: now)
                : .changed
            Section {
                let undone = status == .withdrawn
                let heading = groceryReceiptText(undone ? "Addition undone" : "Saved addition")
                let quantity = groceryReceiptAmount(amount, named: row.name)
                Label(heading, systemImage: undone ? "arrow.uturn.backward.circle" : "checkmark.circle")
                    .font(.headline).foregroundStyle(Theme.action)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: heading))
                    .accessibilityIdentifier("dinner.handoff.saved")
                Text(verbatim: recipe.title).font(Theme.editorialFont(.title2))
                Text(undone ? dinnerFormat("Removed %1$@ of %2$@ from %3$@", quantity, row.name, shop.title) :
                     groceryReceiptText("Added %1$@ of %2$@ to %3$@", quantity, row.name, shop.title))
                    .accessibilityIdentifier("dinner.handoff.amount." + row.id.uuidString)
                if savedReceipt == nil && status != .withdrawn {
                    Text(groceryReceiptText("Previous addition. Opening this receipt adds nothing."))
                }
                if let after = row.after {
                    Text(groceryReceiptText("Grocery row total at save · %@", row.reviewedTotalCountLabel ?? groceryReceiptAmount(after)))
                }
                if let source = shop.contributions.first(where: { $0.id == row.contributionID }),
                   let line = shop.lines.first(where: { $0.id == source.lineID && !$0.isTrashed }),
                   let total = try? shop.quantity(forLineID: line.id) {
                    Text(groceryReceiptText("Current grocery row total · %@", groceryReceiptAmount(total, named: line.name)))
                }
                if status == .available {
                    Button(groceryReceiptText("Undo this addition")) {
                        Task { await withdraw(receipt, shop: shop) }
                    }.disabled(busy || ledger.saving || ledger.hasPendingSave)
                        .accessibilityIdentifier("dinner.handoff.undoAddition")
                } else if status == .pickedUp {
                    Text(groceryReceiptText("This grocery has been picked up. Review the current list."))
                } else if status != .withdrawn {
                    Text(groceryReceiptText("This list changed. Review the current grocery before making another change."))
                }
                if ledger.shop?.id == shop.id {
                    NavigationLink(groceryReceiptText("View %@", shop.title)) {
                        if authorized, ledger.shop?.id == shop.id { LedgerHomeView(model: ledger) }
                    }.accessibilityIdentifier("dinner.handoff.openList")
                } else {
                    Button(dinnerFormat("Switch active shopping list to %@", shop.title)) {
                        Task {
                            await ledger.selectShop(shop.id, authorize: { self.displayedShortfallReceipt?.id == receipt.id })
                            if ledger.workspace.selectedShopID == shop.id { startingSelection = shop.id }
                        }
                    }
                }
                if sourceIsCurrent && hasCurrentShortfall() {
                    Button(groceryReceiptText("Review a separate addition")) {
                        startingAnotherAddition = true
                        startingSelection = ledger.workspace.selectedShopID
                        prepare(.groceries(selected))
                    }.accessibilityIdentifier("dinner.handoff.anotherAddition")
                }
            }
            if error != nil || ledger.error != nil || ledger.hasPendingSave {
                Section {
                    if let error { Text(error) }
                    LedgerSaveStatus(model: ledger, showsLastSave: false)
                }
            }
        }
    }

    @MainActor private func withdraw(_ receipt: DinnerGroceryReceipt, shop: ShoppingLedger) async {
        guard !busy, !ledger.saving, !ledger.hasPendingSave else { return }
        busy = true
        defer { busy = false }
        let canWithdraw = {
            let now = Date()
            guard authorized, startingSelection == ledger.workspace.selectedShopID, displayedShortfallReceipt?.id == receipt.id, let current = destination,
                  current.id == shop.id, current.revisionID == shop.revisionID,
                  let access = try? context(at: now) else { return false }
            return (try? current.dinnerAdditionStatus(receiptID: receipt.id, access: access,
                                                      phase: TonightPlanChoice.phase(pickup, shopID: shop.id), at: now)) == .available
        }
        let saved = await ledger.change(key: "withdraw-dinner-" + receipt.id.uuidString, reviewedPantryBasis: nil,
                                        authorize: canWithdraw) { workspace in
            guard let index = workspace.shops.firstIndex(where: { $0.id == shop.id }) else { throw DinnerPlanningError.stalePreview }
            let now = Date()
            try workspace.shops[index].withdrawDinnerAddition(receiptID: receipt.id, expectedRevision: shop.revisionID,
                access: context(at: now), phase: TonightPlanChoice.phase(pickup, shopID: shop.id), at: now)
        }
        error = saved ? nil : ledger.error ?? message(DinnerPlanningError.stalePreview)
    }

    private func prepare(_ action: SavedDinnerReview.Action) {
        do {
            guard hasCurrentShortfall() else { throw DinnerPlanningError.stalePreview }
            let now = Date(), access = try context(at: now)
            var requested = action
            if case .planTonight = action {
                let day = try MealDay(date: plannedDate ?? now, timeZoneIdentifier: planZone.identifier)
                requested = .plan(day: day, servings: plannedServings)
            }
            review = try SavedDinnerReview(recipe: recipe, action: requested, workspace: ledger.workspace, access: access,
                phase: TonightPlanChoice.phase(pickup, shopID: access.shopID), at: now,
                pantryReview: productChoice.map { ($0.match, $0.basis.originID) }, reservedFoods: productChoice?.reservedFoods ?? [],
                omittedIngredientIDs: omitted, rememberChoices: rememberChoices, newList: newList, catalog: catalog, shortfall: shortfallEvidence)
            error = nil
        } catch { review = nil; self.error = message(error) }
    }
    private func message(_ error: Error) -> String {
        switch error {
        case DinnerPlanningError.paidAccessRequired: dinnerText("This assisted tool requires paid access. Manual dinner editing remains available.")
        case DinnerPlanningError.lockedBasket: dinnerText("This basket is locked. Save a proposal for a purchase amendment.")
        case DinnerPlanningError.reviewRequired("mealPreferences"): dinnerText("Review ingredient and appliance details against your meal preferences.")
        case DinnerPlanningError.reviewRequired("servingGroups"): dinnerServingGroupsWarning
        default: dinnerText("The pickup or dinner plan changed. Make a new preview before applying.")
        }
    }
    @MainActor private func apply(_ review: SavedDinnerReview) async {
        guard !changesBlocked, self.review?.id == review.id, !review.isApplied(in: ledger.workspace) else { return }
        busy = true
        defer { busy = false }
        let key = saveKey(review)
        func validate() throws {
            guard hasCurrentShortfall(committing: key) else { throw DinnerPlanningError.stalePreview }
            if let choice = productChoice {
                guard privateProductAccess(), choice.generation == pickup.privatePantryGeneration,
                      choice.basis.originID == pickup.sourceWorkspaceID, review.pantryProducts?.originID == choice.basis.originID
                else { throw DinnerPlanningError.stalePreview }
            } else if review.pantryProducts != nil { throw DinnerPlanningError.stalePreview }
            let now = Date()
            try review.validateDestination(in: ledger.workspace, access: context(at: now),
                phase: TonightPlanChoice.phase(pickup, shopID: review.shopID), at: now, catalog: catalog, pantryBasis: shortfall?.basis)
        }
        do {
            try validate()
            let saved = await ledger.change(key: key, reviewedPantryBasis: shortfall?.basis ?? productChoice?.basis, authorize: { (try? validate()) != nil }) { workspace in
                let now = Date()
                try review.apply(to: &workspace, access: context(at: now), phase: TonightPlanChoice.phase(pickup, shopID: review.shopID), at: now, catalog: catalog, pantryBasis: shortfall?.basis)
            }
            if !saved && !ledger.hasPendingSave { error = ledger.error ?? message(DinnerPlanningError.stalePreview) }
        } catch {
            invalidateProductChoice()
            self.review = nil
            self.error = message(error)
        }
    }
}

func dinnerGroceryOrigin(_ source: LedgerContribution, in shop: ShoppingLedger, identity: CapturePrivateIdentity?,
                        workspaceID: UUID?, recipe: MealTemplate? = nil) -> String {
    guard source.source == .manual else { return ledgerSourceLabel(source, shop: shop) }
    guard let identity, let workspaceID,
          let receipt = shop.recipeAdditionReceipt(for: source, workspaceID: workspaceID,
              actor: identity.actorID.uuidString, owner: identity.mealFeedbackOwner) else {
        return groceryReceiptText("On this list")
    }
    if let recipe, receipt.recipeID == recipe.id, receipt.recipeRevision == recipe.revision { return recipe.title }
    if receipt.fromCatalog == true, let edition = DinnerPatternCatalog.readableEditions.first(where: {
        $0.id == receipt.recipeID && $0.revision == receipt.recipeRevision
    }) { return edition.title }
    return groceryReceiptText("Earlier recipe addition")
}

extension DinnerGroceryReceipt.Change {
    // Calculated receipt totals have numeric literals. A zero opening balance and
    // one unchanged addition make that total exactly the reviewed ingredient.
    // For any other total, use only a measure recorded on the total itself.
    var reviewedTotalCountLabel: String? {
        guard let after, after.unit == .count else { return nil }
        if let label = after.reviewedGroceryCountLabel(named: name) { return label }
        guard let before, before.unit == .count, before.amount == .zero, before.originalLiteral == "0",
              let added, added.unit == .count, added.amount == after.amount,
              after.originalLiteral == after.amount.description else { return nil }
        return added.reviewedGroceryCountLabel(named: name)
    }

    func dinnerAmountSummary(saved: Bool) -> String? {
        guard let before, let added, let after else { return nil }
        return dinnerFormat(saved ? "Previously %@ · Added %@ · Total at save %@" : "Previously %@ · Adding %@ · Total %@",
                            dinnerQuantity(before, named: name), dinnerQuantity(added, named: name),
                            reviewedTotalCountLabel ?? dinnerQuantity(after))
    }
}

func groceryReceiptSourceAmount(_ source: LedgerContribution) -> String {
    guard source.reviewedPackages == nil, let amount = source.quantity else { return source.sourceQuantityLabel }
    return groceryReceiptAmount(amount, named: source.productName)
}

func groceryReceiptAmount(_ quantity: Quantity?, named name: String? = nil) -> String {
    guard let quantity else { return pantryText("Amount unknown") }
    if let name, let label = quantity.reviewedGroceryCountLabel(named: name) { return label }
    if quantity.unit == .cup, quantity.amount > .zero, quantity.amount < .one {
        if quantity.amount.numerator == 1 && quantity.amount.denominator == 2 { return groceryReceiptText("½ cup") }
        return groceryReceiptText("%@ cup", cookingAmount(quantity.amount))
    }
    return pantryQuantity(quantity)
}

private func groceryReceiptText(_ key: String, _ arguments: CVarArg...) -> String {
    let text = String(localized: String.LocalizationValue(key), table: "DinnerRecoveryRoutes")
    return String(format: text, locale: .current, arguments: arguments)
}

private struct SavedDinnerGroceryDetail: View {
    @ObservedObject var ledger: LedgerModel
    let shopID: UUID
    let receiptID: UUID
    let ingredientID: UUID
    let workspaceID: UUID
    let owner: CapturePrivateIdentity
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    private var detail: LedgerWorkspace.DinnerGroceryDetail? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil, !household.guardianChildOnly, ledger.ready,
              !ledger.hasPendingLedgerDeletion, !ledger.hasPendingPantryProjection, ledger.sourceWorkspaceID == workspaceID,
              CapturePrivateIdentity.current(access: access, household: household) == owner else { return nil }
        return ledger.workspace.dinnerGroceryDetail(shopID: shopID, receiptID: receiptID, ingredientID: ingredientID,
                                                   workspaceID: workspaceID, actor: owner.actorID.uuidString, owner: owner.mealFeedbackOwner)
    }

    var body: some View {
        JournalList {
            if let detail, let shop = ledger.workspace.shops.first(where: { $0.id == shopID }) {
                Section(dinnerText("Saved addition")) {
                    Text(verbatim: detail.saved.name).font(.headline)
                    Text(verbatim: dinnerQuantity(detail.saved.added, named: detail.saved.name))
                }
                Section(shop.title) {
                    if let line = detail.line {
                        Text(verbatim: line.name).font(.headline)
                        Text(dinnerFormat("Current list total · %@", dinnerQuantity(detail.total, named: line.name)))
                        if let source = detail.contribution {
                            Text(dinnerFormat("Current contribution · %@", dinnerQuantity(source.quantity, named: source.productName)))
                        } else {
                            Text(dinnerText("The saved contribution is no longer linked to this grocery."))
                        }
                        if ledger.shop?.id == shopID {
                            NavigationLink(tripText("Item details")) {
                                if self.detail?.line?.id == line.id, ledger.shop?.id == shopID {
                                    LedgerIngredientView(model: ledger, shopID: shopID, lineID: line.id)
                                }
                            }
                        }
                    } else { Text(dinnerText("The current grocery could not be identified.")) }
                }
            } else { Text(dinnerText("This grocery detail is unavailable.")) }
        }.navigationTitle(tripText("Item details")).privacySensitive()
    }
}

private struct DinnerPlanFactsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var count: String
    let zone: TimeZone
    let apply: (Date, Rational) -> Void

    init(date: Date, servings: Rational, zone: TimeZone, apply: @escaping (Date, Rational) -> Void) {
        _date = State(initialValue: date)
        _count = State(initialValue: ledgerAmountInput(servings))
        self.zone = zone
        self.apply = apply
    }
    var body: some View {
        WorkingForm {
            DinnerPlanDateField(date: $date, zone: zone)
            DinnerServingField(count: $count, identifier: "dinner.plan.servings")
            Text(dinnerText("Changing servings keeps the grocery amounts shown. You can edit individual amounts in the planned dinner."))
            Button(dinnerText("Review dinner plan")) {
                if let value = try? DinnerEntry.positive(count) { apply(date, value) }
            }.buttonStyle(PrimaryAction()).disabled((try? DinnerEntry.positive(count)) == nil)
            .accessibilityIdentifier("dinner.plan.reviewFacts")
        }.navigationTitle(dinnerText("Change day and servings")).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } } }
    }
}

struct DinnerPlanDateField: View {
    @Binding var date: Date
    let zone: TimeZone
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(dinnerText("Dinner date")).font(.headline)
            DatePicker(dinnerText("Dinner date"), selection: $date, displayedComponents: .date)
                .datePickerStyle(.compact).labelsHidden().fixedSize()
                .environment(\.timeZone, zone).accessibilityIdentifier("dinner.plan.date")
            ViewThatFits(in: .horizontal) {
                HStack { shortcuts }
                VStack(alignment: .leading) { shortcuts }
            }
        }
    }
    @ViewBuilder private var shortcuts: some View {
        Button(dinnerText("Today")) { date = Date() }.buttonStyle(.bordered).accessibilityIdentifier("dinner.plan.today")
        Button(dinnerText("Tomorrow")) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            if let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()) { date = tomorrow }
        }.buttonStyle(.bordered).accessibilityIdentifier("dinner.plan.tomorrow")
    }
}

struct DinnerServingField: View {
    @Binding var count: String
    let identifier: String
    private var value: Rational? { try? DinnerEntry.positive(count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(dinnerText("Total servings")).font(.headline)
            TextField(dinnerText("Total servings"), text: $count)
                .keyboardType(.numbersAndPunctuation).textFieldStyle(WorkingInputStyle())
                .accessibilityIdentifier(identifier)
            HStack {
                Button {
                    if let value, let next = try? value.subtracting(.one), next > .zero { count = ledgerAmountInput(next) }
                } label: { Image(systemName: "minus").frame(minWidth: 44, minHeight: 44) }
                    .disabled(value.map { $0 <= .one } ?? true)
                    .accessibilityLabel(dinnerText("One fewer serving")).accessibilityIdentifier(identifier + ".less")
                Button {
                    if let value, let next = try? value.adding(.one) { count = ledgerAmountInput(next) }
                } label: { Image(systemName: "plus").frame(minWidth: 44, minHeight: 44) }
                    .disabled(value == nil)
                    .accessibilityLabel(dinnerText("One more serving")).accessibilityIdentifier(identifier + ".more")
            }.buttonStyle(.bordered)
        }
    }
}
