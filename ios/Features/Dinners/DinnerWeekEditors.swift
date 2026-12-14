import SwiftUI
import CoreDomain

struct DinnerOccurrenceView: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    let occurrenceID: UUID
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var calendarPresentation: CalendarOrigin?
    @Environment(\.dismiss) private var leaveOccurrence
    @State private var removalOrigin: DinnerFeatureModel.ChosenMealsOrigin?
    @State private var date = Date()
    @State private var scheduled = false
    @State private var showPreview = false
    @State private var calendarZone = TimeZone.current.identifier
    @State private var calendarRevision: UUID?
    @State private var planningRevision: UUID?
    private var meal: MealOccurrence? { model.shop?.mealOccurrences.first { $0.id == occurrenceID && $0.removedAt == nil } }
    var body: some View {
        Group {
            switch currentRoute {
            case .success(.recovered(let shopID, let currentID)):
                PickupMealRecoveryEntry(model: pickup, ledger: ledger, pickupID: shopID, occurrenceID: currentID, carryoverPlanner: model)
            case .success(.original(let current)):
                if current.carryover != nil {
                    DinnerCarryoverDetailsView(model: model, occurrenceID: occurrenceID)
                } else { occurrenceForm }
            case .failure where meal == nil && draftSwapUndo != nil:
                WorkingForm {
                    if let receipt = draftSwapUndo {
                        DinnerSwapUndoSection(model: model, receipt: receipt)
                    }
                    DinnerFeedback(model: model)
                }.navigationTitle(dinnerText("Dinner swap")).dinnerAccess(model)
            case .failure where removalConfirmed:
                WorkingForm {
                    DinnerBanner(dinnerText("Dinner removed"),
                                 detail: dinnerText("Groceries you added separately and protected lunches stay on the list."),
                                 pose: .checked)
                        .listRowInsets(EdgeInsets())
                    Button(ledgerText("Done")) { leaveOccurrence() }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("dinner.removed.done")
                }
                .navigationTitle(dinnerText("Chosen dinner"))
                .navigationBarTitleDisplayMode(.inline)
                .dinnerAccess(model, keepsOrigin: true)
            case .failure:
                ContentUnavailableView(currentDinnerText("Current dinner unavailable"), systemImage: "arrow.triangle.2.circlepath",
                    description: Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes.")))
                    .accessibilityIdentifier("dinner.currentMealsUnavailable")
            }
        }.toolbar {
            if let origin = calendarOrigin {
                ToolbarItem(placement: .primaryAction) {
                    Button { calendarPresentation = origin } label: {
                        Label(applePlanningText("Add dinner to Calendar"), systemImage: "calendar.badge.plus")
                    }
                    .accessibilityIdentifier("dinner.calendarCopy")
                }
            }
        }
        .sheet(item: $calendarPresentation) { origin in
            NavigationStack {
                if calendarOrigin == origin {
                    DinnerCalendarCopyView(day: origin.day, authorize: { calendarOrigin == origin })
                        .toolbar { ToolbarItem(placement: .cancellationAction) {
                            Button(applePlanningText("Close")) { calendarPresentation = nil }
                        } }
                }
            }
        }
        .onChange(of: calendarOrigin) { _, current in
            if let presented = calendarPresentation, current != presented { calendarPresentation = nil }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { calendarPresentation = nil } }
    }
    private struct CalendarOrigin: Equatable, Identifiable {
        var id: UUID { occurrence }
        let identity: CapturePrivateIdentity
        let occurrence: UUID
        let planner: DinnerFeatureModel.EditorIdentity
        let day: MealDay
    }
    private var calendarOrigin: CalendarOrigin? {
        guard UIApplication.shared.isProtectedDataAvailable, child?.presented != true, household.projection?.grantId == nil,
              let identity = CapturePrivateIdentity.current(access: access, household: household),
              let planner = model.editorIdentity,
              let current = try? model.currentMeals(pickup: pickup).occurrence(occurrenceID),
              !current.isHidden, let day = current.scheduledDay else { return nil }
        return CalendarOrigin(identity: identity, occurrence: occurrenceID, planner: planner, day: day)
    }

    private var removalConfirmed: Bool {
        guard let removalOrigin, !model.store.saving,
              model.chosenMealsAccess(for: removalOrigin, saving: false) == .visible else { return false }
        return model.shop?.mealOccurrences.contains { $0.id == occurrenceID && $0.removedAt != nil } == true
    }

    private var draftSwapUndo: DinnerApplyReceipt? {
        guard let shop = model.shop, model.store === ledger, model.localIdeaWorkspaceID == ledger.sourceWorkspaceID,
              pickup.recoveryLedger === ledger, model.phaseProvider(shop.id) == .draft else { return nil }
        return model.latestUndoableSwap(occurrenceID: occurrenceID)
    }

    private var currentRoute: Result<DinnerMealDestination, Error> {
        Result {
            let route = try model.currentMealDestination(occurrenceID, pickup: pickup)
            // Recovery owns its live lease. An original dinner also needs a verified
            // projection, so stale pantry or recovery data cannot expose a previous plan.
            if case .original = route, !model.store.saving {
                guard case .original = try model.currentMeals(pickup: pickup).occurrence(occurrenceID) else {
                    throw PickupMealRecoveryError.sourceChanged
                }
            }
            return route
        }
    }
    private var occurrenceForm: some View {
        WorkingForm {
            if let meal {
                mealOverview(meal)
                ingredientList(meal)
                Section {
                    NavigationLink(dinnerText("Edit quantities manually")) { DinnerManualAdjustmentView(model: model, meal: meal) }
                    DinnerDecisionButton(model: model, title: dinnerText("Review ingredient portions and guests"),
                                         identifier: "dinnerGuests") { DinnerGuestsView(model: model, meal: meal) }
                } header: {
                    DinnerSectionTitle(dinnerText("Portions and needs"), symbol: "person.2")
                }
                calendarEditor(meal)
                if model.basketPrepAccess(), model.store === ledger, model.localIdeaWorkspaceID == ledger.sourceWorkspaceID,
                   household.projection?.grantId == nil, child?.presented != true,
                   CapturePrivateIdentity.current(access: access, household: household) != nil {
                    DinnerPrepSection(model: model, meal: meal, canScheduleAlerts: pickup.recoveryLedger === ledger)
                }
                if !meal.notes.isEmpty || meal.sourceEvidence != nil {
                    Section {
                        if !meal.notes.isEmpty { Text(verbatim: meal.notes) }
                        if let evidence = meal.sourceEvidence {
                            if let templateID = meal.templateID {
                                NavigationLink(captureText("Original recipe source")) {
                                    RecipeSourceReview(model: model, templateID: templateID, evidence: evidence)
                                }
                            } else { RecipeSourceDisclosure(evidence: evidence) }
                        }
                    }
                }
                Section { DinnerAwayCarryoverLink(model: model, occurrenceID: meal.id) }
                afterCooking(meal)
                Section {
                    Text(dinnerText("Removing this chosen dinner preserves independent manual items and protected lunch reservations."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    Button(dinnerText("Preview removing this dinner"), role: .destructive) {
                        guard let origin = model.chosenMealsOrigin, model.prepare([.remove(occurrenceID: meal.id)]) else { return }
                        removalOrigin = origin
                        showPreview = true
                    }.disabled(!model.editable)
                }
            } else { Text(dinnerText("This chosen dinner is no longer available.")) }
            DinnerFeedback(model: model)
        }.navigationTitle(dinnerText("Chosen dinner")).navigationBarTitleDisplayMode(.inline)
            .dinnerAccess(model, keepsOrigin: true)
            .onAppear(perform: resetCalendarDraft)
            .onChange(of: showPreview) { _, presented in
                if !presented, meal != nil { removalOrigin = nil }
                if !presented, calendarRevision != model.shop?.revisionID { resetCalendarDraft() }
            }
            .dinnerApplyPresentation(model, presented: $showPreview)
    }

    @ViewBuilder private func mealOverview(_ meal: MealOccurrence) -> some View {
        Section {
            mealSummary(meal)
            if model.store === ledger, model.localIdeaWorkspaceID == ledger.sourceWorkspaceID, let shop = model.shop {
                cookingLink(meal, shop: shop)
            }
            if let shop = model.shop, model.phaseProvider(shop.id) == .draft {
                let label = Label(dinnerText("Change day and servings"), systemImage: "calendar.badge.clock")
                if #available(iOS 18, *) {
                    NavigationLink {
                        DinnerManualAdjustmentView(model: model, meal: meal, editsPlan: true)
                    } label: { label }
                    .disabled(!model.editable).accessibilityIdentifier("dinner.occurrence.editPlan")
                } else {
                    // Avoid pushing a second observed form during an iOS 17 handoff.
                    DinnerToolSheetButton(identifier: "dinner.occurrence.editPlan", label: { label }) {
                        DinnerManualAdjustmentView(model: model, meal: meal, editsPlan: true)
                            .dinnerAccess(model, keepsOrigin: true)
                    }.disabled(!model.editable)
                }
            }
        }
        if model.store === ledger, model.localIdeaWorkspaceID == ledger.sourceWorkspaceID, let shop = model.shop {
            if model.phaseProvider(shop.id) == .draft {
                Section {
                    let linked = ledger.sourceWorkspaceID.flatMap { id in
                        pickup.sourceWorkspaceID.flatMap { origin in pickup.currentDinnerActorID.map { actor in
                            ledger.workspace.dinnerPantryLines(shop: shop, workspaceID: id, originID: origin,
                                actorID: actor.uuidString, occurrenceID: meal.id)
                        }}
                    } ?? []
                    DinnerShoppingCheckLink(shopID: shop.id, occurrenceID: meal.id, linkedProducts: !linked.isEmpty)
                    DinnerDecisionButton(model: model, title: dinnerText("Swap this dinner"), identifier: "dinner.swap",
                                         systemImage: "arrow.triangle.2.circlepath") {
                        DinnerSwapView(model: model, meal: meal)
                    }.disabled(!model.editable)
                }
                if let receipt = draftSwapUndo { DinnerSwapUndoSection(model: model, receipt: receipt) }
            } else if model.phaseProvider(shop.id) == .reportedPlaced, pickup.ready,
                      !pickup.saving, !pickup.hasPendingSave, pickup.recoveryLedger === ledger,
                      pickup.journey?.id == shop.id, pickup.journey?.closedAt == nil {
                Section {
                    NavigationLink(dinnerText("Swap this dinner")) {
                        PickupMealRecoveryEntry(model: pickup, ledger: ledger, pickupID: shop.id,
                                                occurrenceID: meal.id, carryoverPlanner: model)
                    }.accessibilityIdentifier("dinner.swap.placed")
                }
            }
        }
    }

    @ViewBuilder private func afterCooking(_ meal: MealOccurrence) -> some View {
        if model.store === ledger, model.localIdeaWorkspaceID == ledger.sourceWorkspaceID, let shop = model.shop {
            Section {
                if pickup.pantryIsActive {
                    NavigationLink(cookCompletionText("Record cooking and leftovers")) {
                        CookCompletionEntry(ledger: ledger, pickup: pickup, shopID: shop.id, mealID: meal.id)
                    }.accessibilityIdentifier("dinner.cookCompletion")
                } else if pickup.pantryRouteAvailable {
                    NavigationLink(cookCompletionText("Set up My Pantry to record cooking and leftovers")) {
                        PantrySetupView(pickup: pickup, ledger: ledger)
                    }.accessibilityIdentifier("dinner.cookSetup")
                }
                NavigationLink(dinnerText("Private meal feedback")) {
                    MealFeedbackEntry(ledger: ledger, source: .occurrence(shopID: shop.id, occurrenceID: meal.id), title: meal.title)
                }.accessibilityIdentifier("dinner.mealFeedback")
                if let suggested = portionSuggestion(meal) {
                    Text(dinnerFormat("You reported too many leftovers. Consider %@ servings for this dinner.", suggested.description))
                    NavigationLink(dinnerText("Review smaller portions")) {
                        DinnerManualAdjustmentView(model: model, meal: meal, suggestedServings: suggested)
                    }
                }
            } header: {
                DinnerSectionTitle(dinnerText("After cooking"), symbol: "takeoutbag.and.cup.and.straw")
            }
        }
    }

    private func calendarEditor(_ meal: MealOccurrence) -> some View {
        let proposedDay = try? DinnerEntry.date(date, zone: calendarZone, scheduled: scheduled)
        return Section {
            Toggle(dinnerText("Assign a date"), isOn: $scheduled)
            if scheduled {
                DatePicker(dinnerText("Dinner date"), selection: $date, displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(identifier: calendarZone) ?? .current)
                    .accessibilityIdentifier("dinnerMoveDate")
            }
            Text(proposedDay.map { DinnerWeekDate.zoneLabel($0, locale: locale) } ?? calendarZone)
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if let proposedDay, proposedDay != meal.scheduledDay,
               let current = try? model.currentMeals(pickup: pickup) {
                DinnerNightContext(day: proposedDay, current: current, away: model.state.weekNotes.contains {
                    $0.shopID == model.shop?.id && $0.day.hasSameCivilDate(as: proposedDay) && $0.kind == .away
                })
            }
            if let task = model.state.prepTasks.first(where: { $0.shopID == model.shop?.id && $0.occurrenceID == meal.id }),
               task.completedAt == nil, model.basketPrepAccess(), model.localIdeaWorkspaceID != nil, proposedDay != meal.scheduledDay {
                Text(dinnerPlanText("After moving dinner, review the new prep time here."))
            }
            Button(dinnerText("Preview calendar change")) {
                do {
                    guard let shop = model.shop else { return }
                    guard calendarRevision == shop.revisionID, planningRevision == model.state.revisionID else {
                        resetCalendarDraft()
                        throw DinnerPlanningError.stalePreview
                    }
                    let day = try DinnerEntry.date(date, zone: calendarZone, scheduled: scheduled)
                    guard day != meal.scheduledDay else { return }
                    showPreview = model.prepare([.move(occurrenceID: meal.id, day: day)], expectedRevision: calendarRevision)
                } catch { model.report(error) }
            }.disabled(!model.editable || calendarRevision == nil || proposedDay == meal.scheduledDay)
                .accessibilityIdentifier("dinnerMoveReview")
        } header: {
            DinnerSectionTitle(dinnerText("Move this dinner"), symbol: "calendar")
        }
    }

    private func mealSummary(_ meal: MealOccurrence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let day = meal.scheduledDay {
                DinnerDayMark(title: DinnerWeekDate.label(day, locale: locale))
                if day.timeZoneIdentifier != model.shop?.basis.timeZoneIdentifier {
                    Text(dinnerFormat("Saved time zone: %@", DinnerWeekDate.zoneLabel(day, locale: locale)))
                        .font(.caption).foregroundStyle(Theme.secondary)
                }
            } else { Text(dinnerText("Unscheduled")).font(.subheadline.bold()) }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: meal.title).marketJournalTitle(.title2)
                    Text(dinnerFormat("Servings: %@", meal.servings.description))
                }.frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize { DinnerPear(.cook, size: 62) }
            }
            ForEach(meal.servingGroups.filter(\.isProtected)) { group in
                Label(dinnerProtectedServings(group), systemImage: "lock.fill").font(.subheadline)
            }
            if meal.isHidden { Text(dinnerText("Hidden dinner")).font(.subheadline.bold()) }
            if let shop = model.shop {
                JournalSourceLabel(kind: .shoppingList, title: shop.title)
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .dinnerPaper()
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    private func cookingLink(_ meal: MealOccurrence, shop: ShoppingLedger) -> some View {
        NavigationLink {
            ChosenDinnerCookingEntry(ledger: ledger, pickup: pickup, shopID: shop.id, mealID: meal.id) {
                guard model.store === ledger, model.localIdeaWorkspaceID == ledger.sourceWorkspaceID,
                      let current = model.shop, current.id == shop.id,
                      case .original(let original) = try model.currentMealDestination(meal.id, pickup: pickup) else {
                    throw PickupMealRecoveryError.sourceChanged
                }
                return try DinnerCookingPage(original: original, shop: current, planning: model.state)
            }
        } label: {
            PrimaryActionLabel(label: Text(recordsText("Cook this dinner")))
        }.accessibilityIdentifier("cooking.openDinner")
    }

    private func ingredientList(_ meal: MealOccurrence) -> some View {
        Section {
            if meal.ingredientContributionIDs.isEmpty {
                Text(dinnerText("This dinner has no planned ingredients.")).foregroundStyle(Theme.secondary)
            }
            ForEach(meal.ingredientContributionIDs, id: \.self) { id in
                if let source = model.shop?.contributions.first(where: { $0.id == id && $0.removedAt == nil }) {
                    let amount = source.checkedWithoutAmount == true && source.quantity == nil
                        ? tonightText("Checked by hand · unmeasured") : dinnerQuantity(source.quantity, named: source.productName)
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(verbatim: source.productName).fixedSize()
                            Spacer(minLength: 0)
                            Text(verbatim: amount).font(.body.weight(.semibold)).foregroundStyle(Theme.action).fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: source.productName)
                            Text(verbatim: amount).font(.body.weight(.semibold)).foregroundStyle(Theme.action)
                        }.fixedSize(horizontal: false, vertical: true)
                    }.accessibilityElement(children: .combine)
                }
            }
        } header: {
            DinnerSectionTitle(dinnerText("Ingredients"), symbol: "list.bullet")
        }
    }

    private func portionSuggestion(_ meal: MealOccurrence) -> Rational? {
        guard household.projection?.grantId == nil, child?.presented != true,
              UIApplication.shared.isProtectedDataAvailable,
              let identity = CapturePrivateIdentity.current(access: access, household: household),
              let shopID = model.shop?.id else { return nil }
        return ledger.workspace.suggestedFutureServings(shopID: shopID, occurrenceID: meal.id, owner: identity.mealFeedbackOwner, at: Date())
    }

    private func resetCalendarDraft() {
        let day = meal?.scheduledDay
        scheduled = day != nil
        date = day?.date ?? Date()
        calendarZone = day?.timeZoneIdentifier ?? model.shop?.basis.timeZoneIdentifier ?? TimeZone.current.identifier
        calendarRevision = model.shop?.revisionID
        planningRevision = model.state.revisionID
    }
}
struct DinnerManualAdjustmentView: View {
    @ObservedObject var model: DinnerFeatureModel
    let meal: MealOccurrence
    let baseRevision: UUID?
    private let basePlanningRevision: UUID
    private let editsPlan: Bool
    private let zone: TimeZone
    @State private var planDate: Date
    @State private var servings: String
    @State private var groups: [DinnerGroupDraft]
    @State private var amounts: [DinnerIngredientDraft]
    @State private var bindings: [DinnerBindingDraft]
    @State private var showPreview = false
    @FocusState private var editingAmount: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var original: Adjustment?
    @State private var submitted: (id: UUID, draft: Adjustment)?
    @State private var confirmingDiscard = false

