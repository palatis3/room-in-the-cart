import SwiftUI
import CoreDomain

/// SwiftUI may retain a row binding while a collection is removed/reordered or
/// its editor is torn down. Resolve identity on every access, never a saved index.
/// The outgoing row can finish reading its snapshot; late writes cannot resurrect
/// it, change its identity, or accidentally edit the row now at its former index.
func dinnerDraftBinding<Element: Identifiable>(_ snapshot: Element, in collection: Binding<[Element]>) -> Binding<Element> {
    let id = snapshot.id
    return Binding(get: {
        collection.wrappedValue.first { $0.id == id } ?? snapshot
    }, set: { updated, transaction in
        guard updated.id == id else { return }
        var current = collection.wrappedValue
        guard let index = current.firstIndex(where: { $0.id == id }) else { return }
        current[index] = updated
        collection.transaction(transaction).wrappedValue = current
    })
}

// Own the full Form row hit area while keeping the semantic label colors.
private struct DinnerIdeaAcceptanceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrimaryActionLabel(label: configuration.label, isPressed: configuration.isPressed)
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
            .contentShape(Rectangle())
    }
}

extension View {
    /// The visible caption and the text line form one input surface. A simultaneous
    /// tap preserves the text field’s native insertion point and selection gestures.
    func dinnerInputRow(_ focus: FocusState<String?>.Binding, field: String) -> some View {
        contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { focus.wrappedValue = field })
    }
}

/// The caption focuses its separately editable field. VoiceOver exposes one native input.
struct DinnerNamedInput<Field: View>: View {
    let title: String
    let activate: () -> Void
    @ViewBuilder let field: () -> Field

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: activate) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless).accessibilityHidden(true)
            field().textFieldStyle(WorkingInputStyle()).accessibilityLabel(title)
                .padding(.horizontal, 20).padding(.bottom, 8)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded(activate))
        }
        .listRowInsets(EdgeInsets())
    }
}

/// Hosting focus with the Form keeps its fields and Done control in the same
/// SwiftUI focus scope, including inside the periodic access check on iOS 17.
struct DinnerEditorFocus<Content: View>: View {
    @FocusState private var field: String?
    @ViewBuilder let content: (FocusState<String?>.Binding) -> Content
    var body: some View { content($field) }
}

