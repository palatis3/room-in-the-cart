import SwiftUI
import CoreDomain

extension DinnerRepeatChoice {
    func hasEdits(included: Bool, servingsText: String?) -> Bool {
        guard included, day == candidate.targetDay else { return true }
        guard let servingsText, servingsText != amountText(servings) else { return false }
        return (try? DinnerEntry.rational(servingsText)) != servings
    }
}

struct DinnerRepeatWeekView: View {
    @Environment(\.locale) private var locale
    @ObservedObject var model: DinnerFeatureModel
    let initialDate: Date
    var useSelectedStart = false
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.closeDinnerDecision) private var close
    @Environment(\.advanceToDinnerApply) private var advance
    @State private var start: Date?
    @State private var review: DinnerRepeatReview?
    @State private var choices: [DinnerRepeatChoice] = []
    private struct Amount {
        var text: String
        var unit: UnitOfMeasure
        init(_ previous: Quantity? = nil) {
            text = previous?.amount.description ?? ""
            unit = previous?.unit ?? .count
        }
        func quantity(preserving previous: Quantity? = nil) throws -> Quantity? {
            try DinnerEntry.quantity(text, unit: unit, preserving: previous)
        }
    }
    @State private var selected: Set<RepeatWeek.Source> = []
    @State private var portions: [RepeatWeek.Source: String] = [:]
    @State private var ingredientAmounts: [RepeatWeek.Source: [UUID: Amount]] = [:]
    @State private var confirmedAmounts: Set<RepeatWeek.Source> = []
    @State private var stapleAmounts: [StapleSource: Amount] = [:]
    @State private var staples: [StapleSource: StapleChoice] = [:]
    @State private var owner: DinnerFeatureModel.EditorIdentity?
    @State private var pendingStart: Date?
    @FocusState private var editingServings: RepeatWeek.Source?

    private var hasEdits: Bool {
        // Ingredient and staple amounts only apply while servings differ or
        // a staple choice is active. Restoring either leaves its cached fields inert.
        !staples.isEmpty || choices.contains {
            $0.hasEdits(included: selected.contains($0.id), servingsText: portions[$0.id])
        }
    }

    private var zone: TimeZone {
        model.shop.flatMap { TimeZone(identifier: $0.basis.timeZoneIdentifier) } ?? .current
    }

    var body: some View {
        WorkingForm {
            if let start, owner == model.editorIdentity, model.accessAvailable {
                weekSelection(start)
                if let review, model.repeatEvidenceIsCurrent(review, pickup: pickup),
                   let current = try? model.currentMeals(pickup: pickup) {
                    meals(current)
                    calendarNotes(review)
                    if !selected.isEmpty { shoppingEstimate(review) }
                    if model.paid {
                        if !review.staples.isEmpty { stapleSection(review) }
                        if !review.evidence.stapleChecks.isEmpty { stapleHistory(review) }
                    } else {
                        Section(dinnerText("Staples for this pickup")) {
                            Text(dinnerText("You can repeat dinners for free. Add staples by hand in Shop. Reviewing past staples here needs a planning seat."))
                        }
                    }
                    if !review.stock.isEmpty { stockSection(review) }
                    if model.budgetVisible, !review.priceChecks.isEmpty {
                        Section(dinnerText("Prices to review")) {
                            ForEach(Array(review.priceChecks.enumerated()), id: \.offset) { _, price in
                                Text(price)
                            }
                        }
                    }
                    Button(dinnerText("Preview repeated week")) { prepare(review) }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("repeatWeek.preview")
                        .disabled(!model.editable || (selected.isEmpty && staples.isEmpty))
                } else if review != nil {
                    Text(dinnerText("The pickup or dinner plan changed. Make a new preview before applying."))
                }
                Button(dinnerText("Reload week and current evidence")) { requestWeek(start) }
                    .accessibilityIdentifier("repeatWeek.reload")
                DinnerFeedback(model: model)
            } else {
                Text(dinnerText("Planning access changed or expired. Reconnect and review again."))
            }
        }
        .navigationTitle(dinnerText("Repeat last week"))
        .environment(\.timeZone, zone)
        .dinnerAccess(model)
        .preference(key: DinnerRepeatEditsVisible.self, value: hasEdits)
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: editingServings != nil, title: dinnerText("Done")) { editingServings = nil }
        .alert(dinnerText("Discard changes to this week?"), isPresented: Binding(
            get: { pendingStart != nil }, set: { if !$0 { pendingStart = nil } }),
            presenting: pendingStart) { date in
            Button(dinnerText("Discard changes"), role: .destructive) { load(date) }
            Button(dinnerText("Keep editing"), role: .cancel) {}
        }
        .onAppear {
            guard start == nil else { return }
            owner = model.editorIdentity
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = .current
            calendar.timeZone = zone
            load(useSelectedStart ? initialDate : calendar.dateInterval(of: .weekOfYear, for: initialDate)?.start ?? initialDate)
        }
        .onChange(of: model.paid) { _, _ in
            if let start, review != nil { refreshMembership(for: start) }
        }
        .onChange(of: model.editorIdentity) { _, current in
            if owner != current { pendingStart = nil; review = nil; close?() }
        }
    }

    private func weekSelection(_ date: Date) -> some View {
        Section {
            if let range = weekRange(from: date, offset: 0), let previous = weekRange(from: date, offset: -7) {
                DinnerBanner(dinnerFormat("Week to plan · %@", range),
                    detail: dinnerText("Previous week") + " · " + previous, pose: .date)
                    .listRowInsets(EdgeInsets())
            }
            if let shop = model.shop {
                JournalSourceLabel(kind: .shoppingList, title: dinnerDestinationLabel(shop, in: model.workspace))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            DinnerOptionField(title: dinnerText("Week starting")) {
                DatePicker(dinnerText("Week starting"), selection: Binding(get: { date }, set: requestWeek),
                           displayedComponents: .date)
                    .accessibilityIdentifier("repeatWeek.start")
            }
            ViewThatFits(in: .horizontal) {
                HStack { weekButtons(date) }.fixedSize(horizontal: true, vertical: true)
                VStack(alignment: .leading) { weekButtons(date) }
            }.buttonStyle(.borderless)
        } footer: {
            Text(dinnerText("Uncheck any dinners you want to leave out. You’ll review the new dates and grocery amounts before saving."))
        }
    }

    @ViewBuilder private func weekButtons(_ date: Date) -> some View {
        Button { moveWeek(-1, from: date) } label: {
            Label(dinnerText("Previous week"), systemImage: "chevron.backward").frame(minHeight: 44)
        }.accessibilityIdentifier("repeatWeek.earlier")
        Button { moveWeek(1, from: date) } label: {
            Label(dinnerText("Next week"), systemImage: "chevron.forward").frame(minHeight: 44)
        }.accessibilityIdentifier("repeatWeek.next")
    }

    private func meals(_ current: DinnerCurrentMeals) -> some View {
        Section {
            if choices.isEmpty { Text(dinnerText("No scheduled dinners were found in the previous week.")) }
            if choices.count > 1 {
                DinnerSelectionControls(ids: choices.map(\.id), selected: $selected)
            }
            ForEach(choices) { snapshot in
                let mealBinding = dinnerDraftBinding(snapshot, in: $choices)
                let meal = snapshot
                let id = meal.id
                Toggle(isOn: Binding(get: { selected.contains(id) }, set: { include in
                    if include { selected.insert(id) } else { selected.remove(id) }
                })) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(dinnerFormat("Add on %@", DinnerWeekDate.label(meal.day, locale: locale)))
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        Text(verbatim: meal.title).font(Theme.editorialFont(.title3))
                        Text(dinnerFormat("Servings: %@", portions[id] ?? amountText(meal.servings))).font(.subheadline)
                        Text(dinnerFormat("From %@ · %@", DinnerWeekDate.label(meal.sourceDay, locale: locale), meal.candidate.shopTitle))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        DinnerNightContext(day: meal.day, current: current, away: review?.notes.contains {
                            $0.kind == .away && $0.day.hasSameCivilDate(as: meal.day)
                        } == true)
                        if selected.contains(id), choices.contains(where: { other in
                            other.id != id && selected.contains(other.id) && other.day.hasSameCivilDate(as: meal.day)
                        }) {
                            Label(dinnerText("Another selected dinner falls on this date."), systemImage: "calendar")
                                .font(.subheadline).foregroundStyle(Theme.warning)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                }.toggleStyle(LabeledRowToggleStyle())
                .accessibilityIdentifier("repeatWeek.meal." + id.shopID.uuidString + "." + id.occurrenceID.uuidString)
                if selected.contains(id) {
                    DisclosureGroup(dinnerText("Change date or servings")) {
                        LabeledContent(dinnerText("Previous date"), value: dinnerDay(meal.sourceDay))
                        if let date = meal.day.date, let bounds = weekBounds {
                            DatePicker(dinnerText("Dinner date"), selection: Binding(get: { date }, set: { newValue in
                                if let day = try? MealDay(date: newValue, timeZoneIdentifier: zone.identifier) {
                                    mealBinding.wrappedValue.day = day
                                }
                            }), in: bounds, displayedComponents: .date)
                        }
                        LabeledContent(dinnerText("Servings")) {
                            TextField(dinnerText("Servings"), text: Binding(
                                get: { portions[id] ?? amountText(meal.servings) },
                                set: { value in
                                    portions[id] = value == amountText(meal.servings) ? nil : value
                                    confirmedAmounts.remove(id)
                                }))
                                .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                                .focused($editingServings, equals: id)
                                .accessibilityIdentifier("repeatWeek.servings." + id.shopID.uuidString + "." + id.occurrenceID.uuidString)
                        }
                        if needsIngredientReview(meal) {
                            Text(dinnerText("Keep the protected servings and review each ingredient amount."))
                            ForEach(meal.candidate.template.ingredients) { ingredient in
                                let amount = Binding<Amount>(
                                    get: { ingredientAmounts[id]?[ingredient.id] ?? Amount(ingredient.quantity) },
                                    set: {
                                        ingredientAmounts[id, default: [:]][ingredient.id] = $0
                                        confirmedAmounts.remove(id)
                                    })
                                Text(ingredient.name).font(.headline)
                                LedgerQuantityFields(amount: amount.text, unit: amount.unit)
                            }
                            Toggle(dinnerText("I reviewed these ingredient amounts"), isOn: Binding(
                                get: { confirmedAmounts.contains(id) },
                                set: { checked in
                                    if checked { confirmedAmounts.insert(id) } else { confirmedAmounts.remove(id) }
                                }))
                        }
                    }
                }
            }
        } header: { DinnerSectionTitle(dinnerText("Dinners to repeat"), symbol: "repeat") }
          footer: {
              if !choices.isEmpty { DinnerSelectionSummary(count: selected.count) }
          }
    }

    @ViewBuilder private func calendarNotes(_ review: DinnerRepeatReview) -> some View {
        if !review.evidence.priorNotes.isEmpty {
            noteSection(dinnerText("Previous week’s calendar notes"), notes: review.evidence.priorNotes)
        }
        if !review.notes.isEmpty {
            noteSection(dinnerText("This week’s calendar changes"), notes: review.notes)
        }
        if !review.evidence.protectedLunches.isEmpty {
            Section(dinnerText("Protected lunches")) {
                ForEach(review.evidence.protectedLunches) { lunch in
                    VStack(alignment: .leading) {
                        Text(lunch.name).font(.headline)
                        Text(lunch.isPriorWeek ? dinnerText("Previous week") : dinnerText("This week"))
                        if let day = lunch.day { Text(dinnerDay(day)) }
                        Text(dinnerQuantity(lunch.quantity))
                    }.accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func noteSection(_ title: String, notes: [DinnerWeekNote]) -> some View {
        Section(title) {
            ForEach(notes) { note in
                VStack(alignment: .leading) {
                    Text(dinnerDay(note.day) + " · " + dinnerNoteKind(note.kind)).font(.headline)
                    Text(note.text)
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func stapleHistory(_ review: DinnerRepeatReview) -> some View {
        Section(dinnerText("Staple history")) {
            ForEach(review.evidence.stapleChecks) { check in
                VStack(alignment: .leading) {
                    Text(check.name).font(.headline)
                    switch check.status {
                    case .reviewNeeded: Text(dinnerText("Choose whether this pickup needs it."))
                    case .needed: Text(dinnerText("Needed"))
                    case .alreadyHandled: Text(dinnerText("Already handled"))
                    case .skipped: Text(dinnerText("Skipped"))
                    case .stale: Text(dinnerText("The earlier decision needs review."))
                    }
                    if let who = check.handledBy { Text(dinnerFormat("Handled on this pickup by %@", who)) }
                    if let who = check.priorHandledBy { Text(dinnerFormat("Handled previously by %@", who)) }
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private func stapleSection(_ review: DinnerRepeatReview) -> some View {
        Section(dinnerText("Staples for this pickup")) {
            Text(dinnerText("Only staples marked Needed add groceries. Leave a choice for later to repeat just the dinners."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(review.staples) { staple in
                Picker(selection: Binding(get: { staples[staple.id] }, set: { staples[staple.id] = $0 })) {
                    Text(weekReviewText("Decide later")).tag(Optional<StapleChoice>.none)
                    Text(dinnerText("Skip")).tag(Optional(StapleChoice.skip))
                    Text(dinnerText("Needed")).tag(Optional(StapleChoice.needed))
                    Text(dinnerText("Already handled")).tag(Optional(StapleChoice.alreadyHandled))
                } label: {
                    VStack(alignment: .leading) {
                        Text(staple.line.name)
                        Text(staple.approval.purpose).font(.caption)
                    }
                }.accessibilityIdentifier("repeatWeek.staple." + staple.source.lineID.uuidString)
                if let next = review.evidence.firstDinner(using: staple.source, among: choices.filter { selected.contains($0.id) }) {
                    LabeledContent(weekReviewText("Next planned use"), value: next.title + " · " + dinnerDay(next.day))
                }
                if staples[staple.id] == .needed {
                    let amount = Binding<Amount>(get: { stapleAmounts[staple.id] ?? Amount() },
                                                 set: { stapleAmounts[staple.id] = $0 })
                    LedgerQuantityFields(amount: amount.text, unit: amount.unit)
                }
            }
        }
    }

    private func shoppingEstimate(_ review: DinnerRepeatReview) -> some View {
        let result = Result {
            try review.evidence.shoppingNeeds(for: editedMeals().map(\.selection), candidates: review.meals.map(\.candidate))
        }
        return Section {
            switch result {
            case .success(let rows):
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.name).font(.headline)
                        if !row.needed.isEmpty {
                            LabeledContent(dinnerText("Selected dinners need"), value: row.needed.map { dinnerQuantity($0) }.joined(separator: ", "))
                        }
                        if !row.free.isEmpty {
                            LabeledContent(dinnerText("Available in the pantry"), value: row.free.map { dinnerQuantity($0) }.joined(separator: ", "))
                        }
                        if row.toObtain.contains(where: { $0.amount > .zero }) {
                            LabeledContent(dinnerText("Still to obtain"), value: row.toObtain.map { dinnerQuantity($0) }.joined(separator: ", "))
                        } else if !row.unresolved {
                            Text(dinnerText("Current available stock covers the selected dinners."))
                        }
                        if row.unresolved { Text(dinnerText("The remaining amount needs review.")) }
                    }.accessibilityElement(children: .combine)
                }
            case .failure:
                Text(dinnerText("Review the selected servings and ingredient amounts to update the estimate."))
            }
        } header: { DinnerSectionTitle(dinnerText("Shopping estimate"), symbol: "basket") }
          footer: { Text(dinnerText("Meals keep their full ingredient amounts. This estimate uses available pantry quantities.")) }
    }

    private func stockSection(_ review: DinnerRepeatReview) -> some View {
        Section(dinnerText("Current pantry stock")) {
            ForEach(review.stock) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.name).font(.headline)
                    if row.unresolved { Text(dinnerText("Available quantity needs review.")) }
                    ForEach(Array(row.free.enumerated()), id: \.offset) { _, quantity in
                        LabeledContent(dinnerText("Available"), value: dinnerQuantity(quantity))
                    }
                    ForEach(row.reserved) { claim in
                        LabeledContent(claim.protected ? dinnerFormat("Protected for %@", claim.name) : dinnerFormat("Reserved for %@", claim.name),
                                       value: dinnerQuantity(claim.quantity))
                    }
                }
            }
        }
    }

    private var weekBounds: ClosedRange<Date>? {
        guard let start else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let first = calendar.startOfDay(for: start)
        guard let next = calendar.date(byAdding: .day, value: 7, to: first) else { return nil }
        return first...next.addingTimeInterval(-1)
    }

    private func moveWeek(_ direction: Int, from start: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if let date = calendar.date(byAdding: .weekOfYear, value: direction, to: start) { requestWeek(date) }
    }

    private func requestWeek(_ date: Date) {
        editingServings = nil
        if hasEdits { pendingStart = date }
        else { load(date) }
    }

    private func weekRange(from start: Date, offset: Int) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let first = calendar.date(byAdding: .day, value: offset, to: start),
              let last = calendar.date(byAdding: .day, value: 6, to: first) else { return nil }
        let formatter = DateIntervalFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: first, to: last)
    }

    private func load(_ date: Date) {
        start = date
        review = nil; choices = []; selected = []; portions = [:]; staples = [:]
        ingredientAmounts = [:]; confirmedAmounts = []; stapleAmounts = [:]
        guard model.editorIdentity == owner, model.accessAvailable else { return }
        do {
            let day = try MealDay(date: date, timeZoneIdentifier: zone.identifier)
            let loaded = try model.repeatWeekReview(start: day, pickup: pickup)
            review = loaded; choices = loaded.meals; selected = Set(loaded.meals.map(\.id))
        } catch { model.report(error) }
    }

    private func refreshMembership(for date: Date) {
        let previous = Dictionary(uniqueKeysWithValues: choices.map { ($0.id, $0) })
        let previouslySelected = selected
        let previousPortions = portions
        let previousAmounts = ingredientAmounts
        let previousConfirmations = confirmedAmounts
        load(date)
        let retained = Set(choices.compactMap { fresh in
            previous[fresh.id]?.candidate == fresh.candidate ? fresh.id : nil
        })
        choices = choices.map { retained.contains($0.id) ? previous[$0.id] ?? $0 : $0 }
        selected = previouslySelected.intersection(retained)
        portions = previousPortions.filter { retained.contains($0.key) }
        ingredientAmounts = previousAmounts.filter { retained.contains($0.key) }
        confirmedAmounts = previousConfirmations.intersection(retained)
    }

    private func needsIngredientReview(_ meal: DinnerRepeatChoice) -> Bool {
        guard let entered = portions[meal.id], let count = try? DinnerEntry.rational(entered) else { return false }
        return count != meal.candidate.template.servings && meal.candidate.template.servingGroups.contains(where: \.isProtected)
    }

    private func editedMeals() throws -> [DinnerRepeatChoice] {
        try choices.filter { selected.contains($0.id) }.map { original in
            var row = original
            if let entered = portions[row.id] {
                row.servings = try DinnerEntry.rational(entered)
                guard row.servings > .zero else { throw DinnerPlanningError.invalid("servings") }
            }
            if needsIngredientReview(row) {
                guard confirmedAmounts.contains(row.id) else {
                    throw DinnerPlanningError.reviewRequired("protectedIngredientAmounts")
                }
                row.ingredientEdits = try row.candidate.template.ingredients.map { ingredient in
                    let amount = ingredientAmounts[row.id]?[ingredient.id] ?? Amount(ingredient.quantity)
                    return DinnerQuantityEdit(contributionID: ingredient.id, quantity: try amount.quantity(preserving: ingredient.quantity))
                }
            }
            return row
        }
    }

    private func prepare(_ review: DinnerRepeatReview) {
        do {
            let rows = try editedMeals()
            let quantities = try stapleAmounts.filter { staples[$0.key] == .needed }.compactMapValues { try $0.quantity() }
            if model.prepareRepeatWeek(review, choices: rows, staples: staples, stapleQuantities: quantities, pickup: pickup) { advance?() }
        } catch { model.report(error) }
    }
}

func weekReviewText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "DinnerRepeatEvidence")
}

/// Name only meals in the authorized projection. A hidden dinner still occupies its date.
struct DinnerNightContext: View {
    let day: MealDay
    let current: DinnerCurrentMeals
    var away = false

    var body: some View {
        let planned = current.on(day)
        let names = planned.filter { !$0.isHidden }.map(\.title)
        if away {
            Label(dinnerText("Away night"), systemImage: "moon").foregroundStyle(Theme.warning)
        }
        if !names.isEmpty {
            Text(dinnerFormat("Already planned · %@", names.formatted(.list(type: .and))))
                .font(.subheadline.weight(.medium))
        }
        if planned.contains(where: \.isHidden) {
            Text(dinnerText("Hidden dinner")).font(.subheadline)
        }
        ForEach(current.cooked(on: day)) { claim in
            let status = cookCompletionText(claim.cookedDinner?.servedAt == nil ? "Reserved cooked portions" : "Cooked portions served")
            Text(status + " · " + claim.name).font(.subheadline.weight(.medium))
        }
    }
}

struct DinnerSelectionControls<ID: Hashable>: View {
    let ids: [ID]
    @Binding var selected: Set<ID>

    var body: some View {
        let allSelected = selected == Set(ids)
        Button {
            selected = allSelected ? [] : Set(ids)
        } label: {
            Label(dinnerText(allSelected ? "Clear selection" : "Select all dinners"),
                  systemImage: allSelected ? "minus.circle" : "checkmark.circle")
                .frame(minHeight: 44)
        }
    }
}

struct DinnerSelectionSummary: View {
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(dinnerFormat("Dinners selected: %d", count)).font(.headline)
            if count > 0 {
                Text(dinnerText("Existing dinners stay in place. Review the grocery changes before saving."))
                    .font(.subheadline)
            }
        }
        .textCase(nil).fixedSize(horizontal: false, vertical: true)
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.onSelection)
        .background(Theme.selection, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
