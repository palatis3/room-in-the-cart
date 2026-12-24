import CoreDomain
import SwiftUI

private func packedText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PackedMeals")
}

private func packedFormat(_ key: String, _ args: CVarArg...) -> String {
    String(format: packedText(key), locale: .current, arguments: args)
}

private extension PackedMeal {
    var statusLabel: String {
        if confirmedAt != nil { return packedText("Confirmed this morning") }
        switch status {
        case .planned: return packedText("Planned")
        case .changed: return packedText("Changed")
        case .packed: return packedText("Packed")
        case .skipped: return packedText("Skipped")
        }
    }
}

private extension PackedMeal.Kind {
    var title: String { self == .breakfast ? packedText("Breakfast") : packedText("Lunch") }
    var icon: String { self == .breakfast ? "sunrise" : "takeoutbag.and.cup.and.straw" }
}

private extension PackedMeal.Equipment {
    var title: String {
        switch self {
        case .cold: return packedText("Cold · no microwave")
        case .microwave: return packedText("Reheat in a microwave")
        case .insulated: return packedText("Insulated food jar")
        }
    }
    var gear: String {
        switch self {
        case .cold: return packedText("Pack the cold bag and ice packs.")
        case .microwave: return packedText("Bring a microwave-safe container.")
        case .insulated: return packedText("Check the insulated jar and lid.")
        }
    }
}

struct PackingOrigin: Identifiable {
    let id = UUID()
    let workspace: UUID
    let adult: CapturePrivateIdentity
    let generation: UUID
    let editor: DinnerFeatureModel.EditorIdentity
    var owner: String { adult.mealFeedbackOwner }

    @MainActor func matches(_ model: DinnerFeatureModel, _ access: WorkspaceAccess, _ household: HouseholdModel) -> Bool {
        UIApplication.shared.isProtectedDataAvailable && model.store.ready && model.basketPrepAccess() &&
        model.localIdeaWorkspaceID == workspace && model.editorIdentity == editor && access.generation == generation &&
        household.projection?.grantId == nil && CapturePrivateIdentity.current(access: access, household: household) == adult
    }
}

/// Keep this entry on Dinners overnight. A fresh adult and ledger binding is
/// captured at presentation, including when entering from a saved batch week.
struct PackedMealsLink: View {
    @ObservedObject var model: DinnerFeatureModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @State private var origin: PackingOrigin?
    // The source is a lazy row on Dinners. Keep its path at the same
    // lifetime as the presentation, independent of changing ledger rows.
    @State private var path: [PackedMeal.Slot] = []

    var body: some View {
        if scene == .active, model.basketPrepAccess(), let workspace = model.localIdeaWorkspaceID,
           let editor = model.editorIdentity, let shop = model.shop, let ledger = model.store as? LedgerModel,
           UIApplication.shared.isProtectedDataAvailable, household.projection?.grantId == nil,
           let adult = CapturePrivateIdentity.current(access: access, household: household) {
            let plans = ledger.workspace.packingPlans(owner: adult.mealFeedbackOwner, workspaceID: workspace)
            let today = try? MealDay(date: model.clock(), timeZoneIdentifier: shop.basis.timeZoneIdentifier)
            let due = plans.contains {
                $0.slot.day == today && $0.needsConfirmation && (model.paid || $0.slot.adult == .me)
            }
            Button {
                path.removeAll()
                origin = PackingOrigin(workspace: workspace, adult: adult, generation: access.generation, editor: editor)
            } label: {
                WorkingRouteLabel(packedText("Breakfast & packed lunch"),
                    detail: due ? packedText("Check today’s bag before you leave.") : packedText("Set aside a serving before dinner."),
                    systemImage: due ? "sunrise.fill" : "takeoutbag.and.cup.and.straw")
            }
            .accessibilityIdentifier("dinner.packedMeals")
            .sheet(item: $origin) { source in
                NavigationStack(path: $path) {
                    PackingAgenda(model: model, ledger: ledger, origin: source)
                        .navigationDestination(for: PackedMeal.Slot.self) { slot in
                            PackingEditor(model: model, ledger: ledger, origin: source, slot: slot)
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(ledgerText("Close")) { origin = nil }
                            }
                        }
                }.privacySensitive()
            }
        }
    }
}

