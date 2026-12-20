import SwiftUI
import UIKit
import CoreDomain

struct UrgentRepairView: View {
    static var entryTitle: String { pTr("Missing a meal ingredient?") }
    @ObservedObject var model: PickupModel
    private enum Field { case food, meal, required, available }
    @FocusState private var field: Field?
    @State private var food = ""
    @State private var meal = ""
    @State private var required = ""
    @State private var available = ""
    @State private var unit: UnitOfMeasure = .count
    @State private var hasDue = false
    @State private var due = Date()
    @State private var confirmedAt: Date?
    @State private var operationID = UUID()
    @State private var showRepair = false
    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            ShopHeading(pTr("Meal shortfall"),
                        detail: pTr("Enter what the meal needs and what you have. Use your shopping list for groceries you want to buy."),
                        pose: .basket)
            WorkingField(pTr("Ingredient"), onTitleTap: { field = .food }) {
                TextField("", text: $food)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .food)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit { field = .meal }
            }
            WorkingField(pTr("Meal or purpose"), onTitleTap: { field = .meal }) {
                TextField("", text: $meal)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .meal)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .onSubmit { field = .required }
            }
            WorkingField(pTr("Amount the meal needs"), onTitleTap: { field = .required }) {
                TextField("", text: $required)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .required)
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.next)
                    .onSubmit { field = .available }
            }
            WorkingField(pTr("Amount you can use now"), onTitleTap: { field = .available }) {
                TextField("", text: $available)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .available)
                    .keyboardType(.numbersAndPunctuation)
                    .submitLabel(.done)
                    .onSubmit { field = nil }
            }
            PickupChoiceRow(title: pTr("Unit"), selection: $unit, options: UnitOfMeasure.allCases.map { ($0, pTr($0.rawValue)) })
            Toggle(pTr("I checked this food’s identity and usable amount"), isOn: Binding(
                get: { confirmedAt != nil }, set: { confirmedAt = $0 ? Date() : nil }
            ))
            Toggle(pTr("Meal deadline is known"), isOn: $hasDue)
            if hasDue { DatePicker(pTr("Needed by"), selection: $due) }
            Button(pTr("Save and review meal options")) { save() }.buttonStyle(PrimaryAction()).disabled(confirmedAt == nil)
        }.navigationTitle(pTr("Missing ingredient"))
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: [food, meal, required, available, unit.rawValue]) { _, _ in confirmedAt = nil }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneAction(visible: field != nil, title: tr("Done")) { field = nil }
            .task { await model.load() }
            .navigationDestination(isPresented: $showRepair) { PickupRepairView(model: model) }
            .disabled(model.saving)
    }
    private func save() {
        do {
            guard let confirmedAt, !food.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !meal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let needed = try ComparisonModel.quantity(required, unit), let stock = try ComparisonModel.quantity(available, unit) else { throw CocoaError(.validationMissingMandatoryProperty) }
            let need = UrgentMealNeed(id: operationID, food: food, meal: meal, required: needed, available: stock, due: hasDue ? due : nil, confirmedAt: confirmedAt)
            Task {
                guard await model.addUrgent(need) else { return }
                operationID = UUID()
                food = ""; meal = ""; required = ""; available = ""
                unit = .count; hasDue = false; due = Date(); self.confirmedAt = nil
                showRepair = true
            }
        } catch { model.error = pTr("Enter the food, meal and valid required and available amounts.") }
    }
}

struct PickupRepairDraft {
    struct Fields: Equatable {
        var needID: UUID?
        var instruction = ""
        var minutes = ""
        var knownDue = false
        var due = Date()
    }

    let shopID: UUID?
    let id = UUID()
    var fields = Fields() {
        didSet {
            if fields != oldValue {
                extraTrip = false
                repeatMeal = false
            }
        }
    }
    var extraTrip = false
    var repeatMeal = false
    // An assisted instruction keeps its stock review through manual text edits.
    // Clearing/restarting the draft is the explicit path back to unbound manual entry.
    var reviewedPantryBasis: LedgerCanonicalPackStockEvidence.Basis?