    private struct Adjustment: Equatable {
        let day: MealDay?
        let servings: String
        let groups: [DinnerGroupDraft]
        let amounts: [DinnerIngredientDraft]
        let bindings: [DinnerBindingDraft]
    }

    private var draft: Adjustment {
        Adjustment(day: try? MealDay(date: planDate, timeZoneIdentifier: zone.identifier),
                   servings: servings, groups: groups, amounts: amounts, bindings: bindings)
    }

    private var hasChanges: Bool { editsPlan && original.map { $0 != draft } == true }

    private var reviewSaved: Bool {
        guard let submitted, let identity = model.editorIdentity else { return false }
        return model.state.applyReceipts.contains {
            $0.id == submitted.id && $0.appliedBy == identity.actorID && $0.proposal.shopID == identity.shopID
        }
    }

    private var reviewsAllocations: Bool { meal.servingGroups.contains(where: \.isProtected) }
    init(model: DinnerFeatureModel, meal: MealOccurrence, suggestedServings: Rational? = nil, editsPlan: Bool = false) {
        self.editsPlan = editsPlan
        basePlanningRevision = model.state.revisionID
        zone = TimeZone(identifier: meal.scheduledDay?.timeZoneIdentifier ?? model.shop?.basis.timeZoneIdentifier ?? "") ?? .current
        _planDate = State(initialValue: meal.scheduledDay?.date ?? Date())
        self.model = model; self.meal = meal; baseRevision = model.shop?.revisionID
        _servings = State(initialValue: (suggestedServings ?? meal.servings).description)
        _groups = State(initialValue: meal.servingGroups.map(DinnerGroupDraft.init))
        _amounts = State(initialValue: meal.ingredientContributionIDs.compactMap { id in
            model.shop?.contributions.first(where: { $0.id == id }).map {
                DinnerIngredientDraft(MealIngredient(id: $0.id, name: $0.productName, quantity: $0.quantity))
            }
        })
        let baseline = model.shop.flatMap { try? DinnerPlanningEngine.manualPortionBindings(occurrenceID: meal.id, ledger: $0, state: model.state) } ?? []
        _bindings = State(initialValue: meal.ingredientContributionIDs.compactMap { id in
            model.shop?.contributions.first { $0.id == id && $0.removedAt == nil }
        }.flatMap { source in meal.servingGroups.map { group in
            DinnerBindingDraft(contribution: source, group: group,
                existing: baseline.first { $0.contributionID == source.id && $0.groupID == group.id })
        } })
    }
    private var reviewButton: some View {
        Button(dinnerText(editsPlan ? "Review dinner plan" : "Review")) {
            editingAmount = nil
            do {
                guard basePlanningRevision == model.state.revisionID else { throw DinnerPlanningError.stalePreview }
                let changes = try amounts.map { DinnerQuantityEdit(contributionID: $0.id, quantity: try $0.reviewedQuantity()) }
                let reviewedGroups = try groups.map { try $0.group() }
                let reviewedBindings = reviewsAllocations ? try bindings.map { row in
                    guard let group = reviewedGroups.first(where: { $0.id == row.groupID }) else { throw DinnerPlanningError.reviewRequired("portionBinding") }
                    return try row.binding(occurrenceID: meal.id, servings: group.servings)
                } : nil
                showPreview = model.prepare([.adjust(DinnerAdjustment(occurrenceID: meal.id, servings: try DinnerEntry.positive(servings),
                    groups: reviewedGroups, quantities: changes, portionBindings: reviewedBindings,
                    scheduledDay: editsPlan ? try MealDay(date: planDate, timeZoneIdentifier: zone.identifier) : nil))], expectedRevision: baseRevision)
                if showPreview, let id = model.preview?.proposal.id { submitted = (id, draft) }
            } catch { model.report(error) }
        }.disabled(!model.editable).accessibilityIdentifier("dinner.occurrence.review")
    }
    var body: some View {
        WorkingForm {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: meal.title).marketJournalTitle(.title2)
                    Text(dinnerFormat("Servings: %@", meal.servings.description)).foregroundStyle(Theme.secondary)
                }
                .dinnerPaper().listRowInsets(EdgeInsets())
                if editsPlan { DinnerPlanDateField(date: $planDate, zone: zone) }
                DinnerServingField(count: $servings, identifier: "dinner.occurrence.servings")
                if editsPlan {
                    if servings != meal.servings.description, let shop = model.shop,
                       model.workspace.packSelections.contains(where: { selection in
                           selection.shopID == shop.id && selection.isNoPurchase && selection.request.offerA.id == DinnerPantryProducts.atHomeOfferID &&
                           shop.contributions(forLineID: selection.lineID).contains { $0.source == .meal(occurrenceID: meal.id) }
                       }) {
                        Text(dinnerText("After changing servings, open Review pantry purchases in this dinner to confirm what you still need to buy."))
                    }
                    if !amounts.isEmpty {
                        Text(dinnerText("Changing the serving count keeps the ingredient amounts shown below. Edit those amounts separately."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    reviewButton.buttonStyle(PrimaryAction())
                } else {
                    Text(dinnerText("Enter each resulting amount explicitly. This Free editor does not scale ingredients automatically."))
                }
            }
            Section {
                ForEach($groups) { $group in
                    if group.isProtected {
                        Text(group.name)
                        Label(dinnerFormat("Protected servings: %@", group.servings), systemImage: "lock.fill")
                    } else {
                        TextField(dinnerText("Group name"), text: $group.name)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(dinnerText("Group servings")).font(.caption).foregroundStyle(Theme.secondary)
                            TextField(dinnerText("Group servings"), text: $group.servings)
                                .focused($editingAmount, equals: group.id)
                                .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                                .frame(minHeight: 44)
                        }
                    }
                }
                Button(dinnerText("Add serving group")) {
                    let group = DinnerGroupDraft(); groups.append(group)
                    if reviewsAllocations {
                        for id in meal.ingredientContributionIDs {
                            if let source = model.shop?.contributions.first(where: { $0.id == id }) {
                                bindings.append(DinnerBindingDraft(contribution: source,
                                    group: ServingGroup(id: group.id, name: "", servings: .one), existing: nil))
                            }
                        }
                    }
                }.disabled(groups.count >= 100)
            } header: {
                DinnerSectionTitle(dinnerText("Serving groups"), symbol: "person.2")
            }
            Section {
                ForEach($amounts) { $amount in
                    VStack(alignment: .leading) {
                        Text(amount.name).font(.headline)
                        Text(dinnerText("Amount, optional")).font(.caption).foregroundStyle(Theme.secondary)
                        TextField(dinnerText("Amount, optional"), text: $amount.amount)
                            .focused($editingAmount, equals: amount.id)
                            .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textFieldStyle(WorkingInputStyle())
                        DinnerUnitPicker(unit: $amount.unit)
                    }
                }
            } header: {
                if !amounts.isEmpty {
                    DinnerSectionTitle(dinnerText("Resulting grocery amounts"), symbol: "basket")
                }
            }
            if reviewsAllocations {
                Section(dinnerText("Resulting ingredient portions")) {
                    Text(dinnerText("Keep protected food as saved. Enter the resulting amount for every other group, including zero. Together they must equal each new ingredient total."))
                    ForEach(bindings) { snapshot in
                        let row = dinnerDraftBinding(snapshot, in: $bindings)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(snapshot.product).font(.headline)
                            Text(groups.first { $0.id == snapshot.groupID }?.name ?? snapshot.group.name)
                            if snapshot.group.isProtected {
                                Text(dinnerText("Protected group"))
                                Text(dinnerQuantity(snapshot.protectedQuantity, named: snapshot.product))
                            } else {
                                Text(dinnerText("Resulting amount for this group")).font(.caption).foregroundStyle(Theme.secondary)
                                TextField(dinnerText("Resulting amount for this group"), text: row.amount)
                                    .focused($editingAmount, equals: snapshot.id)
                                    .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .frame(minHeight: 44)
                                    .accessibilityIdentifier("dinnerManualBinding.\(snapshot.contributionID).\(snapshot.groupID)")
                                DinnerUnitPicker(unit: row.unit)
                            }
                        }
                    }
                    if bindings.contains(where: { $0.group.isProtected && $0.protectedQuantity == nil }) {
                        Text(dinnerText("The current protected amount is unresolved. Review the current ingredient quantities before changing this dinner."))
                    }
                }
            }
            if !editsPlan { Section { reviewButton.buttonStyle(PrimaryAction()) } }
            DinnerFeedback(model: model)
        }.navigationTitle(dinnerText(editsPlan ? "Change day and servings" : "Manual quantities")).dinnerAccess(model)
            .onAppear { if editsPlan && original == nil { original = draft } }
            .onChange(of: reviewSaved) { _, saved in
                // Closing a preview alone must never mark the draft as saved.
                if saved, let submitted {
                    // A later retry acknowledges the submitted values, even if the editor has since changed.
                    original = submitted.draft
                    self.submitted = nil
                }
            }
            .preference(key: DinnerManualEditsVisible.self, value: hasChanges)
            .navigationBarBackButtonHidden(hasChanges)
            .interactiveDismissDisabled(hasChanges)
            .toolbar {
                if hasChanges {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dinnerText("Cancel")) { confirmingDiscard = true }
                            .accessibilityIdentifier("dinner.occurrence.cancelEdit")
                    }
                }
            }
            .alert(dinnerText("Discard changes to this dinner?"), isPresented: $confirmingDiscard) {
                Button(dinnerText("Keep editing"), role: .cancel) {}
                Button(dinnerText("Discard changes"), role: .destructive) { dismiss() }
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneAction(visible: editingAmount != nil, title: dinnerText("Done")) { editingAmount = nil }
            .dinnerApplyPresentation(model, presented: $showPreview)
    }
}
struct DinnerGuestsView: View {
    @ObservedObject var model: DinnerFeatureModel
    let meal: MealOccurrence
    @State private var baseRevision: UUID?
    @State private var planningRevision: UUID
    @State private var bindings: [DinnerBindingDraft]
    @State private var groups: [DinnerGroupDraft]
    @State private var showPreview = false
    @Environment(\.closeDinnerDecision) private var closeDecision
    @State private var showCapturedPreview = false
    private struct GuestReview: Identifiable, Hashable {
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.shopID == rhs.shopID && lhs.actorID == rhs.actorID }
        func hash(into hasher: inout Hasher) { hasher.combine(id); hasher.combine(shopID); hasher.combine(actorID) }
        let id: UUID
        let shopID: UUID
        let planningRevision: UUID
        let scope: DinnerAccessContext.Scope
        let actorID: String
        let choice: CaptureGuestMealChoice
    }
    @State private var guestReview: GuestReview?
    private func authorized(_ review: GuestReview) -> Bool {
        guard model.editable, model.accessAvailable, model.shop?.id == review.shopID,
              model.shop?.revisionID == review.id, model.state.revisionID == review.planningRevision, let access = model.accessProvider(review.shopID) else { return false }
        return access.scope == review.scope && access.actorID == review.actorID
    }

    init(model: DinnerFeatureModel, meal: MealOccurrence) {
        self.model = model; self.meal = meal
        _baseRevision = State(initialValue: model.shop?.revisionID)
        _planningRevision = State(initialValue: model.state.revisionID)
        _groups = State(initialValue: meal.servingGroups.map(DinnerGroupDraft.init))
        let sources = meal.ingredientContributionIDs.compactMap { id in model.shop?.contributions.first { $0.id == id && $0.removedAt == nil } }
        _bindings = State(initialValue: sources.flatMap { source in meal.servingGroups.map { group in
            DinnerBindingDraft(contribution: source, group: group,
                existing: model.state.portionBindings.first { $0.occurrenceID == meal.id && $0.contributionID == source.id && $0.groupID == group.id })
        } })
    }
    @FocusState private var enteringServings: Bool
    @State private var keyboardVisible = false
    @State private var reviewAfterTyping = false
    private func reviewGuestTotals() {
        if enteringServings && keyboardVisible {
            reviewAfterTyping = true
            enteringServings = false
        } else { prepareGuestTotals() }
    }
    private func prepareGuestTotals() {
        do {
            guard model.shop?.revisionID == baseRevision, model.state.revisionID == planningRevision else { throw DinnerPlanningError.stalePreview }
            let values = try Dictionary(uniqueKeysWithValues: groups.map { ($0.id, try DinnerEntry.positive($0.servings)) })
            showPreview = model.previewGuests(occurrenceID: meal.id, servings: values, isolated: !model.paid)
        } catch { model.report(error) }
    }
    var body: some View {
        WorkingForm {
            if groups.isEmpty {
                Section { Text(dinnerText("This dinner has no named serving groups. Use manual quantity editing or choose a dinner with reviewed groups.")) }
            } else {
                Section {
                    DinnerBanner(dinnerText("How many will eat?"),
                        detail: dinnerText(model.paid
                            ? "Save each group’s current amounts first. Then enter the new serving totals to review how much to buy."
                            : "Explore new serving totals for free. To change groceries by hand, return to the dinner and choose Edit quantities manually."),
                        pose: .math)
                        .listRowInsets(EdgeInsets())
                }
                Section(dinnerText("Review the current ingredient portions")) {
                    Text(dinnerText("For every ingredient, enter the current amount assigned to each group. These amounts must total the current ingredient need. Enter zero explicitly when a group uses none."))
                    ForEach($bindings) { $binding in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(binding.product).font(.headline)
                            Text(dinnerFormat("%@ · %@ servings", binding.group.name, binding.group.servings.description))
                            TextField(dinnerText("Current amount for this group"), text: $binding.amount)
                                .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                            DinnerUnitPicker(unit: $binding.unit)
                            if binding.group.isProtected { Text(dinnerText("Protected group")) }
                        }.padding(.vertical, 5)
                    }
                    Button(dinnerText("Save reviewed ingredient bindings")) {
                        Task {
                            do {
                                guard model.shop?.revisionID == baseRevision, model.state.revisionID == planningRevision else { throw DinnerPlanningError.stalePreview }
                                if await model.saveBindings(try bindings.map { try $0.binding(occurrenceID: meal.id) }, occurrenceID: meal.id) {
                                    planningRevision = model.state.revisionID
                                }
                            }
                            catch { model.report(error) }
                        }
                    }.disabled(!model.editable)
                }
                Section(dinnerText("New serving totals")) {
                    Button(captureText("Review guest change")) {
                        guard let shop = model.shop, let access = model.accessProvider(shop.id),
                              let saved = shop.mealOccurrences.first(where: { $0.id == meal.id && $0.removedAt == nil }) else { return }
                        let choice = CaptureGuestMealChoice(id: saved.id, title: saved.title,
                            groups: saved.servingGroups.map { .init(id: $0.id, name: $0.name, currentServings: $0.servings, isProtected: $0.isProtected) })
                        guestReview = GuestReview(id: shop.revisionID, shopID: shop.id, planningRevision: model.state.revisionID, scope: access.scope, actorID: access.actorID, choice: choice)
                    }.disabled(!model.editable || !model.accessAvailable || groups.allSatisfy(\.isProtected))
                    ForEach($groups) { $group in
                        Text(group.name).font(.headline)
                        if group.isProtected {
                            Text(dinnerFormat("Protected servings: %@", group.servings))
                        } else { TextField(dinnerText("New total servings for this group"), text: $group.servings).keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled().focused($enteringServings).accessibilityIdentifier("dinnerGuestServings") }
                    }
                    Text(dinnerText("The assisted preview uses saved ingredient bindings. Protected groups remain unchanged."))
                    Button(model.paid ? dinnerText("Preview guest changes") : dinnerText("Explore guest changes without applying")) {
                        reviewGuestTotals()
                    }.buttonStyle(PrimaryAction()).disabled(!model.editable)
                }
            }
            DinnerFeedback(model: model)
        }.navigationTitle(dinnerText("Guests and protected portions")).dinnerAccess(model, keepsOrigin: true)
            .scrollDismissesKeyboard(.immediately)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in keyboardVisible = true }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                keyboardVisible = false
                if reviewAfterTyping { reviewAfterTyping = false; prepareGuestTotals() }
            }
             .toolbar {
                if groups.contains(where: { !$0.isProtected }) {
                    ToolbarItem(placement: .primaryAction) {
                        Button(dinnerText("Review"), action: reviewGuestTotals)
                            .disabled(!model.editable).accessibilityIdentifier("dinnerGuestPreview")
                    }
                }
            }
            .navigationDestination(item: $guestReview) { review in
                    GuestCaptureReviewView(meals: [review.choice], dismissAfterPreview: false, cancelDecision: closeDecision, authorize: { authorized(review) }) { result in
                        guard authorized(review) else { return }
                        showCapturedPreview = model.previewGuestTotal(occurrenceID: result.occurrenceID, groupID: result.groupID,
                            total: result.total, reviewedRevision: review.id)
                    }.dinnerApplyPresentation(model, presented: $showCapturedPreview)
            }
            .dinnerApplyPresentation(model, presented: $showPreview)
    }
}
struct DinnerNoteView: View {
    @ObservedObject var model: DinnerFeatureModel
    let day: MealDay
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.locale) private var locale
    @FocusState private var editingText: Bool
    @State private var id = UUID()
    @State private var original: DinnerWeekNote?
    @State private var initialEditor: DinnerFeatureModel.EditorIdentity?
    @State private var kind = DinnerWeekNote.Kind.away
    @State private var text = ""
    private enum NoteDestination { case edit(DinnerWeekNote), new, close }
    @State private var pendingDestination: NoteDestination?
    private var hasEdits: Bool { kind != (original?.kind ?? .away) || text != (original?.text ?? "") }
    @Environment(\.dismiss) private var dismiss
    private var editingDay: MealDay { original?.day ?? day }

    init(model: DinnerFeatureModel, day: MealDay) {
        self.model = model
        self.day = day
        _initialEditor = State(initialValue: model.editorIdentity)
    }

    var body: some View {
        if let initialEditor, model.editorIdentity == initialEditor {
            editor(for: initialEditor)
        } else {
            Text(dinnerText("Planning access changed or expired. Reconnect and review again.")).padding()
        }
    }

    private func editor(for identity: DinnerFeatureModel.EditorIdentity) -> some View {
        let notes = model.state.weekNotes.filter { $0.shopID == identity.shopID && $0.day.hasSameCivilDate(as: day) }
        return WorkingForm {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text(DinnerWeekDate.label(editingDay, locale: locale)).marketJournalTitle(.title2)
                    if let shop = model.shop {
                        JournalSourceLabel(kind: .shoppingList, title: shop.title).foregroundStyle(Theme.secondary)
                    }
                    if editingDay.timeZoneIdentifier != day.timeZoneIdentifier {
                        Text(dinnerFormat("Saved time zone: %@", DinnerWeekDate.zoneLabel(editingDay, locale: locale)))
                            .font(.caption).foregroundStyle(Theme.secondary)
                    }
                }.dinnerPaper().listRowInsets(EdgeInsets())
                if !notes.isEmpty {
                    Text(dinnerText("Choose a note to edit, or write a new one below."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    ForEach(notes) { note in
                        Button { if original?.id != note.id { navigate(.edit(note)) } } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(dinnerNoteKind(note.kind), systemImage: original?.id == note.id ? "checkmark.circle.fill" : "note.text")
                                    .font(.headline)
                                if !note.text.isEmpty { Text(verbatim: note.text) }
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(original?.id == note.id ? .isSelected : [])
                    }
                    if original != nil {
                        Button(dinnerText("New day note")) { navigate(.new) }
                    }
                }
            }
            Section(dinnerText(original == nil ? "New day note" : "Edit day note")) {
                Picker(dinnerText("Note type"), selection: $kind) {
                    ForEach([DinnerWeekNote.Kind.away, .guests, .side, .carryoverReview], id: \.self) { Text(dinnerNoteKind($0)).tag($0) }
                }
                WorkingField(dinnerText("Notes"), onTitleTap: { editingText = true }) {
                    TextField(dinnerText("Notes"), text: $text, axis: .vertical)
                        .focused($editingText).textFieldStyle(WorkingInputStyle())
                }
                Text(dinnerText("A day note does not remove or rescale chosen dinners. Review those changes separately."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button(dinnerText("Save day note")) {
                    editingText = false
                    let note = DinnerWeekNote(id: original?.id ?? id, shopID: identity.shopID, day: editingDay, kind: kind, text: text)
                    let reviewed = original
                    Task {
                        if await model.saveNote(note, replacing: reviewed, editor: identity) { dismiss() }
                    }
                }.buttonStyle(PrimaryAction()).disabled(!model.editable)
            }
            if kind == .away || kind == .carryoverReview {
                Section { DinnerAwayCarryoverLink(model: model, day: editingDay) }
            }
            Section(dinnerText("Adjust plans for this day")) {
                if let meals = try? model.currentMeals(pickup: pickup) {
                    ForEach(meals.on(editingDay)) { meal in
                        NavigationLink(meal.title) {
                            DinnerOccurrenceView(model: model, occurrenceID: meal.id)
                        }
                    }
                    ForEach(meals.cooked(on: editingDay)) { claim in
                        NavigationLink { DinnerCookedPortionsView(model: model, id: claim.id) } label: {
                            DinnerCookedPortionsLabel(claim: claim)
                        }
                    }
                } else {
                    Text(currentDinnerText("Current dinners could not be verified. Reopen the same pickup and review its saved changes."))
                }
                NavigationLink(dinnerText("Protect a lunch or side")) {
                    DinnerReservationView(model: model, day: editingDay)
                }.accessibilityIdentifier("dinner.day.protectLunch")
            }
            DinnerFeedback(model: model)
        }.navigationTitle(dinnerText("Day note")).dinnerAccess(model, keepsOrigin: true)
            .navigationBarBackButtonHidden(hasEdits)
            .toolbar {
                if hasEdits {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dinnerText("Cancel")) { navigate(.close) }.disabled(model.busy)
                    }
                }
            }
            .alert(dinnerText("Discard changes to this note?"), isPresented: Binding(
                get: { pendingDestination != nil }, set: { if !$0 { pendingDestination = nil } }),
                presenting: pendingDestination) { target in
                Button(dinnerText("Discard changes"), role: .destructive) { navigate(target, discard: true) }
                Button(dinnerText("Keep editing"), role: .cancel) {}
            }
            .keyboardDoneAction(visible: editingText, title: dinnerText("Done"), identifier: "dinnerNoteKeyboardDone") {
                editingText = false
            }
    }

    private func navigate(_ target: NoteDestination, discard: Bool = false) {
        editingText = false
        if hasEdits && !discard { pendingDestination = target; return }
        switch target {
        case .edit(let note): original = note; kind = note.kind; text = note.text
        case .new: original = nil; kind = .away; text = ""
        case .close: dismiss()
        }
    }
}
struct DinnerReservationView: View {
    private enum Field: Hashable { case food, amount, purpose }
    @ObservedObject var model: DinnerFeatureModel
    @FocusState private var field: Field?
    @State private var name = ""
    @State private var amount = ""
    @State private var unit = UnitOfMeasure.count
    @State private var purpose = ""
    @State private var scheduled: Bool
    @State private var date: Date
    @State private var calendarZone: String
    @State private var initialEditor: DinnerFeatureModel.EditorIdentity?
    @State private var parent: UUID?
    @State private var showPreview = false
    init(model: DinnerFeatureModel, day: MealDay? = nil) {
        self.model = model
        _scheduled = State(initialValue: day != nil)
        _date = State(initialValue: day?.date ?? Date())
        _calendarZone = State(initialValue: day?.timeZoneIdentifier ?? model.shop?.basis.timeZoneIdentifier ?? TimeZone.current.identifier)
        _initialEditor = State(initialValue: model.editorIdentity)
    }