private struct PackingAgenda: View {
    @ObservedObject var model: DinnerFeatureModel
    @ObservedObject var ledger: LedgerModel
    let origin: PackingOrigin
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.locale) private var locale
    @State private var selectedDay: MealDay?

    var body: some View {
        TimelineView(.everyMinute) { _ in
            if origin.matches(model, access, household), let shop = model.shop,
               let days = try? PackedMeal.days(at: model.clock(), zone: shop.basis.timeZoneIdentifier, paid: model.paid) {
                let saved = ledger.workspace.packingPlans(owner: origin.owner, workspaceID: origin.workspace)
                let plans = saved.filter { model.paid || $0.slot.adult == .me }
                let today = days[0]
                let morning = plans.filter { $0.slot.day == today }
                let selected = selectedDay.flatMap { days.contains($0) ? $0 : nil } ?? days[1]
                JournalList {
                    if !morning.isEmpty && selected != today {
                        Section {
                            ForEach(morning) { meal in route(meal.slot, meal: meal) }
                        } header: { DinnerSectionTitle(packedText("Before you leave"), symbol: "sunrise.fill") }
                    }
                    Section {
                        DinnerBanner(selected == days[1] ? packedText("Pack for tomorrow") : DinnerWeekDate.label(selected, locale: locale),
                            detail: packedText("Plan one serving per bag. Check the food, storage and gear before you go."), pose: .basket)
                            .listRowInsets(EdgeInsets())
                        Picker(packedText("Eating day"), selection: Binding(get: { selected }, set: { selectedDay = $0 })) {
                            ForEach(days, id: \.self) { day in Text(DinnerWeekDate.label(day, locale: locale)).tag(day) }
                        }
                    } footer: { Text(DinnerWeekDate.zoneLabel(selected, locale: locale)) }
                    ForEach(model.paid ? PackedMeal.Adult.allCases : [.me], id: \.self) { adult in
                        Section {
                            ForEach(PackedMeal.Kind.allCases, id: \.self) { kind in
                                let slot = PackedMeal.Slot(day: selected, kind: kind, adult: adult)
                                route(slot, meal: plans.first { $0.slot == slot })
                            }
                        } header: {
                            DinnerSectionTitle(adult == .me ? packedText("My bag") : packedText("Second adult"), symbol: "person")
                        }
                    }
                    if model.paid {
                        let upcoming = plans.filter { $0.slot.day != selected && $0.slot.day != today && days.contains($0.slot.day) }
                            .sorted { $0.slot.day.iso8601 < $1.slot.day.iso8601 }
                        if !upcoming.isEmpty {
                            Section {
                                ForEach(upcoming) { meal in route(meal.slot, meal: meal, dated: true) }
                            } header: { DinnerSectionTitle(packedText("Other days"), symbol: "calendar") }
                        }
                    }
                    Section {
                        NavigationLink {
                            ProteinPerPortionView(model: model, ledger: ledger, origin: origin)
                        } label: {
                            WorkingRouteLabel(proteinText("Protein per portion"),
                                detail: proteinText("Use package labels and the portions you made."), systemImage: "divide.circle")
                        }
                        .accessibilityIdentifier("packing.protein")
                    }
                    if !saved.isEmpty {
                        Section {
                            DisclosureGroup(packedText("Manage saved plans")) {
                                ForEach(saved.sorted { $0.slot.day.iso8601 > $1.slot.day.iso8601 }) { plan in
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(DinnerWeekDate.label(plan.slot.day, locale: locale)).font(.subheadline)
                                        Text(verbatim: "\(plan.recipe.person) · \(plan.recipe.title)").font(.headline)
                                        DeletePackingPlan(model: model, ledger: ledger, origin: origin, plan: plan)
                                    }
                                }
                            }
                        } footer: {
                            Text(packedText("When you save a plan, this list clears your packing notes over seven days old."))
                        }
                    }
                    Section {
                        Label(packedText("Private to this list on this device. Packing leaves groceries, holds and pantry counts unchanged."),
                              systemImage: "lock").font(.subheadline).foregroundStyle(Theme.secondary)
                        if !model.paid {
                            Text(packedText("Household adds a second adult and planning for the next seven days."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }
                }
            } else { Text(dinnerText("Unlock the same private workspace to review this meal.")) }
        }
        .navigationTitle(packedText("Breakfast & packed lunch")).navigationBarTitleDisplayMode(.inline)
    }

    private func route(_ slot: PackedMeal.Slot, meal: PackedMeal?, dated: Bool = false) -> some View {
        NavigationLink(value: slot) {
            if let meal {
                WorkingRouteLabel("\(slot.kind.title) · \(meal.recipe.title)",
                    detail: [dated ? DinnerWeekDate.label(slot.day, locale: locale) : nil, meal.recipe.person, meal.statusLabel]
                        .compactMap { $0 }.joined(separator: " · "),
                    systemImage: meal.confirmedAt == nil ? slot.kind.icon : "checkmark.circle.fill")
            } else {
                WorkingRouteLabel(slot.kind.title, detail: packedText("Choose what to pack"), systemImage: slot.kind.icon)
            }
        }.accessibilityIdentifier("packing.\(slot.kind.rawValue).\(slot.adult.rawValue).\(slot.day.iso8601)")
    }
}

private struct DeletePackingPlan: View {
    @ObservedObject var model: DinnerFeatureModel
    @ObservedObject var ledger: LedgerModel
    let origin: PackingOrigin
    let plan: PackedMeal
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scene
    @State private var confirming = false
    @State private var failed = false

    var body: some View {
        Button(packedText("Delete packing plan"), role: .destructive) { confirming = true }
            .disabled(!model.editable)
            .accessibilityIdentifier("packing.delete")
            .confirmationDialog(packedText("Delete packing plan"), isPresented: $confirming, titleVisibility: .visible) {
                Button(packedText("Delete packing plan"), role: .destructive) {
                    Task { @MainActor in
                        let success = await ledger.change(key: "delete-packing-\(plan.id)", reviewedPantryBasis: nil,
                            authorize: { scene == .active && origin.matches(model, access, household) && model.store === ledger }) { workspace in
                                let authority = try model.access(for: origin.editor.shopID)
                                try workspace.deletePacking(plan, owner: origin.owner, access: authority, at: model.clock())
                            }
                        failed = !success
                    }
                }
            } message: {
                Text(packedFormat("Remove the packing notes for %@? Groceries, holds and pantry counts stay the same.", plan.recipe.title))
            }
        if failed {
            Text(packedText("Couldn’t save this change. Reopen the meal and check the latest plan.")).foregroundStyle(Theme.error)
        }
    }
}

private struct PackingEditor: View {
    @ObservedObject var model: DinnerFeatureModel
    @ObservedObject var ledger: LedgerModel
    let origin: PackingOrigin
    let slot: PackedMeal.Slot
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scene
    @State private var editing: PackedMeal?
    @Environment(\.dynamicTypeSize) private var typeSize
    private enum PackingField { case person, dish, directions }
    @FocusState private var field: PackingField?
    @State private var draft = PackedMeal.Recipe(person: "", title: "", directions: "", equipment: .cold)
    @State private var saving = false
    @State private var failed = false

    private var current: PackedMeal? {
        ledger.workspace.packingPlans(owner: origin.owner, workspaceID: origin.workspace).first { $0.slot == slot }
    }

    private var allowed: Bool {
        guard scene == .active, origin.matches(model, access, household), model.store === ledger,
              slot.adult == .me || model.paid, let shop = model.shop,
              let days = try? PackedMeal.days(at: model.clock(), zone: shop.basis.timeZoneIdentifier, paid: model.paid)
        else { return false }
        return days.contains(slot.day)
    }

    private func measurement(_ id: UUID, _ week: BatchCookingWeek?) -> PackedMeal.Yield {
        guard pickup.ready, !pickup.saving, !pickup.hasPendingSave, pickup.recoveryLedger === ledger else { return .unavailable }
        let records = pickup.journeys.first { $0.id == origin.editor.shopID }?.cookedMeals ?? []
        guard let cook = records.last(where: {
            $0.isActive && $0.draft.ledgerID == origin.workspace && $0.draft.meal.id == id
        })?.draft else { return .planned }
        guard pickup.pantryRouteAvailable, let actual = BatchMealYield.read(cook, week: week, pickup: pickup)
        else { return .unavailable }
        return .measured(actual)
    }

    private var dinners: [PackedMeal.Dinner] {
        guard let authority = try? model.access(for: origin.editor.shopID),
              let meals = try? model.currentMeals(pickup: pickup),
              let options = try? ledger.workspace.packingDinners(for: slot, access: authority, at: model.clock(), measurement: measurement)
        else { return [] }
        let original = Set(meals.all.compactMap { meal -> UUID? in
            guard case .original = meal else { return nil }
            return meal.id
        })
        return options.filter { option in
            original.contains(option.id) && ledger.workspace.packingSource(option, options: [option], slot: slot,
                owner: origin.owner, workspaceID: origin.workspace) != nil
        }
    }

    private func count(_ dinner: PackedMeal.Dinner) -> Int {
        ledger.workspace.packingCount(for: dinner, slot: slot, owner: origin.owner, workspaceID: origin.workspace)
    }

    private func available(_ dinner: PackedMeal.Dinner?) -> Bool {
        guard let dinner else { return true }
        return ledger.workspace.packingSource(dinner, options: dinners, slot: slot, owner: origin.owner, workspaceID: origin.workspace) != nil
    }

    var body: some View {
        TimelineView(.everyMinute) { _ in
            if allowed {
                WorkingForm {
                    if let meal = current, editing == nil {
                        checklist(meal)
                    } else {
                        recipeEditor
                    }
                    if failed {
                        Text(packedText("Couldn’t save this change. Reopen the meal and check the latest plan."))
                            .foregroundStyle(Theme.error)
                    }
                }
                .disabled(saving || !model.editable)
            } else { Text(dinnerText("Unlock the same private workspace to review this meal.")) }
        }
        .navigationTitle(slot.kind.title).navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if field != nil {
                FocusedDoneBar(title: dinnerText("Done"), identifier: "packing.done",
                               containerIdentifier: "packing.keyboardBar") { field = nil }
            }
        }
        .onAppear {
            if draft.person.isEmpty, slot.adult == .me { draft.person = packedText("Me") }
        }
    }

    @ViewBuilder private var recipeEditor: some View {
        Section {
            TextField(packedText("Who is it for?"), text: $draft.person)
                .focused($field, equals: .person)
                .accessibilityIdentifier("packing.person")
            if !dinners.isEmpty || draft.dinner != nil {
                Menu {
                    Button(packedText("Separate recipe")) {
                        draft.select(nil) { packedFormat("Pack one serving of %@.", $0) }
                    }
                    ForEach(dinners) { dinner in
                        Button(dinner.title) {
                            draft.select(dinner) { packedFormat("Pack one serving of %@.", $0) }
                        }
                    }
                } label: {
                    WorkingRouteLabel(draft.dinner?.title ?? packedText("Use a planned dinner"), systemImage: "frying.pan")
                }
            }
            if let dinner = draft.dinner { portion(dinner) }
        } header: { DinnerSectionTitle(DinnerWeekDate.label(slot.day, locale: locale), symbol: slot.kind.icon) }

        Section {
            let favorites = model.paid ? ledger.workspace.mealTemplates.map(DinnerFavorite.saved) +
                model.state.acceptedDinners.map(DinnerFavorite.accepted) : ledger.workspace.dinnerFavorites
            if !favorites.isEmpty {
                Menu(packedText("Start with a saved recipe")) {
                    ForEach(favorites) { favorite in
                        Button(favorite.template.title) {
                            let recipe = favorite.template
                            let directions = ([packedFormat("Original recipe · %@ servings", recipe.servings.description)] +
                                recipe.ingredients.map { $0.name + " · " + dinnerQuantity($0.quantity) } +
                                (recipe.recipeSteps?.map(\.instruction) ?? []) + [recipe.notes])
                                .filter { !$0.isEmpty }.joined(separator: "\n")
                            draft.useIndependentRecipe(title: recipe.title, directions: directions)
                        }
                    }
                }
            }
            TextField(packedText("Dish name"), text: $draft.title)
                .focused($field, equals: .dish)
                .accessibilityIdentifier("packing.title")
            TextField(packedText("Ingredients and how to pack one serving"), text: $draft.directions, axis: .vertical)
                .lineLimit(3...10)
                .focused($field, equals: .directions)
                .accessibilityIdentifier("packing.directions")
            if draft.directions.utf8.count > 8192 {
                Text(packedText("Shorten the recipe to just the steps for this bag.")).foregroundStyle(Theme.warning)
            }
            Picker(packedText("At mealtime"), selection: $draft.equipment) {
                ForEach(PackedMeal.Equipment.allCases, id: \.self) { item in Text(item.title).tag(item) }
            }
            Label(draft.equipment.gear, systemImage: "bag").font(.subheadline).foregroundStyle(Theme.secondary)
        } header: { DinnerSectionTitle(packedText("Recipe for one"), symbol: "book") }
        Section {
            Button(editing == nil ? packedText("Save packing plan") : packedText("Save changes")) {
                save(.save(draft), prior: editing)
            }
            .buttonStyle(PrimaryAction())
            .disabled((try? draft.validate()) == nil || !available(draft.dinner))
            .accessibilityIdentifier("packing.save")
            if editing != nil { Button(ledgerText("Cancel")) { editing = nil; failed = false } }
        } footer: {
            Text(packedText("Check actual portions and storage yourself. Saving adds no groceries and makes no pantry reservation."))
        }
    }

    @ViewBuilder private func portion(_ dinner: PackedMeal.Dinner) -> some View {
        if let dinner = ledger.workspace.packingSource(dinner, options: dinners, slot: slot, owner: origin.owner, workspaceID: origin.workspace) {
            let assigned = min(dinner.capacity, count(dinner))
            VStack(alignment: .leading, spacing: 6) {
                Label(packedFormat("Before serving %@, set aside one portion for this bag.", dinner.title),
                      systemImage: "takeoutbag.and.cup.and.straw").font(.headline)
                if dinner.promised {
                    Text(packedFormat("Already in the lunch count · %d of %d assigned", assigned, dinner.capacity))
                } else {
                    Text(packedFormat("%d for bags · %d left for dinner", assigned, dinner.capacity - assigned))
                }
            }.fixedSize(horizontal: false, vertical: true).dinnerPaper(DinnerTint.honey).listRowInsets(EdgeInsets())
        } else {
            Text(packedText("This serving is unavailable or the dinner changed. Choose another dinner or a separate recipe."))
                .foregroundStyle(Theme.warning)
        }
    }

    @ViewBuilder private func checklist(_ meal: PackedMeal) -> some View {
        let today = (try? MealDay(date: model.clock(), timeZoneIdentifier: slot.day.timeZoneIdentifier)) == slot.day
        let valid = available(meal.recipe.dinner)
        Section {
            DinnerBanner(meal.recipe.title, detail: [meal.recipe.person, meal.statusLabel, DinnerWeekDate.label(slot.day, locale: locale)]
                .joined(separator: " · "), pose: meal.status == .packed ? .checked : .cook, acknowledgement: meal.checks.count)
                .listRowInsets(EdgeInsets())
            if let dinner = meal.recipe.dinner, meal.status != .skipped && meal.status != .packed { portion(dinner) }
            if meal.status == .packed && !valid {
                Text(packedText("This serving is unavailable or the dinner changed. Choose another dinner or a separate recipe."))
                    .foregroundStyle(Theme.warning)
            }
            Text(verbatim: meal.recipe.directions).fixedSize(horizontal: false, vertical: true)
            Label(meal.recipe.equipment.title, systemImage: "bag")
        }
        if meal.status == .planned || meal.status == .changed {
            Section {
                ForEach(PackedMeal.Check.allCases, id: \.self) { step in
                    let done = meal.checks.contains(step)
                    let status = done ? packedText("Done") : packedText("To do")
                    Button { save(.check(step, !done), prior: meal) } label: {
                        WorkingRouteLabel(checkLabel(step, meal: meal),
                                          detail: typeSize.isAccessibilitySize ? status : nil,
                                          systemImage: done ? "checkmark.circle.fill" : "circle")
                    }
                    .accessibilityLabel(checkLabel(step, meal: meal))
                    .accessibilityValue(status)
                    .accessibilityAddTraits(done ? .isSelected : [])
                    .accessibilityIdentifier("packing.\(step.rawValue)")
                }
                Button(packedText("Mark packed")) { save(.pack, prior: meal) }
                    .buttonStyle(PrimaryAction()).disabled(!meal.readyToPack).accessibilityIdentifier("packing.pack")
            } header: { DinnerSectionTitle(packedText("Packing checklist"), symbol: "checklist") }
            .disabled(!valid)
        } else if meal.status == .packed && meal.confirmedAt == nil {
            Section {
                if today {
                    Text(packedText("Check how the food was stored and decide whether to take it."))
                    Button(packedText("I have my bag")) { save(.confirm, prior: meal) }
                        .buttonStyle(PrimaryAction()).disabled(!valid).accessibilityIdentifier("packing.confirm")
                } else {
                    Label(packedText("Come back here in the morning to confirm your bag."), systemImage: "sunrise")
                }
            }
        }
        Section {
            Button(meal.status == .skipped ? packedText("Plan again") : packedText("Change meal")) {
                draft = meal.recipe; editing = meal; failed = false
            }
            if meal.status != .skipped {
                Button(packedText("Skip this meal")) { save(.skip, prior: meal) }.accessibilityIdentifier("packing.skip")
            }
        } footer: {
            Text(packedText("Changing the meal resets its checklist. Skipping leaves existing portion holds in place."))
        }
        Section { DeletePackingPlan(model: model, ledger: ledger, origin: origin, plan: meal) }
    }

    private func checkLabel(_ check: PackedMeal.Check, meal: PackedMeal) -> String {
        switch check {
        case .portion: return packedFormat("Set aside one serving for %@.", meal.recipe.person)
        case .storage: return packedText("Decide how to store and transport this food.")
        case .gear: return meal.recipe.equipment.gear
        }
    }

    private func save(_ action: PackedMeal.Action, prior: PackedMeal?) {
        guard allowed, !saving, model.editable else { return }
        let paid = model.paid
        let linked: PackedMeal.Dinner?
        switch action {
        case .skip: linked = nil
        case .save(let recipe): linked = recipe.dinner
        default: linked = prior?.recipe.dinner
        }
        saving = true; failed = false
        Task { @MainActor in
            defer { saving = false }
            let success = await ledger.change(key: "packing-\(slot.day.iso8601)-\(slot.kind.rawValue)-\(slot.adult.rawValue)",
                reviewedPantryBasis: nil, authorize: { allowed && model.paid == paid && available(linked) }) { workspace in
                let authority = try model.access(for: origin.editor.shopID)
                try workspace.updatePacking(action, slot: slot, owner: origin.owner, expectedRevision: prior?.revision,
                                            access: authority, at: model.clock(), measurement: measurement)
            }
            if success { editing = nil } else { failed = true }
        }
    }
}
