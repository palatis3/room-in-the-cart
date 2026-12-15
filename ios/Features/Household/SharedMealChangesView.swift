import SwiftUI
import CoreDomain
import HouseholdClient

extension SharedMealChangeRequest {
    var accessibilityReference: String {
        occurrenceId.uuidString.lowercased() + "." + proposalId.uuidString.lowercased()
    }
}

func dinnerDecisionTitle(day: String?, locale: Locale) -> String {
    guard let date = sharedMealDayText(day, locale: locale) else { return ht("View dinner decision") }
    return String(format: ht("View decision for %@"), locale: locale, date)
}

enum SelectedDinnerReview {
    case swap(UUID)
    case attendance(UUID, AttendanceReplyBasis?)
    case invitation(InvitedDinner)
    case decisions(UUID)

    var id: UUID {
        switch self {
        case .swap(let id), .attendance(let id, _), .decisions(let id): id
        case .invitation(let dinner): dinner.occurrence.id
        }
    }
    var invitation: InvitedDinner? {
        if case .invitation(let dinner) = self { return dinner }
        return nil
    }
    var decisionsOnly: Bool {
        if case .decisions = self { return true }
        return false
    }
    var requiresSwap: Bool {
        if case .swap = self { return true }
        return false
    }
}

struct SharedMealChangesView: View {
    @ObservedObject var household: HouseholdModel
    var seed: SharedMealChangeSeed? = nil
    var selectedDinner: SelectedDinnerReview? = nil
    var onSubmitted: (() -> Void)? = nil
    var onReviewOpened: () -> Void = {}
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: SharedMealChangeModel?
    private var scope: SharedMealChangeScope? { household.sharedMealChangeScope }
    var body: some View {
        Group {
            if let model, model.scope == scope {
                SharedMealChangeContent(model: model, household: household, seed: seed, selectedDinner: selectedDinner,
                                        onSubmitted: onSubmitted, onReviewOpened: onReviewOpened)
                    .id(model.scope)
            } else { ContentUnavailableView(ht("Shared meal changes"), systemImage: "person.2", description: Text(ht("Refresh the household and check meal planning access."))) }
        }
        .navigationTitle(ht(selectedDinner?.decisionsOnly == true ? "Dinner decisions" : "Shared meal changes"))
        .task(id: scope) { await open() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model?.invalidate() }
            else { Task { await open() } }
        }
        .onDisappear { model?.invalidate() }
    }
    @MainActor private func open() async {
        model?.invalidate(); model = nil
        guard let scope, let service = household.service else { return }
        let next = SharedMealChangeModel(scope: scope, service: service, store: household.decisionStore, runtime: { self.scope })
        model = next; await next.load()
    }
}

struct SharedMealPreparationFacts: View {
    let planning: SharedMealPlanning
    var body: some View {
        if let exclusions = planning.exclusions, !exclusions.isEmpty {
            LabeledContent(ht("Meal exclusions"), value: exclusions.joined(separator: ", "))
                .accessibilityIdentifier("shared-meal-exclusions")
        }
        if let minutes = planning.leadTimeMinutes {
            LabeledContent(ht("Preparation time in minutes"), value: minutes.formatted())
                .accessibilityIdentifier("shared-meal-preparation-minutes")
        }
        if let steps = planning.completedSteps, !steps.isEmpty {
            LabeledContent(ht("Completed preparation steps"), value: steps.joined(separator: "\n"))
        }
    }
}

