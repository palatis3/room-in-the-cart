import SwiftUI
import CoreDomain

/// This entry owns a live private-workspace lease. Shared recovery requires the
/// server command described by the recovery contract and is not routed here.
struct PickupMealRecoveryEntry: View {
    @ObservedObject var model: PickupModel
    @ObservedObject var ledger: LedgerModel
    let pickupID: UUID
    var occurrenceID: UUID? = nil
    var carryoverPlanner: DinnerFeatureModel? = nil
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.guardianChildCoordinator) private var guardianChild
    @State private var session = PickupStockReviewSession()
    @State private var leaseID = UUID()
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            if currentAuthority() != nil {
                switch definitions {
                case .success(let values):
                    let visible = values.filter { occurrenceID == nil || $0.meal.id == occurrenceID }
                    if visible.isEmpty {
                        Text(recoveryText("No exactly linked dinner is available for replacement."))
                    } else {
                        pickupSummary(visible)
                    }
                    ForEach(visible, id: \.meal.id) { value in
                        Section {
                            PickupRecoveryMealSummary(definition: value, allocation: model.stockAllocation,
                                                      carryovers: model.journey?.awayCarryovers ?? [], compact: true)
                            if model.journey?.mealRecovery?.domain.events.contains(where: { $0.request.target.id == value.meal.id }) == true {
                                NavigationLink(recordsText("Cook this dinner")) {
                                    ChosenDinnerCookingEntry(ledger: ledger, pickup: model, shopID: pickupID, mealID: value.meal.id) {
                                        guard currentAuthority() != nil,
                                              let current = try model.recoveryDefinitions().first(where: { $0.meal.id == value.meal.id }),
                                              model.journey?.mealRecovery?.domain.events.contains(where: { $0.request.target.id == value.meal.id }) == true
                                        else { throw PickupMealRecoveryError.sourceChanged }
                                        return try DinnerCookingPage(recovered: current)
                                    }
                                }.accessibilityIdentifier("cooking.openReplacement")
                                if model.pantryIsActive {
                                    NavigationLink(cookCompletionText("Record cooking and leftovers")) {
                                        CookCompletionEntry(ledger: ledger, pickup: model, shopID: pickupID, mealID: value.meal.id)
                                    }.accessibilityIdentifier("dinner.cookCompletion")
                                }
                            }
                            if model.journey?.closedAt == nil {
                                if model.journey?.mealRecovery?.domain.events.contains(where: { $0.request.target.id == value.meal.id }) == true {
                                    NavigationLink(dinnerText("Move this dinner")) {
                                        PickupRecoveryCalendarView(model: model, original: value, currentAuthority: currentAuthority)
                                            .id(leaseID)
                                    }.accessibilityIdentifier("mealRecovery.move." + value.meal.id.uuidString)
                                }
                                if let history = model.journey?.mealRecovery,
                                   let event = history.domain.events.last(where: { $0.request.target.id == value.meal.id }),
                                   history.definitions.contains(where: { $0.operationID == event.id && $0.undoOf == nil }) {
                                    NavigationLink(recoveryText("Review Undo for this dinner swap")) {
                                        PickupRecoveryUndoView(model: model, forward: event.id,
                                            currentAuthority: { acceptedAuthority() ?? currentAuthority() })
                                            .id(leaseID)
                                    }.accessibilityIdentifier("mealRecovery.undo." + value.meal.id.uuidString)
                                }
                                let manualTitle = recoveryText("Write a replacement")
                                let manualLabel = String.localizedStringWithFormat(recoveryText("Replace %@"), value.meal.title)
                                NavigationLink {
                                    PickupMealRecoveryEditor(model: model, original: value,
                                        currentAuthority: currentAuthority)
                                        .id(leaseID)
                                } label: {
                                    ShopActionLabel(manualTitle, systemImage: "square.and.pencil")
                                }
                                .accessibilityLabel(manualLabel)
                                .accessibilityInputLabels([Text(manualTitle), Text(manualLabel)])
                                .accessibilityIdentifier("mealRecovery.target." + value.meal.id.uuidString)
                                if let carryoverPlanner {
                                    DinnerAwayCarryoverLink(model: carryoverPlanner, occurrenceID: value.meal.id)
                                }
                                if membership.model?.hasPaidAccess == true {
                                    let acceptedTitle = recoveryText("Choose an accepted dinner")
                                    let acceptedLabel = String.localizedStringWithFormat(recoveryText("Choose an accepted dinner for %@"), value.meal.title)
                                    NavigationLink {
                                        acceptedDinners(for: value)
                                    } label: {
                                        ShopActionLabel(acceptedTitle, systemImage: "book")
                                    }
                                    .accessibilityLabel(acceptedLabel)
                                    .accessibilityInputLabels([Text(acceptedTitle), Text(acceptedLabel)])
                                    .accessibilityIdentifier("mealRecovery.accepted." + value.meal.id.uuidString)
                                }
                            }
                        } header: {
                            DinnerSectionTitle(value.meal.title, symbol: "fork.knife")
                        }
                    }
                case .failure:
                    if model.journey?.mealSource == nil {
                        Text(recoveryText("This pickup was saved without the original dinner links. In Shop, open Repair a meal to review portions and save manual instructions."))
                    } else {
                        Text(recoveryText("The original meal links cannot be verified. Review the source pickup before replacing a dinner."))
                    }
                }
            } else {
                Text(recoveryText("Return to the same unlocked private pickup to review its dinners."))
            }
        }
        .navigationTitle(recoveryText("Current dinners after arrival"))
        .onAppear { refreshBoundary() }
        .onChange(of: presentation) { _, _ in refreshBoundary() }
        .onChange(of: membership.model?.hasPaidAccess) { _, _ in rotateLease() }
        .onChange(of: model.selectedID) { _, _ in rotateLease() }
        .onChange(of: ledger.shop?.revisionID) { _, _ in rotateLease() }
        .onChange(of: ledger.sourceWorkspaceID) { _, _ in rotateLease() }
    }
    @ViewBuilder private func pickupSummary(_ meals: [PickupRecoveryMealDefinition]) -> some View {
        let paid = membership.model?.hasPaidAccess == true
        let closed = model.journey?.closedAt != nil
        Section {
            if closed {
                DinnerBanner(recoveryText("Saved dinners"),
                    detail: recoveryText("This pickup is closed. You can read its saved dinner instructions."),
                    pose: .book)
                    .listRowInsets(EdgeInsets())
            } else {
                let shortage = firstShortage(meals)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            BrandScopeLabel(recoveryText("Private pickup"), systemImage: "lock")
                            Text(shortage ?? recoveryText("Check the food for each dinner"))
                                .marketJournalTitle(.title2)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !typeSize.isAccessibilitySize { DinnerPear(.cook, size: 64) }
                    }
                    Text(recoveryText(paid
                        ? "Use an accepted dinner with your plan or write a replacement for free."
                        : "Manual changes are free. You can read saved instructions. Choosing an accepted dinner needs paid access."))
                        .font(.subheadline).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(paid ? "mealRecovery.savedAccess" : "mealRecovery.manualAccess")
                }
                .dinnerPaper(shortage == nil ? DinnerTint.lavender : DinnerTint.honey)
                .listRowInsets(EdgeInsets())
                if shortage != nil, occurrenceID == nil, ledger.shop?.id == pickupID,
                   let start = DinnerWeekRepair.pickupStart(meals, pickup: model, ledger: ledger) {
                    NavigationLink {
                        DinnerPlanningEntry(destination: .repairWeek(start), expectedShopID: pickupID)
                    } label: {
                        ShopActionLabel(HouseholdTool.weekRepair.title,
                                        detail: weekRepairText("See which dinners can wait for missing groceries."),
                                        systemImage: HouseholdTool.weekRepair.symbol)
                    }.accessibilityIdentifier("mealRecovery.weekRepair")
                }
            }
        }
    }

    private func firstShortage(_ meals: [PickupRecoveryMealDefinition]) -> String? {
        guard let allocation = model.stockAllocation else { return nil }
        for definition in meals {
            for item in definition.meal.ingredients {
                guard let coverage = allocation.demands.first(where: { $0.id == item.need.id }),
                      let amount = coverage.shortfall, amount > .zero else { continue }
                return String.localizedStringWithFormat(recoveryText("%@ · Short %@ of %@"),
                    definition.meal.title, pQuantity(amount, unit: coverage.unit), item.foodName)
            }
        }
        return nil
    }

    private func acceptedDinners(for original: PickupRecoveryMealDefinition) -> some View {
        let library = ledger.workspace.dinnerPlanning.acceptedDinners.filter(\.acceptedFallback)
        return WorkingForm {
            if acceptedAuthority() != nil {
                DinnerBanner(original.meal.title,
                    detail: recoveryText("Choose a dinner to check its ingredients and portions."),
                    pose: .book)
                    .listRowInsets(EdgeInsets())
                if library.isEmpty { Text(recoveryText("No accepted dinners yet. Go back to write a replacement.")) }
                ForEach(library) { dinner in
                    NavigationLink {
                        if let draft = try? PickupRecoveryDraft(original, using: dinner.template) {
                            PickupMealRecoveryEditor(model: model, original: original, initialDraft: draft,
                                currentAuthority: acceptedAuthority)
                                .id("\(leaseID)/\(dinner.id)/\(dinner.template.revision)")
                        } else {
                            Text(recoveryText("Review the saved recipe’s quantities, serving groups and exclusions before using it for this dinner."))
                        }
                    } label: {
                        ShopActionLabel(dinner.template.title,
                            detail: dinnerFormat("Servings: %@", dinner.template.servings.description),
                            systemImage: "fork.knife")
                    }
                    .accessibilityLabel(dinner.template.title)
                    .accessibilityValue(dinnerFormat("Servings: %@", dinner.template.servings.description))
                }
            } else { Text(dinnerText("This assisted tool requires paid access. Manual dinner editing remains available.")) }
        }.navigationTitle(recoveryText("Accepted dinners"))
    }
    private func acceptedAuthority() -> PickupRecoveryAuthority? {
        guard membership.model?.hasPaidAccess == true, var authority = currentAuthority() else { return nil }
        authority.permitsAcceptedDinner = true
        return authority
    }
    private var definitions: Result<[PickupRecoveryMealDefinition], Error> {
        Result { try model.recoveryDefinitions() }
    }
    private var presentation: PickupStockReviewPresentation {
        .current(workspaceID: model.sourceWorkspaceID, localActorID: access.localActorID,
            workspaceUnlocked: access.unlocked, sceneActive: scenePhase == .active,
            childPresented: guardianChild?.presented == true, household: household)
    }
    private func currentAuthority() -> PickupRecoveryAuthority? {
        guard session.scope(for: presentation) != nil, ledger.ready, !ledger.saving,
              !ledger.hasPendingSave, model.ready, model.selectedID == pickupID,
              model.journey?.id == pickupID, ledger.shop?.id == pickupID,
              let workspace = ledger.sourceWorkspaceID, let revision = ledger.shop?.revisionID else { return nil }
        return .init(presentation: presentation, ledgerWorkspaceID: workspace,
            ledgerRevisionID: revision, selectedPickupID: pickupID, leaseID: leaseID)
    }
    private func refreshBoundary() {
        if session.refresh(presentation) { rotateLease() }
    }
    private func rotateLease() { leaseID = UUID() }
}

