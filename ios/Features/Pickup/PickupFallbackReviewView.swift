import SwiftUI
import CoreDomain

struct PickupFallbackReviewEntry: View {
    @ObservedObject var model: PickupModel
    @ObservedObject var ledger: LedgerModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    let select: (PickupRepairDraft) -> Void

    private var permitted: Bool {
        scenePhase == .active && access.unlocked && !household.locked && (household.projection.map { ["shopper","organizer"].contains($0.role) } ?? true) &&
        membership.model?.hasPaidAccess == true && ledger.ready && !ledger.saving && !ledger.hasPendingSave && model.ready && !model.saving && !model.hasPendingSave
    }
    private func canonicalSupply(for journey: PickupJourney) throws -> PickupFallbackCanonicalSupply? {
        guard model.pantryIsActive else { return nil }
        guard let context = try model.pantryReviewContext() else { throw MealRecoveryError.stale }
        return try .prepare(journey: journey, context: context)
    }
    private func stockIdentity(_ supply: PickupFallbackCanonicalSupply?) -> String {
        guard let basis = supply?.basis else { return "legacy" }
        return "\(basis.originID)/\(basis.inventoryRevision)/" + basis.sourceHeads.map { "\($0.journeyID):\($0.revision)" }.joined(separator: "/")
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { tick in
            if permitted, let journey = model.journey {
                let state = ledger.workspace.dinnerPlanning
                let shop = ledger.workspace.shops.first { $0.id == journey.id }
                let chosen = Set((shop?.mealOccurrences ?? []).filter { $0.removedAt == nil }.compactMap(\.templateID))
                let canonical = try? canonicalSupply(for: journey)
                if !model.pantryIsActive || canonical != nil {
                PickupFallbackReviewView(journey: journey, library: state.acceptedDinners.filter(\.acceptedFallback), chosen: chosen,
                                         now: tick.date, canonical: canonical, authorized: { permitted && model.journey?.revision == journey.revision &&
                                            model.journey?.id == journey.id && ledger.workspace.dinnerPlanning.revisionID == state.revisionID &&
                                            ledger.workspace.shops.first(where: { $0.id == journey.id })?.revisionID == shop?.revisionID &&
                                            (!model.pantryIsActive || canonical != nil) &&
                                            (try? canonicalSupply(for: journey))?.basis == canonical?.basis }, select: select)
                    .id("\(journey.id)/\(journey.revision)/\(state.revisionID)/\(shop?.revisionID.uuidString ?? "")/\(stockIdentity(canonical))")
                } else { FallbackPantryUnavailable() }
            } else {
                WorkingForm {
                    if scenePhase == .active, access.unlocked, !household.locked, membership.model?.hasPaidAccess != true {
                        WorkingRecordHeading(pTr("Accepted dinner options"),
                                             detail: dinnerText("This assisted tool requires paid access. Manual dinner editing remains available."),
                                             systemImage: "lock")
                        Button(recoveryText("Return to manual repair")) { dismiss() }
                            .buttonStyle(PrimaryAction())
                    } else {
                        Text(pTr("Reopen the private pickup to review dinner options."))
                    }
                }
            }
        }.navigationTitle(dinnerText("Recover with an accepted dinner"))
            .task { if !ledger.ready { await ledger.open() } }
    }
}