struct SharedMealPlanningFacts: View {
    let planning: SharedMealPlanning
    var body: some View {
        SharedMealPreparationFacts(planning: planning)

        ForEach(planning.groups) { group in
            LabeledContent(group.name, value: "\(group.servings.numerator)/\(group.servings.denominator)")
            if group.protected { Label(ht("Protected portions"), systemImage: "lock") }
        }
        ForEach(planning.ingredients) { ingredient in
            VStack(alignment: .leading) {
                Text(verbatim: ingredient.name).font(.headline)
                if let q = ingredient.quantity, let amount = try? Rational(Int64(q.amount.numerator), Int64(q.amount.denominator)), let unit = UnitOfMeasure(rawValue: q.unit) {
                    LabeledContent(ht("Ingredient quantity"), value: pQuantity(amount, unit: unit))
                    LabeledContent(ht("Original quantity evidence"), value: q.originalLiteral)
                } else { Text(ht("Ingredient quantity is unknown.")) }
                ForEach(ingredient.groupIds, id: \.self) { id in
                    if let group = planning.groups.first(where: { $0.id == id }) { LabeledContent(ht("Reserved for group"), value: group.name) }
                }
                ForEach((planning.bindings ?? []).filter { $0.ingredientId == ingredient.id }) { binding in
                    if let amount = try? Rational(Int64(binding.quantity.amount.numerator), Int64(binding.quantity.amount.denominator)), let unit = UnitOfMeasure(rawValue: binding.quantity.unit), let group = planning.groups.first(where: { $0.id == binding.groupId }) {
                        LabeledContent(group.name, value: pQuantity(amount, unit: unit))
                    }
                }
                ForEach(ingredient.exclusions, id: \.self) { Text(verbatim: $0) }
            }
        }
    }
}

