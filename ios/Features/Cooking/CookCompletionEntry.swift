import SwiftUI
import CoreDomain

func cookCompletionText(_ key: String) -> String { String(localized: String.LocalizationValue(key), table: "CookCompletion") }

struct CookCompletionEntry: View {
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    let shopID: UUID
    let mealID: UUID
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = CookCompletionEditorModel()
    @StateObject private var lifetime = CookReviewLifetime()
    private struct Origin: Equatable {
        let identity: CapturePrivateIdentity
        let inventory: UUID
        let ledger: UUID
        let shop: UUID
        let meal: UUID
    }
    @State private var interruptedOrigin: Origin?
    private struct Scope: Equatable {
        let origin: Origin
        let generation: UUID
        let preferences: UUID?
    }
    private var foreground: Bool { scene == .active && UIApplication.shared.applicationState == .active }
    private var privateIdentity: CapturePrivateIdentity? {
        guard UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: access, household: household)
    }
    private var scope: Scope? {
        guard foreground, let identity = privateIdentity,
              pickup.pantryIsActive, pickup.pantryRouteAvailable,
              ledger.workspace.selectedShopID == shopID,
              ledger.workspace.shops.first(where: { $0.id == shopID })?.mealOccurrences.contains(where: { $0.id == mealID && $0.removedAt == nil }) == true,
              let inventory = pickup.sourceWorkspaceID, let ledgerID = ledger.sourceWorkspaceID else { return nil }
        return Scope(origin: Origin(identity: identity, inventory: inventory, ledger: ledgerID, shop: shopID, meal: mealID),
                     generation: pickup.privatePantryGeneration, preferences: ledger.workspace.dinnerPlanning.privateMealPreferences?.revision)
    }
    var body: some View {
        if #available(iOS 18, *) {
            entry
        } else {
            // A retained large title covers the first saved status after confirmation on iOS 17.
            entry.navigationBarTitleDisplayMode(.inline)
        }
    }
    private var entry: some View {
        Group {
            if scope == nil {
                Text(cookCompletionText("Unlock the same private workspace and reopen this dinner to record cooking."))
            } else if let undo = model.undoReview {
                CookCompletionUndoView(model: model, review: undo)
            } else if let completed = model.completed {
                CookCompletionSavedView(model: model, ledger: ledger, pickup: pickup, draft: completed)
            } else if let review = model.review {
                CookCompletionReviewView(model: model, review: review)
            } else if model.context != nil {
                CookCompletionForm(model: model, draftWasCleared: interruptedOrigin != nil && interruptedOrigin == scope?.origin)
            } else {
                JournalList {
                    if model.busy { ProgressView(cookCompletionText("Loading current food and dinner…")) }
                    else {
                        Text(cookCompletionText("Current food or dinner details could not be verified. Nothing new has been confirmed."))
                        Button(cookCompletionText("Reload current dinner")) { Task { await model.reload() } }
                    }
                }
            }
        }
        .navigationTitle(cookCompletionText("Record cooking"))
        .privacySensitive()
        .interactiveDismissDisabled(model.busy)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(cookCompletionText(model.hasAttemptedMutation ? "Close" : "Cancel")) { dismiss() }.disabled(model.busy)
            }
        }
        .onChange(of: scope) { old, new in
            if let old, new == nil {
                // Only retain where a draft was lost. Its contents and review authority are invalidated below.
                interruptedOrigin = !foreground && privateIdentity == old.origin.identity && model.hasUnsavedDraft ? old.origin : nil
            } else if let new, interruptedOrigin != new.origin {
                interruptedOrigin = nil
            }
        }
        .onChange(of: privateIdentity) { _, _ in interruptedOrigin = nil }
        .onChange(of: model.hasUnsavedDraft) { _, edited in
            if edited && foreground { interruptedOrigin = nil }
        }
        .onDisappear { interruptedOrigin = nil; lifetime.end(); model.invalidate() }
        .task(id: scope) {
            let token = lifetime.begin()
            model.invalidate()
            guard let original = scope else { return }
            let authorized = { lifetime.permits(token) && scope == original }
            let session = PantryCookSession(ledger: ledger, pickup: pickup, authorize: authorized)
            await model.open(session: session, shopID: shopID, mealID: mealID, authorize: authorized)
        }
    }
}