    mutating func synchronize(with journey: PickupJourney?) {
        if shopID != journey?.id {
            self = PickupRepairDraft(shopID: journey?.id)
        } else if journey?.repairs.contains(where: { $0.id == id }) == true {
            var next = PickupRepairDraft(shopID: shopID, fields: fields)
            next.fields.instruction = ""
            self = next
        }
    }

    func instruction(in journey: PickupJourney, at now: Date) -> PickupRepair? {
        guard shopID == journey.id, let needID = fields.needID,
              !fields.instruction.isEmpty,
              fields.minutes.isEmpty || Int(fields.minutes).map({ (0...10080).contains($0) }) == true else { return nil }
        let savedDue = journey.savedMealDeadline(for: needID)
        return PickupRepair(id: id, needID: needID, instruction: fields.instruction, createdAt: now,
                            extraTripAgreed: extraTrip, repeatMealAgreed: repeatMeal, elapsedMinutes: Int(fields.minutes),
                            due: fields.knownDue ? min(fields.due, savedDue ?? fields.due) : savedDue)
    }
}

struct PickupRepairView: View {
    @Environment(\.pickupLedger) private var fallbackLedger
    @ObservedObject var model: PickupModel
    private enum Field { case purpose, amount, instruction, minutes }
    @FocusState private var field: Field?
    @FocusState private var stockField: PickupNewStockSection.Field?
    @State private var needSource: PickupOrderSource?
    @State private var lineID: UUID?
    @State private var purpose = ""
    @State private var amount = ""
    @State private var priority: AllocationPriority = .required
    @State private var repairDraft = PickupRepairDraft(shopID: nil)
    @State private var submittingRepair = false
    var body: some View {
        let journey = model.journey
        let repairNeeds = journey?.currentRepairNeeds ?? []
        let urgentNeeds = journey?.recoveryCurrentUrgent ?? []
        let showsCoverage = (journey?.pickup != nil && !repairNeeds.isEmpty) || !urgentNeeds.isEmpty
        let demands = showsCoverage ? (model.allocation?.demands ?? []) : []
        let coverageByNeed = Dictionary(demands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        WorkingForm {
            PickupSaveStatus(model: model)
            if let ledger = fallbackLedger, let pickupID = model.journey?.id,
               model.journey?.basket?.phase == .reportedPlaced {
                Section {
                    NavigationLink {
                        PickupMealRecoveryEntry(model: model, ledger: ledger, pickupID: pickupID)
                    } label: {
                        ShopActionLabel(recoveryText("Current dinners after arrival"),
                            detail: recoveryText("Check shortages and saved instructions for this pickup."), systemImage: "fork.knife")
                    }.accessibilityIdentifier("pickup.mealRecovery")
                }
            }
            if let pickup = journey?.pickup {
                Section(pTr("Meal needs and protected portions")) {
                    ForEach(repairNeeds) { need in
                        reviewedNeed(need, coverage: coverageByNeed[need.id])
                    }
                    needFields(pickup)
                }
            }
            ForEach(urgentNeeds) { need in
                urgentSection(need, coverage: coverageByNeed[need.id])
            }
            ForEach(model.journey?.carriedMeals ?? []) { need in
                Section(pTr("Carried meal need · review before accepting")) {
                    Text("\(need.name): \(pQuantity(need.amount))")
                    Text(pTr("No current stock or purchase is assumed for this carried need."))
                }
            }
            if model.journey?.closedAt == nil { PickupNewStockSection(model: model, field: $stockField).id(model.selectedID) }
            if let journey = model.journey { PickupSavedStockSection(model: model, journey: journey) }
            if let ledger = fallbackLedger {
                NavigationLink {
                    PickupFallbackReviewEntry(model: model, ledger: ledger) { selected in
                        guard selected.shopID == model.journey?.id else { return }
                        repairDraft = selected
                    }
                } label: {
                    ShopActionLabel(dinnerText("Recover with an accepted dinner"),
                        detail: recoveryText("Compare saved options with paid access, or write instructions below for free."),
                        systemImage: "book")
                }
                .accessibilityLabel(dinnerText("Recover with an accepted dinner"))
                .accessibilityValue(recoveryText("Compare saved options with paid access, or write instructions below for free."))
            }
            Section(pTr("Free manual meal repair")) {
                let choices: [(UUID?, String)] = [(nil, pTr("Choose a need"))]
                    + repairNeeds.map { (Optional($0.id), $0.name) } + urgentNeeds.map { (Optional($0.id), $0.meal) }
                PickupChoiceRow(title: pTr("Affected meal need"), selection: $repairDraft.fields.needID, options: choices)
                if let id = repairDraft.fields.needID {
                    if let coverage = coverageByNeed[id] {
                        PickupAmountRow(pTr("Still short"), coverage.shortfall.map { pQuantity($0, unit: coverage.unit) } ?? pTr("Unresolved"))
                    }
                    if let detail = journey?.recoveryCurrentDetails.first(where: { $0.id == id }), !detail.exclusions.isEmpty {
                        Text("\(pTr("Keep these exclusions")): \(detail.exclusions.joined(separator: ", "))").font(.headline)
                    }
                }
                WorkingField(pTr("Exact food, portions, exclusions and instructions"), onTitleTap: { field = .instruction }) {
                    TextField("", text: $repairDraft.fields.instruction, axis: .vertical)
                        .textFieldStyle(WorkingInputStyle()).focused($field, equals: .instruction)
                }
                WorkingField(pTr("Remaining elapsed preparation minutes (optional)"), onTitleTap: { field = .minutes }) {
                    TextField("", text: $repairDraft.fields.minutes).textFieldStyle(WorkingInputStyle())
                        .keyboardType(.numberPad).focused($field, equals: .minutes)
                }
                Toggle(pTr("Meal deadline is known"), isOn: $repairDraft.fields.knownDue)
                if repairDraft.fields.knownDue { DatePicker(pTr("Meal deadline"), selection: $repairDraft.fields.due) }
                Text(pTr("Include thawing, soaking and marinating time unless those steps are already complete. A note does not confirm new stock or settle a shortage."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                if let saved = journey?.savedMealDeadline(for: repairDraft.fields.needID) {
                    LabeledContent(shopText("Saved meal deadline"), value: saved.formatted())
                    if repairDraft.fields.knownDue, repairDraft.fields.due > saved {
                        Text(shopText("The earlier saved deadline still applies.")).font(.subheadline)
                    }
                }
                Toggle(pTr("I agree to an extra top-up trip for this repair"), isOn: $repairDraft.extraTrip)
                Toggle(pTr("I agree to repeat a meal for this repair"), isOn: $repairDraft.repeatMeal)
                Button(pTr("Save reviewed repair instructions")) { saveRepair() }.buttonStyle(PrimaryAction())
                if repairDraft.reviewedPantryBasis != nil {
                    Button(dinnerText("Start a new manual instruction")) {
                        let target = repairDraft.fields.needID
                        repairDraft = PickupRepairDraft(shopID: model.journey?.id)
                        repairDraft.fields.needID = target
                    }
                }
            }.disabled(submittingRepair || model.saving || model.hasPendingSave)
            ForEach(model.journey?.currentRepairInstructions ?? []) { repair in
                Section(pTr("Saved meal instruction")) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let name = repairNeeds.first(where: { $0.id == repair.needID })?.name
                            ?? urgentNeeds.first(where: { $0.id == repair.needID })?.meal {
                            Text(verbatim: name).marketJournalTitle(.title3)
                        }
                        Text(verbatim: repair.instruction).fixedSize(horizontal: false, vertical: true)
                        if let due = repair.due { LabeledContent(pTr("Needed by"), value: due.formatted()) }
                        Text(pTr(repair.timingConfirmed ? "Entered preparation time fits the deadline" : "Timing conditional or deadline missed · review before cooking"))
                            .font(.subheadline.weight(.medium))
                        Text(repair.createdAt.formatted()).font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .shopPaper()
                }
            }
            NavigationLink {
                PickupCookView(model: model)
            } label: {
                ShopActionLabel(pTr("Preview a dated cook instruction"), systemImage: "doc.text")
            }
            .accessibilityLabel(pTr("Preview a dated cook instruction"))
            // The new instruction reaches the journey only after the repair
            // commits. Never open a preview of the previous revision mid-save.
            .disabled(submittingRepair || model.saving || model.hasPendingSave)
        }.navigationTitle(pTr("Repair the meal"))
            .onChange(of: PickupOrderSource(model: model), initial: true) { _, source in
                if needSource == nil || (lineID == nil && purpose.isEmpty && amount.isEmpty && priority == .required) {
                    needSource = source
                } else if source != needSource, field == .purpose || field == .amount {
                    field = nil
                }
            }
            .onChange(of: model.journey?.id, initial: true) { _, _ in repairDraft.synchronize(with: model.journey) }
            .onChange(of: model.journey?.repairs.last?.id) { _, _ in repairDraft.synchronize(with: model.journey) }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneAction(visible: field != nil || stockField != nil, title: tr("Done")) {
                field = nil
                stockField = nil
            }
    }

    @ViewBuilder private func needFields(_ pickup: PickupLedger) -> some View {
        if let needSource, needSource.matches(model) {
            Text(pTr("Enter separate named needs within the food required. Protected portions allocate before dinner portions."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            PickupChoiceRow(title: pTr("Food"), selection: $lineID,
                options: [(nil, pTr("Choose a line"))] + pickup.orderLines.map { (Optional($0.id), $0.name) })
            if let line = pickup.orderLines.first(where: { $0.id == lineID }) {
                PickupAmountRow(pTr("Original order quantity"), pQuantity(line.ordered))
            }
            WorkingField(pTr("Meal or protected purpose"), onTitleTap: { field = .purpose }) {
                TextField("", text: $purpose).textFieldStyle(WorkingInputStyle()).focused($field, equals: .purpose)
                    .submitLabel(.next).onSubmit { field = .amount }
            }
            WorkingField(pTr("Amount in original line units"), onTitleTap: { field = .amount }) {
                TextField("", text: $amount).textFieldStyle(WorkingInputStyle()).keyboardType(.numbersAndPunctuation).focused($field, equals: .amount)
            }
            Picker(pTr("Priority"), selection: $priority) {
                Text(pTr("Protected")) .tag(AllocationPriority.protected)
                Text(pTr("Required")).tag(AllocationPriority.required)
                Text(pTr("Flexible")).tag(AllocationPriority.flexible)
            }
            Button(pTr("Add reviewed need")) { addNeed() }.frame(minHeight: 44)
        } else if let needSource {
            Text(shopText("This form can’t save to the current pickup.")).font(.subheadline)
            if needSource.original(in: model) != nil {
                Button(shopText("Return to original pickup")) {
                    guard needSource.original(in: model) != nil, !model.saving, !model.hasPendingSave else { return }
                    model.selectedID = needSource.journeyID
                }.disabled(model.saving || model.hasPendingSave)
            }
        }
    }

    private func reviewedNeed(_ need: AllocationNeed, coverage: StockDemandCoverage?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("\(need.name): \(pQuantity(need.amount))").font(.headline).monospacedDigit()
            if need.priority == .protected {
                BrandScopeLabel(pTr("set aside first"), systemImage: "shield")
            }
            if let coverage { coverageSummary(coverage) }
            if let detail = model.journey?.recoveryCurrentDetails.first(where: { $0.id == need.id }) {
                if !detail.exclusions.isEmpty { Text("\(pTr("Keep these exclusions")): \(detail.exclusions.joined(separator: ", "))") }
                if let day = detail.scheduledDay { Text("\(day.iso8601) · \(day.timeZoneIdentifier)") }
                if let minutes = detail.leadTimeMinutes { Text("\(pTr("Saved elapsed preparation minutes")): \(minutes)") }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func urgentSection(_ need: UrgentMealNeed, coverage: StockDemandCoverage?) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: need.food).marketJournalTitle(.title3)
                PickupAmountRow(pTr("Required"), pQuantity(need.required))
                if need.carriedFromID == nil {
                    PickupAmountRow(pTr("Initially observed available"), pQuantity(need.available))
                } else { Text(pTr("Previous stock is not assumed available for this shop. Confirm it again.")) }
                if let coverage {
                    Divider()
                    coverageSummary(coverage)
                }
                Text(need.due.map { "\(pTr("Needed by")): \($0.formatted())" } ?? pTr("Deadline unknown · timing remains conditional"))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Text(pTr(need.resolved ? "Manually marked handled" : "Open meal need")).font(.headline)
            }
            .fixedSize(horizontal: false, vertical: true)
            .shopPaper()
            if !need.resolved {
                Button(pTr("Mark handled after reviewing the meal")) {
                    Task {
                        await model.change { value in
                            if let index = value.urgent.firstIndex(where: { $0.id == need.id }) {
                                value.urgent[index].resolved = true
                            }
                        }
                    }
                }
                .frame(minHeight: 44)
            }
        } header: { Text(need.meal).textCase(nil) }
    }

    private func coverageSummary(_ coverage: StockDemandCoverage) -> some View {
        let allocated = coverage.allocated?.description ?? pTr("Unresolved")
        let shortfall = coverage.shortfall.map { pQuantity($0, unit: coverage.unit) } ?? pTr("Unresolved")
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(pTr("Allocated")): \(allocated) · \(pTr("Still short")): \(shortfall)")
                .font(.body.weight(.medium)).monospacedDigit()
            ForEach(coverage.issues, id: \.self) { Text(pTr($0.rawValue)).font(.subheadline).foregroundStyle(Theme.secondary) }
        }
    }

    private func addNeed() {
        guard let needSource, needSource.matches(model) else { return }
        do {
            guard let line = model.journey?.pickup?.orderLines.first(where: { $0.id == lineID }), !purpose.isEmpty, let quantity = try ComparisonModel.quantity(amount, line.ordered.unit) else { throw CocoaError(.validationMissingMandatoryProperty) }
            let need = AllocationNeed(id: UUID(), orderLineID: line.id, name: purpose, amount: quantity, priority: priority)
            Task {
                guard needSource.matches(model) else { return }
                if await model.change({ value in
                    guard value.id == needSource.journeyID, value.pickup?.orderLines.contains(line) == true else {
                        throw PickupError.unknownOrderLine
                    }
                    value.needs.append(need)
                    if let pickup = value.pickup {
                        // Stock-only commitments remain in physicalStockNeeds; receipt
                        // allocation checks only food that was actually ordered.
                        let actualLineIDs = Set(pickup.orderLines.map(\.id))
                        _ = try pickup.allocate(value.needs.filter { actualLineIDs.contains($0.orderLineID) })
                    }
                }) { purpose = ""; amount = "" }
            }
        } catch { model.error = pTr("Choose the food, purpose and a valid quantity.") }
    }
    private func saveRepair() {
        guard !submittingRepair, !model.saving, !model.hasPendingSave, let journey = model.journey else { return }
        repairDraft.synchronize(with: journey)
        guard let repair = repairDraft.instruction(in: journey, at: Date()) else {
            model.error = pTr("Choose a need and enter instructions and valid preparation minutes.")
            return
        }
        let pantryBasis = repairDraft.reviewedPantryBasis
        submittingRepair = true
        Task {
            defer { submittingRepair = false }
            if await model.saveReviewedRepair(repair, journeyID: journey.id, reviewedPantryBasis: pantryBasis) {
                repairDraft.synchronize(with: model.journey)
            }
        }
    }
}

struct PickupCookView: View {
    @ObservedObject var model: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var readback: PickupCookReadbackBinding?
    @State private var language = "en-US"
    @State private var requestedLanguage: String?
    @State private var includeBudget = false
    @State private var text = ""
    @FocusState private var editorFocused: Bool
    @State private var prepared: CookHandoffReview?
    @State private var preparedRevision: Int64?
    @State private var preparedText = ""
    @State private var preparedShopID: UUID?
    @State private var noteID: UUID?
    private enum SavedRow: Hashable { case status(UUID), share(UUID), recipient(UUID) }
    @State private var pendingSavedCopy: UUID?
    @State private var draftID = UUID()
    @State private var editingSavedID: UUID?
    @State private var sharing: HandoffCopy?
    var body: some View {
        ScrollViewReader { scroll in
            instructionForm(scroll: scroll)
        }
    }