private struct SharedMealChangeContent: View {
    @ObservedObject var model: SharedMealChangeModel
    @ObservedObject var household: HouseholdModel
    let seed: SharedMealChangeSeed?
    let selectedDinner: SelectedDinnerReview?
    let onSubmitted: (() -> Void)?
    let onReviewOpened: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var selected: UUID?
    @State private var evidence = MealEligibilityEvidence()
    @State private var candidate: SharedMeal?
    @State private var reason = ""
    @State private var clearing = false
    @State private var dismissing: SharedMealChangePage.Proposal?
    @State private var notice: String?
    @State private var openingShop = false
    @FocusState private var inputFocus: String?
    var body: some View {
        WorkingForm {
            if let page = model.page {
                if selectedDinner == nil, seed == nil, model.review == nil, !model.hasPending {
                    HistoryPanel(ht(page.shopper ? "Review meal changes" : "Suggest a meal change"),
                        detail: ht(page.shopper
                            ? "Check portions and ingredients before you approve a change to the shopping list."
                            : "Choose a dinner and explain what to change. The shopper reviews your suggestion."),
                        pose: page.shopper ? .book : .cook)
                }
                if selectedDinner?.decisionsOnly != true && (!page.shopper || seed != nil || selectedDinner != nil) && model.review == nil && !model.hasPending { editor(page) }
                if let review = model.review {
                    Section {
                        if let original = page.meals.first(where: { $0.id == review.request.occurrenceId }) {
                            HistoryHeading(ht("Current shared meal"), symbol: "calendar")
                            SharedMealFacts(meal: original.meal)
                        }
                        HistoryHeading(ht("Proposed meal"), symbol: "square.and.pencil")
                        SharedMealFacts(meal: review.request.meal)
                        LabeledContent(ht("Reason for change"), value: review.request.reason)
                        LabeledContent(ht("For review by"), value: page.shopperLabel ?? ht("Assigned shopper"))
                        Text(ht("Sending a proposal does not change shared packs, spending, reservations, or retailer instructions."))
                        Button(ht("Send reviewed proposal")) { Task { await model.sendReviewed() } }
                            .buttonStyle(PrimaryAction(journal: true)).accessibilityIdentifier("meal-change-send")
                        Button(ht("Cancel proposal review")) {
                            model.cancelReview()
                            if selectedDinner?.invitation != nil { dismiss() }
                        }
                    } header: {
                        HistoryHeading(ht("Review exact proposal"), symbol: "list.clipboard")
                    }
                }
                Section {
                    let proposals = page.proposals.filter { proposal in
                        (selectedDinner == nil || proposal.request.occurrenceId == selectedDinner?.id) &&
                            (selectedDinner?.decisionsOnly != true || proposal.state != "pending")
                    }
                    if proposals.isEmpty {
                        Text(ht(selectedDinner?.decisionsOnly == true ? "No saved decision for this dinner yet." : "No shared meal changes yet."))
                    }
                    ForEach(proposals) { proposal in
                        if selectedDinner?.decisionsOnly == true {
                            proposalDetails(proposal, page: page)
                        } else {
                            DisclosureGroup {
                                proposalDetails(proposal, page: page)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(verbatim: proposal.request.meal.title).font(.headline)
                                    Text(verbatim: sharedMealScheduleText(proposal.request.meal.day, locale: locale))
                                        .font(.subheadline).foregroundStyle(Theme.secondary)
                                    Text(proposal.state == "pending" ? status(proposal, page) : dinnerDecisionTitle(day: proposal.request.meal.day, locale: locale))
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "meal-change-proposal." + proposal.request.accessibilityReference))
                        }
                    }
                } header: {
                    HistoryHeading(ht(selectedDinner?.decisionsOnly == true ? "Dinner decisions" : "Shared proposals"),
                                   symbol: "person.2")
                }
            }
            if selectedDinner?.decisionsOnly != true, let pending = model.pending, selectedDinner == nil || selectedDinner?.id == pending.request.occurrenceId {
                Section {
                    SharedMealFacts(meal: pending.request.meal)
                    LabeledContent(ht("Reason for change"), value: pending.request.reason)
                    Text(ht("Retry keeps the original proposal, occurrence, and reviewed revision. It never updates them silently."))
                    Button(ht("Retry saved proposal")) { Task { await model.retry() } }
                    Button(ht("Check status and clear local retry"), role: .destructive) { clearing = true }
                } header: {
                    HistoryHeading(ht("Exact saved proposal retry"), symbol: "clock.arrow.circlepath")
                }
            } else if model.hasPending && selectedDinner != nil && selectedDinner?.decisionsOnly != true {
                Text(ht("Open shared meal changes to check your earlier proposal before sending another."))
            } else if model.hasPending && selectedDinner == nil {
                Text(ht("A private pending proposal needs current planning access before it can be shown."))
                Button(ht("Check status and clear local retry"), role: .destructive) { clearing = true }
            }
            if let notice = model.notice ?? notice { Text(notice).accessibilityIdentifier("meal-change-notice") }
            if model.busy || openingShop { ProgressView() }
            Button(ht("Refresh shared changes")) {
                Task {
                    candidate = nil; selected = nil
                    await model.load()
                    if let selectedDinner, let meal = model.page?.meals.first(where: { $0.id == selectedDinner.id }) {
                        selected = meal.id; candidate = meal.meal
                        evidence = .init(); reason = ""
                    }
                }
            }
        }
        .disabled(model.busy || openingShop || !model.live)
        .onChange(of: model.submitted) { _, id in if id != nil { onSubmitted?() } }
        .keyboardDoneAction(visible: inputFocus != nil, title: ht("Done"), identifier: "meal-change-keyboard-done") { inputFocus = nil }
        .confirmationDialog(ht("Clear local proposal retry?"), isPresented: $clearing, titleVisibility: .visible) {
            Button(ht("Check status and clear local retry"), role: .destructive) { Task { await model.clearPendingAfterStatusReview() } }
        } message: { Text(ht("This does not withdraw or undo a proposal. The shopper may already have applied it. Exact retry remains the way to confirm the original submission.")) }
        .confirmationDialog(ht("Dismiss shared proposal"), isPresented: Binding(get: { dismissing != nil }, set: { if !$0 { dismissing = nil } }), presenting: dismissing) { value in
            Button(ht("Dismiss shared proposal"), role: .destructive) { Task { await model.dismiss(value) } }
        }
    }
    @ViewBuilder private func proposalDetails(_ proposal: SharedMealChangePage.Proposal, page: SharedMealChangePage) -> some View {
        Text(verbatim: proposal.request.meal.title).font(.headline)
        Text(verbatim: sharedMealScheduleText(proposal.request.meal.day, locale: locale))
        if let original = proposal.original, original.portions != proposal.request.meal.portions {
            LabeledContent(ht("Original dinner servings"), value: original.portions.formatted())
            LabeledContent(ht(proposal.state == "applied" ? "Accepted dinner servings" : "Proposed dinner servings"),
                           value: proposal.request.meal.portions.formatted())
        }
        Text(status(proposal, page))
        LabeledContent(ht(proposal.state == "pending" ? "For review by" : "Decided by"),
                       value: page.shopperLabel ?? ht("Assigned shopper"))
        LabeledContent(ht("Reason for change"), value: proposal.request.reason)
        if household.projection?.role == "shopper",
           let field = SharedMessageField.mealChangeReason(proposal, shopper: page.shopper) {
            SharedSafetyButton(channel: household.sharedSafetyChannel(sourceIsCurrent: {
                guard model.live, let current = model.page, current.shopper,
                      let row = current.proposals.first(where: { $0.id == proposal.id }) else { return false }
                return SharedMessageField.mealChangeReason(row, shopper: current.shopper) == field
            }, afterBlock: {
                dismissing = nil
                await model.refreshAfterBlockingPublication()
            }), fields: [field], refreshOnConfirmedBlock: true)
        }
        DisclosureGroup(ht("Reviewed meal details")) {
            if let original = proposal.original { Text(ht("Original reviewed meal")); SharedMealFacts(meal: original) }
            else { Text(ht("New meal from an explicitly approved household idea")) }
            Text(ht(proposal.state == "applied" ? "Accepted meal" : "Proposed meal")); SharedMealFacts(meal: proposal.request.meal)
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(label: ht("Reviewed meal details"), identifier: "meal-change-details." + proposal.request.accessibilityReference))
        if page.shopper && proposal.state == "pending" {
            Button(ht("Review change with shared packs")) { Task { await review(proposal) } }
                .buttonStyle(PrimaryAction(journal: true))
                .disabled(!proposal.isCurrent(in: page)).accessibilityIdentifier("meal-change-shopper-review")
            Button(ht("Dismiss shared proposal"), role: .destructive) { dismissing = proposal }
        }
    }

    @ViewBuilder private func editor(_ page: SharedMealChangePage) -> some View {
        Section(ht(selectedDinner?.invitation != nil ? "Invited dinner" : "Choose the exact shared occurrence")) {
            if selectedDinner == nil { Text(ht("Select the shared occurrence explicitly. Similar names are not a match.")) }
            if let seed { LabeledContent(ht("Local source meal"), value: seed.title); LabeledContent(ht("Mapped local occurrence"), value: seed.localOccurrenceID.uuidString) }
            Group {
                if let invited = selectedDinner?.invitation {
                    if let target = page.meals.first(where: { $0 == invited.occurrence }), !page.shopper {
                        Text(verbatim: target.meal.title).font(.headline)
                        Text(verbatim: sharedMealScheduleText(target.meal.day, locale: locale))
                    } else { Text(ht("Return to the invitation to check this dinner again.")) }
                } else {
                    Picker(ht("Shared occurrence"), selection: $selected) {
                        Text(ht("Choose a meal")).tag(nil as UUID?)
                        ForEach(page.meals) { row in
                            Text(verbatim: "\(row.meal.title) · \(sharedMealScheduleText(row.meal.day, locale: locale))").tag(Optional(row.id))
                        }
                    }.accessibilityIdentifier("meal-change-occurrence")
                    .disabled(selectedDinner != nil)
                }
            }
            .onAppear { if let selectedDinner { selected = selectedDinner.id } }
            .onChange(of: selected) { _, id in
                candidate = page.meals.first(where: { $0.id == id })?.meal
                if let seed, let original = candidate {
                    var replacement = seed.planning
                    replacement.deadline = original.planning?.deadline
                    candidate?.title = seed.title; candidate?.portions = seed.portions; candidate?.planning = replacement
                }
                evidence = .init(); reason = ""; model.cancelReview()
            }
            if page.phase != "draft" { Text(ht("The order is frozen or placed. This remains an amendment proposal; it cannot change the placed basket.")) }
        }
        if let candidate, let selected, selectedDinner?.invitation.map({ !page.shopper && page.meals.contains($0.occurrence) }) ?? true {
            Section {
                TextField(ht("Meal name"), text: field(\.title)).focused($inputFocus, equals: "meal-name")
                Stepper(value: field(\.portions), in: 1...1000) { LabeledContent(ht("Portions"), value: candidate.portions.formatted()) }
                    .disabled(selectedDinner?.requiresSwap == true)
                Text(ht("The shared date stays unchanged. Use the separate date proposal for a calendar move."))
                if let planning = candidate.planning { SharedMealPreparationFacts(planning: planning) }
                SharedMealPlanningEditor(planning: Binding(get: { self.candidate?.planning ?? .init(groups: [], ingredients: []) }, set: { self.candidate?.planning = $0 }), inputFocus: $inputFocus)
                if page.preferenceRevision != nil {
                    MealEvidenceFields(draft: $evidence)
                        .onChange(of: candidate.planning?.ingredients) { _,_ in evidence = .init(); model.cancelReview() }
                }
                TextField(ht("Reason for change"), text: $reason, axis: .vertical).focused($inputFocus, equals: "reason").accessibilityIdentifier("meal-change-reason")
                Text(ht("Changing portions does not scale ingredient quantities or calculate packs here. Review each entered amount."))
                if page.shopper {
                    Text(ht("As the assigned shopper, review this mapped meal with the actual shared packs and checkout quote before applying."))
                    Button(ht("Review mapped meal with shared packs")) { Task {
                        if var edit = await model.reviewedShopperSeed(occurrenceID: selected, meal: candidate, evidence: evidence.shared) {
                            if selectedDinner?.requiresSwap == true { edit.dinnerSwap = true }
                            if case .attendance(_, let basis) = selectedDinner { edit.attendanceReply = basis }
                            await openDraft(edit)
                        }
                    } }.buttonStyle(PrimaryAction(journal: true))
                        .disabled(model.busy || page.phase != "draft").accessibilityIdentifier("meal-change-shopper-seed")
                } else {
                    Button(ht("Review shared proposal")) { Task { await model.prepare(occurrenceID: selected, meal: candidate, reason: reason, evidence: evidence.shared, invitationID: selectedDinner?.invitation?.inviteId) } }
                        .buttonStyle(PrimaryAction(journal: true))
                        .disabled(!model.canPropose).accessibilityIdentifier("meal-change-prepare")
                }
            } header: {
                HistoryHeading(ht("Proposed meal"), symbol: "square.and.pencil")
            }
        }
    }
    private func field<T>(_ key: WritableKeyPath<SharedMeal,T>) -> Binding<T> {
        Binding(get: { candidate![keyPath: key] }, set: { candidate?[keyPath: key] = $0; model.cancelReview() })
    }
    private func status(_ proposal: SharedMealChangePage.Proposal, _ page: SharedMealChangePage) -> String {
        if proposal.requiresPreferenceReview == true { return dinnerText("Household meal preferences changed. Review the ingredients again.") }
        switch proposal.state {
        case "applied": return ht("Applied once by the shopper.")
        case "dismissed": return ht("Dismissed by the shopper.")
        default: return proposal.isCurrent(in: page) ? ht("Pending shopper review.") : ht("The source revision or order phase changed. Review a fresh proposal; this one will not be rebased.")
        }
    }
    @MainActor private func review(_ proposal: SharedMealChangePage.Proposal) async {
        if let edit = await model.reviewedEdit(proposal) { await openDraft(edit) }
    }
    @MainActor private func openDraft(_ edit: SharedMealEdit) async {
        guard !openingShop, model.live, let page = model.page, page.shopper, page.phase == "draft" else { return }
        openingShop = true
        defer { openingShop = false }
        let loaded = await household.reviewableMealShop(model.scope, shopID: page.shopId,
            revision: page.shopRevision, authority: page.authorityEpoch)
        guard model.live, model.page == page else { return }
        guard let shared = loaded else {
            notice = ht("Return to the shared shop and refresh or finish the current edit first."); return
        }
        shared.beginEditing(); guard shared.editing else { return }
        shared.draft.mealEdit = edit
        dismiss(); onReviewOpened()
    }

}