enum DinnerEditorPurpose { case manual, reusable, idea }
struct DinnerTemplateEditor: View {
    @ObservedObject var model: DinnerFeatureModel
    let purpose: DinnerEditorPurpose
    let isDecisionRoot: Bool
    enum ReviewPresentation { case sheet, inPlace, inPlaceClosingDecisionOnSave }
    private let reviewPresentation: ReviewPresentation
    private var reviewsInPlace: Bool { reviewPresentation != .sheet }
    private struct ManualReview {
        let proposal: DinnerProposal
        let occurrence: MealOccurrence
        let ingredients: [LedgerContribution]
        let atHomeLines: Set<UUID>
    }
    private enum ManualSaveResult {
        case saved(ManualReview), changed
    }
    @State private var initialDraft: DinnerTemplateDraft
    @State private var initialScheduled: Bool
    @State private var initialDate: Date
    @State private var manualReview: ManualReview?
    @State private var confirmDiscard = false
    @State private var newIngredient: UUID?
    @State private var showFieldErrors = false
    @State private var reviewFailure: UUID?
    @State private var originalIdea: DinnerIdeaDraft?
    @State private var atHome: [UUID: String] = [:]
    @State private var draft: DinnerTemplateDraft
    @State private var scheduled = false
    @State private var date = Date()
    @State private var fallback = false
    @State private var yieldConfirmed = false
    @State private var availabilityConfirmed = false
    @State private var assumptions = ""
    @State private var reviewed: MealTemplate?
    @State private var originalIdentity: DinnerFeatureModel.EditorIdentity?
    @State private var supplyEvidence: [DinnerIdeaFoodEvidence]
    @State private var reviewedIdea: DinnerIdeaDraft?
    @State private var acceptedID = UUID()
    @State private var showPreview = false
    @State private var completed = false
    @State private var savedAsDraft = false
    @State private var accepting = false
    @State private var activeAttempt: UUID?
    @State private var firstSaveCue: BrandCartMotion.Cue?
    @State private var presentInEditor = false
    @AccessibilityFocusState private var savedResultFocused: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dinnerHousehold) private var dinnerHousehold
    @Environment(\.closeDinnerDecision) private var closeDecision
    init(model: DinnerFeatureModel, purpose: DinnerEditorPurpose, initial: MealTemplate? = nil, idea: DinnerIdeaDraft? = nil, servingsUnknown: Bool = false, planForDay: Bool = false, initialDay: MealDay? = nil, isDecisionRoot: Bool = false, reviewPresentation: ReviewPresentation = .sheet) {
        self.model = model; self.purpose = purpose
        self.isDecisionRoot = isDecisionRoot
        self.reviewPresentation = reviewPresentation
        let startDate = initialDay?.date ?? Date()
        let assigned = planForDay || initialDay != nil
        _scheduled = State(initialValue: assigned)
        _initialScheduled = State(initialValue: assigned)
        _date = State(initialValue: startDate)
        _initialDate = State(initialValue: startDate)
        _originalIdea = State(initialValue: idea)
        _originalIdentity = State(initialValue: model.editorIdentity)
        _supplyEvidence = State(initialValue: idea?.supplyEvidence ?? [])
        var draft = DinnerTemplateDraft(idea?.template ?? initial)
        if servingsUnknown { draft.servings = "" }
        _initialDraft = State(initialValue: draft)
        _draft = State(initialValue: draft)
        _acceptedID = State(initialValue: model.state.acceptedDinners.first(where: { $0.sourceIdeaID == idea?.id && idea != nil })?.id ?? UUID())
        _yieldConfirmed = State(initialValue: idea?.yieldConfirmed ?? false)
        _availabilityConfirmed = State(initialValue: idea?.availabilityConfirmed ?? false)
        _assumptions = State(initialValue: idea?.assumptions.joined(separator: "\n") ?? "")
    }
    var body: some View {
        if let originalIdentity, model.editorIdentity == originalIdentity {
            editor
        } else {
            Text(dinnerText("Planning access changed or expired. Reconnect and review again.")).padding()
        }
    }
    private var manualSaveResult: ManualSaveResult? {
        guard let manualReview, let originalIdentity, model.editorIdentity == originalIdentity,
              let shop = model.shop, shop.id == manualReview.proposal.shopID else { return nil }
        let occurrence = shop.mealOccurrences.first { $0.id == manualReview.occurrence.id }
        let hasReceipt = model.state.applyReceipts.contains {
            $0.proposal == manualReview.proposal && $0.appliedBy == originalIdentity.actorID
        }
        guard hasReceipt || occurrence != nil else { return nil }
        guard hasReceipt, let occurrence, occurrence == manualReview.occurrence else { return .changed }
        let ids = Set(occurrence.ingredientContributionIDs)
        let saved = shop.contributions.filter { ids.contains($0.id) }
        let lines = Set(saved.map(\.lineID))
        let active = shop.lines.filter { lines.contains($0.id) && !$0.isTrashed }
        guard saved.count == ids.count, saved == manualReview.ingredients, active.count == lines.count,
              Set(active.filter { $0.dinnerAtHomeAt != nil }.map(\.id)) == manualReview.atHomeLines else { return .changed }
        return .saved(manualReview)
    }
    private var hasManualEdits: Bool {
        guard purpose == .manual, manualSaveResult == nil else { return false }
        return draft != initialDraft || scheduled != initialScheduled || (scheduled && date != initialDate) || !atHome.isEmpty
    }

    private var editor: some View {
        Group {
            if reviewsInPlace {
                if showPreview {
                    DinnerPreviewView(model: model, showsToolbarCancel: true)
                        .environment(\.closeDinnerDecision, finishManualPreview)
                        .navigationBarBackButtonHidden()
                        .interactiveDismissDisabled(hasManualEdits || model.busy)
                } else { focusedForm }
            } else {
                focusedForm.dinnerApplyPresentation(model, presented: $showPreview)
            }
        }.preference(key: DinnerManualEditsVisible.self, value: hasManualEdits || (reviewsInPlace && showPreview && model.busy))
            .preference(key: DinnerManualPreviewVisible.self, value: reviewsInPlace && showPreview)
    }

    private func finishManualPreview() {
        showPreview = false
        if reviewPresentation == .inPlaceClosingDecisionOnSave, manualSaveResult != nil { closeDecision?() }
    }

    // Keep Review within reach for a long grocery list. On short screens and at
    // accessibility sizes the button scrolls with the form to leave room to type.
    private var pinsReview: Bool {
        purpose == .manual && !typeSize.isAccessibilitySize && verticalSize != .compact
    }

    private var focusedForm: some View {
        DinnerEditorFocus { focus in focusedEditor(focus) }.dinnerAccess(model)
    }
    private func focusedEditor(_ inputFocus: FocusState<String?>.Binding) -> some View {
        VStack(spacing: 0) {
            if inputFocus.wrappedValue != nil {
                DinnerFocusedDoneBar(identifier: purpose == .idea ? "dinnerFocusedKeyboardDone" : dinnerText("Done")) {
                    inputFocus.wrappedValue = nil
                }
            }
            ScrollViewReader { scroll in
                editorForm(inputFocus)
                    .onChange(of: newIngredient) { _, id in
                        // Bring the lazy row into the form before asking its name field to focus.
                        if let id { scroll.scrollTo(id, anchor: .top) }
                    }
                    .onChange(of: reviewFailure) { _, _ in
                        scroll.scrollTo("reviewFeedback", anchor: .bottom)
                    }
                    .onChange(of: inputFocus.wrappedValue) { _, field in
                        guard showFieldErrors, let field, field == "title" || field == "servings" else { return }
                        scroll.scrollTo(field, anchor: .top)
                    }
            }
            if !showPreview, manualSaveResult == nil, pinsReview {
                reviewButton(inputFocus)
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(Theme.canvas)
            } else if !showPreview, manualSaveResult != nil {
                Button(dinnerText("Done")) { dismiss() }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("dinner.manual.done")
                    .padding(.horizontal, 20).padding(.vertical, 8)
                    .background(Theme.canvas)
            }
        }
        .navigationTitle(purpose == .manual ? dinnerText("Manual dinner") : purpose == .idea ? dinnerText("Dinner idea") : dinnerText("Reusable dinner"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hasManualEdits && !isDecisionRoot)
        .interactiveDismissDisabled(hasManualEdits)
        .confirmationDialog(dinnerText("Discard this dinner?"), isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button(dinnerText("Discard dinner"), role: .destructive) { dismiss() }
            Button(dinnerText("Keep editing"), role: .cancel) {}
        }
        .toolbar {
            if hasManualEdits && !isDecisionRoot {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(dinnerText("Cancel")) { confirmDiscard = true }
                        .accessibilityIdentifier("dinner.manual.cancel")
                }
            }
            if purpose == .idea, reviewed != nil, reviewedIdea != nil, !completed, inputFocus.wrappedValue == nil {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(dinnerText("Edit"), action: continueEditing)
                        .disabled(accepting).accessibilityIdentifier("dinnerReviewEdit")
                }
            }
        }
        .onAppear { presentInEditor = true }
        .onDisappear {
            presentInEditor = false
            activeAttempt = nil
            firstSaveCue = nil
        }
        .onChange(of: scene) { _, phase in
            if phase != .active { activeAttempt = nil; firstSaveCue = nil }
        }
    }
    private func editorForm(_ inputFocus: FocusState<String?>.Binding) -> some View {
        let manualResult = showPreview ? nil : manualSaveResult
        return WorkingForm {
            if let manualResult {
                manualSaveConfirmation(manualResult)
            } else if completed {
                let showsFirstSaveMark = firstSaveCue != nil && model.milestoneAccess() && !typeSize.isAccessibilitySize
                Section {
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            if let reviewed { Text(verbatim: reviewed.title).marketJournalTitle(.title2) }
                            Text(dinnerText(savedAsDraft ? "Idea draft saved. You can edit it again in Dinner ideas." :
                                "Dinner saved. Choose it separately to add grocery needs."))
                                .accessibilityFocused($savedResultFocused)
                                .accessibilityIdentifier(showsFirstSaveMark ? "dinner.firstSaveConfirmation" : "dinner.savedConfirmation")
                            if !savedAsDraft {
                                Text(dinnerText(model.state.freeReusableDinnerID == acceptedID
                                    ? "Find your Free reusable dinner in Dinner library. You can plan a night there."
                                    : "Find this recipe in Dinner library. Your calendar stayed the same."))
                                    .font(.subheadline).foregroundStyle(Theme.secondary)
                            }
                        }
                        if showsFirstSaveMark {
                            BrandCartMotion(cue: firstSaveCue, kind: .firstDinner)
                                .frame(width: 48, height: 48)
                        } else if !typeSize.isAccessibilitySize {
                            DinnerPear(savedAsDraft ? .book : .checked, size: 64)
                        }
                    }
                    .dinnerPaper(DinnerTint.sage)
                    .listRowInsets(EdgeInsets())
                    .accessibilityElement(children: .contain)
                    .onAppear { savedResultFocused = true }
                    Button(dinnerText("Done")) { dismiss() }.buttonStyle(PrimaryAction())
                }
            } else if let reviewed {
                reviewedFacts(reviewed)
                Section {
                    if let idea = reviewedIdea {
                        let review = DinnerIdeaEngine.review(idea)
                        ForEach(review.issues, id: \.self) { Text(dinnerIssue($0)) }
                        Text(review.canClaimCoverage ? dinnerText("Yield and availability were marked reviewed. Pack prices still need separate evidence.") : dinnerText("Acceptance does not confirm food coverage, stock or checkout cost."))
                        DinnerIdeaSupplyViews(model: model, idea: idea) { value, ingredientID in
                            supplyEvidence.removeAll { $0.id == ingredientID }
                            if let value { supplyEvidence.append(value) }
                            reviewedIdea?.supplyEvidence = supplyEvidence
                        }
                        .disabled(accepting)
                        Button(dinnerText("Accept idea")) {
                            saveAccepted { feedback in
                                await model.acceptIdea(idea, acceptedID: acceptedID, onFirstSave: feedback)
                            }
                        }
                        .buttonStyle(DinnerIdeaAcceptanceButtonStyle())
                        .listRowInsets(EdgeInsets())
                        .disabled(!review.canAccept || !model.editable)
                        .accessibilityIdentifier("dinnerAcceptIdea")
                        Button(dinnerText("Save editable draft")) {
                            Task {
                                guard await model.saveIdea(idea) else { return }
                                originalIdea = idea
                                if reviewedIdea == idea {
                                    savedAsDraft = true
                                    completed = true
                                }
                            }
                        }
                            .foregroundStyle(Theme.action).disabled(!model.editable)
                    } else {
                        Button(dinnerText("Save accepted dinner")) {
                            saveAccepted { feedback in
                                await model.accept(reviewed, id: acceptedID, fallback: fallback, onFirstSave: feedback)
                            }
                        }
                            .buttonStyle(PrimaryAction()).disabled(!model.editable).accessibilityIdentifier("ledgerSaveDinner")
                    }
                    Button(dinnerText("Continue editing"), action: continueEditing)
                        .foregroundStyle(Theme.action).disabled(accepting)
                }
            } else {
                DinnerTemplateFields(draft: $draft, focus: inputFocus, atHome: $atHome, newIngredient: $newIngredient,
                                     offersAtHome: purpose == .manual && model.localIdeaWorkspaceID != nil,
                                     manual: purpose == .manual, showFieldErrors: showFieldErrors) {
                    if purpose == .manual {
                        nightPicker
                    }
                }
                if purpose == .reusable {
                    Section {
                        Toggle(dinnerText("Accept as a fallback dinner"), isOn: $fallback)
                            .toggleStyle(LabeledRowToggleStyle())
                        if fallback {
                            Text(dinnerText("This marks the recipe as a backup. You still decide whether to replace a dinner."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        Text(dinnerText("Saving a reusable dinner does not choose it for this pickup."))
                    }
                }
                if purpose == .idea {
                    Section(dinnerText("Review assumptions")) {
                        if originalIdea?.catalogVersion == "reviewed-catalog-v1" {
                            Text(dinnerText("Suggested by Room in the Cart"))
                        }
                        workingTextField(dinnerText("Assumptions, one per line"), text: $assumptions, axis: .vertical)
                            .focused(inputFocus, equals: "assumptions")
                            .accessibilityLabel(dinnerText("Assumptions, one per line"))
                        Toggle(dinnerText("Usable yield reviewed"), isOn: $yieldConfirmed)
                        Toggle(dinnerText("Availability reviewed"), isOn: $availabilityConfirmed)
                        if let originalIdea, !originalIdea.hardExclusions.isEmpty {
                            Text(dinnerFormat("Required exclusions: %@", originalIdea.hardExclusions.joined(separator: ", ")))
                        }
                        Text(dinnerText("Review every ingredient and quantity. Accepted ideas remain separate from chosen dinners."))
                    }
                }
                if !draft.title.isEmpty, dinnerHousehold?.decisionAccess != nil {
                    NavigationLink(HistoryCopy.text("Family decision history")) { FamilyDecisionsEntry(localShopID: model.shop?.id, initialDish: draft.title) }
                        .foregroundStyle(Theme.action)
                }
                if purpose == .manual, let shop = model.shop { grocerySummary(shop) }
                if !pinsReview { Section { reviewButton(inputFocus) } }
            }
            if !completed, manualResult == nil { DinnerFeedback(model: model).id("reviewFeedback") }
        }.id(manualResult != nil)
    }

    private var nightPicker: some View {
        Section {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    DinnerPear(.date, size: 52, acknowledgement: scheduled ? 1 : 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(dinnerText("Assign a date"), isOn: $scheduled)
                        .toggleStyle(LabeledRowToggleStyle())
                    if !scheduled {
                        Text(dinnerText("You can choose a night later."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(DinnerTint.lavender)
            .listRowInsets(EdgeInsets())
            if scheduled {
                DatePicker(dinnerText("Dinner date"), selection: $date, displayedComponents: .date)
                    .accessibilityIdentifier("dinner.manual.date")
                    .environment(\.timeZone, model.shop.flatMap { TimeZone(identifier: $0.basis.timeZoneIdentifier) } ?? .current)
            }
        } header: {
            DinnerSectionTitle(dinnerText("Night"), symbol: "calendar")
        }
    }

    @ViewBuilder private func reviewedFacts(_ meal: MealTemplate) -> some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: meal.title).marketJournalTitle(.title2)
                    LabeledContent(ledgerText("Servings")) {
                        Text(verbatim: meal.servings.description).font(.headline).monospacedDigit()
                    }
                    if let minutes = meal.leadTimeMinutes {
                        Text(tonightText("Preparation time") + " · " + Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes])))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
                if !typeSize.isAccessibilitySize { DinnerPear(.book, size: 60) }
            }
            .dinnerPaper()
            .listRowInsets(EdgeInsets())
            MealPreferenceIssues(result: MealEligibilityPolicy.evaluate(profile: model.mealPreferences, template: meal))
        } header: {
            DinnerSectionTitle(dinnerText("Review dinner"), symbol: "checklist")
        }
        DinnerReviewedIngredients(ingredients: meal.ingredients)
        if !meal.servingGroups.isEmpty {
            Section {
                ForEach(meal.servingGroups) { group in
                    Text(dinnerFormat("%@ · %@ servings", group.name, group.servings.description))
                    if group.isProtected {
                        Label(dinnerText("Protected group"), systemImage: "lock")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                    }
                }
            } header: {
                DinnerSectionTitle(dinnerText("Serving groups"), symbol: "person.2")
            }
        }
        DinnerReviewedInstructions(steps: meal.recipeSteps)
        if !meal.notes.isEmpty || !meal.exclusions.isEmpty || meal.sourceURL != nil {
            Section {
                if !meal.notes.isEmpty { Text(verbatim: meal.notes) }
                if !meal.exclusions.isEmpty {
                    Text(ledgerFormat("Exclusions: %@", meal.exclusions.joined(separator: ", ")))
                }
                if let source = meal.sourceURL {
                    Text(verbatim: source).textSelection(.enabled).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            } header: {
                DinnerSectionTitle(dinnerText("Notes"), symbol: "note.text")
            }
        }
    }

    private func reviewButton(_ focus: FocusState<String?>.Binding) -> some View {
        Button(dinnerText("Review")) { review(focus) }
            .buttonStyle(PrimaryAction()).disabled(!model.editable)
            .accessibilityIdentifier("ledgerReviewDinner")
    }

    private func grocerySummary(_ shop: ShoppingLedger) -> some View {
        let entered = draft.ingredients.filter { !$0.isEmptyPlaceholder }
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                Label(dinnerDestinationLabel(shop, in: model.workspace), systemImage: "basket")
                    .font(.headline).foregroundStyle(Theme.ink)
                if entered.isEmpty {
                    Text(dinnerText("Only the dinner will be saved. Your shopping list stays the same."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                } else {
                    ForEach(entered) { row in
                        let home = row.checkedWithoutAmount && atHome[row.id] == row.name
                        let amount = row.checkedWithoutAmount ? dinnerText("No amount specified") :
                            dinnerQuantity(try? row.reviewedQuantity(), named: row.name)
                        VStack(alignment: .leading, spacing: 4) {
                            GroceryNameAndAmount(name: row.name, amount: amount)
                            if home {
                                Label(dinnerText("Already at home"), systemImage: "checkmark.circle")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.onSelection)
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
            }
            .dinnerPaper()
            .listRowInsets(EdgeInsets())
            .accessibilityIdentifier("dinner.manual.grocerySummary")
        }
    }

    @ViewBuilder private func manualSaveConfirmation(_ result: ManualSaveResult) -> some View {
        switch result {
        case .saved(let review):
            let occurrence = review.occurrence
            let groceries = review.ingredients.filter { !review.atHomeLines.contains($0.lineID) }
            let home = review.ingredients.filter { review.atHomeLines.contains($0.lineID) }
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        Label(dinnerText("Dinner changes saved."), systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.onSelection)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(dinnerText("Dinner changes saved."))
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("dinner.manual.saved")
                            .accessibilityFocused($savedResultFocused)
                            .onAppear { savedResultFocused = true }
                        Text(verbatim: occurrence.title).marketJournalTitle(.title2)
                        Text(occurrence.scheduledDay.map { DinnerWeekDate.label($0, locale: locale) } ?? dinnerText("Unscheduled"))
                            .accessibilityIdentifier("dinner.manual.savedDate")
                        Text(dinnerFormat("Servings: %@", occurrence.servings.description)).monospacedDigit()
                    }
                    .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    if !typeSize.isAccessibilitySize { DinnerPear(.checked, size: 72) }
                }
                .dinnerPaper(DinnerTint.sage)
                .listRowInsets(EdgeInsets())
            }
            if let shop = model.shop {
                let list = dinnerDestinationLabel(shop, in: model.workspace)
                Section {
                    Text(verbatim: groceries.isEmpty ? dinnerFormat("No groceries added to %@.", list)
                        : dinnerFormat("Added to %@", list))
                        .marketJournalTitle(.title3)
                        .accessibilityIdentifier("dinner.manual.groceryResult")
                    ForEach(groceries) { item in
                        let amount = item.isHandCheckedUnmeasuredIngredient ? dinnerText("No amount specified")
                            : dinnerQuantity(item.quantity, named: item.productName)
                        GroceryNameAndAmount(name: item.productName, amount: amount)
                            .accessibilityElement(children: .combine)
                    }
                }
                if !home.isEmpty {
                    Section {
                        ForEach(home) { item in
                            Label(item.productName, systemImage: "checkmark.circle")
                                .foregroundStyle(Theme.onSelection)
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("Already at home"), symbol: "house")
                    }
                }
            }
            Section {
                Text(dinnerText("Find this meal in All chosen dinners. Your reusable recipes stayed the same."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .dinnerPaper().listRowInsets(EdgeInsets())
            }
        case .changed:
            Section { Text(dinnerText("This dinner changed. Review the current dinner plan.")) }
        }
    }

    private func saveAccepted(_ save: @escaping (@escaping (DinnerFeatureModel.FirstDinnerSave) -> Void) async -> Bool) {
        guard !accepting, let originalIdentity, model.editorIdentity == originalIdentity else { return }
        let attempt = UUID()
        activeAttempt = attempt
        accepting = true
        Task {
            let saved = await save { receipt in
                guard activeAttempt == attempt, presentInEditor, scene == .active,
                      model.milestoneAccess(), originalIdentity == receipt.editor, model.editorIdentity == receipt.editor,
                      acceptedID == receipt.acceptedID else { return }
                firstSaveCue = .init()
            }
            accepting = false
            activeAttempt = nil
            if saved, presentInEditor, model.editorIdentity == originalIdentity { completed = true }
        }
    }

    private func continueEditing() {
        reviewed = nil
        reviewedIdea = nil
    }

    private func review(_ inputFocus: FocusState<String?>.Binding) {
        guard model.editable, manualSaveResult == nil, !showPreview else { return }
        do {
            if purpose == .manual {
                showFieldErrors = true
                if draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    inputFocus.wrappedValue = "title"
                    return
                }
                if (try? DinnerEntry.positive(draft.servings)) == nil {
                    inputFocus.wrappedValue = "servings"
                    return
                }
            }
            let template = try draft.template(validate: purpose != .idea, skipEmptyIngredients: purpose == .manual)
            inputFocus.wrappedValue = nil
            if purpose == .manual {
                guard let shop = model.shop else { return }
                let day = try DinnerEntry.date(date, zone: shop.basis.timeZoneIdentifier, scheduled: scheduled)
                let confirmed = Set(draft.ingredients.filter { $0.checkedWithoutAmount && atHome[$0.id] == $0.name }.map(\.id))
                let meal = PlannedDinner(template: template, day: day, confirmedAtHome: confirmed)
                if model.prepare([.choose(meal)]), let preview = model.preview,
                   let occurrence = preview.projectedMeals.first(where: { $0.id == meal.occurrenceID }) {
                    let ids = Set(occurrence.ingredientContributionIDs)
                    let ingredients = preview.projectedContributions.filter { ids.contains($0.id) }
                    manualReview = ManualReview(proposal: preview.proposal, occurrence: occurrence,
                        ingredients: ingredients, atHomeLines: preview.confirmedAtHomeLineIDs.intersection(ingredients.map(\.lineID)))
                    showPreview = true
                } else if model.error != nil {
                    reviewFailure = UUID()
                }
            } else if purpose == .idea {
                var idea = try originalIdea ?? model.newIdea(seed: 0, exclusions: DinnerEntry.list(draft.exclusions), manual: template)
                idea.preferenceRevision = model.mealPreferences?.revision
                idea.template = template; idea.yieldConfirmed = yieldConfirmed; idea.availabilityConfirmed = availabilityConfirmed
                supplyEvidence = supplyEvidence.filter { row in
                    row.workspaceID == model.localIdeaWorkspaceID && row.shopID == model.shop?.id &&
                    template.ingredients.contains { $0.id == row.id && $0.name == row.ingredientName }
                }
                idea.supplyEvidence = supplyEvidence.isEmpty ? nil : supplyEvidence
                idea.assumptions = DinnerEntry.list(assumptions); reviewedIdea = idea; reviewed = template
                model.clearErrorAfterSuccessfulReview()
            } else {
                reviewed = template
                model.clearErrorAfterSuccessfulReview()
            }
        } catch {
            model.report(error)
            if pinsReview {
                inputFocus.wrappedValue = nil
                reviewFailure = UUID()
            }
        }
    }
}