private struct PickupRecoveryUndoView: View {
    @ObservedObject var model: PickupModel
    let forward: UUID
    let currentAuthority: () -> PickupRecoveryAuthority?
    @Environment(\.dismiss) private var dismiss
    @State private var review: PickupMealRecoveryReview?
    @State private var message: String?
    @State private var repeatAgreed = false
    @State private var acceptsOpenNeeds = false
    @State private var busy = false
    var body: some View {
        WorkingForm {
            if let review, currentAuthority() == review.authority {
                Section {
                    PickupAmountRow(recoveryText("Current dinner"), review.domain.request.target.title)
                }
                Section {
                    Text(review.definition.meal.title).marketJournalTitle(.title2)
                        .accessibilityIdentifier("mealRecovery.restoredTitle")
                    PickupRecoveryMealSummary(definition: review.definition, allocation: review.domain.afterAllocation,
                        carryovers: model.journey?.awayCarryovers ?? [])
                    Text(recoveryText("This saves a new set of dinner instructions. Your original order, receipts and charges keep their recorded values."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } header: { DinnerSectionTitle(recoveryText("Dinner to restore"), symbol: "arrow.uturn.backward") }
                Section {
                    ForEach(review.domain.afterAllocation.demands, id: \.id) { demand in
                        if let name = review.domain.after.demands.first(where: { $0.id == demand.id })?.name {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: name).font(.headline)
                                RecoveryAllocationLine(coverage: demand)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                } header: { DinnerSectionTitle(recoveryText("Food after Undo"), symbol: "basket") }
                Section {
                    if review.domain.repeatRequired {
                        Toggle(recoveryText("I agree if this replacement repeats an accepted meal"), isOn: $repeatAgreed)
                    }
                    if !review.domain.feasible {
                        Toggle(recoveryText("I accept that unresolved food or timing remains open"), isOn: $acceptsOpenNeeds)
                    }
                    Button(recoveryText("Confirm Undo of this dinner swap")) {
                        var approved = review
                        approved.domain = review.domain.confirming(repeatMeal: repeatAgreed, extraTrip: false, unresolved: acceptsOpenNeeds)
                        busy = true
                        Task {
                            let saved = await model.applyMealRecovery(approved, currentAuthority: currentAuthority)
                            busy = false
                            if saved { dismiss() }
                            else { self.review = nil; message = recoveryText("This dinner or its food changed. Review its current instructions before undoing the swap.") }
                        }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(busy || (review.domain.repeatRequired && !repeatAgreed) || (!review.domain.feasible && !acceptsOpenNeeds))
                    .accessibilityIdentifier("mealRecovery.confirmUndo")
                }
            } else {
                if let message {
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Theme.warningSurface)
                }
                Button(recoveryText("Review the saved swap again")) { Task { await prepare() } }.disabled(busy)
            }
        }.navigationTitle(recoveryText("Undo dinner swap")).task { await prepare() }
    }
    @MainActor private func prepare() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        review = nil; message = nil; repeatAgreed = false; acceptsOpenNeeds = false
        guard let expected = currentAuthority() else { message = recoveryText("Reopen the pickup in the same private workspace."); return }
        if model.pantryIsActive {
            guard await model.refreshPantryStock() else {
                message = recoveryText("This dinner or its food changed. Review its current instructions before undoing the swap.")
                return
            }
        }
        guard !Task.isCancelled, let authority = currentAuthority(), authority == expected else { message = recoveryText("Reopen the pickup in the same private workspace."); return }
        do { review = try model.prepareRecoveryUndo(forward: forward, authority: authority) }
        catch PickupRecoveryUndoError.actor { message = recoveryText("The adult who saved this swap must review its Undo.") }
        catch PickupRecoveryUndoError.stock { message = recoveryText("The food counts or reservations used by this swap changed. Review the current food before choosing another dinner.") }
        catch PickupRecoveryUndoError.cooked { message = recoveryText("This dinner has a cooking record. Review what was cooked before replacing it.") }
        catch PickupRecoveryUndoError.repair { message = recoveryText("A separate repair instruction belongs to one of these dinners. Review it before choosing another dinner.") }
        catch MealRecoveryError.protectedAllocation { message = recoveryText("Restoring this dinner would change food already allocated to another need. Review the affected meals and reservations.") }
        catch PickupRecoveryUndoError.constraints { message = recoveryText("The earlier dinner does not meet the current reviewed meal requirements.") }
        catch { message = recoveryText("This dinner or its food changed. Review its current instructions before undoing the swap.") }
    }
}

private struct PickupRecoveryMealSummary: View {
    let definition: PickupRecoveryMealDefinition
    let allocation: StockAllocationResult?
    let carryovers: [AwayCarryoverRecord]
    var compact = false
    @Environment(\.locale) private var locale
    var body: some View {
        let meal = definition.meal
        ForEach(meal.ingredients, id: \.need.id) { item in
            VStack(alignment: .leading, spacing: 6) {
                Text(item.foodName + " · " + pQuantity(item.need.amount)).font(.headline).monospacedDigit()
                if item.need.priority == .protected { BrandScopeLabel(recoveryText("Protected · unchanged"), systemImage: "shield") }
                if let rule = definition.ingredientRules.first(where: { $0.needID == item.need.id }) {
                    if !rule.notes.isEmpty { Text(rule.notes) }
                    if !rule.exclusions.isEmpty { Text(recoveryText("Keep these exclusions") + ": " + pExclusions(rule.exclusions)).fixedSize(horizontal: false, vertical: true) }
                }
                let transfers = carryovers.filter { $0.intent.sourceNeed.id == item.need.id && ($0.phase == .completed || $0.phase == .reserved) }
                ForEach(transfers) { record in
                    Text(pTr("Reserved for carryover") + ": " + pQuantity(record.intent.plan.link.quantity) + " · " + dinnerDay(record.intent.plan.day))
                }
                let coverage = allocation?.demands.first { $0.id == item.need.id }
                if coverage != nil || transfers.isEmpty { RecoveryAllocationLine(coverage: coverage) }
            }.accessibilityElement(children: .combine)
                .accessibilityIdentifier("mealRecovery.need." + item.need.id.uuidString)
        }
        PickupAmountRow(recoveryText("Servings"), meal.servings.description)
        if let day = meal.scheduledDay {
            Text(DinnerWeekDate.label(day, locale: locale))
        }
        if !compact || meal.due != nil { zone }
        if let deadline = meal.due {
            PickupAmountRow(recoveryText("Needed by"), recoveryDate(deadline, zone: meal.timeZoneID))
        } else {
            Text(compact ? recoveryText("No deadline saved") : recoveryText("Deadline unknown · timing remains conditional"))
        }
        ForEach(definition.groups) { group in
            Text(group.name + ": " + group.servings.description +
                (group.isProtected ? " · " + recoveryText("Protected") : ""))
        }
        if !meal.exclusions.isEmpty { Text(recoveryText("Keep these exclusions") + ": " + pExclusions(meal.exclusions)).fixedSize(horizontal: false, vertical: true) }
        if compact {
            DisclosureGroup {
                if meal.due == nil { zone }
                preparation
            } label: {
                Text(recoveryText("Prep time and notes"))
                    .frame(minHeight: 44, alignment: .leading)
            }
            .accessibilityIdentifier("mealRecovery.prep." + meal.id.uuidString)
        } else {
            preparation
        }
    }

    private var zone: some View {
        let meal = definition.meal
        return Text(meal.scheduledDay.map { DinnerWeekDate.zoneLabel($0, locale: locale) } ?? meal.timeZoneID)
            .font(.subheadline).foregroundStyle(Theme.secondary)
    }

    @ViewBuilder private var preparation: some View {
        let meal = definition.meal
        if let minutes = meal.remainingElapsedMinutes {
            Text(pTr("Saved elapsed preparation minutes") + ": " + String(minutes))
        } else { Text(pTr("Remaining preparation time unknown")) }
        if let minutes = meal.requiredLeadMinutes {
            Text(pTr("Required advance preparation (minutes)") + ": " + String(minutes))
        }
        if meal.advanceStepsCompleted { Text(pTr("Advance preparation confirmed complete")) }
        if !definition.notes.isEmpty { Text(definition.notes) }
        if let source = definition.sourceURL { Text(source).textSelection(.enabled) }
    }
}

private func recoveryDate(_ date: Date, zone: String) -> String {
    date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened,
        timeZone: TimeZone(identifier: zone) ?? .current))
}