private struct SharedMealPlanningEditor: View {
    @Binding var planning: SharedMealPlanning
    var inputFocus: FocusState<String?>.Binding
    var body: some View {
        ForEach(planning.groups) { group in
            SharedMealGroupEditor(group: groupBinding(group), inputFocus: inputFocus)
        }
        Button(ht("Add serving group")) { planning.groups.append(.init(name: "", servings: .init(numerator: 1), protected: false)) }.disabled(planning.groups.count >= 30)
        ForEach(planning.ingredients) { ingredient in
            SharedMealIngredientEditor(planning: $planning, ingredient: ingredientBinding(ingredient), inputFocus: inputFocus)
        }
        Button(ht("Add proposed ingredient")) { planning.ingredients.append(.init(name: "", quantity: nil, groupIds: [], exclusions: [])) }.disabled(planning.ingredients.count >= 60)
        if !(planning.bindings ?? []).isEmpty {
            Text(ht("Group amounts must add up to the ingredient total in the same unit. Review each amount; quantities are not scaled automatically."))
        }
    }
    private func ingredientBinding(_ snapshot: SharedMealPlanning.Ingredient) -> Binding<SharedMealPlanning.Ingredient> {
        // SwiftUI can read a retiring row after removal. Resolve by identity,
        // and never let a late field write recreate or edit a different row.
        Binding(get: { planning.ingredients.first(where: { $0.id == snapshot.id }) ?? snapshot }, set: { value in
            guard let index = planning.ingredients.firstIndex(where: { $0.id == snapshot.id }) else { return }
            planning.ingredients[index] = value
        })
    }
    private func groupBinding(_ snapshot: SharedMealPlanning.Group) -> Binding<SharedMealPlanning.Group> {
        Binding(get: { planning.groups.first(where: { $0.id == snapshot.id }) ?? snapshot }, set: { value in
            guard let index = planning.groups.firstIndex(where: { $0.id == snapshot.id }) else { return }
            planning.groups[index] = value
        })
    }
}