    var body: some View {
        if let initialEditor, model.editorIdentity == initialEditor {
            ScrollViewReader { scroll in form(scroll) }
        } else {
            Text(dinnerText("Planning access changed or expired. Reconnect and review again.")).padding()
        }
    }

    private func advance(to target: Field, using scroll: ScrollViewProxy) {
        scroll.scrollTo(target, anchor: .center)
        field = target
    }

    private func form(_ scroll: ScrollViewProxy) -> some View {
        WorkingForm {
            Section {
                if let shop = model.shop {
                    JournalSourceLabel(kind: .shoppingList, title: shop.title).foregroundStyle(Theme.secondary)
                }
                Picker(dinnerText("Existing source"), selection: $parent) {
                    Text(dinnerText("Add a separate grocery need")).tag(UUID?.none)
                    ForEach((model.shop?.contributions ?? []).filter { $0.removedAt == nil && $0.source.canSupplyExistingQuantity }) { source in
                        Text(dinnerFormat("%@ · %@", source.productName, dinnerQuantity(source.quantity, named: source.productName))).tag(Optional(source.id))
                    }
                }
                Text(dinnerText(parent == nil ? "This adds the amount below to the grocery list." : "This sets aside part of the selected grocery amount. Check that it is the same food."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } header: {
                DinnerSectionTitle(dinnerText("Where will the food come from?"), symbol: "basket")
            }
            Section {
                WorkingField(dinnerText("Food name")) {
                    TextField(dinnerText("Food name"), text: $name).focused($field, equals: .food)
                        .submitLabel(.next).onSubmit { advance(to: .amount, using: scroll) }.textFieldStyle(WorkingInputStyle())
                }
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { field = .food })
                .id(Field.food)
                WorkingField(dinnerText("Protected amount")) {
                    TextField(dinnerText("Protected amount"), text: $amount).focused($field, equals: .amount)
                        .submitLabel(.next).onSubmit { advance(to: .purpose, using: scroll) }
                        .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .textFieldStyle(WorkingInputStyle())
                }
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { field = .amount })
                .id(Field.amount)
                DinnerUnitPicker(unit: $unit)
                WorkingField(dinnerText("Purpose, such as lunch")) {
                    TextField(dinnerText("Purpose, such as lunch"), text: $purpose).focused($field, equals: .purpose)
                        .submitLabel(.done).onSubmit { field = nil }.textFieldStyle(WorkingInputStyle())
                }
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { field = .purpose })
                .id(Field.purpose)
                Toggle(dinnerText("Assign a date"), isOn: $scheduled)
                if scheduled {
                    DatePicker(dinnerText("Needed date"), selection: $date, displayedComponents: .date)
                        .environment(\.timeZone, TimeZone(identifier: calendarZone) ?? .current)
                }
            }
            Section {
                Button(dinnerText("Review protected need")) {
                    field = nil
                    do {
                        guard let quantity = try DinnerEntry.quantity(amount, unit: unit) else { throw DomainError.invalidNumber }
                        let day = try DinnerEntry.date(date, zone: calendarZone, scheduled: scheduled)
                        showPreview = model.prepare([.reserve(DinnerReservation(name: name, quantity: quantity, purpose: purpose, day: day, withinContributionID: parent))])
                    } catch { model.report(error) }
                }.buttonStyle(PrimaryAction()).disabled(!model.editable)
            }
            DinnerFeedback(model: model)
        }.navigationTitle(dinnerText("Protect food")).dinnerAccess(model, keepsOrigin: true)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let active = field {
                    HStack {
                        if active != .purpose {
                            Button { advance(to: active == .food ? .amount : .purpose, using: scroll) } label: {
                                ViewThatFits(in: .horizontal) {
                                    Text(tonightText("Next")).fixedSize()
                                    Image(systemName: "arrow.forward")
                                }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel(tonightText("Next"))
                            .accessibilityIdentifier("dinnerReservationKeyboardNext")
                        }
                        Spacer()
                        Button { field = nil } label: {
                            Text(dinnerText("Done")).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("dinnerReservationKeyboardDone")
                    }
                    .font(.body.weight(.semibold))
                    .padding(.horizontal)
                    .background(.bar)
                }
            }
            .dinnerApplyPresentation(model, presented: $showPreview)
    }
}