struct DinnerReviewedIngredients: View {
    let ingredients: [MealIngredient]
    var body: some View {
        if !ingredients.isEmpty {
            Section {
                ForEach(ingredients) { ingredient in
                    VStack(alignment: .leading, spacing: 4) {
                        GroceryNameAndAmount(name: ingredient.name, amount: ingredient.reviewedAmountLabel)
                        if !ingredient.notes.isEmpty {
                            Text(verbatim: ingredient.notes).font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        if !ingredient.exclusions.isEmpty {
                            Text(ledgerFormat("Exclusions: %@", ingredient.exclusions.joined(separator: ", ")))
                                .font(.subheadline)
                        }
                    }.accessibilityElement(children: .combine)
                }
            } header: {
                DinnerSectionTitle(dinnerText("Ingredients"), symbol: "basket")
            }
        }
    }
}

struct DinnerReviewedInstructions: View {
    let steps: [RecipeStep]?
    @State private var expanded = false

    var body: some View {
        if let steps, !steps.isEmpty {
            if steps.count > 4 {
                Section {
                    DisclosureGroup(isExpanded: $expanded) {
                        stepRows(steps)
                    } label: {
                        DinnerSectionTitle(dinnerText("Cooking instructions"), symbol: "list.number")
                        Text(verbatim: steps.count.formatted()).font(.headline).foregroundStyle(Theme.action)
                    }
                    .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "dinner.review.instructions"))
                }
            } else {
                Section {
                    stepRows(steps)
                } header: {
                    DinnerSectionTitle(dinnerText("Cooking instructions"), symbol: "list.number")
                }
            }
        }
    }

    private func stepRows(_ steps: [RecipeStep]) -> some View {
        ForEach(steps.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text((index + 1).formatted()).font(.headline).foregroundStyle(Theme.action)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: steps[index].instruction)
                    if let minutes = steps[index].suggestedTimerMinutes {
                        Text(String(format: recordsText("Suggested timer: %lld min"), Int64(minutes)))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                }
            }.accessibilityElement(children: .combine)
        }
    }
}

