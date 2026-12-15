import SwiftUI
import HouseholdClient

struct HouseholdTonightReturn {
    struct Pair {
        let secondRecipeID: UUID
        let secondDay: Date
        let lots: Set<UUID>
    }
    let recipeID: UUID
    let day: Date
    let pair: Pair?
    let session: HouseholdPantrySession
    let subject: String
    let generation: UUID
    let grantEpoch: Int
    let expires: Date

    func canResume(in currentSession: HouseholdPantrySession, scope: HouseholdPantryRuntime, grant: Int, now: Date) -> Bool {
        subject == scope.subject && generation == scope.generation && session == currentSession && grantEpoch == grant && now < expires
    }

    func matchesPair(_ recipeIDs: [UUID], hasPaidSeat: Bool, now: Date) -> Bool {
        guard let pair, hasPaidSeat, now < expires else { return false }
        return recipeIDs == [recipeID, pair.secondRecipeID]
    }
}

struct HouseholdTonightLink: View {
    @ObservedObject var household: HouseholdModel
    var body: some View {
        if household.projection?.canBrowseHouseholdTonight == true, let scope = household.householdPantryScope {
            NavigationLink {
                HouseholdTonightView(household: household, scope: scope)
            } label: {
                HistoryRouteLabel(tonightText("Household Tonight"), detail: cookingText("See what you can cook from the shared pantry."),
                                  symbol: "fork.knife", tint: DinnerTint.honey)
            }.accessibilityIdentifier("household.tonight")
        }
    }
}

private struct HouseholdTonightView: View {
    @ObservedObject var household: HouseholdModel
    let scope: HouseholdPantryRuntime
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var membership: MembershipCoordinator
    @State private var twoNights: HouseholdTwoNightPlan?
    @State private var pairDenied = false
    @State private var selectedLots = Set<UUID>()
    @State private var session: HouseholdPantrySession?
    @State private var page: HouseholdTonightPage?
    @State private var selection: HouseholdTonightPage.Recipe?
    @State private var preview: Preview?
    @State private var secondSelection: HouseholdTonightPage.Recipe?
    @State private var secondDay = sharedMealPickerToday()
    @State private var day = sharedMealPickerToday()
    @State private var notice: String?
    @State private var busy = false
    @State private var generation = UUID()
    @State private var recipeLots: [HouseholdPantryPage.Lot] = []
    @State private var editingRecipe = false
    @State private var originalRecipe: HouseholdTonightPage.EditableRecipe?
    @State private var recipeWrite: HouseholdTonightRecipeWrite?
    @State private var managingShop = false
    @State private var choosingShop = false

    private struct Preview {
        let recipe: HouseholdTonightPage.Recipe
        let page: HouseholdTonightPage
        let shop: ShopperShop
        let day: String
        let occurrence = UUID()
        let second: HouseholdTonightPage.Recipe?
        let secondDay: String
        let secondOccurrence = UUID()
        let lots: Set<UUID>
    }

    private var paid: Bool { !pairDenied && seatDeadline != nil }
    private var seatDeadline: Date? {
        membership.sharedCookingDeadline(householdID: scope.householdID, memberID: scope.memberID)
    }

    private func discardPair() {
        let resume = household.tonightDestinationReturn
        let resumingPair = resume?.pair != nil && resume?.generation == scope.generation && resume?.subject == scope.subject
        guard twoNights != nil || secondSelection != nil || resumingPair else { return }
        if secondSelection != nil { preview = nil; selection = nil; secondSelection = nil }
        if resumingPair { household.tonightDestinationReturn = nil }
        twoNights = nil
        selectedLots = []
        notice = cookingText("The two-dinner review closed. You can still review individual recipes.")
    }