private struct PickupFallbackReviewView: View {
    let journey: PickupJourney
    let library: [AcceptedDinner]
    let chosen: Set<UUID>
    let now: Date
    let canonical: PickupFallbackCanonicalSupply?
    let authorized: () -> Bool
    let select: (PickupRepairDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var review = PickupFallbackReview()
    @FocusState private var focused: String?
    @AccessibilityFocusState private var resultFocused: Bool
    private var choices: [StockNeed] { PickupFallbackOptions.needs(journey) }
    private var mealOptions: [(UUID?, String)] {
        let resolved = Set(journey.recoveryCurrentUrgent.filter(\.resolved).map(\.id))
        return [(nil, dinnerText("Choose a meal"))] + choices
            .filter { $0.priority != .protected && !resolved.contains($0.id) }
            .map { (Optional($0.id), $0.name) }
    }
    private var foodNames: [UUID:String] {
        var names = Dictionary(uniqueKeysWithValues: (journey.pickup?.orderLines ?? []).map { ($0.id,$0.name) })
        if let canonical {
            names.merge(canonical.foodNames) { _, current in current }
        } else {
            for lot in PickupFallbackOptions.lots(journey, at: now) { names[lot.foodID] = names[lot.foodID] ?? lot.name }
        }
        return names
    }
    private func rankedBest(at date: Date) -> PickupFallbackOption? {
        try? PickupFallbackOptions.ranked(journey: journey, library: library, chosenTemplates: chosen,
                                          draft: review.draft, at: date, paid: authorized(), canonical: canonical).first
    }

    var body: some View {
        ScrollViewReader { scroll in
            comparisonForm
                .task(id: review.isReviewed) {
                    guard review.isReviewed else { return }
                    await Task.yield()
                    guard !Task.isCancelled, review.isReviewed else { return }
                    scroll.scrollTo("pickup.fallback.result", anchor: .top)
                    resultFocused = true
                }
        }
    }

    private var comparisonForm: some View {
        let draft = review.draft
        let best = review.isReviewed ? rankedBest(at: now) : nil
        return WorkingForm {
            DinnerBanner(recoveryText("Compare accepted dinners"),
                detail: recoveryText("Check food, timing and any extra trip. The option you choose goes into a draft for you to review."),
                pose: .cook)
                .listRowInsets(EdgeInsets())
            if library.isEmpty {
                Text(dinnerText("No household dinner is marked as an accepted fallback."))
                Button(recoveryText("Return to manual repair")) { dismiss() }
                    .buttonStyle(PrimaryAction())
            } else {
                shortfallSection
                tripSection
                librarySection
                if draft.target == nil || draft.deadline == nil || draft.portions.isEmpty {
                    Text(recoveryText("Choose a meal, enter portions and set a deadline to compare options."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Button(dinnerText("Review feasible repairs")) {
                    if authorized() {
                        focused = nil
                        review.reviewDraft()
                    }
                }
                .buttonStyle(PrimaryAction())
                .disabled(draft.target == nil || draft.deadline == nil || draft.portions.isEmpty)
            }
            if review.isReviewed {
                Section {
                    if let best {
                        Text(verbatim: best.instruction)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityFocused($resultFocused)
                            .id("pickup.fallback.result")
                        Text(dinnerFormat("Remaining time including any trip: %d minutes",best.minutes))
                            .font(.headline).monospacedDigit()
                        if let usual = try? DinnerEntry.minutes(draft.usualMinutes) {
                            Text(dinnerFormat("Your usual fallback: %d minutes",usual))
                        }
                        ForEach(best.buys) { buy in
                            PickupAmountRow("\(buy.label) × \(buy.count)", dinnerMoney(buy.cost))
                        }
                        if best.requiresTrip {
                            Text(dinnerFormat("Extra checkout including entered fees and tax: %@",dinnerMoney(best.extraCash)))
                                .font(.headline).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                            Toggle(dinnerText("I agree to an extra top-up trip for this repair"), isOn: Binding(
                                get: { review.agreedTrip == best },
                                set: { agrees in
                                    if review.isReviewed, draft == review.draft { review.agreedTrip = agrees ? best : nil }
                                }
                            ))
                        }
                        if best.repeatRequired {
                            Toggle(dinnerFormat("I agree to repeat %@ for this repair", best.title), isOn: Binding(
                                get: { review.agreedRepeat == best },
                                set: { agrees in
                                    if review.isReviewed, draft == review.draft { review.agreedRepeat = agrees ? best : nil }
                                }
                            ))
                        }
                        Button(dinnerText("Use in manual repair instructions")) {
                            guard draft == review.draft,
                                  let repair = review.manualRepair(for: best, fresh: rankedBest(at: Date()), in: journey) else {
                                review.cancelReview()
                                return
                            }
                            select(repair)
                            dismiss()
                        }.buttonStyle(PrimaryAction()).disabled(!review.canUse(best, fresh: best))
                    } else {
                        Text(dinnerText("No feasible accepted repair is confirmed. Keep the need open or edit it manually."))
                            .foregroundStyle(Theme.warning).listRowBackground(Theme.warningSurface)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityFocused($resultFocused)
                            .id("pickup.fallback.result")
                        Button(recoveryText("Return to manual repair")) { dismiss() }
                    }
                } header: { DinnerSectionTitle(dinnerText("Smallest feasible repair"), symbol: "fork.knife") }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: focused != nil, title: tr("Done"), identifier: "pickup.fallback.done") { focused = nil }
        .onDisappear { review.cancelReview() }
        .onChange(of: best) { _, updated in review.rankedOfferChanged(to: updated) }
        .onChange(of: draft.target) { _, new in
            review.draft.deadline = journey.savedMealDeadline(for: new)
            review.draft.reviews = [:]
        }
    }

    private var librarySection: some View {
        Section {
            Text(recoveryText("Open a dinner to match its ingredients and check how much prep time it needs."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(library) { dinner in
                NavigationLink {
                    FallbackRecipeEditor(dinner: dinner, currency: journey.currency, foods: foodNames, authorized: authorized,
                        review: Binding(get: { review.draft.reviews[dinner.id] ?? .init() },
                                        set: { review.draft.reviews[dinner.id] = $0 }))
                } label: {
                    ShopActionLabel(dinner.template.title,
                        detail: dinnerFormat("Servings: %@", dinner.template.servings.description), systemImage: "book")
                }
                .accessibilityLabel(dinner.template.title)
                .accessibilityValue(dinnerFormat("Servings: %@", dinner.template.servings.description))
            }
        } header: { DinnerSectionTitle(dinnerText("Accepted fallbacks"), symbol: "book") }
    }

    private var shortfallSection: some View {
        let draft = review.draft
        return Section {
            PickupChoiceRow(title: dinnerText("Need to repair"), selection: $review.draft.target, options: mealOptions)
            fallbackField(dinnerText("Required portions"), text: $review.draft.portions, focus: $focused)
            Toggle(dinnerText("Meal deadline is known"), isOn: Binding(get: { review.draft.deadline != nil },
                set: { review.draft.deadline = $0 ? Date() : nil }))
            if let date = Binding($review.draft.deadline) {
                DatePicker(dinnerText("Meal deadline"), selection: date)
                if let saved = journey.savedMealDeadline(for: draft.target), date.wrappedValue > saved {
                    VStack(alignment: .leading, spacing: 4) {
                        PickupAmountRow(shopText("Saved meal deadline"), saved.formatted(date: .abbreviated, time: .shortened))
                        Text(recoveryText("The saved deadline still applies."))
                            .font(.subheadline).foregroundStyle(Theme.warning)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let rule = journey.recoveryCurrentDetails.first(where: { $0.id == draft.target }), !rule.exclusions.isEmpty {
                Text(dinnerFormat("Keep these exclusions: %@", rule.exclusions.joined(separator: ", ")))
                    .font(.headline).fixedSize(horizontal: false, vertical: true)
            }
            if let canonical {
                ForEach(canonical.reservations(excluding: draft.target)) { hold in
                    BrandScopeLabel(dinnerFormat("Reserved: %@ · %@", hold.name, dinnerQuantity(hold.amount)), systemImage: "shield")
                }
            } else {
                ForEach(choices.filter { $0.id != draft.target }) { need in
                    BrandScopeLabel(dinnerFormat("Reserved: %@ · %@", need.name, dinnerQuantity(need.amount)), systemImage: "shield")
                }
            }
            fallbackField(dinnerText("Usual fallback minutes, optional"), text: $review.draft.usualMinutes, focus: $focused, keyboard: .numberPad)
            Toggle(dinnerText("Include repeated dinners in the review"), isOn: $review.draft.permitsRepeat)
        } header: {
            DinnerSectionTitle(pTr("Meal shortfall"), symbol: "basket")
        } footer: {
            Text(canonical != nil
                 ? dinnerText("Only current confirmed pantry food can feed a fallback. Other needs stay reserved; these instructions do not release or replace them.")
                 : dinnerText("Only checked usable food from this pickup and its confirmed stock can feed a fallback. All other named needs stay reserved."))
        }
    }

    private var tripSection: some View {
        Section {
            DisclosureGroup {
                fallbackField(dinnerFormat("Maximum available for a top-up, %@", journey.currency.rawValue),
                              text: $review.draft.topUpBudget, focus: $focused, keyboard: .decimalPad)
                fallbackField(dinnerFormat("Top-up fees and tax, including zero, %@", journey.currency.rawValue),
                              text: $review.draft.topUpCharges, focus: $focused, keyboard: .decimalPad)
                fallbackField(dinnerText("Round-trip minutes for a top-up"), text: $review.draft.tripMinutes, focus: $focused, keyboard: .numberPad)
            } label: {
                WorkingRouteLabel(recoveryText("Extra shopping trip"),
                    detail: recoveryText("If you need more food, enter the cost and time limits for another trip."), systemImage: "cart")
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pickup.fallback.trip"))
        }
    }
}

private struct FallbackRecipeEditor: View {
    let dinner: AcceptedDinner
    let currency: Currency
    let foods: [UUID:String]
    let authorized: () -> Bool
    @Environment(\.scenePhase) private var scenePhase
    @Binding var review: FallbackRecipeReview
    @FocusState private var focused: String?
    private func foodOptions(for ingredientID: UUID) -> [(UUID?, String)] {
        var options: [(UUID?, String)] = [(nil, dinnerText("Select a food identity"))]
        for id in foods.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            if let name = foods[id] { options.append((id, name)) }
        }
        if foods[ingredientID] == nil { options.append((ingredientID, dinnerText("Top-up only for this ingredient"))) }
        return options
    }
    var body: some View {
        if scenePhase == .active && authorized() {
            WorkingForm {
                PickupAmountRow(recoveryText("Servings"), dinner.template.servings.description)
                ForEach(dinner.template.ingredients) { ingredient in
                    let binding = Binding(get: { review.ingredients[ingredient.id] ?? FallbackIngredientReview() },
                                          set: { review.ingredients[ingredient.id] = $0 })
                    Section {
                        PickupAmountRow(pTr("Required"), dinnerQuantity(ingredient.quantity))
                        let rules = dinner.template.exclusions + ingredient.exclusions
                        if !rules.isEmpty {
                            Text(dinnerFormat("Keep these exclusions: %@", rules.joined(separator: ", ")))
                                .font(.headline).fixedSize(horizontal: false, vertical: true)
                        }
                        PickupChoiceRow(title: dinnerText("Reviewed food identity"), selection: binding.foodID,
                            options: foodOptions(for: ingredient.id))
                        packDetails(ingredient.id, binding: binding)
                    } header: { DinnerSectionTitle(ingredient.name, symbol: "basket") }
                }
                Section {
                    if let lead = dinner.template.leadTimeMinutes {
                        Text(dinnerFormat("Saved elapsed preparation: %d minutes", lead)).monospacedDigit()
                    }
                    fallbackField(dinnerText("Reviewed remaining elapsed minutes"), text: $review.elapsedMinutes,
                                  focus: $focused, keyboard: .numberPad)
                    Toggle(dinnerText("I checked that the required advance steps are already complete"), isOn: $review.completedLeadReviewed)
                    Toggle(dinnerText("I checked these food identities, yields and exclusions for this meal"), isOn: $review.reviewedIdentityYieldAndExclusions)
                } header: { DinnerSectionTitle(dinnerText("Preparation timing"), symbol: "clock") }
            }
            .navigationTitle(dinner.template.title)
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneAction(visible: focused != nil, title: tr("Done"), identifier: "pickup.fallback.food.done") { focused = nil }
        } else {
            FallbackPantryUnavailable()
        }
    }

    private func packDetails(_ id: UUID, binding: Binding<FallbackIngredientReview>) -> some View {
        DisclosureGroup {
            fallbackField(dinnerText("Pack description"), text: binding.packLabel, focus: $focused, ingredient: id, keyboard: .default)
            fallbackField(dinnerText("Usable amount per pack"), text: binding.packYield, focus: $focused, ingredient: id)
            DinnerUnitPicker(unit: binding.packUnit)
            fallbackField(dinnerFormat("Price per pack in %@", currency.rawValue), text: binding.packPrice,
                          focus: $focused, ingredient: id, keyboard: .decimalPad)
            fallbackField(dinnerText("Confirmed packages available"), text: binding.availablePacks,
                          focus: $focused, ingredient: id, keyboard: .numberPad)
        } label: {
            let name = binding.wrappedValue.packLabel
            WorkingRouteLabel(recoveryText("Pack to buy if needed"), detail: name.isEmpty ? nil : name, systemImage: "shippingbox")
        }
        .disclosureGroupStyle(LabeledFormDisclosureStyle(identifier: "pickup.fallback.pack." + id.uuidString))
    }
}

private struct FallbackPantryUnavailable: View {
    var body: some View {
        WorkingForm {
            Label(pantryText("Could not load a complete pantry. No partial availability is shown."), systemImage: "exclamationmark.circle")
                .foregroundStyle(Theme.warning).listRowBackground(Theme.warningSurface)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
private func fallbackField(_ label: String, text: Binding<String>, focus: FocusState<String?>.Binding,
                           ingredient: UUID? = nil, keyboard: UIKeyboardType = .numbersAndPunctuation) -> some View {
    let key = (ingredient?.uuidString ?? "") + label
    return WorkingField(label, onTitleTap: { focus.wrappedValue = key }) {
        TextField("", text: text)
            .textFieldStyle(WorkingInputStyle())
            .keyboardType(keyboard)
            .focused(focus, equals: key)
    }
}