struct DinnerTemplateFields<Night: View>: View {
    @Binding var draft: DinnerTemplateDraft
    let focus: FocusState<String?>.Binding
    @Binding var atHome: [UUID: String]
    @Binding var newIngredient: UUID?
    let offersAtHome: Bool
    let manual: Bool
    let showFieldErrors: Bool
    @ViewBuilder let night: () -> Night
    @State private var showRecipeDetails = false
    @State private var showPreferences = false
    @State private var pendingRemoval: DinnerIngredientDraft?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Section {
            DinnerNamedInput(title: dinnerText("Dinner name"), activate: { focus.wrappedValue = "title" }) {
                TextField(dinnerText("Dinner name"), text: $draft.title, prompt: Text(dinnerText("For example, bean tacos")).foregroundStyle(Theme.secondary))
                    .focused(focus, equals: "title")
                    .submitLabel(.next)
                    .onSubmit { focus.wrappedValue = "servings" }
                    .accessibilityIdentifier("ledgerDinnerTitle")
            }.id("title")
            if showFieldErrors, draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(dinnerText("Enter a dinner name.")).foregroundStyle(Theme.error).accessibilityIdentifier("dinner.manual.nameError")
            }
            DinnerNamedInput(title: dinnerText("Total servings"), activate: { focus.wrappedValue = "servings" }) {
                TextField(dinnerText("Total servings"), text: $draft.servings, prompt: Text(dinnerText("For example, 2")).foregroundStyle(Theme.secondary))
                    .focused(focus, equals: "servings")
                    .submitLabel(.done).onSubmit { focus.wrappedValue = nil }
                    .accessibilityIdentifier("ledgerDinnerServings")
                    .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
            }.id("servings")
            if showFieldErrors, (try? DinnerEntry.positive(draft.servings)) == nil {
                Text(dinnerText("Total servings: enter a number greater than zero.")).foregroundStyle(Theme.error)
            }
        } header: {
            DinnerSectionTitle(dinnerText("Dinner"), symbol: "fork.knife")
        }
        night()
        if !manual { recipeDetails }
        Section {
            Text(dinnerText(manual ? "Skip this section for dinner only. To add an ingredient, enter an amount or choose “Use without a measured amount”." : "Enter exact amounts or leave them unresolved. Count means individual units, not packs."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(draft.ingredients) { ingredient in
                ingredientRow(ingredient)
            }
            Button {
                let added = DinnerIngredientDraft()
                draft.ingredients.append(added)
                newIngredient = added.id
            } label: {
                Label(dinnerText(draft.ingredients.isEmpty ? "Add ingredient" : "Add another ingredient"), systemImage: "plus")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }.foregroundStyle(Theme.action).disabled(draft.ingredients.count >= 200)
                .accessibilityIdentifier("dinner.ingredient.add")
        } header: {
            DinnerSectionTitle(dinnerText("Ingredients"), symbol: "basket")
        }
        .confirmationDialog(dinnerText("Remove this ingredient?"), isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible, presenting: pendingRemoval) { ingredient in
            Button(dinnerText("Remove ingredient"), role: .destructive) {
                draft.ingredients.removeAll { $0.id == ingredient.id }
                atHome[ingredient.id] = nil
            }
            Button(dinnerText("Keep editing"), role: .cancel) {}
        } message: { ingredient in
            Text(verbatim: ingredient.name)
        }
        if manual { recipeDetails }
        Section {
            DisclosureGroup(isExpanded: $showPreferences) {
                MealEvidenceFields(draft: $draft.evidence, focus: focus)
            } label: {
                Label(tonightText("Ingredients, brands and equipment (optional)"), systemImage: "slider.horizontal.3")
                    .foregroundStyle(Theme.action)
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: tonightText("Ingredients, brands and equipment (optional)"), identifier: "dinner.mealEvidence"))
        }
        Section {
            if !manual || !draft.groups.isEmpty {
                Text(dinnerText("Name each group explicitly. Protected groups keep their reviewed portions when guests change."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            ForEach(draft.groups) { group in
                let row = dinnerDraftBinding(group, in: $draft.groups)
                VStack(alignment: .leading, spacing: 8) {
                    WorkingField(dinnerText("Group name")) {
                        TextField(dinnerText("Group name"), text: row.name, prompt: Text(verbatim: "—"))
                            .focused(focus, equals: "group.\(group.id).name")
                    }
                    WorkingField(dinnerText("Group servings")) {
                        TextField(dinnerText("Group servings"), text: row.servings, prompt: Text(verbatim: "—"))
                            .focused(focus, equals: "group.\(group.id).servings")
                            .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Toggle(dinnerText("Protected group"), isOn: row.isProtected)
                    Button(dinnerText("Remove group"), role: .destructive) { draft.groups.removeAll { $0.id == group.id } }
                        .buttonStyle(.borderless).foregroundStyle(Theme.error)
                }.padding(.vertical, 6).textFieldStyle(WorkingInputStyle())
            }
            Button { draft.groups.append(DinnerGroupDraft()) } label: {
                Label(dinnerText("Add serving group"), systemImage: "person.badge.plus")
                    .frame(minHeight: 44)
            }
            .foregroundStyle(Theme.action).disabled(draft.groups.count >= 100)
        } header: {
            DinnerSectionTitle(dinnerText("Serving groups"), symbol: "person.2")
        }
    }

    private func ingredientRow(_ ingredient: DinnerIngredientDraft) -> some View {
        let row = dinnerDraftBinding(ingredient, in: $draft.ingredients)
        let prefix = "ingredient.\(ingredient.id)."
        return VStack(alignment: .leading, spacing: 8) {
            if draft.ingredients.count > 1, let position = draft.ingredients.firstIndex(where: { $0.id == ingredient.id }) {
                Text(dinnerFormat("Ingredient %lld", Int64(position + 1)))
                    .font(.headline).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            }
            if let source = ingredient.originalWording { Text(verbatim: source).font(.subheadline).foregroundStyle(Theme.secondary) }
            draftField(dinnerText("Ingredient name"), value: row.name, key: prefix + "name")
            if !ingredient.checkedWithoutAmount {
                ingredientAmount(row, prefix: prefix)
            }
            Toggle(tonightText("Use without a measured amount"), isOn: row.checkedWithoutAmount)
                .toggleStyle(LabeledRowToggleStyle())
                .accessibilityLabel(ingredient.name.isEmpty ? tonightText("Use without a measured amount") :
                    ingredient.name + ", " + tonightText("Use without a measured amount"))
            if offersAtHome, !ingredient.checkedWithoutAmount, ingredient.amount.isEmpty,
               !ingredient.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(dinnerText("Already have it? Choose “Use without a measured amount”, then mark it as already at home."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if offersAtHome, ingredient.checkedWithoutAmount,
               !ingredient.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Toggle(dinnerText("I have this at home. Leave it off this shopping list."), isOn: Binding(
                    get: { atHome[ingredient.id] == ingredient.name },
                    set: { atHome[ingredient.id] = $0 ? ingredient.name : nil }
                ))
                .toggleStyle(LabeledRowToggleStyle())
                .accessibilityLabel(ingredient.name + ", " + dinnerText("I have this at home. Leave it off this shopping list."))
                .accessibilityIdentifier("dinner.atHome." + ingredient.id.uuidString)
            }
            if manual {
                DisclosureGroup {
                    ingredientNotes(row, prefix: prefix)
                } label: { Text(dinnerText("Notes and exclusions")) }
                    .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: prefix + "details"))
            } else { ingredientNotes(row, prefix: prefix) }
            if !manual || draft.ingredients.count > 1 || !ingredient.isEmptyPlaceholder {
                Button(role: .destructive) {
                    focus.wrappedValue = nil
                    pendingRemoval = ingredient
                } label: {
                    Text(dinnerText("Remove ingredient"))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless).foregroundStyle(Theme.error)
                .accessibilityIdentifier(prefix + "remove")
                .accessibilityValue(Text(verbatim: ingredient.name))
            }
        }.padding(.vertical, 6)
        .id(ingredient.id)
        .task(id: newIngredient == ingredient.id) {
            guard newIngredient == ingredient.id else { return }
            focus.wrappedValue = prefix + "name"
            newIngredient = nil
        }
        .onChange(of: ingredient.name) { _, _ in atHome[ingredient.id] = nil }
        .onChange(of: ingredient.checkedWithoutAmount) { _, _ in atHome[ingredient.id] = nil }
    }

    private func ingredientAmount(_ row: Binding<DinnerIngredientDraft>, prefix: String) -> some View {
        let layout = typeSize > .large || dinnerUnit(row.unit.wrappedValue).count > 10
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
        return layout {
            draftField(dinnerText("Amount, optional"), value: row.amount, key: prefix + "amount", axis: .horizontal)
                .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled()
            VStack(alignment: .leading, spacing: 5) {
                Text(dinnerText("Unit")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
                DinnerUnitPicker(unit: row.unit)
                    .pickerStyle(.menu).labelsHidden()
                    .frame(minHeight: 44, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func ingredientNotes(_ row: Binding<DinnerIngredientDraft>, prefix: String) -> some View {
        draftField(dinnerText("Ingredient notes"), value: row.notes, key: prefix + "notes")
        draftField(dinnerText("Ingredient exclusions, one per line"), value: row.exclusions, key: prefix + "exclusions")
    }

    private var recipeDetails: some View {
        Section {
            DisclosureGroup(isExpanded: $showRecipeDetails) {
                draftField(dinnerText("Notes"), value: $draft.notes, key: "notes")
                draftField(dinnerText("Source URL, optional"), value: $draft.source, key: "source", axis: .horizontal)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                draftField(tonightText("Ingredients to avoid, one per line"), value: $draft.exclusions, key: "exclusions")
                draftField(tonightText("Minutes of prep remaining (optional)"), value: $draft.lead, key: "leadTime", axis: .horizontal)
                    .keyboardType(.numberPad)
                draftField(dinnerText("Completed steps, one per line"), value: $draft.completed, key: "completed")
            } label: {
                Label(tonightText("Optional recipe details"), systemImage: "note.text")
                    .foregroundStyle(Theme.action)
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: tonightText("Optional recipe details"), identifier: "dinner.recipeDetails"))
        }
    }

    private func draftField(_ title: String, value: Binding<String>, key: String, axis: Axis = .vertical) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Keep the purpose visible when a value replaces the native prompt.
            // The editable field already exposes this same accessible name.
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            TextField(title, text: value, prompt: Text(""), axis: axis)
                .textFieldStyle(WorkingInputStyle())
                .fixedSize(horizontal: false, vertical: true)
                .focused(focus, equals: key)
                .accessibilityLabel(title).accessibilityIdentifier(key)
        }
        .dinnerInputRow(focus, field: key)
    }
}
struct DinnerUnitPicker: View {
    @Binding var unit: UnitOfMeasure
    var body: some View {
        Picker(dinnerText("Unit"), selection: $unit) { ForEach(UnitOfMeasure.allCases, id: \.self) { Text(dinnerUnit($0)).tag($0) } }
    }
}
struct DinnerLibraryView: View {
    @ObservedObject var model: DinnerFeatureModel
    @Environment(\.pickupLedger) private var liveLedger
    @EnvironmentObject private var workspaceAccess: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @Environment(\.guardianChildCoordinator) private var child
    @State private var query = ""
    @State private var pinnedOnly = false
    @State private var sources: [TonightMealModel.Source] = []
    private struct SourceScope: Equatable {
        let identity: CapturePrivateIdentity
        let ledgerID: UUID
    }
    @State private var finishedSourceRead: SourceScope?
    @State private var sourceReadFailed = false
    @State private var reviewingSource: TonightMealModel.Source?
    @State private var planning: AcceptedDinner?
    @State private var date = Date()
    private var identity: CapturePrivateIdentity? {
        guard let liveLedger, model.store === liveLedger, model.basketPrepAccess(), model.localIdeaWorkspaceID != nil,
              scene == .active, UIApplication.shared.isProtectedDataAvailable,
              child?.presented != true, household.projection?.grantId == nil else { return nil }
        return CapturePrivateIdentity.current(access: workspaceAccess, household: household)
    }

    private func visible(_ key: CookSoonPin.Recipe) -> Bool {
        guard pinnedOnly else { return true }
        guard let owner = identity?.mealFeedbackOwner else { return false }
        return model.workspace.cookSoonPins.contains(.init(owner: owner, recipe: key))
    }
    @ViewBuilder private func pin(_ key: CookSoonPin.Recipe) -> some View {
        if let liveLedger, let original = identity {
            RecipePinButton(ledger: liveLedger, recipe: key, owner: original.mealFeedbackOwner,
                            authorize: { identity == original })
        }
    }
    private var sourceScope: SourceScope? {
        guard let identity, let ledgerID = liveLedger?.sourceWorkspaceID else { return nil }
        return SourceScope(identity: identity, ledgerID: ledgerID)
    }
    private func loadSources() async {
        reviewingSource = nil
        finishedSourceRead = nil
        sourceReadFailed = false
        sources = []
        guard let original = sourceScope else { return }
        let authorized = { sourceScope == original && !Task.isCancelled }
        do {
            let current = try await TonightRecipeLibrary.read(authorize: authorized)
            guard authorized() else { return }
            sources = current
        } catch {
            guard authorized() else { return }
            sourceReadFailed = true
        }
        finishedSourceRead = original
    }

    private var filtering: Bool { pinnedOnly || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var accepted: [AcceptedDinner] {
        model.state.acceptedDinners.filter { $0.template.matchesRecipeSearch(query) && visible(.reviewed($0.template.id)) }
    }
    private var earlier: [MealTemplate] {
        model.workspace.mealTemplates.filter { $0.matchesRecipeSearch(query) && visible(.reviewed($0.id)) }
    }
    private var imported: [TonightMealModel.Source] {
        guard let sourceScope, finishedSourceRead == sourceScope else { return [] }
        return sources.filter {
            visible(.imported($0.id)) && PrivateRecipeSearch.matches(query, title: $0.recipe.title, ingredients: $0.recipe.ingredients)
        }
    }
    @ViewBuilder private var libraryTools: some View {
        Section {
            NavigationLink {
                DinnerTemplateEditor(model: model, purpose: .reusable)
            } label: {
                Label(dinnerText("Save a familiar dinner"), systemImage: "plus")
                    .font(.headline).foregroundStyle(Theme.action).frame(minHeight: 44)
            }.accessibilityIdentifier("ledgerNewTemplate")
            Text(dinnerText("One accepted dinner can be your Free reusable dinner. Changing this selection does not change dinners already chosen."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        if let liveLedger, model.store === liveLedger {
            Section { RecordsRecoveryLink(accessibilityID: "dinner.recipeFiles", dinnerModel: model) }
        }
    }

    @State private var showPreview = false
    var body: some View {
        JournalList {
            Group {
                Section {
                    if model.localIdeaWorkspaceID != nil {
                        DinnerBanner(dinnerText("Private recipes"),
                            detail: dinnerText("Save a recipe here to use again. Find meals you’ve planned in All chosen dinners."),
                            pose: .book, acknowledgement: pinnedOnly ? 1 : 0)
                            .listRowInsets(EdgeInsets())
                    }
                    PrivateRecipeSearchField(query: $query)
                    if identity != nil { Toggle(tonightText("Show Cook soon only"), isOn: $pinnedOnly) }
                }
                if !earlier.isEmpty {
                    Section {
                        if !model.paid && earlier.contains(where: { $0.id != model.workspace.mealTemplates.first?.id }) {
                            Text(dinnerText("Free includes quick reuse of the first recipe you saved here. For other recipes, choose Plan for a day and review the amounts."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        ForEach(earlier) { template in
                            NavigationLink { DinnerTemplateEditor(model: model, purpose: .reusable, initial: template) } label: {
                                Text(verbatim: template.title).marketJournalTitle(.title2)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            if identity != nil {
                                DinnerServingNote(template: template)
                                if let evidence = template.sourceEvidence { RecipeSourceDisclosure(evidence: evidence) }
                                SavedDinnerHandoffLink(recipe: template)
                                    .disabled(!model.paid && template.id != model.workspace.mealTemplates.first?.id)
                                pin(.reviewed(template.id))
                            }
                            NavigationLink(tonightText("Plan for a day")) {
                                DinnerTemplateEditor(model: model, purpose: .manual, initial: template, planForDay: true)
                            }
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("My recipes"), symbol: "book")
                    }
                }
                if !filtering { libraryTools }
                if filtering, accepted.isEmpty, earlier.isEmpty, imported.isEmpty,
                   !sourceReadFailed, sourceScope == nil || finishedSourceRead == sourceScope {
                    Text(tonightText("No matching recipes")).accessibilityIdentifier("dinner.recipeNoMatch")
                }
                if !accepted.isEmpty || (!filtering && earlier.isEmpty) {
                    Section {
                        if model.state.acceptedDinners.isEmpty {
                            Text(dinnerText("No accepted dinners yet."))
                        } else if model.state.acceptedDinners.count > 1 {
                            DinnerReuseExplanation(hasSeat: model.paid)
                        }
                        ForEach(accepted) { dinner in
                            let isFreeReusable = model.state.freeReusableDinnerID == dinner.id
                            VStack(alignment: .leading, spacing: 8) {
                                Text(verbatim: dinner.template.title).marketJournalTitle(.title2)
                                DinnerServingNote(template: dinner.template)
                                if dinner.acceptedFallback { Text(dinnerText("Accepted fallback")) }
                                if isFreeReusable {
                                    Label(dinnerText("Your Free reusable dinner"), systemImage: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.onSelection)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(Theme.selection, in: RoundedRectangle(cornerRadius: 9))
                                }
                            }
                            .padding(.horizontal, 16).padding(.vertical, 14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(isFreeReusable ? DinnerTint.sage : DinnerTint.lavender)
                            .listRowInsets(EdgeInsets())
                            pin(.reviewed(dinner.template.id))
                            if let evidence = dinner.template.sourceEvidence {
                                NavigationLink(captureText("Original recipe source")) {
                                    RecipeSourceReview(model: model, templateID: dinner.template.id, evidence: evidence)
                                }
                            }
                            if !isFreeReusable {
                                Button(dinnerText("Use as Free reusable dinner")) { Task { _ = await model.selectFree(dinner.id) } }
                            }
                            if let liveLedger, identity != nil, isFreeReusable || model.paid {
                                NavigationLink(recordsText("Cook this recipe")) {
                                    ReusableDinnerCookingEntry(ledger: liveLedger, recipe: dinner.template, acceptedID: dinner.id) {
                                        model.store === liveLedger && model.basketPrepAccess() &&
                                            (model.state.freeReusableDinnerID == dinner.id || model.paid)
                                    }
                                }
                            }
                            if identity != nil {
                                SavedDinnerHandoffLink(recipe: dinner.template)
                                    .disabled(!model.paid && !isFreeReusable)
                            }
                            Button(dinnerText("Choose for this pickup")) { showPreview = model.choose(dinner, day: nil) }
                                .disabled(!model.paid && !isFreeReusable).accessibilityIdentifier("ledgerChooseTemplate")
                            if planning?.id == dinner.id, isFreeReusable || model.paid, let zone = model.shop?.basis.timeZoneIdentifier {
                                DatePicker(dinnerText("Dinner date"), selection: $date, displayedComponents: .date)
                                    .environment(\.timeZone, TimeZone(identifier: zone) ?? .current)
                                Button(tonightText("Preview dinner choice")) {
                                    do {
                                        let day = try MealDay(date: date, timeZoneIdentifier: zone)
                                        showPreview = model.choose(dinner, day: day)
                                    } catch { model.report(error) }
                                }
                            } else {
                                Button(tonightText("Plan for a day")) { planning = dinner; date = Date() }
                                    .disabled(!model.paid && !isFreeReusable)
                            }
                            NavigationLink(dinnerText("Review as a new dinner version")) {
                                DinnerTemplateEditor(model: model, purpose: .reusable, initial: dinner.template)
                            }
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("Accepted dinners"), symbol: "book.closed")
                    }
                }
                if let sourceScope, sourceScope == finishedSourceRead, sourceReadFailed {
                    Section(tonightText("Saved sources to review")) {
                        Text(dinnerText("Your saved recipe sources couldn’t be opened."))
                        Button(recordsText("Try again")) { Task { await loadSources() } }
                            .accessibilityIdentifier("dinner.retryRecipeSources")
                    }
                }
                if !imported.isEmpty {
                    Section(tonightText("Saved sources to review")) {
                        ForEach(imported) { source in
                            Button { reviewingSource = source } label: {
                                WorkingRouteLabel(source.recipe.title,
                                    detail: tonightText("Saved source — review servings and ingredient amounts"), systemImage: "doc.text")
                            }
                            pin(.imported(source.id))
                        }
                    }
                }
                if filtering { libraryTools }
                DinnerFeedback(model: model)
            }.listRowBackground(Theme.surface)
        }.navigationTitle(dinnerText("Dinner library")).dinnerAccess(model, keepsOrigin: true).disabled(!model.editable)
            .onChange(of: model.paid) { _, paid in
                if !paid && planning?.id != model.state.freeReusableDinnerID { planning = nil }
            }
            .task(id: sourceScope) {
                query = ""; pinnedOnly = false; planning = nil
                await loadSources()
            }
            .sheet(item: $reviewingSource) { source in
                if let liveLedger, let original = sourceScope, original == finishedSourceRead {
                    NavigationStack {
                        TonightRecipeReview(ledger: liveLedger, source: source,
                                            currentIdentity: { sourceScope == original ? original.identity : nil })
                    }
                }
            }
            .dinnerApplyPresentation(model, presented: $showPreview)
    }
}
struct DinnerReuseExplanation: View {
    let hasSeat: Bool
    var body: some View {
        WorkingRecordHeading(dinnerText(hasSeat ? "Reuse any accepted dinner" : "Choose one dinner to reuse"),
            detail: dinnerText(hasSeat
                ? "Your Free choice is the one you can still reuse if your planning seat ends."
                : "Switch your Free choice anytime. Your other recipes, planned dinners and shopping list stay as they are."),
            systemImage: "book.closed")
    }
}

private struct DinnerServingNote: View {
    let template: MealTemplate
    @State private var expanded = false
    @State private var reveal = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(dinnerFormat("Servings: %@", template.servings.description), systemImage: "fork.knife")
                .font(.body.weight(.medium)).monospacedDigit()
            if !template.servingGroups.isEmpty {
                Button {
                    reveal = false
                    expanded.toggle()
                } label: {
                    Label(dinnerText("Serving details"), systemImage: expanded ? "chevron.down" : "chevron.forward")
                        .frame(minHeight: 44)
                }.buttonStyle(.borderless)
                    .accessibilityValue(expanded ? Text("Expanded") : Text("Collapsed"))
                if expanded {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(template.servingGroups) { group in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dinnerFormat("%@ · %@ servings", group.name, group.servings.description))
                                if group.isProtected {
                                    Label(dinnerText("Protected group"), systemImage: "lock")
                                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                                }
                            }.accessibilityElement(children: .combine)
                        }
                    }
                    .opacity(reduceMotion || reveal ? 1 : 0.8)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: reveal)
                    .onAppear { reveal = true }
                }
            }
        }
    }
}

struct DinnerIdeasView: View {
    @ObservedObject var model: DinnerFeatureModel
    @State private var patternIndex = 0
    @State private var exclusions = ""
    @State private var generated: DinnerIdeaDraft?
    @FocusState private var enteringExclusions: Bool
    var body: some View {
        JournalList {
            Group {
                Section {
                    DinnerBanner(dinnerText("Start with a dinner idea"),
                        detail: dinnerText("Accept an idea to save it in Dinner library. You can choose a night later."),
                        pose: .cook)
                        .listRowInsets(EdgeInsets())
                    NavigationLink {
                        DinnerTemplateEditor(model: model, purpose: .idea)
                    } label: {
                        Label(dinnerText("Write a dinner idea"), systemImage: "square.and.pencil")
                            .font(.headline).foregroundStyle(Theme.action).frame(minHeight: 44)
                    }
                }
                if !model.ideaCatalog.isEmpty {
                    Section {
                        let patterns = model.ideaPatterns
                        Picker(dinnerText("Starting meal"), selection: $patternIndex) {
                            ForEach(Array(patterns.enumerated()), id: \.element.id) { index, pattern in
                                Text(pattern.title).tag(index)
                            }
                        }
                        if patterns.indices.contains(patternIndex) {
                            patternFacts(patterns[patternIndex])
                        } else { Text(dinnerText("No meal patterns match the current constraints.")) }
                        WorkingField(dinnerText("Hard exclusions, one per line"), onTitleTap: { enteringExclusions = true }) {
                            TextField(dinnerText("Hard exclusions, one per line"), text: $exclusions, prompt: Text(""), axis: .vertical)
                                .textFieldStyle(WorkingInputStyle()).focused($enteringExclusions)
                        }
                        Button(dinnerText("Prepare editable idea")) {
                            enteringExclusions = false
                            do {
                                generated = try model.newIdea(seed: UInt64(patternIndex), exclusions: DinnerEntry.list(exclusions))
                            } catch { model.report(error) }
                        }
                        .buttonStyle(PrimaryAction())
                        .disabled(!patterns.indices.contains(patternIndex))
                        if let generated {
                            Text(verbatim: generated.template.title)
                                .marketJournalTitle(.title2)
                            NavigationLink(dinnerText("Review prepared idea")) { DinnerTemplateEditor(model: model, purpose: .idea, idea: generated) }
                        }
                    } header: {
                        DinnerSectionTitle(dinnerText("Room in the Cart meal patterns"), symbol: "fork.knife")
                    }
                }
                Section {
                    if model.state.ideas.isEmpty { Text(dinnerText("No saved idea drafts.")) }
                    ForEach(model.state.ideas) { idea in
                        NavigationLink(idea.template.title) { DinnerTemplateEditor(model: model, purpose: .idea, idea: idea) }
                    }
                } header: {
                    DinnerSectionTitle(dinnerText("Saved idea drafts"), symbol: "note.text")
                }
                DinnerFeedback(model: model)
            }.listRowBackground(Theme.surface)
        }.navigationTitle(dinnerText("Dinner ideas"))
            .keyboardDoneAction(visible: enteringExclusions, title: dinnerText("Done"), identifier: "dinner.idea.exclusionsDone") {
                enteringExclusions = false
            }
            .onChange(of: model.ideaPatterns.map(\.id)) { _, _ in generated = nil; patternIndex = 0 }
            .onChange(of: patternIndex) { _,_ in generated = nil }
            .onChange(of: exclusions) { _,_ in generated = nil }
            .dinnerAccess(model).disabled(!model.editable)
    }

    private func patternFacts(_ pattern: MealTemplate) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: pattern.ingredients.map(\.name).formatted(.list(type: .and)))
                .font(.headline)
            Text(dinnerFormat("Servings: %@", pattern.servings.description))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if let minutes = pattern.leadTimeMinutes {
                Text(tonightText("Preparation time") + " · " + Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes])))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            MealPreferenceIssues(result: MealEligibilityPolicy.evaluate(profile: model.mealPreferences, template: pattern))
        }.padding(.vertical, 4)
    }
}

/// A form sibling gives Done its own rectangular target, clear of navigation and keyboard chrome.
struct DinnerFocusedDoneBar: View {
    var identifier = "dinnerFocusedKeyboardDone"
    let dismissKeyboard: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: dismissKeyboard) {
                Text(dinnerText("Done"))
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.action)
            .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.canvas, ignoresSafeAreaEdges: [])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dinnerFocusedKeyboardDoneBar")
    }
}