/// Keep the shortfall explicit even at zero. An unreadable amount never looks covered.
private struct RecoveryAllocationLine: View {
    let coverage: StockDemandCoverage?
    var prefix: String? = nil
    var previous = false

    var body: some View {
        let allocated = coverage.flatMap { row in row.allocated.map { pQuantity($0, unit: row.unit) } } ?? recoveryText("Unresolved")
        let shortfall = coverage.flatMap { row in row.shortfall.map { pQuantity($0, unit: row.unit) } } ?? recoveryText("Unresolved")
        let needsReview = coverage?.shortfall != Rational.zero || coverage?.allocated == nil
        let amounts = recoveryText("Allocated") + ": " + allocated + " · " + recoveryText("Still short") + ": " + shortfall
        let text = (prefix.map { $0 + ": " } ?? "") + amounts
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: text)
                .font(previous ? .subheadline : .body.weight(.medium)).monospacedDigit()
                .foregroundStyle(previous ? Theme.secondary : (needsReview ? Theme.warning : Theme.ink))
            if !previous, let coverage {
                ForEach(coverage.issues, id: \.self) { issue in
                    Text(pTr(issue.rawValue)).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The editor captures metadata and explicit matching; the adapter owns stock
/// evidence, validation, allocations, authority, persistence and exact replay.
private struct PickupMealRecoveryEditor: View {
    @ObservedObject var model: PickupModel
    let original: PickupRecoveryMealDefinition
    let currentAuthority: () -> PickupRecoveryAuthority?
    @State private var draftAuthority: PickupRecoveryAuthority?
    @State private var draft: PickupRecoveryDraft
    @State private var review: PickupMealRecoveryReview?
    private struct PreviewFailure: Identifiable {
        let id = UUID()
        let message: String
    }
    @State private var previewFailure: PreviewFailure?
    @State private var lastFocusedFailure: UUID?
    @AccessibilityFocusState private var failureFocus: UUID?
    @State private var agreesTrip = false
    @State private var agreesRepeat = false
    @State private var acceptsUnresolved = false
    @State private var effectsReviewed = false
    @State private var applied = false
    @FocusState private var focused: String?
    @AccessibilityFocusState private var resultFocused: Bool

    init(model: PickupModel, original: PickupRecoveryMealDefinition, initialDraft: PickupRecoveryDraft? = nil,
         currentAuthority: @escaping () -> PickupRecoveryAuthority?) {
        self.model = model; self.original = original; self.currentAuthority = currentAuthority
        _draft = State(initialValue: initialDraft ?? PickupRecoveryDraft(original))
        _draftAuthority = State(initialValue: currentAuthority())
    }
    var body: some View {
        ScrollViewReader { scroll in
            editorForm
                .task(id: previewFailure?.id) {
                    guard let failure = previewFailure else { return }
                    // The form inserts the row after the failed attempt. Scroll to its
                    // leading edge so even a long translation starts above the inset.
                    await Task.yield()
                    guard !Task.isCancelled, previewFailure?.id == failure.id else { return }
                    scroll.scrollTo(failure.id, anchor: .top)
                }
        }
    }

    private var editorForm: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            if liveAuthority() == nil {
                Text(recoveryText("Return to the same unlocked private pickup to review its dinners."))
            } else if applied {
                Section {
                    let current = try? model.recoveryDefinitions().first(where: { $0.meal.id == original.meal.id })
                    if let current {
                        DinnerBanner(current.meal.title, detail: recoveryText("Saved on this iPhone"), pose: .checked)
                            .listRowInsets(EdgeInsets())
                    }
                    Text(recoveryText("Dinner replacement saved. The original purchase is unchanged."))
                        .accessibilityFocused($resultFocused).accessibilityIdentifier("mealRecovery.saved")
                    if let current {
                        PickupRecoveryMealSummary(definition: current, allocation: model.stockAllocation, carryovers: model.journey?.awayCarryovers ?? [])
                    }
                }
            } else if let review {
                reviewSections(review)
            } else {
                if let failure = previewFailure {
                    Text(failure.message)
                        .foregroundStyle(Theme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .listRowBackground(Theme.errorSurface)
                        .accessibilityIdentifier("mealRecovery.error")
                        .accessibilityFocused($failureFocus, equals: failure.id)
                        .id(failure.id)
                        .task(id: failure.id) {
                            // Focus announces the visible message once per attempt,
                            // including consecutive failures with identical wording.
                            await Task.yield()
                            guard !Task.isCancelled, previewFailure?.id == failure.id,
                                  lastFocusedFailure != failure.id else { return }
                            lastFocusedFailure = failure.id
                            failureFocus = failure.id
                        }
                }
                editorSections
            }
        }
        // Each step starts at its own heading, even after scrolling a long editor.
        .id(applied ? "saved" : review == nil ? "edit" : "review")
        .navigationTitle(recoveryText("Replace a whole dinner"))
        .environment(\.timeZone, TimeZone(identifier: original.meal.timeZoneID) ?? .current)
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if draft.identityReviewed && focused == nil && !applied && review == nil && liveAuthority() != nil {
                previewButton.padding(.horizontal, 16).padding(.vertical, 8).background(Theme.canvas)
            }
        }
        .toolbar {
            if focused != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(tr("Done")) { focused = nil }
                }
            }
        }
        .disabled(model.saving)
        .onChange(of: model.journey?.revision) { _, _ in
            guard liveAuthority() != nil, let review, let history = model.journey?.mealRecovery,
                  history.domain.events.contains(where: { $0.request == confirmed(review).domain.request }),
                  history.definitions.contains(where: { $0.operationID == review.id && $0.definition == review.definition }) else { return }
            applied = true
            self.review = nil
            resultFocused = true
        }
        .onChange(of: draft.rows) { _, _ in draft.identityReviewed = false }
        .onChange(of: draft) { _, _ in previewFailure = nil }
    }
    @ViewBuilder private var editorSections: some View {
        Section {
            WorkingRecordHeading(original.meal.title,
                detail: recoveryText("Check what each meal still needs. Your order and charges stay the same."),
                systemImage: "fork.knife")
            DisclosureGroup(recoveryText("Current dinner")) {
                PickupRecoveryMealSummary(definition: original, allocation: model.stockAllocation, carryovers: model.journey?.awayCarryovers ?? [])
            }.disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "mealRecovery.original"))
        }
        Section(draft.template == nil ? recoveryText("Manual replacement") : recoveryText("Accepted dinner")) {
            if let template = draft.template {
                Text(template.title).font(.headline)
                if !template.notes.isEmpty { Text(template.notes) }
                if let url = template.sourceURL { Text(url).textSelection(.enabled) }
                if let minutes = template.leadTimeMinutes { Text(pTr("Required advance preparation (minutes)") + ": " + String(minutes)) }
            } else {
                field("Dinner title", text: $draft.title, id: "title")
                    .submitLabel(.next)
                    .onSubmit { focused = "notes" }
                field("Notes and preparation instructions", text: $draft.notes, id: "notes", multiline: true)
                field("Recipe source URL (optional)", text: $draft.sourceURL, id: "source")
                Text(recoveryText("This is a new manual dinner version. It does not edit the reusable recipe. Serving groups, protected portions and saved exclusions remain in force."))
            }
            let exclusions = Array(Set(original.meal.exclusions + (draft.template?.exclusions ?? []))).sorted()
            if !exclusions.isEmpty { Text(recoveryText("Keep these exclusions") + ": " + pExclusions(exclusions)).fixedSize(horizontal: false, vertical: true) }
            ForEach(draft.rows) { row in
                ingredient(row)
            }
            ForEach(draft.template == nil ? draft.editableGroups : [], id: \.self) { groupID in
                Button(recoveryText("Add ingredient") + " · " + draft.groupName(groupID)) { draft.add(groupID: groupID) }
                    .foregroundStyle(Theme.action)
            }
        }
        Section(recoveryText("Time and review")) {
            field("Minutes left to prep", text: $draft.minutes, id: "minutes")
                .keyboardType(.numberPad)
            Text(recoveryText("Count thawing, soaking and marinating. Leave time blank if you’re unsure."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Toggle(recoveryText("Required advance preparation is already complete"), isOn: $draft.advanceComplete)
            if original.meal.due == nil {
                Toggle(recoveryText("I can confirm this previously unknown deadline"), isOn: $draft.confirmsDeadline)
                if draft.confirmsDeadline { DatePicker(recoveryText("Needed by"), selection: $draft.deadline) }
            }
            Toggle(recoveryText("I reviewed every food identity, usable unit and inherited exclusion"), isOn: $draft.identityReviewed)
                .onChange(of: draft.identityReviewed) { _, reviewed in
                    if reviewed { focused = nil }
                }
            Toggle(recoveryText("This replacement proposes an extra trip"), isOn: $draft.proposesTrip)
            if draft.proposesTrip {
                Text(recoveryText("Agreeing to a trip does not add stock or confirm a delivery."))
            }
            if !draft.identityReviewed { previewButton }
        }
    }
    @ViewBuilder private func ingredient(_ row: PickupRecoveryDraft.Ingredient) -> some View {
        let fields = dinnerDraftBinding(row, in: $draft.rows)
        VStack(alignment: .leading, spacing: 10) {
            Text(draft.groupName(row.groupID)).font(.headline).fixedSize(horizontal: false, vertical: true)
            if draft.template != nil {
                Text(row.name).fixedSize(horizontal: false, vertical: true)
                if let quantity = try? DinnerEntry.quantity(row.amount, unit: row.unit) { Text(pQuantity(quantity)).fixedSize(horizontal: false, vertical: true) }
                if !row.notes.isEmpty { Text(row.notes).fixedSize(horizontal: false, vertical: true) }
            } else {
                field("Food name", text: fields.name, id: row.id.uuidString + ".name")
            }
            let matches = model.recoveryStockMatches
            PickupChoiceRow(title: recoveryText("Reviewed matching food"), selection: fields.foodID,
                options: [(nil, recoveryText("No match yet"))] + matches.map { (Optional($0.id), $0.name) })
            if draft.template == nil {
                field("Required usable amount", text: fields.amount, id: row.id.uuidString + ".amount")
                    .keyboardType(.decimalPad)
                PickupChoiceRow(title: recoveryText("Usable unit"), selection: fields.unit,
                    options: UnitOfMeasure.allCases.map { ($0, dinnerUnit($0)) })
                field("Ingredient notes", text: fields.notes, id: row.id.uuidString + ".notes", multiline: true)
            }
        }
        // A picker changing its value can compress a long all-in-one Form
        // cell. Keep required exclusions independent of both editable rows.
        if !row.requiredExclusions.isEmpty {
            let names = row.requiredExclusions.joined(separator: "\n")
            VStack(alignment: .leading, spacing: 6) {
                Text(recoveryText("Keep these exclusions")).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: names)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("mealRecovery.requiredExclusions." + row.id.uuidString)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
        }
        VStack(alignment: .leading, spacing: 10) {
            field("Additional exclusions, one per line", text: fields.extraExclusions,
                  id: row.id.uuidString + ".exclusions", multiline: true)
            if draft.template == nil {
                Button(role: .destructive) { draft.rows.removeAll { $0.id == row.id } } label: {
                    Text(recoveryText("Remove ingredient"))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless).foregroundStyle(Theme.error)
            }
        }
    }
    @ViewBuilder private func reviewSections(_ value: PickupMealRecoveryReview) -> some View {
        Section(recoveryText("Review every current meal")) {
            Text(String.localizedStringWithFormat(recoveryText("Replace %@ with %@"), original.meal.title, value.definition.meal.title))
                .font(Theme.editorialFont(.title2))
                .foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(recoveryText(value.domain.feasible ? "Confirmed food and entered preparation fit this deadline" : "Conditional replacement · unresolved food or timing stays open"))
                .font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(value.domain.feasible ? Theme.ink : Theme.warning)
                .listRowBackground(value.domain.feasible ? DinnerTint.sage : Theme.warningSurface)
                .accessibilityFocused($resultFocused)
            PickupAmountRow(recoveryText("Reviewed at"), value.domain.request.reviewedAt.formatted())
            ForEach(value.domain.after.meals) { meal in
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: meal.title).marketJournalTitle(.title3)
                    ForEach(meal.ingredients, id: \.need.id) { item in
                        Text(item.foodName + " · " + pQuantity(item.need.amount)).font(.headline).monospacedDigit()
                        if item.need.priority == .protected { Text(recoveryText("Protected · unchanged")) }
                        if let before = value.domain.beforeAllocation.demands.first(where: { $0.id == item.need.id }) {
                            RecoveryAllocationLine(coverage: before, prefix: recoveryText("Before"), previous: true)
                        }
                        RecoveryAllocationLine(coverage: value.domain.afterAllocation.demands.first { $0.id == item.need.id },
                                               prefix: recoveryText("After"))
                    }
                }.accessibilityElement(children: .combine).accessibilityIdentifier("mealRecovery.previewMeal." + meal.id.uuidString)
            }
            ForEach(value.domain.after.outsideDemands, id: \.id) { need in
                VStack(alignment: .leading) {
                    Text(need.name + " · " + pQuantity(need.amount)).font(.headline).monospacedDigit()
                    if need.priority == .protected { Text(recoveryText("Protected · unchanged")) }
                    RecoveryAllocationLine(coverage: value.domain.beforeAllocation.demands.first { $0.id == need.id },
                                           prefix: recoveryText("Before"), previous: true)
                    RecoveryAllocationLine(coverage: value.domain.afterAllocation.demands.first { $0.id == need.id },
                                           prefix: recoveryText("After"))
                }
            }
        }
        Section {
            DisclosureGroup(recoveryText("Before replacement")) {
                Text(original.meal.title).font(.headline)
                PickupRecoveryMealSummary(definition: original, allocation: value.domain.beforeAllocation, carryovers: model.journey?.awayCarryovers ?? [])
            }.disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "mealRecovery.before"))
        }
        Section {
            Text(recoveryText("Only confirmed stock available at the review time can cover a need. Future observations and planned trips do not add available food."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if let canonical = value.domain.canonicalAllocation {
                ForEach(canonical.lots, id: \.id) { lot in
                    VStack(alignment: .leading) {
                        Text(lot.name + " · " + pantryCount(lot.count)).font(.headline).monospacedDigit()
                        Text(pantryPlacePath(lot.location, lot.namedPlace))
                        Text(pantryText("Last quantity confirmation") + ": " + lot.confirmedAt.formatted())
                    }
                }
            }
            ForEach(value.domain.stockEvidence, id: \.lot.id) { item in
                VStack(alignment: .leading) {
                    Text(item.lot.name + " · " + pQuantity(item.lot.usable)).font(.headline).monospacedDigit()
                    Text(pTr(item.lot.source.rawValue))
                    Text(recoveryText("Available from") + ": " + item.availableAt.formatted())
                }
            }
        } header: { DinnerSectionTitle(recoveryText("Reviewed stock evidence"), symbol: "basket") }
        Section {
            Text(value.definition.meal.title).marketJournalTitle(.title2)
            PickupRecoveryMealSummary(definition: value.definition, allocation: value.domain.afterAllocation, carryovers: model.journey?.awayCarryovers ?? [])
        } header: { DinnerSectionTitle(recoveryText("Complete replacement instructions"), symbol: "fork.knife") }
        Section {
            Group {
                if value.domain.repeatRequired {
                    Toggle(recoveryText("I agree if this replacement repeats an accepted meal"), isOn: $agreesRepeat)
                }
                if value.domain.request.proposesExtraTrip {
                    Toggle(recoveryText("I agree to this extra trip"), isOn: $agreesTrip)
                }
                if !value.domain.feasible {
                    Toggle(recoveryText("I accept that unresolved food or timing remains open"), isOn: $acceptsUnresolved)
                }
                Toggle(recoveryText("I reviewed the replacement and every other meal’s remaining shortage"), isOn: $effectsReviewed)
            }.disabled(model.hasPendingSave)
            Button(recoveryText("Apply reviewed dinner replacement")) {
                let approved = confirmed(value)
                Task {
                    if await model.applyMealRecovery(approved, currentAuthority: liveAuthority) {
                        applied = true; review = nil; resultFocused = true
                    }
                }
            }.buttonStyle(PrimaryAction())
                .disabled(!effectsReviewed || (value.domain.repeatRequired && !agreesRepeat) ||
                    (value.domain.request.proposesExtraTrip && !agreesTrip) || (!value.domain.feasible && !acceptsUnresolved) ||
                    liveAuthority() == nil)
                .accessibilityIdentifier("mealRecovery.apply")
            Button(recoveryText("Continue editing")) { review = nil; effectsReviewed = false }
                .foregroundStyle(Theme.action).disabled(model.hasPendingSave)
        }
    }
    private func field(_ key: String, text: Binding<String>, id: String, multiline: Bool = false) -> some View {
        WorkingField(recoveryText(key), onTitleTap: { focused = id }) {
            TextField("", text: text, axis: multiline ? .vertical : .horizontal)
                .textFieldStyle(WorkingInputStyle())
                .accessibilityIdentifier("mealRecovery." + id)
                .focused($focused, equals: id)
        }
    }
    private func confirmed(_ value: PickupMealRecoveryReview) -> PickupMealRecoveryReview {
        var approved = value
        approved.domain = value.domain.confirming(repeatMeal: agreesRepeat, extraTrip: agreesTrip, unresolved: acceptsUnresolved)
        return approved
    }
    private func liveAuthority() -> PickupRecoveryAuthority? {
        guard let authority = currentAuthority(), authority == draftAuthority else { return nil }
        return authority
    }
    private var previewButton: some View {
        Button(recoveryText("Preview changes")) { preview() }
            .buttonStyle(PrimaryAction()).disabled(!draft.identityReviewed || model.hasPendingSave)
            .accessibilityIdentifier("mealRecovery.preview")
    }

    private func preview() {
        do {
            guard let authority = liveAuthority() else { throw PickupMealRecoveryError.stale }
            focused = nil
            review = try model.prepareMealRecovery(definition: draft.definition(), operationID: draft.operationID,
                confirmedUnknownDeadline: draft.confirmsDeadline ? draft.deadline : nil,
                agreesToRepeat: false, proposesExtraTrip: draft.proposesTrip,
                agreesToExtraTrip: false, acceptsUnresolved: false, authority: authority)
            previewFailure = nil; effectsReviewed = false; resultFocused = true
            agreesRepeat = false; agreesTrip = false; acceptsUnresolved = false
        } catch {
            previewFailure = PreviewFailure(message: previewMessage(for: error))
        }
    }

    private func previewMessage(for error: Error) -> String {
        switch error {
        case PickupMealRecoveryError.stale, PickupMealRecoveryError.sourceChanged,
             PickupMealRecoveryError.metadataChanged, PickupMealRecoveryError.forbidden,
             PickupMealRecoveryError.unavailable, MealRecoveryError.stale:
            return recoveryText("Go back and reopen this dinner to check the latest pickup.")
        case MealRecoveryError.protectedAllocation:
            return recoveryText("Keep the portions set aside for other meals. Check the amounts.")
        default:
            if !draft.minutes.isEmpty, (try? DinnerEntry.minutes(draft.minutes)) == nil {
                return recoveryText("Check the prep time. Use whole minutes or leave it blank.")
            }
            return recoveryText("Check the dinner name, food matches, quantities and exclusions before previewing again.")
        }
    }
}

/// Long food names and unset choices need the same width as the surrounding form.
/// A cancelled sheet leaves the original selection and review state untouched.
struct PickupChoiceRow<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(Value, String)]
    @State private var choosing = false

    var body: some View {
        let value = options.first { $0.0 == selection }?.1 ?? recoveryText("Unresolved")
        Button { choosing = true } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.subheadline).foregroundStyle(Theme.secondary)
                Text(value).font(.body.weight(.medium)).foregroundStyle(Theme.action)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .sheet(isPresented: $choosing) {
            NavigationStack {
                WorkingForm {
                    Section {
                        ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                            Button {
                                selection = option.0
                                choosing = false
                            } label: {
                                HStack(alignment: .firstTextBaseline) {
                                    Text(option.1).fixedSize(horizontal: false, vertical: true)
                                    if option.0 == selection {
                                        Spacer(minLength: 4)
                                        Image(systemName: "checkmark").accessibilityHidden(true)
                                    }
                                }
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .accessibilityLabel(option.1)
                            .accessibilityAddTraits(option.0 == selection ? .isSelected : [])
                        }
                    } header: { Text(title).fixedSize(horizontal: false, vertical: true) }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(pTr("Cancel")) { choosing = false }
                    }
                }
            }
        }
    }
}