    private var live: Bool {
        scene == .active && UIApplication.shared.isProtectedDataAvailable && household.projection?.canBrowseHouseholdTonight == true && household.householdPantryScope == scope
    }
    var body: some View {
        Group {
            if live {
                JournalList {
                    Section {
                        HistoryPanel(household.projection?.household.label ?? "",
                            detail: tonightText("Only recipes reviewed for this household and food available after reservations are shown here."),
                            pose: preview != nil ? .book : selection != nil ? .date : .cook,
                            tint: DinnerTint.sage, acknowledgement: Int(day.timeIntervalSinceReferenceDate))
                    }
                    if let notice { Text(notice).accessibilityIdentifier("householdTonight.notice") }
                    if busy { ProgressView() }
                    if let page {
                        if let preview { confirmation(preview) }
                        else if let selection { destination(selection, page: page) }
                        else { browse(page) }
                    } else if !busy {
                        Button(ht("Refresh household")) { Task { await load() } }
                    }
                }
            } else { Text(ht("Refresh the household and check meal planning access.")) }
        }
        .navigationTitle(tonightText("Household Tonight")).privacySensitive()
        .task(id: live) { reset(); if live { await load() } }
        .onChange(of: paid) { _, current in if !current { discardPair() } }
        .onChange(of: seatDeadline) { _, current in if current != nil { pairDenied = false } }
        .task(id: seatDeadline) {
            guard let end = seatDeadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch { return }
            if seatDeadline == nil { pairDenied = true; discardPair() }
        }
        .onDisappear { reset() }
        .sheet(isPresented: $editingRecipe, onDismiss: { if live { Task { await load() } } }) {
            if live, let page, page.canReviewRecipes {
                NavigationStack {
                    HouseholdTonightRecipeEditor(householdName: household.projection?.household.label ?? "", lots: recipeLots, original: originalRecipe?.reviewedRecipe) { meal, evidence, lots, labels in
                        try await save(meal, evidence: evidence, lots: lots, labels: labels, page: page)
                    }
                }
            }
        }
        .sheet(isPresented: $choosingShop, onDismiss: { if live { Task { await load() } } }) {
            NavigationStack { HouseholdShopSelector(household: household) }
        }
        .sheet(isPresented: $managingShop, onDismiss: { if live { Task { await load() } } }) {
            NavigationStack { HouseholdShopView(model: household)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ht("Close")) { managingShop = false } } } }
        }
    }

    @ViewBuilder private func browse(_ page: HouseholdTonightPage) -> some View {
        Section {
            if let date = serviceDate(page.asOf) { LabeledContent(ht("Previously confirmed"), value: date.formatted()) }
            if page.recipes.isEmpty {
                Text(tonightText("No household recipes are available for tonight.")).font(.headline)
                if !page.canReviewRecipes { Text(tonightText("Ask a household organizer to review a recipe or update its ingredient details.")) }
            }
            if page.excludedCount > 0 { LabeledContent(tonightText("Recipes excluded by household restrictions"), value: page.excludedCount.formatted()) }
            if page.canReviewRecipes {
                Button(tonightText("Review a household recipe")) { Task { await openRecipe(page) } }.disabled(busy)
                    .accessibilityIdentifier("householdTonight.recipe.new")
            }
            Button(tonightText("Refresh recipes and pantry"), systemImage: "arrow.clockwise") { Task { await load() } }.disabled(busy)
        }
        if paid {
            Section {
                if let twoNights {
                    if !twoNights.lots.isEmpty {
                        Text(cookingText("Choose up to 12 foods to use first. Leave all unchecked to consider any of them."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    ForEach(twoNights.lots) { lot in
                        Toggle(isOn: Binding(get: { selectedLots.contains(lot.id) }, set: { selected in
                            if selected { selectedLots.insert(lot.id) } else { selectedLots.remove(lot.id) }
                            Task { await loadTwoNights(page) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(verbatim: lot.name)
                                if let date = serviceDate(lot.useFirstAt) {
                                    Text(verbatim: [ht("Use first by"), date.formatted(date: .abbreviated, time: .omitted),
                                        String(lot.id.uuidString.suffix(6))].joined(separator: " · ")).font(.caption)
                                }
                            }
                        }.disabled(busy || (!selectedLots.contains(lot.id) && selectedLots.count >= 12))
                    }
                    if !busy {
                        if twoNights.recipeIds.isEmpty {
                            Text(cookingText("Current unreserved food does not cover two reviewed dinners."))
                        } else {
                            ForEach(Array(twoNights.recipeIds.enumerated()), id: \.element) { index, id in
                                if let recipe = page.recipes.first(where: { $0.id == id }) {
                                    LabeledContent(cookingText(index == 0 ? "First dinner" : "Second dinner"), value: recipe.title)
                                }
                            }
                            if !twoNights.remainders.isEmpty {
                                Text(cookingText("These amounts would remain after both dinners.")).font(.subheadline)
                            }
                            ForEach(twoNights.remainders) { lot in
                                LabeledContent(lot.name, value: lot.amount + " " + cookingText(lot.unit))
                            }
                            Button(cookingText("Review both dinners")) {
                                guard paid, self.twoNights == twoNights, twoNights.recipeIds.count == 2,
                                      let first = page.recipes.first(where: { $0.id == twoNights.recipeIds[0] }),
                                      let second = page.recipes.first(where: { $0.id == twoNights.recipeIds[1] }) else { return }
                                day = sharedMealPickerToday()
                                secondDay = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: day) ?? day
                                selection = first; secondSelection = second; notice = nil
                            }
                            .buttonStyle(PrimaryAction(journal: true))
                            .accessibilityIdentifier("householdTonight.reviewPair")
                        }
                    }
                } else {
                    Button { Task { await loadTwoNights(page) } } label: {
                        HistoryRouteLabel(cookingText("Find two dinners using available food"),
                            detail: cookingText("Preview two recipes and what would be left. Nothing is reserved."),
                            symbol: "calendar")
                    }.disabled(busy).accessibilityIdentifier("householdTonight.findPair")
                }
            } header: {
                HistoryHeading(cookingText("Use soon across two dinners"), symbol: "calendar.badge.clock")
            }
        }
        if !paid, page.recipes.contains(where: { $0.status == .eligible }), notice == nil {
            Text(cookingText("Choose one dinner below. Comparing two at once needs an assigned Household seat."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
        if page.canReviewRecipes, let excluded = page.excludedReviewedRecipes, !excluded.isEmpty {
            Section(tonightText("Your recipes excluded from Tonight")) {
                ForEach(excluded) { record in
                    Button {
                        Task { await openRecipe(page, original: record) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(verbatim: record.reviewedRecipe.title)
                            Text(tonightText("Edit household recipe")).font(.caption)
                        }
                    }.disabled(busy)
                }
            }
        }
        ForEach(page.recipes) { recipe in
            Section {
                Text(verbatim: recipe.title).marketJournalTitle(.title2)
                if page.canReviewRecipes, let editable = recipe.editable {
                    Button(tonightText("Edit household recipe")) { Task { await openRecipe(page, original: editable) } }
                        .disabled(busy)
                }
                LabeledContent(ledgerText("Servings"), value: recipe.portions.formatted())
                if let minutes = recipe.minutes { LabeledContent(tonightText("Preparation minutes"), value: minutes.formatted()) }
                else { Text(dinnerText("Total elapsed preparation time is unknown.")) }
                ForEach(recipe.ingredients) { ingredient in
                    VStack(alignment: .leading) {
                        Text(verbatim: ingredient.name).font(.headline)
                        if let missing = ingredient.missing {
                            LabeledContent(tonightText("Still needed"), value: deliveryQuantityText(missing))
                                .fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.warning)
                        } else {
                            Text(tonightText(ingredient.status == .covered ? "Covered by available household food" : "Available quantity needs review"))
                                .font(.subheadline).foregroundStyle(ingredient.status == .covered ? Theme.secondary : Theme.warning)
                        }
                        if let time = ingredient.evidenceAt.flatMap(serviceDate) { Text(time.formatted(date: .abbreviated, time: .shortened)).font(.caption) }
                        if ingredient.useSoon {
                            Label(pantryText("Use soon"), systemImage: "calendar.badge.clock")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                        }
                    }
                }
                Text(tonightText(recipe.checkoutEstimate == .noPurchaseNeeded ?
                    "Confirmed pantry food covers these recipe amounts." : "Some amounts or package prices still need review."))
                if recipe.status == .eligible {
                    Button(tonightText("Choose a shared dinner destination")) { selection = recipe; secondSelection = nil; notice = nil }
                        .buttonStyle(PrimaryAction(journal: true))
                        .accessibilityIdentifier("householdTonight.choose." + recipe.id.uuidString)
                } else { Text(tonightText("Review household restrictions and recipe details before choosing this meal.")) }
            }
        }
    }

    @ViewBuilder private func destination(_ recipe: HouseholdTonightPage.Recipe, page: HouseholdTonightPage) -> some View {
        Section {
            Text(verbatim: recipe.title).font(.headline)
            DatePicker(ht("Meal day"), selection: $day, displayedComponents: .date)
                .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            if let secondSelection {
                Text(verbatim: secondSelection.title)
                DatePicker(cookingText("Second dinner day"), selection: $secondDay, displayedComponents: .date)
                    .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            }
            if secondSelection != nil, sharedMealDay(secondDay) <= sharedMealDay(day) {
                Text(cookingText("Choose a later date for the second dinner.")).foregroundStyle(Theme.error)
            }
            if let shop = household.sharedShop, shop.canManage, let id = household.projection?.shopId {
                Button {
                    Task { await prepare(recipe, page: page, shop: shop) }
                } label: {
                    VStack(alignment: .leading) {
                        Text(tonightText("Review this shared shop"))
                        Text(verbatim: String(id.suffix(8))).font(.caption.monospaced())
                    }
                }.disabled(secondSelection != nil && (!paid || sharedMealDay(secondDay) <= sharedMealDay(day)))
                    .accessibilityIdentifier("householdTonight.destination")
            }
            if household.projection?.canSelectShop == true || household.projection?.selectionRequired == true {
                Button(ht("Choose shared shop")) { remember(recipe, page: page); choosingShop = true }
            }
            if let shop = household.sharedShop, shop.canCreate || shop.canStartAnother {
                Button(tonightText("Review a new shared shop")) {
                    remember(recipe, page: page)
                    if shop.canCreate { shop.beginEditing() } else { shop.beginAnotherShop() }
                    managingShop = true
                }
            }
            if household.sharedShop?.canManage != true {
                Text(tonightText("You can browse the shared recipes and available food. Ask the assigned shopper to plan this dinner, or choose a draft shop assigned to you."))
            } else { Text(tonightText("Only the assigned shopper can add a dinner to a draft shared shop.")) }
            Button(ht("Cancel")) { household.tonightDestinationReturn = nil; selection = nil; secondSelection = nil; notice = nil }.accessibilityIdentifier("householdTonight.cancel")
        } header: {
            HistoryHeading(tonightText("Choose a shared dinner destination"), symbol: "calendar")
        }.disabled(busy)
    }

    @ViewBuilder private func confirmation(_ value: Preview) -> some View {
        Section {
            Text(verbatim: value.recipe.title).font(.headline)
            LabeledContent(ht("Shared household shop"), value: String(value.shop.shopId.suffix(8)))
            Text(verbatim: sharedMealScheduleText(value.day))
            if let second = value.second {
                LabeledContent(second.title, value: sharedMealScheduleText(value.secondDay))
                Text(cookingText("Both dinners will be added to this shop. Food quantities change when you record cooking."))
            } else {
                Text(tonightText("Confirm to add one dinner to this shared shop. Pantry quantities and shopping items stay as reviewed."))
            }
            Button(value.second == nil ? tonightText("Confirm shared dinner") : cookingText("Confirm both dinners")) { Task { await apply(value) } }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("householdTonight.confirm").disabled(value.second != nil && !paid)
            Button(cookingText("Change dates or shop")) { preview = nil }
                .accessibilityIdentifier("householdTonight.editDestination")
            Button(ht("Cancel")) { preview = nil; selection = nil; secondSelection = nil }.accessibilityIdentifier("householdTonight.cancel")
        } header: {
            HistoryHeading(tonightText("Review dinner choice"), symbol: "checklist")
        }.disabled(busy)
    }

    @MainActor private func loadTwoNights(_ reviewed: HouseholdTonightPage) async {
        guard live, paid, !busy, page == reviewed, let session, let service = household.service else { return }
        let start = generation
        let selected = selectedLots
        busy = true
        defer { if generation == start { busy = false } }
        do {
            let plan = try await service.twoNightPlan(for: session, page: reviewed, lots: selected)
            guard current(start), paid, self.page == reviewed, selectedLots == selected else { return }
            twoNights = plan
            notice = nil
        } catch {
            if current(start) {
                twoNights = nil; selectedLots = []; secondSelection = nil
                if case ClientError.service(status: 403, code: "membership_inactive", correlationID: _, retryAfter: _) = error {
                    pairDenied = true
                    notice = cookingText("Choose one dinner below. Comparing two at once needs an assigned Household seat.")
                } else if case ClientError.service(let status, _, _, _) = error, [401, 403, 404].contains(status) {
                    await fail(error)
                } else {
                    notice = cookingText("Refresh recipes and pantry before reviewing two dinners again.")
                }
            }
        }
    }

    private func remember(_ recipe: HouseholdTonightPage.Recipe, page: HouseholdTonightPage) {
        guard let session, live else { return }
        let pair = secondSelection.map { HouseholdTonightReturn.Pair(secondRecipeID: $0.id, secondDay: secondDay, lots: selectedLots) }
        household.tonightDestinationReturn = .init(recipeID: recipe.id, day: day, pair: pair, session: session, subject: scope.subject,
            generation: scope.generation, grantEpoch: page.grantEpoch, expires: Date().addingTimeInterval(600))
    }
    private func reset() {
        twoNights = nil; selectedLots = []; secondSelection = nil
        generation = UUID(); session = nil; page = nil; selection = nil; preview = nil; notice = nil; busy = false
        editingRecipe = false; originalRecipe = nil; recipeWrite = nil; recipeLots = []; choosingShop = false; managingShop = false
    }
    private func current(_ start: UUID) -> Bool { live && generation == start && !Task.isCancelled }

    @MainActor private func load() async {
        guard live, !busy, let p = household.projection, let service = household.service else { return }
        let start = generation
        twoNights = nil; selectedLots = []; secondSelection = nil
        busy = true; page = nil; preview = nil; selection = nil; notice = nil
        defer { if generation == start { busy = false } }
        do {
            let session = try await service.householdPantrySession(for: p)
            let result = try await service.householdTonight(for: session)
            guard current(start) else { return }
            self.session = session
            page = result
            if let resume = household.tonightDestinationReturn {
                household.tonightDestinationReturn = nil
                guard resume.canResume(in: session, scope: scope, grant: result.grantEpoch, now: Date()),
                      let first = result.recipes.first(where: { $0.id == resume.recipeID && $0.status == .eligible }) else { return }
                if let pair = resume.pair {
                    guard paid, let second = result.recipes.first(where: { $0.id == pair.secondRecipeID && $0.status == .eligible }) else {
                        notice = tonightText("Household stock, the recipe or planning access changed. Refresh before choosing again.")
                        return
                    }
                    let plan = try await service.twoNightPlan(for: session, page: result, lots: pair.lots)
                    guard current(start), self.page == result else { return }
                    guard resume.matchesPair(plan.recipeIds, hasPaidSeat: paid, now: Date()) else {
                        notice = tonightText("Household stock, the recipe or planning access changed. Refresh before choosing again.")
                        return
                    }
                    twoNights = plan
                    selectedLots = pair.lots
                    secondSelection = second
                    secondDay = pair.secondDay
                }
                selection = first
                day = resume.day
            }
        } catch { if current(start) { await fail(error) } }
    }

    @MainActor private func openRecipe(_ reviewed: HouseholdTonightPage, original: HouseholdTonightPage.EditableRecipe? = nil) async {
        guard live, !busy, page == reviewed, reviewed.canReviewRecipes, let service = household.service, let session else { return }
        let start = generation
        busy = true
        defer { if generation == start { busy = false } }
        do {
            var previous: HouseholdPantryPage?
            var lots: [HouseholdPantryPage.Lot] = []
            repeat {
                let next = try await service.householdPantryPage(for: session, after: previous)
                guard current(start), next.grantEpoch == reviewed.grantEpoch, next.pantryRevision == reviewed.pantryRevision else {
                    throw ClientError.service(status: 409, code: "stale_review", correlationID: nil, retryAfter: nil)
                }
                lots += next.lots
                previous = next
            } while previous?.nextCursor != nil
            if current(start) { recipeWrite = nil; originalRecipe = original; recipeLots = lots; editingRecipe = true }
        } catch { if current(start) { await fail(error) } }
    }

    @MainActor private func save(_ meal: SharedMeal, evidence: SharedMealPreferenceEvidence, lots: [UUID: [UUID]], labels: [HouseholdTonightProductReview], page: HouseholdTonightPage) async throws {
        guard live, self.page == page, page.canReviewRecipes, let projection = household.projection, let service = household.service else { throw ClientError.accessEnded }
        let start = generation
        let session = try await service.householdPantrySession(for: projection)
        if recipeWrite == nil { recipeWrite = try await service.prepareTonightRecipe(meal, evidence: evidence, reviewedLots: lots, productReviews: labels, page: page, session: session, replacing: originalRecipe) }
        guard current(start), let recipeWrite, recipeWrite.session == session else { throw ClientError.cancelled }
        // Retain exact bytes for a lost reply. A different draft needs a fresh explicit review.
        do { try await service.saveTonightRecipe(recipeWrite) }
        catch {
            guard current(start) else { throw ClientError.cancelled }
            if case ClientError.service(let code, _, _, _) = error, [403,404,409].contains(code) { await fail(error) }
            throw error
        }
        guard current(start) else { throw ClientError.cancelled }
        self.recipeWrite = nil
    }

    @MainActor private func prepare(_ recipe: HouseholdTonightPage.Recipe, page: HouseholdTonightPage, shop: HouseholdShopModel) async {
        guard !busy, live, selection == recipe, self.page == page, secondSelection == nil || paid else { return }
        let reviewedSecond = secondSelection
        let start = generation
        busy = true
        defer { if generation == start { busy = false } }
        await shop.load()
        guard current(start), selection == recipe, reviewedSecond == secondSelection, reviewedSecond == nil || paid else { return }
        guard household.sharedShop === shop, shop.canManage, shop.pending == nil,
              !shop.editing, let destination = shop.shop, destination.phase == "draft", destination.shopId == shop.scope.shopId else {
            if current(start) { notice = tonightText("Choose a current draft shop and resolve any saved change first.") }
            return
        }
        preview = Preview(recipe: recipe, page: page, shop: destination, day: sharedMealDay(day),
                          second: secondSelection, secondDay: sharedMealDay(secondDay), lots: selectedLots); notice = nil
    }

    @MainActor private func apply(_ value: Preview) async {
        guard !busy, live, let shop = household.sharedShop, preview?.occurrence == value.occurrence else { return }
        let start = generation
        busy = true
        defer { if generation == start { busy = false } }
        do {
            if value.second != nil && !paid { discardPair(); return }
            try await shop.chooseTonight(value.recipe, from: value.page, destination: value.shop, day: value.day, occurrence: value.occurrence,
                second: value.second.map { ($0, value.secondDay, value.secondOccurrence) }, selectedLots: value.lots)
            guard current(start) else { return }
            preview = nil; selection = nil; secondSelection = nil
            notice = value.second == nil ? tonightText("Dinner added to the shared shop.") : cookingText("Both dinners were added to the shared shop.")
            if value.second != nil { twoNights = nil; selectedLots = [] }
        } catch { if current(start) { await fail(error) } }
    }

    @MainActor private func fail(_ error: Error) async {
        household.tonightDestinationReturn = nil
        preview = nil; selection = nil; page = nil; editingRecipe = false; recipeWrite = nil
        switch error as? ClientError {
        case .service(status: 403, code: "membership_inactive", correlationID: _, retryAfter: _):
            pairDenied = true
            twoNights = nil; selectedLots = []; secondSelection = nil
            notice = cookingText("Refresh recipes and pantry before reviewing two dinners again.")
        case .accessEnded, .sessionNeeded, .service(status: 401, code: _, correlationID: _, retryAfter: _),
             .service(status: 403, code: _, correlationID: _, retryAfter: _),
             .service(status: 404, code: _, correlationID: _, retryAfter: _):
            notice = ht("Refresh the household and check meal planning access.")
            await household.refresh()
        case .service(status: 409, code: _, correlationID: _, retryAfter: _):
            notice = tonightText("Household stock, the recipe or planning access changed. Refresh before choosing again.")
        default: notice = tonightText("The result could not be confirmed. Check the shared shop for a saved change before retrying.")
        }
    }
}