/// Each cue starts at the originating user or commit event. Recreating its view
/// later can only show the remaining interval, never restart a completed event.
struct BrandCartMotion: View {
    struct Cue: Equatable {
        let id = UUID()
        let began = ContinuousClock.now
    }
    enum Kind { case firstDinner, aboutReplay }
    let cue: Cue?
    let kind: Kind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @State private var cancelled: UUID?

    var body: some View {
        Group {
            if let cue, !reduceMotion, scene == .active, cancelled != cue.id {
                TimelineView(.animation) { _ in
                    let pose = pose(at: elapsed(since: cue))
                    BrandCartMark(pearOffset: pose.offset, pearAngle: pose.angle)
                }
                .task(id: cue.id) {
                    try? await ContinuousClock().sleep(until: cue.began.advanced(by: .milliseconds(duration)))
                    if !Task.isCancelled { cancelled = cue.id }
                }
            } else { BrandCartMark() }
        }
        .onChange(of: cue, initial: true) { _, incoming in
            if scene != .active || reduceMotion { cancelled = incoming?.id }
        }
        .onDisappear { cancelled = cue?.id }
        .onChange(of: scene) { _, phase in if phase != .active { cancelled = cue?.id } }
        .onChange(of: reduceMotion) { _, reduced in if reduced { cancelled = cue?.id } }
        .accessibilityHidden(true)
    }

    private var duration: Int { kind == .firstDinner ? 120 : 480 }

    private func elapsed(since cue: Cue) -> Double {
        let delta = cue.began.duration(to: .now).components
        return Double(delta.seconds) * 1_000 + Double(delta.attoseconds) / 1e15
    }

    private func pose(at milliseconds: Double) -> (offset: CGSize, angle: Double) {
        let tip: Double = kind == .firstDinner ? 35 : 125
        let tuck: Double = kind == .firstDinner ? 80 : 300
        func progress(_ start: Double, _ end: Double) -> Double {
            let x = min(1, max(0, (milliseconds - start) / (end - start)))
            return x * x * (3 - 2 * x)
        }
        if milliseconds < tip {
            return (CGSize(width: 2, height: -3), 5 * progress(0, tip))
        }
        if milliseconds < tuck {
            let p = progress(tip, tuck)
            return (CGSize(width: 2 - 2 * p, height: -3 + 2 * p), 5 - 3 * p)
        }
        let p = progress(tuck, Double(duration))
        return (CGSize(width: 0, height: -1 + p), 2 - 2 * p)
    }
}