    private func instructionForm(scroll: ScrollViewProxy) -> some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            CookLiveViewContextLink()
            Section(recoveryText("Dated copy")) {
                journalStackedMenu(pTr("Recipient language"),
                    value: pTr(language.hasPrefix("es") ? "Español (EE. UU.)" : "English (US)"),
                    id: "pickup.recipientLanguage") {
                    Button(pTr("English (US)")) { selectLanguage("en-US") }
                    Button(pTr("Español (EE. UU.)")) { selectLanguage("es-US") }
                }
                Toggle(pTr("Include private budget in this copy"), isOn: Binding(
                    get: { includeBudget }, set: { includeBudget = $0; readback = nil }
                ))
                Button { prepare() } label: {
                    ShopActionLabel(pTr("Prepare complete dated instruction"), systemImage: "doc.text")
                }
                .accessibilityLabel(pTr("Prepare complete dated instruction"))
                WorkingField(pTr("Editable cook instruction")) {
                    // The form owns scrolling, including through long generated instructions.
                    TextEditor(text: $text)
                        .scrollDisabled(true)
                        .frame(minHeight: text.isEmpty ? 96 : 220)
                        .modifier(WorkingInputBorder(isFocused: editorFocused))
                        .focused($editorFocused)
                        .accessibilityLabel(pTr("Editable cook instruction"))
                }.id("pickup.cookInstructionEditor")
            }
            .disabled(model.saving)
            if let readback {
                Section {
                    if typeSize.isAccessibilitySize {
                        DisclosureGroup(recoveryText("Read the copy aloud")) {
                            cookReadback(readback)
                        }.disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pickup.readback"))
                    } else {
                        cookReadback(readback)
                    }
                }
            }
            if let noteID, let copy = model.handoffCopy(channel: .cook, versionID: noteID, language: language) {
                Text(recoveryText(model.isCurrent(copy)
                    ? "Saved on this iPhone. Saving a copy doesn’t send it."
                    : "This is an earlier copy. Prepare a new one for current instructions."))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(SavedRow.status(noteID))
                CookSavedCopyShareButton(copy: copy) {
                    guard access.unlocked, scenePhase == .active, self.noteID == copy.versionID,
                          language == copy.language, text == copy.fullText,
                          await model.recordCookShare(.shareOpened, copy: copy), access.unlocked,
                          scenePhase == .active, model.journey?.id == copy.shopID, self.noteID == copy.versionID,
                          language == copy.language, text == copy.fullText else { return }
                    sharing = copy
                }
                .id(SavedRow.share(noteID))
                HandoffPrintButton(copy: copy, allowed: access.unlocked && text == copy.fullText && model.isCurrent(copy))
                PickupRecipientSection(model: model, channel: .cook, versionID: noteID, language: language)
                    .id(SavedRow.recipient(noteID))
            }
            if let notes = model.journey?.notes, !notes.isEmpty {
                Section(pTr("Saved cook notes")) {
                    ForEach(notes.reversed()) { note in
                        savedNote(note, scroll: scroll)
                    }
                }
            }
        }.navigationTitle(pTr("Tell the cook"))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Keep the draft action above the tabs. Once saved, make room
                // for the dated copy and its separate sharing controls.
                if noteID == nil && !text.isEmpty && !editorFocused {
                    Button(pTr("Save dated copy")) {
                        Task {
                            if await saveNote() { pendingSavedCopy = noteID }
                        }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(model.saving || model.hasPendingSave)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Theme.canvas)
                }
            }
            // The saved rows replace the draft's pinned action. Scroll only once
            // the form has rendered that change, and only for this save.
            .onChange(of: pendingSavedCopy) { _, saved in
                guard let saved else { return }
                pendingSavedCopy = nil
                guard scenePhase == .active, noteID == saved else { return }
                scroll.scrollTo(SavedRow.status(saved), anchor: .top)
            }
            .keyboardDoneAction(visible: editorFocused, title: tr("Done"), identifier: "pickup.cook.keyboardDone") {
                editorFocused = false
            }
            .alert(pTr("Replace your edited instruction?"), isPresented: Binding(
                get: { requestedLanguage != nil }, set: { if !$0 { requestedLanguage = nil } }
            ), presenting: requestedLanguage) { next in
                Button(pTr("Prepare in the new language")) { changeLanguage(to: next) }
                Button(pTr("Cancel"), role: .cancel) {}
            } message: { _ in
                Text(pTr("Changing the recipient language prepares a new instruction from the pickup and replaces your unsaved wording."))
            }
            .onAppear { includeBudget = false; readback = nil }
            .onDisappear { readback = nil }
            .onChange(of: text) { _, value in
                draftID = UUID()
                if value != readback?.text { readback = nil }
                if let noteID, model.journey?.notes.first(where: { $0.id == noteID })?.text != value { self.noteID = nil }
            }
            .onChange(of: model.journey?.id) { _, _ in
                requestedLanguage = nil; readback = nil; noteID = nil; editingSavedID = nil; prepared = nil; text = ""
            }
            .onChange(of: model.journey?.revision) { _, _ in readback = nil }
            .onReceive(model.cookLedgerRevisions) { _ in readback = nil }
            .onChange(of: readbackContext) { _, _ in readback = nil }
            .onChange(of: scenePhase) { _, phase in if phase != .active { readback = nil } }
            .sheet(item: $sharing) { copy in
                PickupActivitySheet(text: copy.fullText) { completed, destination in
                    Task { await model.recordCookShare(completed ? .shareCompleted : .shareCancelled, copy: copy, destination: destination) }
                }
            }
    }

    private func cookReadback(_ binding: PickupCookReadbackBinding) -> some View {
        CookReadbackView(instruction: binding.instruction, authorize: authorizeReadback)
            .id(binding.authorityBindingID)
    }

    private func savedNote(_ note: PickupCookNote, scroll: ScrollViewProxy) -> some View {
        let localeName = pTr(note.language.hasPrefix("es") ? "Español (EE. UU.)" : "English (US)")
        let version = pCook("Revision", language: note.language) + " " + String(note.revision)
        return VStack(alignment: .leading, spacing: 6) {
            Text(recoveryText("Saved on this iPhone") + " · " + note.createdAt.formatted())
                .font(.headline).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            Text(localeName + " · " + version).font(.subheadline).foregroundStyle(Theme.secondary)
            if let sent = note.sentTo { Text("\(pTr("Reported sent to")): \(sent)") }
            Button(pTr("Review this saved copy")) {
                editorFocused = false
                includeBudget = false
                readback = nil; prepared = nil; preparedRevision = nil
                language = note.language; text = note.text; noteID = note.id; editingSavedID = note.id
                // Opening a saved copy changes the size of the readback
                // and sharing sections between this button and its editor.
                DispatchQueue.main.async {
                    guard scenePhase == .active, noteID == note.id else { return }
                    scroll.scrollTo("pickup.cookInstructionEditor", anchor: .top)
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(Theme.action)
            .accessibilityValue(note.createdAt.formatted() + " · " + localeName + " · " + version)
        }
    }

    private var readbackContext: PickupCookReadbackContext {
        .init(scope: .init(localActorID: access.localActorID, accountSubject: household.identity?.subject,
            householdID: household.projection?.household.id, memberID: household.projection?.memberId, role: household.projection?.role),
            workspaceUnlocked: access.unlocked, householdLocked: household.locked,
            saving: model.saving, pendingSave: model.hasPendingSave)
    }
    private func authorizeReadback(_ requested: CookReadbackInstruction, at: Date) -> Bool {
        guard let readback, requested == readback.instruction else { return false }
        return readback.isCurrent(journey: model.cookJourney, allocation: model.allocation, result: model.result,
            language: language, includeBudget: includeBudget, text: text, context: readbackContext, at: at)
    }
    private func selectLanguage(_ next: String) {
        guard next != language else { return }
        let savedText = model.journey?.notes.first { $0.id == noteID }?.text
        if !text.isEmpty && text != savedText && (prepared == nil || text != preparedText) {
            requestedLanguage = next
        } else {
            changeLanguage(to: next)
        }
    }

    private func changeLanguage(to next: String) {
        if text.isEmpty {
            language = next
            includeBudget = false
            readback = nil
            editingSavedID = nil
            prepared = nil
            noteID = nil
            return
        }
        guard let journey = model.cookJourney, !model.saving, !model.hasPendingSave else {
            model.error = pTr("The source changed. Prepare and review the current instruction.")
            return
        }
        language = next
        includeBudget = false
        prepare(journey)
    }

    private func prepare() {
        readback = nil
        guard let value = model.cookJourney, !model.saving, !model.hasPendingSave else { return }
        prepare(value)
    }
    private func prepare(_ value: PickupJourney) {
        let at = Date(), timeZone = TimeZone.current
        text = PickupCookProjection.text(journey: value, allocation: model.allocation, result: model.result,
            language: language, includeBudget: includeBudget, at: at, timeZone: timeZone)
        prepared = sourceReview(value, zone: timeZone, custom: false)
        preparedText = text; preparedShopID = value.id; preparedRevision = value.revision; editingSavedID = nil
        noteID = nil
        readback = PickupCookReadbackBinding(journey: value, allocation: model.allocation, result: model.result,
            language: language, includeBudget: includeBudget, text: text, context: readbackContext, at: at, timeZone: timeZone)
    }
    private func sourceReview(_ value: PickupJourney, zone: TimeZone, custom: Bool) -> CookHandoffReview {
        CookHandoffReview(pieces: PickupCookProjection.pieces(journey: value, allocation: model.allocation, language: language, timeZone: zone),
                          timeZoneID: zone.identifier, includesBudget: includeBudget, customWording: custom,
                          budget: includeBudget ? model.result.map { PickupCookProjection.budgetText($0, language: language) } : nil)
    }
    @discardableResult private func saveNote() async -> Bool {
        readback = nil
        guard let value = model.cookJourney, !text.isEmpty else { return false }
        if let saved = value.notes.first(where: { $0.id == (noteID ?? draftID) && $0.text == text && $0.language == language }) {
            noteID = saved.id
            return true
        }
        if let editingSavedID {
            guard let source = model.handoffCopy(channel: .cook, versionID: editingSavedID, language: language), model.isCurrent(source) else {
                model.error = pTr("The source changed. Prepare and review the current instruction.")
                return false
            }
        }
        let zone = prepared.flatMap { TimeZone(identifier: $0.timeZoneID) } ?? .current
        if let prepared, (preparedShopID != value.id || preparedRevision != value.revision || prepared != sourceReview(value, zone: zone, custom: false)) {
            model.error = pTr("The source changed. Prepare and review the current instruction.")
            return false
        }
        // Keep the source ID while a failed store write is retried from PickupSaveStatus.
        let id = value.notes.contains(where: { $0.id == draftID }) ? UUID() : draftID
        draftID = id
        var note = PickupCookNote(id: id, text: text, language: language, createdAt: Date(), revision: value.revision)
        note.reviewedHandoff = sourceReview(value, zone: zone, custom: prepared == nil || text != preparedText)
        if await model.change({ $0.notes.append(note) }) {
            // A completed save must not dismiss a newer draft or a different pickup.
            guard model.journey?.id == value.id, draftID == id, text == note.text, language == note.language else { return false }
            noteID = id; editingSavedID = id; prepared = nil; includeBudget = false; return true
        }
        return false
    }
}

private struct CookSavedCopyShareButton: View {
    let copy: HandoffCopy
    let share: @MainActor () async -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var includePrivateWording = false
    @State private var opening = false

    var body: some View {
        if copy.needsPrivateReview {
            Toggle(pTr("Include the saved private or edited wording in this share"), isOn: $includePrivateWording)
        }
        let title = pTr("Share saved dated copy")
        let canShare = !opening && (!copy.needsPrivateReview || includePrivateWording)
        Button {
            guard !opening, !copy.needsPrivateReview || includePrivateWording else { return }
            includePrivateWording = false
            opening = true
            Task {
                await share()
                opening = false
            }
        } label: {
            ShopActionLabel(title, systemImage: "square.and.arrow.up")
                .opacity(canShare ? 1 : 0.5)
        }
        .accessibilityLabel(title)
        .disabled(!canShare)
        .onDisappear { includePrivateWording = false }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { includePrivateWording = false }
        }
    }
}
