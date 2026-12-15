import SwiftUI
import CoreDomain
import HouseholdClient

struct SharedMealIdeasView: View {
    @ObservedObject var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: SharedMealIdeaModel?
    @State private var selectedProposal: ProposalSelection?
    @State private var showingProposal = false
    private struct ProposalSelection {
        let idea: SharedMealIdeaPage.Idea
        let scope: SharedMealChangeScope
    }
    private var scope: SharedMealChangeScope? { household.sharedMealChangeScope }
    var body: some View {
        VStack(spacing: 0) {
            if let model, model.scope == scope {
                SharedMealIdeaEditor(model: model, household: household, onPropose: { idea, reviewedScope in
                    guard idea.state == "approved", reviewedScope == scope else { return }
                    selectedProposal = .init(idea: idea, scope: reviewedScope)
                    showingProposal = true
                }).id(model.scope)
            } else {
                ContentUnavailableView(ht("Household dinner ideas"), systemImage: "person.2", description: Text(ht("Refresh the household and check meal planning access.")))
            }
        }.navigationTitle(ht("Household dinner ideas"))
        // Keep the destination outside the editor Form's disabled environment.
        // Its approved value stays stable when the parent model is invalidated.
        .navigationDestination(isPresented: $showingProposal) {
            if let selectedProposal, selectedProposal.scope == scope {
                SharedMealIdeaProposalView(household: household, idea: selectedProposal.idea, scope: selectedProposal.scope)
            } else { Text(ht("Refresh the household and check meal planning access.")) }
        }
        .task(id: scope) {
            if selectedProposal?.scope != scope { showingProposal = false; selectedProposal = nil }
            await open()
        }
        .onChange(of: showingProposal) { _, presented in if !presented { selectedProposal = nil } }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                model?.invalidate(); showingProposal = false; selectedProposal = nil
            } else { Task { await open() } }
        }.onDisappear { model?.invalidate() }
    }
    @MainActor private func open() async {
        model?.invalidate(); model = nil
        guard let scope, let service = household.service else { return }
        let next = SharedMealIdeaModel(scope: scope, service: service, runtime: { self.scope })
        model = next; await next.load()
    }
}