private struct CookCompletionForm: View {
    @ObservedObject var model: CookCompletionEditorModel
    let draftWasCleared: Bool
    @FocusState private var focus: String?

    var body: some View {
        WorkingForm {
            if let context = model.context {
                if draftWasCleared {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(cookCompletionText("Cooking draft cleared")).font(.headline).accessibilityAddTraits(.isHeader)
                            Text(cookCompletionText("Nothing was saved when you left. Check the servings, ingredient use and leftovers again."))
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("cook.interruptedDraft")
                    }
                }
                Section(cookCompletionText("What you cooked")) {
                    DinnerBanner(context.title, detail: cookCompletionText("Confirm the actual servings and time. Recipe quantities do not determine what was used."))
                        .listRowInsets(EdgeInsets())
                    WorkingField(cookCompletionText("Servings made"), onTitleTap: { focus = "servings" }) {
                        TextField(cookCompletionText("Servings made"), text: $model.servings, prompt: Text(verbatim: "—"))
                            .textFieldStyle(WorkingInputStyle())
                            .keyboardType(.numbersAndPunctuation)
                            .focused($focus, equals: "servings")
                            .accessibilityLabel(cookCompletionText("Servings made"))
                            .accessibilityIdentifier("cook.servings")
                    }
                    DinnerOptionField(title: cookCompletionText("Cooked at")) {
                        DatePicker(cookCompletionText("Cooked at"), selection: $model.cookedAt, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                    }
                }
                ForEach($model.ingredients) { $ingredient in
                    Section {
                        LabeledContent(cookCompletionText("Planned amount"), value: pantryQuantity(ingredient.planned))
                        DinnerOptionField(title: cookCompletionText("Actual use")) {
                            Picker(cookCompletionText("Actual use"), selection: $ingredient.use) {
                                Text(cookCompletionText("Choose what happened")).tag(CookCompletionEditorModel.IngredientUse.undecided)
                                Text(cookCompletionText("Not used")).tag(CookCompletionEditorModel.IngredientUse.notUsed)
                                Text(cookCompletionText("Used the listed ingredient outside My Pantry")).tag(CookCompletionEditorModel.IngredientUse.plannedUntracked)
                                Text(cookCompletionText("Used")).tag(CookCompletionEditorModel.IngredientUse.used)
                            }.pickerStyle(.menu).accessibilityIdentifier("cook.ingredient.\(ingredient.id)")
                        }
                        if ingredient.use == .used {
                            ForEach($ingredient.parts) { $part in
                                CookCompletionPartView(model: model, ingredientID: ingredient.id, part: $part,
                                                       canRemove: ingredient.parts.count > 1, focus: $focus)
                            }
                            Button { model.addPart(ingredientID: ingredient.id) } label: {
                                Label(cookCompletionText("Add another batch or untracked part"), systemImage: "plus.circle")
                            }
                        } else if ingredient.use == .plannedUntracked {
                            Text(cookCompletionText("This records unresolved use without changing a pantry count. It does not mean nothing was used."))
                                .font(.subheadline).foregroundStyle(Theme.warning)
                        }
                    } header: {
                        Text(verbatim: ingredient.name).marketJournalTitle(.title3)
                    }
                }
                Section {
                    Text(cookCompletionText("Count leftovers independently. They are not inferred from planned portions."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    DinnerOptionField(title: cookCompletionText("Leftovers")) {
                        Picker(cookCompletionText("Leftovers"), selection: $model.leftoverChoice) {
                            Text(cookCompletionText("Choose what remains")).tag(CookCompletionEditorModel.LeftoverChoice.undecided)
                            Text(cookCompletionText("No leftovers")).tag(CookCompletionEditorModel.LeftoverChoice.none)
                            Text(cookCompletionText("I counted leftovers")).tag(CookCompletionEditorModel.LeftoverChoice.recorded)
                        }.pickerStyle(.menu).accessibilityIdentifier("cook.leftoverChoice")
                    }
                    if model.leftoverChoice == .recorded {
                        ForEach($model.leftovers) { $row in
                            VStack(alignment: .leading, spacing: 8) {
                                leftoverField(cookCompletionText("Leftover name"), text: $row.name, id: "cook.leftoverName.\(row.id)", numeric: false)
                                leftoverField(cookCompletionText("Counted portions"), text: $row.portions, id: "cook.countedPortions.\(row.id)")
                                DinnerOptionField(title: cookCompletionText("Storage")) {
                                    Picker(cookCompletionText("Storage"), selection: $row.location) {
                                        ForEach(InventoryLocation.allCases, id: \.self) { Text(pantryLocationName($0)).tag($0) }
                                    }
                                }
                                leftoverField(cookCompletionText("Hold portions for lunch (optional)"), text: $row.lunch, id: "cook.lunchPortions.\(row.id)")
                                Toggle(cookCompletionText("Plan these leftovers for dinner"), isOn: $row.scheduleDinner)
                                    .accessibilityIdentifier("cook.planLeftovers.\(row.id)")
                                if row.scheduleDinner {
                                    leftoverField(cookCompletionText("Portions for dinner"), text: $row.dinnerPortions, id: "cook.dinnerPortions.\(row.id)")
                                    DinnerOptionField(title: cookCompletionText("Dinner day")) {
                                        DatePicker(cookCompletionText("Dinner day"), selection: $row.dinnerDate, displayedComponents: .date)
                                            .environment(\.timeZone, TimeZone(identifier: context.shop.basis.timeZoneIdentifier) ?? .current)
                                    }
                                }
                                Button(cookCompletionText("Remove leftover row"), role: .destructive) {
                                    let id = row.id
                                    model.leftovers.removeAll { $0.id == id }
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        Button { model.addLeftover() } label: {
                            Label(cookCompletionText("Add counted leftovers"), systemImage: "plus.circle")
                        }
                    }
                } header: {
                    DinnerSectionTitle(cookCompletionText("Food remaining after cooking"), symbol: "takeoutbag.and.cup.and.straw")
                }
                CookCompletionNotice(model: model)
                Section {
                    Button(cookCompletionText("Review cooking and inventory changes")) { Task { await model.prepareReview() } }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("cook.review")
                    Button(cookCompletionText("Discard this draft and reload current counts")) { Task { await model.reload() } }
                }
            }
        }
        .disabled(!model.canEdit)
        .keyboardDoneAction(visible: focus != nil, title: dinnerText("Done"), identifier: "cook.keyboardDone") { focus = nil }
    }

    private func leftoverField(_ title: String, text: Binding<String>, id: String, numeric: Bool = true) -> some View {
        WorkingField(title, onTitleTap: { focus = id }) {
            TextField("", text: text)
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(numeric ? .numbersAndPunctuation : .default)
                .focused($focus, equals: id)
                .accessibilityIdentifier(id)
        }
    }
}

func cookBatchLabel(_ lot: InventoryLot) -> String {
    let location = pantryPlacePath(lot.location, lot.namedPlace)
    let identifier = lot.id.uuidString.suffix(6)
    return "\(lot.name) · \(location) · \(identifier)"
}

struct CookBatchSummary: View {
    let lot: InventoryLot
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(cookCompletionText("Current pantry count"),
                           value: lot.count.quantity?.reviewedGroceryCountLabel(named: lot.name) ?? pantryCount(lot.count))
                .monospacedDigit()
            Text(lot.confirmedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CookCompletionPartView: View {
    @ObservedObject var model: CookCompletionEditorModel
    let ingredientID: UUID
    @Binding var part: CookCompletionEditorModel.Part
    let canRemove: Bool
    let focus: FocusState<String?>.Binding
    @State private var selectingSubstitute = false
    var body: some View {
        recordTypePicker
        if part.use == .measured || part.use == .unmeasured {
            batchFields
        } else if part.use == .untracked {
            Text(cookCompletionText("This records unresolved use without changing a pantry count. It does not mean nothing was used."))
                .font(.subheadline).foregroundStyle(Theme.warning)
        }
        if part.use != .undecided {
            substitutionFields
        }
        Button(cookCompletionText("Review possible substitutions")) { selectingSubstitute = true }
            .sheet(isPresented: $selectingSubstitute) {
                NavigationStack { CookSubstitutionReview(model: model, ingredientID: ingredientID, partID: part.id) }
            }
        if canRemove {
            Button(cookCompletionText("Remove this part"), role: .destructive) {
                model.removePart(ingredientID: ingredientID, partID: part.id)
            }
        }
    }

    private var recordTypePicker: some View {
        DinnerOptionField(title: cookCompletionText("How was this part recorded?")) {
            Picker(cookCompletionText("How was this part recorded?"), selection: $part.use) {
                Text(cookCompletionText("Choose a record type")).tag(CookCompletionEditorModel.PartUse.undecided)
                Text(cookCompletionText("Known amount from a pantry batch")).tag(CookCompletionEditorModel.PartUse.measured)
                Text(cookCompletionText("Used some from a pantry batch")).tag(CookCompletionEditorModel.PartUse.unmeasured)
                Text(cookCompletionText("Food not tracked in this pantry")).tag(CookCompletionEditorModel.PartUse.untracked)
            }.pickerStyle(.menu).accessibilityIdentifier("cook.part.\(part.id)")
        }
    }

    @ViewBuilder private var batchFields: some View {
        DinnerOptionField(title: cookCompletionText("Actual batch used")) {
            Picker(cookCompletionText("Actual batch used"), selection: Binding(get: { part.lotID }, set: { id in
                model.selectBatch(id, ingredientID: ingredientID, partID: part.id)
            })) {
                Text(cookCompletionText("Choose a batch")).tag(UUID?.none)
                ForEach(model.context?.inventory.lots ?? []) { lot in
                    Text(cookBatchLabel(lot)).tag(Optional(lot.id))
                }
            }
        }
        if let lot = model.context?.inventory.lots.first(where: { $0.id == part.lotID }) {
            CookBatchSummary(lot: lot)
        }
        if part.use == .measured {
            LedgerQuantityFields(amount: $part.amount, unit: $part.unit, amountFocus: (focus, "cook.amount.\(part.id)"),
                                 amountLabel: cookCompletionText("Actual amount used"))
                .textFieldStyle(WorkingInputStyle())
            if part.unit == .count, let lot = model.context?.inventory.lots.first(where: { $0.id == part.lotID }),
               let source = lot.count.quantity, let value = try? LedgerEntry.rational(part.amount),
               let measured = source.projectedBalance(value, named: lot.name).reviewedGroceryCountLabel(named: lot.name) {
                LabeledContent(cookCompletionText("Actual amount used"), value: measured)
            }
            if part.needsNewMeasurement && part.amount.isEmpty {
                Text(cookCompletionText("The previous amount could not be converted. Enter how much you used from this batch."))
            }
        }
        else {
            Text(cookCompletionText("The selected batch’s remaining quantity will become unknown. Existing holds are retained for review."))
                .font(.subheadline).foregroundStyle(Theme.warning)
        }
    }

    @ViewBuilder private var substitutionFields: some View {
        DinnerOptionField(title: cookCompletionText("Ingredient or substitution")) {
            Picker(cookCompletionText("Ingredient or substitution"), selection: $part.relation) {
                Text(cookCompletionText("Review the food used")).tag(CookCompletionEditorModel.Relation.undecided)
                Text(cookCompletionText("The planned ingredient")).tag(CookCompletionEditorModel.Relation.ingredient)
                Text(cookCompletionText("A substitution")).tag(CookCompletionEditorModel.Relation.substitution)
            }.pickerStyle(.menu).accessibilityIdentifier("cook.relation.\(part.id)")
        }
        if part.relation == .substitution {
            let key = "cook.substitute.\(part.id)"
            WorkingField(cookCompletionText("Actual substituted food"), onTitleTap: { focus.wrappedValue = key }) {
                TextField("", text: $part.substitution)
                    .textFieldStyle(WorkingInputStyle())
                    .focused(focus, equals: key)
            }
            Text(cookCompletionText("Record what actually happened even if it differed from your preferences. This is not an eligibility recommendation."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }
}

private struct CookSubstitutionReview: View {
    @ObservedObject var model: CookCompletionEditorModel
    let ingredientID: UUID
    let partID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var food: InventoryLot?
    @State private var failed = false
    var body: some View {
        Group {
            if !model.hasAccess { Text(cookCompletionText("Private access changed. Reopen the cooking review.")) }
            else {
                JournalList {
                    let suggestions = model.suggestions(for: ingredientID)
                    WorkingRecordHeading(model.ingredients.first { $0.id == ingredientID }?.name ?? cookCompletionText("Ingredient"),
                                         detail: cookCompletionText("Suggestions need compatible reviewed product details and currently free stock. You can separately record an actual substitution in the cooking form."),
                                         systemImage: "arrow.triangle.2.circlepath")
                    if suggestions.isEmpty {
                        Text(cookCompletionText("No pantry batches to review. You can still enter the food you used in the cooking form."))
                    }
                    ForEach(suggestions) { row in
                        Section {
                            WorkingRecordHeading(row.lot.name,
                                                 detail: pantryPlacePath(row.lot.location, row.lot.namedPlace) + " · " + pantryCount(row.lot.count),
                                                 systemImage: "shippingbox")
                            LabeledContent(cookCompletionText("Currently free"), value: pantryQuantity(row.available))
                                .font(.headline).monospacedDigit()
                            ForEach(Array((row.issues + row.softDifferences).enumerated()), id: \.offset) { _, issue in
                                Text(tonightIssue(issue)).foregroundStyle(Theme.warning)
                            }
                            Button(cookCompletionText("Review this batch’s ingredient and brand details")) { food = row.lot }
                            Button(cookCompletionText("Use as a reviewed substitution")) {
                                do { try model.chooseSuggestion(row, ingredientID: ingredientID, partID: partID); dismiss() }
                                catch { failed = true }
                            }.buttonStyle(PrimaryAction(journal: true)).disabled(!row.eligible)
                        }
                    }
                    if failed { Text(cookCompletionText("The batch or preferences changed. Reopen the cooking review.")) }
                }
            }
        }.navigationTitle(cookCompletionText("Substitutions to review")).privacySensitive()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(cookCompletionText("Cancel")) { dismiss() } } }
            .sheet(item: $food) { lot in
                NavigationStack {
                    TonightFoodReview(food: .init(id: lot.id, name: lot.name,
                        detail: pantryPlacePath(lot.location, lot.namedPlace) + " · " + pantryCount(lot.count)),
                        authorize: { model.hasAccess }) { evidence in try model.reviewFoodDetails(lot: lot, evidence: evidence) }
                }
            }
    }
}

private struct CookCompletionReviewView: View {
    @ObservedObject var model: CookCompletionEditorModel
    let review: CookCompletion.Review
    var body: some View {
        WorkingForm {
            Section(cookCompletionText("Review what was cooked")) {
                Text(verbatim: review.draft.cookedTitle).marketJournalTitle(.title2)
                LabeledContent(cookCompletionText("Servings made"), value: review.draft.servingsMade.description)
                LabeledContent(cookCompletionText("Cooked at"), value: review.draft.cookedAt.formatted(date: .abbreviated, time: .shortened))
                ForEach(review.draft.parts) { part in
                    VStack(alignment: .leading) {
                        Text(model.ingredients.first(where: { $0.id == part.contributionID })?.name ?? cookCompletionText("Ingredient")).font(.headline)
                        Text(cookUseText(part.use, lots: model.context?.inventory.lots ?? []))
                        if let name = part.substitution { Text(cookCompletionText("Actual substitution") + ": " + name) }
                    }
                }
            }
            Section {
                ForEach(review.changes, id: \.lot.id) { change in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: change.lot.name).font(.headline)
                        Text(pantryPlacePath(change.lot.location, change.lot.namedPlace)).font(.subheadline).foregroundStyle(Theme.secondary)
                        if let previous = model.context?.inventory.lots.first(where: { $0.id == change.lot.id }) {
                            LabeledContent(cookCompletionText("Before cooking"), value: pantryCount(previous.count))
                        }
                        if let output = review.draft.leftovers.first(where: { $0.id == change.lot.id }) {
                            LabeledContent(cookCompletionText("Counted portions"), value: output.portions.description)
                        } else {
                            LabeledContent(cookCompletionText("After cooking"), value: pantryCount(change.lot.count))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if review.changes.isEmpty { Text(cookCompletionText("No pantry quantities change.")) }
                if review.draft.leftovers.isEmpty { Text(cookCompletionText("No leftovers")) }
                if review.needsInventoryReview {
                    Text(cookCompletionText("Cooking will be recorded with unresolved use. Inventory still needs review."))
                        .font(.headline).foregroundStyle(Theme.warning)
                }
            } header: {
                DinnerSectionTitle(cookCompletionText("Resulting pantry counts"), symbol: "cabinet")
            }
            Section {
                Text(cookCompletionText("Only supported holds for known amounts used by this meal are fulfilled. Other holds are retained."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                ForEach(review.outputReservations) { claim in
                    if let dinner = claim.cookedDinner {
                        LabeledContent(dinnerDay(dinner.day), value: claim.name + " · " + pantryQuantity(claim.amount))
                    } else {
                        LabeledContent(claim.name, value: pantryQuantity(claim.amount))
                    }
                }
                ForEach(review.affectedHolds) { impact in
                    VStack(alignment: .leading) {
                        Text(model.context?.inventory.reservations.first(where: { $0.id == impact.id })?.name ?? cookCompletionText("Held portion"))
                        LabeledContent(cookCompletionText("Backed after cooking"), value: pantryQuantity(impact.backed))
                        LabeledContent(cookCompletionText("Shortfall after cooking"), value: pantryQuantity(impact.shortfall))
                        if impact.unresolved { Text(cookCompletionText("This hold needs inventory review.")) }
                    }
                }
                if review.affectedHolds.isEmpty { Text(cookCompletionText("No other held portions change.")) }
            } header: {
                DinnerSectionTitle(cookCompletionText("Held portions"), symbol: "bookmark")
            }
            CookCompletionNotice(model: model)
            Section {
                Button(cookCompletionText(model.attemptedApply ? "Retry the same confirmation" : "Confirm cooked meal and inventory changes")) { Task { await model.confirm() } }
                    .buttonStyle(PrimaryAction()).disabled(!model.canConfirm).accessibilityIdentifier("cook.confirm")
                if !model.attemptedApply {
                    Button(cookCompletionText("Keep editing")) { model.keepEditing() }.disabled(model.busy)
                } else {
                    Button(cookCompletionText("Check saved completion")) { Task { await model.reload() } }.disabled(model.busy)
                }
            }
        }.navigationTitle(cookCompletionText("Confirm cooking"))
    }
}

private struct CookCompletionSavedView: View {
    @ObservedObject var model: CookCompletionEditorModel
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    let draft: CookCompletionDraft
    @State private var reviewingUse = false
    @State private var reviewingFeedback = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var recordedNames: [UUID: String] {
        if let recovered = draft.recoveredMeal {
            return Dictionary(uniqueKeysWithValues: recovered.ingredients.map { ($0.need.id, $0.foodName) })
        }
        return Dictionary(uniqueKeysWithValues: (model.context?.shop.contributions ?? []).map { ($0.id, $0.productName) })
    }
    var body: some View {
        let names = recordedNames
        JournalList {
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(cookCompletionText("Cooking recorded")).font(.headline)
                            .accessibilityIdentifier("cook.saved")
                        Text(verbatim: draft.cookedTitle).marketJournalTitle(.title2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    if !typeSize.isAccessibilitySize { DinnerPear(.checked, size: 60) }
                }
                .dinnerPaper(DinnerTint.sage).listRowInsets(EdgeInsets())
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent(cookCompletionText("Servings made"), value: draft.servingsMade.description)
                    LabeledContent(cookCompletionText("Cooked at"), value: draft.cookedAt.formatted(date: .abbreviated, time: .shortened))
                }.monospacedDigit()
                Text(cookCompletionText(model.remainingUnresolvedUseIDs.isEmpty ? "Inventory changes recorded." : "Inventory needs review. Unresolved use remains linked to this cooking event."))
                    .font(.body.weight(.medium))
                    .foregroundStyle(model.remainingUnresolvedUseIDs.isEmpty ? Theme.ink : Theme.warning)
                    .accessibilityIdentifier("cook.inventoryStatus")
                if !model.remainingUnresolvedUseIDs.isEmpty {
                    Button(cookCompletionText("Review unresolved ingredient use")) { reviewingUse = true }
                        .buttonStyle(PrimaryAction())
                        .disabled(model.busy || !model.hasAccess).accessibilityIdentifier("cook.resolution.open")
                }
            }
            Section(cookCompletionText("Confirmed leftovers")) {
                ForEach(draft.leftovers) { output in
                    LabeledContent(output.name, value: output.portions.description + " · " + pantryLocationName(output.location))
                    CookLeftoverLabelButton(pickup: pickup, origin: draft.inventoryID, lotID: output.id,
                        authorized: { model.hasAccess && !model.busy })
                }
                if draft.leftovers.isEmpty { Text(cookCompletionText("No leftovers recorded.")) }
            }
            CookCompletionNotice(model: model)
            Section {
                if draft.recoveredMeal == nil {
                    Button { reviewingFeedback = true } label: {
                        Label(dinnerText("Private meal feedback"), systemImage: "bubble.left")
                    }.accessibilityIdentifier("cook.mealFeedback")
                }
                Button { Task { await model.prepareUndo() } } label: {
                    Label(cookCompletionText("Review Undo for this cooking"), systemImage: "arrow.uturn.backward")
                }.disabled(!model.canReviewUndo).accessibilityIdentifier("cook.undo.review")
            } footer: {
                Text(cookCompletionText("Undo is available only while the affected counts, leftovers and holds still match this cooking record."))
            }
            Section(cookCompletionText("Recorded ingredient use")) {
                ForEach(draft.parts) { part in
                    VStack(alignment: .leading) {
                        Text(names[part.contributionID] ?? cookCompletionText("Ingredient")).font(.headline)
                        Text(cookUseText(part.use, lots: model.context?.inventory.lots ?? [], recorded: true))
                        if let substitute = part.substitution { Text(cookCompletionText("Actual substitution") + ": " + substitute) }
                    }
                }
            }
            if let receipts = model.context?.completedRecord?.resolutions, !receipts.isEmpty {
                Section(cookCompletionText("Saved ingredient-use corrections")) {
                    ForEach(receipts, id: \.eventID) { receipt in
                        VStack(alignment: .leading) {
                            if let part = draft.parts.first(where: { $0.id == receipt.eventID }) {
                                Text(names[part.contributionID] ?? cookCompletionText("Ingredient")).font(.headline)
                            }
                            Text(cookResolutionAction(receipt.decision.action))
                            switch receipt.decision {
                            case .outsidePantry: EmptyView()
                            case .alreadyIncluded(_, let used), .recount(_, _, let used):
                                LabeledContent(cookCompletionText("Actual amount used"), value: pantryQuantity(used))
                            case .deduct(_, let used): LabeledContent(cookCompletionText("Actual amount used"), value: pantryQuantity(used))
                            }
                            Text(receipt.confirmedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                            if let after = receipt.after { Text(pantryCount(after)) }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $reviewingFeedback) {
            NavigationStack {
                MealFeedbackEntry(ledger: ledger, source: .occurrence(shopID: draft.shopID, occurrenceID: draft.meal.id), title: draft.cookedTitle)
            }
        }
        .sheet(isPresented: $reviewingUse, onDismiss: { Task { await model.reload() } }) {
            NavigationStack {
                CookResolutionEntry(ledger: ledger, pickup: pickup, shopID: draft.shopID, mealID: draft.meal.id,
                    ingredientNames: names,
                    authorize: { model.hasAccess })
            }
        }
    }
}

private struct CookCompletionUndoView: View {
    @ObservedObject var model: CookCompletionEditorModel
    let review: PantryCookUndoReview
    var body: some View {
        JournalList {
            Section(cookCompletionText("Review Undo")) {
                Text(cookCompletionText("Restore the input counts and holds from before this cooking and remove its confirmed leftover batches. Review these changes before confirming."))
                LabeledContent(cookCompletionText("Input counts to restore"), value: String(review.restoredInputCount))
                LabeledContent(cookCompletionText("Leftover batches to remove"), value: String(review.removedLeftoverCount))
                LabeledContent(cookCompletionText("Holds to restore"), value: String(review.restoredHoldCount))
                if let holds = review.releasedOutputHolds {
                    Text(cookCompletionText("Leftover reservations to release")).font(.headline)
                    ForEach(holds) { hold in
                        VStack(alignment: .leading, spacing: 4) {
                            LabeledContent(hold.name, value: pantryQuantity(hold.amount))
                            if let day = hold.cookedDinner?.day { Text(dinnerDay(day)) }
                        }.accessibilityElement(children: .combine)
                    }
                }
                LabeledContent(cookCompletionText("Reviewed ingredient uses affected by Undo"), value: String(review.resolvedUseCount))
                Text(cookCompletionText("Original cooking and ingredient-use correction history is retained after Undo."))
                if !review.preservedCountNames.isEmpty {
                    Text(cookCompletionText("Current pantry counts kept unchanged")).font(.headline)
                    ForEach(Array(review.preservedCountNames.enumerated()), id: \.offset) { _, name in Text(name) }
                }
                ForEach(Array(review.restoredInputs.enumerated()), id: \.offset) { _, input in
                    LabeledContent(input.name, value: input.countWording ?? pantryCount(input.count))
                }
                ForEach(Array(review.removedLeftovers.enumerated()), id: \.offset) { _, name in
                    Text(cookCompletionText("Remove leftover batch") + ": " + name)
                }
                Text(cookCompletionText("Confirm only after checking these quantities now. The restored counts will be recorded as confirmed now, not as a fresh copy of the old check."))
                    .font(.body.weight(.medium)).foregroundStyle(Theme.warning)
            }
            CookCompletionNotice(model: model)
            Section {
                Button(cookCompletionText(model.attemptedUndo ? "Retry the same Undo" : "Confirm Undo"), role: .destructive) { Task { await model.confirmUndo() } }
                    .disabled(!model.canConfirmUndo).accessibilityIdentifier("cook.undo.confirm")
                if model.attemptedUndo {
                    Button(cookCompletionText("Check saved completion")) { Task { await model.reload() } }.disabled(model.busy)
                } else {
                    Button(cookCompletionText("Keep cooking record")) { model.cancelUndo() }.disabled(model.busy)
                }
            }
        }.navigationTitle(cookCompletionText("Review Undo"))
    }
}

private struct CookCompletionNotice: View {
    @ObservedObject var model: CookCompletionEditorModel
    var body: some View {
        if let notice = model.notice {
            let saved = notice == .saved || notice == .undone
            Text(cookNoticeText(notice))
                .foregroundStyle(saved ? Theme.ink : Theme.warning)
                .font(.body.weight(.medium))
                .accessibilityIdentifier("cook.status")
        }
        if model.busy { ProgressView(cookCompletionText("Working…")) }
    }
}
private func cookUseText(_ use: CookCompletionDraft.Part.Use, lots: [InventoryLot], recorded: Bool = false) -> String {
    switch use {
    case .notUsed: return cookCompletionText("Not used")
    case .untracked: return cookCompletionText(recorded ? "Food was untracked when cooking; see any later ingredient-use correction." : "Used food not tracked in this pantry — unresolved")
    case .lot(let id, _, let amount):
        let name = lots.first(where: { $0.id == id })?.name ?? cookCompletionText("Selected batch")
        let quantity = amount.map { $0.reviewedGroceryCountLabel(named: name) ?? pantryQuantity($0) }
        let unmeasured = recorded ? "Use was unmeasured when cooking; see any later ingredient-use correction." : "Used an unmeasured amount — remaining count becomes unknown"
        return name + " · " + (quantity ?? cookCompletionText(unmeasured))
    }
}
func cookNoticeText(_ notice: CookCompletionEditorModel.Notice, text: (String) -> String = cookCompletionText) -> String {
    switch notice {
    case .unavailable: text("Current details could not be verified. Reopen or reload this dinner.")
    case .invalidEntry: text("Review every ingredient, enter positive known amounts and servings, and confirm whether leftovers remain.")
    case .invalidPortionHolds: text("Lunch and dinner portions together exceed the counted leftovers.")
    case .leftoversExceedServings(let counted, let made):
        [text("The counted leftovers exceed the servings made. Check the portions in each leftover batch or edit the servings made, then review again."),
         counted.map { text("Counted portions") + " · " + $0.description },
         text("Servings made") + " · " + made.description].compactMap { $0 }.joined(separator: "\n")
    case .reviewChanged: text("Counts, preferences or the dinner changed, or a unit could not be converted. Reload and review. A newer count may already include this cooking.")
    case .insufficientStock: text("The measured use exceeds available stock. Review the actual count and held portions, or record the use as unmeasured or untracked.")
    case .uncertain: text("This confirmation may have saved. Retry the same confirmation or check the saved completion before making another change.")
    case .saved: text("Cooking and its reviewed inventory changes were saved together.")
    case .undoChanged: text("Undo could not be reviewed. Counts, leftovers or holds may have changed. Reload the saved cooking record; newer food changes will not be overwritten.")
    case .undoUncertain: text("Undo may have saved. Retry the same Undo or check the saved completion before recording cooking again.")
    case .undone: text("Cooking was undone. Review every ingredient again before recording another completion.")
    case .undoIndependentCount(let name):
        text("Undo is unavailable because a later physical count must be preserved. Review the current food instead.") + (name.map { " · " + $0 } ?? "")
    case .undoAmendedInputChanged(let name):
        text("A later change affected food used by this cooking. Undo cannot overwrite its current pantry record.") + (name.map { " · " + $0 } ?? "")
    }
}