private struct SharedMealGroupEditor: View {
    @Binding var group: SharedMealPlanning.Group
    var inputFocus: FocusState<String?>.Binding
    var body: some View {
        DisclosureGroup(group.name.isEmpty ? ht("Serving group") : group.name) {
            TextField(ht("Group name"), text: $group.name).focused(inputFocus, equals: group.id.uuidString + ".name")
            LabeledContent(ht("Serving numerator")) { TextField(ht("Serving numerator"), value: $group.servings.numerator, format: .number).keyboardType(.numberPad).focused(inputFocus, equals: group.id.uuidString + ".numerator") }
            LabeledContent(ht("Serving denominator")) { TextField(ht("Serving denominator"), value: $group.servings.denominator, format: .number).keyboardType(.numberPad).focused(inputFocus, equals: group.id.uuidString + ".denominator") }
            Toggle(ht("Protected portions"), isOn: $group.protected)
        }
    }
}

private struct SharedMealIngredientEditor: View {
    @Binding var planning: SharedMealPlanning
    @Binding var ingredient: SharedMealPlanning.Ingredient
    var inputFocus: FocusState<String?>.Binding
    var body: some View {
        DisclosureGroup(ingredient.name.isEmpty ? ht("Ingredient") : ingredient.name) {
                TextField(ht("Ingredient name"), text: $ingredient.name).focused(inputFocus, equals: ingredient.id.uuidString + ".name")
                Toggle(ht("Known ingredient quantity"), isOn: Binding(get: { ingredient.quantity != nil }, set: { ingredient.quantity = $0 ? .init(amount: .init(numerator: 1), unit: "count", originalLiteral: "") : nil }))
                if ingredient.quantity != nil {
                    SharedMealQuantityFields(quantity: Binding(
                        get: { ingredient.quantity ?? .init(amount: .init(numerator: 1), unit: "count", originalLiteral: "") },
                        set: { if ingredient.quantity != nil { ingredient.quantity = $0 } }), inputFocus: inputFocus, prefix: ingredient.id.uuidString)
                }
                ForEach((planning.bindings ?? []).filter { $0.ingredientId == ingredient.id }) { allocation in
                    if let group = planning.groups.first(where: { $0.id == allocation.groupId }) {
                        VStack(alignment: .leading) {
                            LabeledContent(ht("Amount for serving group"), value: group.name)
                            if group.protected { Label(ht("Protected portions"), systemImage: "lock") }
                            SharedMealQuantityFields(quantity: allocationQuantity(allocation.id), inputFocus: inputFocus, prefix: allocation.id.uuidString)
                        }
                    }
                }
                ForEach(planning.groups) { group in
                    Toggle(group.name, isOn: Binding(get: { ingredient.groupIds.contains(group.id) }, set: { included in
                        planning.setProposedGroup(group.id, for: ingredient.id, included: included)
                    }))
                }
                ForEach(ingredient.exclusions, id: \.self) { Text(verbatim: $0) }
                Button(ht("Remove proposed ingredient"), role: .destructive) { planning.removeProposedIngredient(ingredient.id) }
        }
    }
    private func allocationQuantity(_ id: UUID) -> Binding<SharedMealQuantity> {
        Binding(get: {
            planning.bindings?.first(where: { $0.id == id })?.quantity ?? .init(amount: .init(numerator: 1), unit: "count", originalLiteral: "")
        }, set: { quantity in
            guard let index = planning.bindings?.firstIndex(where: { $0.id == id }) else { return }
            planning.bindings?[index].quantity = quantity
        })
    }
}

/// Both quantities retain their entered rational, unit and evidence. Editing a
/// field never scales another group or converts an amount behind the scenes.
private struct SharedMealQuantityFields: View {
    @Binding var quantity: SharedMealQuantity
    var inputFocus: FocusState<String?>.Binding
    let prefix: String
    var body: some View {
        LabeledContent(ht("Quantity numerator")) { TextField(ht("Quantity numerator"), value: $quantity.amount.numerator, format: .number).keyboardType(.numberPad).focused(inputFocus, equals: prefix + ".numerator").accessibilityIdentifier("meal-change-quantity." + prefix.lowercased() + ".numerator") }
        LabeledContent(ht("Quantity denominator")) { TextField(ht("Quantity denominator"), value: $quantity.amount.denominator, format: .number).keyboardType(.numberPad).focused(inputFocus, equals: prefix + ".denominator") }
        Picker(ht("Ingredient unit"), selection: $quantity.unit) {
            ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0.rawValue) }
        }
        LabeledContent(ht("Original quantity evidence")) {
            TextField(ht("Original quantity evidence"), text: $quantity.originalLiteral).focused(inputFocus, equals: prefix + ".evidence")
        }
    }
}