private struct SharedMealIdeaEditor: View {
    @ObservedObject var model: SharedMealIdeaModel
    @ObservedObject var household: HouseholdModel
    let onPropose: (SharedMealIdeaPage.Idea, SharedMealChangeScope) -> Void
    @State private var selection = SharedMealIdeaSelection()
    @State private var templateUses = 0
    @State private var reviewed = false
    @State private var blockedAuthors: Set<UUID> = []
    @State private var reviewApproval = false
    @FocusState private var inputFocus: String?
    private var saved: SharedMealIdeaPage.Idea? { selection.saved(in: model.page) }
    private var own: Bool {
        selection.foreignAuthor == nil && (saved == nil || saved?.actorId == UUID(uuidString: model.scope.memberID))
    }
    private var draftBinding: Binding<SharedMealIdeaDraft> {
        if own { return $selection.localDraft }
        return .constant(saved?.draft ?? selection.localDraft)
    }
    private var draft: SharedMealIdeaDraft {
        get { draftBinding.wrappedValue }
        nonmutating set { if own { selection.localDraft = newValue } }
    }
    var body: some View {
        WorkingForm {
            if let page = model.page {
                WorkingRecordHeading(household.projection?.household.label ?? ht("Household dinner ideas"),
                    detail: ht("Save an idea, check the ingredients, then propose a night. The shopper decides what goes on the list."),
                    systemImage: "lightbulb")
                    .privacySensitive()
                Text(ht("Enter only food evidence this household may share. Private device stock, prices, and decision history are not imported."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Section {
                    ForEach(page.ideas.filter { !blockedAuthors.contains($0.actorId) }) { idea in
                        Button { selection.select(idea, memberID: model.scope.memberID); reviewed = false } label: {
                            HistoryRouteLabel(idea.draft.title,
                                detail: idea.state == "approved" ? ht("Adult approved") : ht("Draft only"),
                                symbol: idea.state == "approved" ? "checkmark.seal" : "square.and.pencil",
                                tint: idea.state == "approved" ? DinnerTint.sage : DinnerTint.lavender)
                        }.disabled(model.pending != nil)
                        .accessibilityAddTraits(selection.id == idea.id ? .isSelected : [])
                        if let field = SharedMessageField.mealIdeaTitle(idea, shopper: page.shopper, memberID: model.scope.memberID) {
                            SharedSafetyButton(channel: household.sharedSafetyChannel(afterBlock: {
                                guard model.live else { return }
                                if selection.foreignAuthor == idea.actorId { newDraft() }
                                blockedAuthors.insert(idea.actorId)
                                await model.load()
                            }), fields: [field])
                        }
                    }
                    Button(ht("New manual household idea"), systemImage: "plus") { newDraft() }
                        .disabled(model.pending != nil)
                    Button(action: template) {
                        HistoryPanel(ht("Bean and rice bowls"), detail: ht("Use editable household idea template"),
                                     pose: .cook, tint: DinnerTint.honey, acknowledgement: templateUses)
                    }
                    .buttonStyle(DinnerPress())
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .accessibilityLabel(ht("Use editable household idea template"))
                    .accessibilityHint(ht("Bean and rice bowls"))
                    .disabled(model.pending != nil)
                } header: {
                    HistoryHeading(ht("Saved household ideas"), symbol: "lightbulb")
                }
                ideaFields
            } else if model.busy {
                ProgressView(ht("Household dinner ideas"))
            }
            if let notice = model.notice { Text(notice).accessibilityIdentifier("household-idea-notice") }
            if model.pending != nil {
                Section {
                    Button(ht("Reconcile household idea status")) { Task { await model.reconcile() } }
                    Button(ht("Retry exact saved idea")) { Task { await model.retry() } }
                } header: {
                    HistoryHeading(ht("Unconfirmed household idea"), symbol: "clock.arrow.circlepath")
                }
            }
            Button(ht("Refresh household ideas")) { Task { await model.load() } }
        }.disabled(model.busy || !model.live)
        .keyboardDoneAction(visible: inputFocus != nil, title: ht("Done"), identifier: "household-idea-keyboard-done") { inputFocus = nil }
        .onChange(of: draft) { _, _ in reviewed = false }
        .onChange(of: model.page) { _, page in
            selection.reconcile(page)
            if page == nil { reviewApproval = false; reviewed = false }
        }
        .confirmationDialog(ht("Approve this household idea?"), isPresented: $reviewApproval, titleVisibility: .visible) {
            Button(ht("Approve meal and quantities")) { Task { await model.write(ideaID: selection.id, draft: draft, approve: true, reviewed: reviewed) } }
            Button(ht("Cancel")) { reviewApproval = false }
                .accessibilityIdentifier("household-idea-cancel-approval")
        } message: { Text(ht("This saves adult approval only. Linking a meal and changing shared packs require separate reviews.")) }
    }

    @ViewBuilder private var ideaFields: some View {
        Group {
            Section {
                TextField(ht("Meal name"), text: draftBinding.title)
                    .autocorrectionDisabled()
                    .focused($inputFocus, equals: "title")
                Text(draft.source == "app_template" ? ht("Source: app-owned editable template") : ht("Source: household manual entry"))
                Stepper(value: draftBinding.servings, in: 1...1000) { LabeledContent(ht("Suggested servings"), value: draft.servings.formatted()) }
                number(dinnerText("Total elapsed preparation minutes, if known"), value: draftBinding.minutes).focused($inputFocus, equals: "minutes")
                multilineField(ht("Assumed extras, one per line"), values: draftBinding.assumedExtras, focus: "extras")
                multilineField(ht("Shared household exclusions, one per line"), values: draftBinding.exclusions, focus: "exclusions")
                Text(ht("Review exclusions with the household. This does not read private decision history."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } header: {
                HistoryHeading(ht("Editable household idea"), symbol: "square.and.pencil")
            }.disabled(!own || model.pending != nil)
            if model.page?.preferenceRevision != nil {
                Section(dinnerText("Meal preference details")) {
                    MealEvidenceFields(draft: Binding(get: { MealEligibilityEvidence(shared: draft.preferenceEvidence) },
                        set: { draft.preferenceEvidence = $0.shared }))
                }.disabled(!own || model.pending != nil)
            }
            ForEach(draft.ingredients) { snapshot in
                let ingredient = dinnerDraftBinding(snapshot, in: draftBinding.ingredients)
                let id = snapshot.id
                let prefix = "ingredient.\(id)."
                Section {
                    TextField(ht("Ingredient name"), text: Binding(get: { ingredient.wrappedValue.name }, set: { value in
                        ingredient.wrappedValue.name = value; draft.preferenceEvidence = nil; reviewed = false
                    })).focused($inputFocus, equals: prefix + "name")
                    Picker(ht("Ingredient unit"), selection: ingredient.unit) {
                        Text(ht("Count")).tag("count"); Text(ht("Grams")).tag("gram"); Text(ht("Kilograms")).tag("kilogram")
                        Text(ht("Ounces")).tag("ounce"); Text(ht("Pounds")).tag("pound")
                        Text(ht("Milliliters")).tag("milliliter"); Text(ht("Liters")).tag("liter")
                        Text(ht("Fluid ounces")).tag("fluidOunce"); Text(ht("Cups")).tag("cup")
                    }
                    SharedIdeaAmountField(title: ht("Required quantity"), value: ingredient.required, focus: $inputFocus, fieldID: prefix + "required")
                    SharedIdeaAmountField(title: ht("Household stock in this unit"), value: ingredient.stock, focus: $inputFocus, fieldID: prefix + "stock")
                    ForEach(ingredient.wrappedValue.reservations) { snapshot in
                        let reservation = dinnerDraftBinding(snapshot, in: ingredient.reservations)
                        let reservationID = snapshot.id
                        let field = prefix + "reservation.\(reservationID)."
                        TextField(ht("Named reservation"), text: reservation.name)
                            .focused($inputFocus, equals: field + "name")
                        SharedIdeaAmountField(title: ht("Reserved quantity"), value: Binding(get: { reservation.wrappedValue.amount }, set: { reservation.wrappedValue.amount = $0 ?? 0 }),
                                             focus: $inputFocus, fieldID: field + "amount")
                        Button(ht("Remove reservation"), role: .destructive) {
                            inputFocus = nil
                            ingredient.wrappedValue.reservations.removeAll { $0.id == reservationID }
                        }
                    }
                    Button(ht("Add named reservation")) { ingredient.wrappedValue.reservations.append(.init(name: "", amount: 1)) }.disabled(ingredient.wrappedValue.reservations.count >= 20)
                    SharedIdeaAmountField(title: ht("Whole package quantity"), value: ingredient.pack, focus: $inputFocus, fieldID: prefix + "pack")
                    number(ht("Usable yield numerator"), value: ingredient.usableNumerator).focused($inputFocus, equals: prefix + "numerator")
                    number(ht("Usable yield denominator"), value: ingredient.usableDenominator).focused($inputFocus, equals: prefix + "denominator")
                    Text(ht("Use the same unit throughout. Enter 1 / 1 only when the whole pack is usable. Blank evidence remains unknown."))
                    TextField(ht("Household stock and package evidence"), text: ingredient.evidence, axis: .vertical)
                        .focused($inputFocus, equals: prefix + "evidence")
                        .accessibilityLabel(ht("Household stock and package evidence"))
                        .accessibilityIdentifier("household-idea-evidence")
                    Button(ht("Remove ingredient"), role: .destructive) { draft.ingredients.removeAll { $0.id == id }; draft.preferenceEvidence = nil; reviewed = false }.disabled(draft.ingredients.count == 1)
                }.disabled(!own || model.pending != nil)
            }
            if own {
                Button(ht("Add ingredient")) { draft.ingredients.append(.init()); draft.preferenceEvidence = nil; reviewed = false }.disabled(draft.ingredients.count >= 60 || model.pending != nil)
                Button(ht("Save household draft for review")) {
                    let reviewedDraft = draft.normalizedForSave(), selectedID = selection.id
                    draft = reviewedDraft
                    Task { await model.write(ideaID: selectedID, draft: reviewedDraft, approve: false, reviewed: false) }
                }
                    .buttonStyle(PrimaryAction(journal: true))
                    .disabled(model.pending != nil || saved?.draft == draft).accessibilityIdentifier("household-idea-save")
            }
            if let saved, saved.draft == draft {
                SharedMealIdeaPreviewView(idea: saved)
                if let check = saved.preview.preferenceCheck {
                    if !check.blocked.isEmpty { Text(dinnerText("This idea conflicts with a household meal constraint.")) }
                    if check.unresolved.contains("ingredient") { Text(dinnerText("Ingredient details still need review.")) }
                    if check.unresolved.contains("appliance") { Text(dinnerText("Required appliances are unknown.")) }
                    if check.unresolved.contains("brand") { Text(dinnerText("Brand details are unknown.")) }
                    if check.unresolved.contains("duration_unknown") || check.soft.contains("duration_unknown") { Text(dinnerText("Total elapsed preparation time is unknown.")) }
                    if check.blocked.contains("duration_over") || check.soft.contains("duration_over") { Text(dinnerText("Total preparation time exceeds your available time.")) }
                    if check.unresolved.contains("effort") { Text(dinnerText("Recipe effort is unknown.")) }
                    if !check.soft.isEmpty { Text(dinnerText("This idea differs from a soft household preference.")) }
                }
                if saved.preview.requiresPreferenceReview == true {
                    Text(dinnerText("Household preferences changed. Review this idea again."))
                }
                if saved.state == "approved" && saved.preview.requiresPreferenceReview != true {
                    Text(ht("Approved idea only. It is not scheduled and has changed no shared shopping lines."))
                        .font(.body.weight(.medium)).dinnerPaper(DinnerTint.sage)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    Button(ht("Separately propose this approved meal")) { onPropose(saved, model.scope) }
                        .buttonStyle(PrimaryAction(journal: true))
                        .disabled(!own).accessibilityIdentifier("household-idea-propose")
                } else if own {
                    Toggle(ht("I reviewed these household quantities, exclusions, reservations, and usable packs"), isOn: $reviewed)
                    Button(ht("Review adult approval")) { reviewApproval = true }
                        .buttonStyle(PrimaryAction(journal: true))
                        .disabled(!reviewed || !saved.preview.canApprove || model.pending != nil).accessibilityIdentifier("household-idea-approve")
                }
            } else { Text(ht("Save corrections to receive a fresh household preview. Saving edits replaces any earlier approval of this draft.")) }
        }
    }

    private func multilineField(_ title: String, values: Binding<[String]>, focus: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline).accessibilityHidden(true)
            TextField("", text: lines(values), axis: .vertical)
                .focused($inputFocus, equals: focus)
                .accessibilityLabel(title)
                .frame(minHeight: 44)
        }
    }
    private func lines(_ value: Binding<[String]>) -> Binding<String> {
        Binding(get: { value.wrappedValue.joined(separator: "\n") },
                set: { value.wrappedValue = $0.components(separatedBy: "\n") })
    }
    private func number(_ title: String, value: Binding<Int?>) -> some View { TextField(title, value: value, format: .number).keyboardType(.numberPad) }
    private func newDraft() {
        selection = .init()
        reviewed = false
    }

    private func template() {
        newDraft()
        templateUses += 1
        draft = .init(title: ht("Bean and rice bowls"), source: "app_template", servings: 2, minutes: 25,
            assumedExtras: [ht("Water and cooking equipment; review any seasoning separately")],
            ingredients: [.init(name: ht("Rice"), required: 150, evidence: ht("Template quantity; household stock and package evidence still needed")),
                          .init(name: ht("Beans"), required: 250, evidence: ht("Template quantity; household stock and package evidence still needed"))])
    }
}

struct SharedMealIdeaPreviewView: View {
    let idea: SharedMealIdeaPage.Idea
    var body: some View {
        Section {
            ForEach(idea.preview.ingredients) { p in
                if let ingredient = idea.draft.ingredients.first(where: { $0.id == p.id }) {
                    Text(verbatim: ingredient.name).font(.headline)
                    Text(sharedIdeaUnitLabel(ingredient.unit))
                    LabeledContent(ht("Named reserved quantity"), value: p.reserved?.text ?? ht("Unknown"))
                    LabeledContent(ht("Remaining household stock"), value: p.remaining?.text ?? ht("Unknown"))
                    LabeledContent(ht("Uncovered quantity"), value: p.shortage?.text ?? ht("Unknown"))
                        .fontWeight(.semibold).monospacedDigit()
                    LabeledContent(ht("Whole packs needed"), value: p.wholePacks.map(String.init) ?? ht("Unknown"))
                    if p.arithmeticUnavailable == true { Text(ht("This fraction exceeds the supported exact calculation range. Review smaller equivalent quantities.")) }
                    if p.excluded { Text(ht("This ingredient conflicts with a reviewed household exclusion. Replace or remove it.")) }
                    Text(ht("Price unresolved. The shopper must separately review shared packs and budget."))
                        .font(.subheadline).foregroundStyle(Theme.warning)
                }
            }
            if !idea.preview.canApprove { Text(ht("Resolve exclusions and unknown stock, quantity, pack, or usable yield before approval.")) }
        } header: {
            HistoryHeading(ht("Reviewed household supply"), symbol: "cabinet")
        }
    }
}

private func sharedIdeaUnitLabel(_ unit: String) -> String {
    switch unit {
    case "count": return ht("Count")
    case "gram": return ht("Grams")
    case "kilogram": return ht("Kilograms")
    case "ounce": return ht("Ounces")
    case "pound": return ht("Pounds")
    case "milliliter": return ht("Milliliters")
    case "liter": return ht("Liters")
    case "fluidOunce": return ht("Fluid ounces")
    case "cup": return ht("Cups")
    default: return unit
    }
}
private struct SharedIdeaAmountField: View {
    let title: String
    @Binding var value: SharedMealIdeaAmount?
    let focus: FocusState<String?>.Binding
    let fieldID: String
    @State private var entered = ""
    var body: some View {
        TextField(title, text: $entered).keyboardType(.numbersAndPunctuation).focused(focus, equals: fieldID)
            .onAppear { entered = value?.text ?? "" }
            .onChange(of: entered) { _, text in value = SharedMealIdeaAmount.parse(text) }
            .onChange(of: value) { _, amount in if focus.wrappedValue != fieldID { entered = amount?.text ?? "" } }
            .accessibilityHint(ht("Enter a whole number or an exact fraction, such as 1/2. Blank means unknown."))
    }
}

extension MealEligibilityEvidence {
    init(shared: SharedMealPreferenceEvidence?) {
        self.init()
        reviewedIngredientDetails = shared?.reviewedIngredientDetails
        requiredAppliances = shared?.requiredAppliances
        brands = shared?.brands
        effort = shared?.effort.flatMap(MealEffort.init(rawValue:))
    }
    var shared: SharedMealPreferenceEvidence {
        var result = SharedMealPreferenceEvidence()
        result.reviewedIngredientDetails = reviewedIngredientDetails
        result.requiredAppliances = requiredAppliances
        result.brands = brands
        result.effort = effort?.rawValue
        return result
    }
}
