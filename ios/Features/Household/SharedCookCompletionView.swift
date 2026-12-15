import HouseholdClient
import SwiftUI

func cookingText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "SharedCooking")
}

// A named seat expires at the earlier of the eligibility check and the term or grace period.
// Each screen still checks its own shop, pantry and operation permissions.
extension MembershipCoordinator {
    func sharedCookingDeadline(householdID: String, memberID: String) -> Date? {
        guard let model, !model.isStopped, model.context?.householdID == householdID,
              model.context?.purchaserID == memberID, model.hasPaidAccess,
              let snapshot = model.state.snapshot,
              let end = snapshot.status == .grace ? snapshot.graceExpiresAt : snapshot.expiresAt else { return nil }
        return min(snapshot.validUntil, end)
    }
}

private struct ActualUse: Identifiable {
    let id = UUID()
    var needID: UUID
    var mode = ""
    var lotID: UUID?
    var amount = ""
    var unit = ""
}
private struct CookedOutput: Identifiable {
    let id = UUID()
    var name = ""
    var portions = 1
    var location = "fridge"
    var allocations: [UUID: Int] = [:]
    var includeUseFirst = false
    var useFirstAt = Date()
}

struct SharedCookCompletionView: View {
    @ObservedObject var model: HouseholdShopModel
    @ObservedObject var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    let shopID, occurrence: UUID
    @State private var review: SharedCookReview?
    @State private var rows: [ActualUse] = []
    @State private var outputs: [CookedOutput] = []
    @State private var servings = 1
    @State private var failed = false
    @State private var resolution: SharedCookReview.Unresolved?
    @State private var resolveLot: UUID?
    @State private var resolveAmount = ""
    @State private var included = false
    @State private var confirmUndo = false
    @FocusState private var input: UUID?
    @FocusState private var correctingAmount: Bool

    @State private var readID = UUID()
    @State private var portionReviewAvailable = false

    private var seatDeadline: Date? {
        membership.sharedCookingDeadline(householdID: model.householdID, memberID: model.memberID)
    }
    private var paid: Bool { seatDeadline != nil }
    private var canReserve: Bool { paid && portionReviewAvailable }
    private var outputPortions: Int { outputs.reduce(0) { $0 + $1.portions } }
    private var allowed: Bool {
        !household.locked && household.sharedShop === model && model.canCompleteCook &&
            model.scope.shopId.flatMap(UUID.init(uuidString:)) == shopID
    }
    var body: some View {
        WorkingForm {
            if allowed, model.pendingSharedCook, model.delivery == .waiting {
                Button(cookingText("Retry saved cooking change")) { Task { await model.retry(); await load() } }
                    .disabled(model.busy)
            }
            if allowed, let review {
                Section {
                    HistoryPanel(review.title,
                        detail: review.completion == nil
                            ? cookingText("Record what you used and what’s left in the shared pantry.")
                            : cookingText("Cooking completed"),
                        pose: review.completion == nil ? .cook : .checked, tint: DinnerTint.sage)
                        .privacySensitive()
                }
                if let completion = review.completion {
                    Section {
                        LabeledContent(cookingText("Actual servings"), value: completion.servings.formatted())
                        if completion.unresolved.isEmpty {
                            Label(cookingText("Inventory updated"), systemImage: "checkmark.circle")
                                .font(.headline).foregroundStyle(Theme.action)
                        } else {
                            Label(cookingText("Inventory needs review"), systemImage: "exclamationmark.triangle")
                                .font(.headline).foregroundStyle(Theme.warning)
                        }
                        ForEach(completion.unresolved) { row in
                            if let need = review.needs.first(where: { $0.id == row.needId }) {
                                Button { resolution = row; resolveLot = row.lotId; resolveAmount = ""; included = false } label: {
                                    Label(([need.name] + need.groupNames).joined(separator: " · "), systemImage: "pencil")
                                }
                            }
                        }
                        if model.canReadPantry {
                            NavigationLink(ht("Pantry and freezer")) {
                                SharedPantryView(model: model, household: household, shopID: shopID)
                            }
                        }
                        if model.canShareMealFeedback {
                            NavigationLink(cookingText("Household meal feedback")) {
                                SharedCookFeedbackView(model: model, occurrence: occurrence, cook: completion.cookId)
                            }.accessibilityIdentifier("sharedCook.mealFeedback")
                        }
                        Button(cookingText("Undo cooking changes"), role: .destructive) { confirmUndo = true }
                    }
                } else {
                    Stepper(value: $servings, in: 1...1000) {
                        LabeledContent(cookingText("Actual servings"), value: servings.formatted())
                    }
                    ForEach(review.needs) { need in ingredient(need) }
                    Section {
                        if paid && !portionReviewAvailable {
                            Text(cookingText("Couldn’t verify portion reservations. Refresh or save the leftovers without reservations."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        } else if !paid {
                            Text(cookingText("You can save leftovers without reservations. Reserving portions for another meal needs a verified Household seat."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        } else if review.portionTargets?.isEmpty != false {
                            Text(cookingText("No meals are eligible for portion reservations.")).font(.subheadline)
                        }
                        ForEach($outputs) { $output in
                            WorkingField(cookingText("Food name"), onTitleTap: { input = output.id }) {
                                TextField(cookingText("Food name"), text: $output.name, prompt: Text(""))
                                    .focused($input, equals: output.id).textFieldStyle(WorkingInputStyle())
                            }
                            Stepper(value: $output.portions, in: 1...1000) {
                                LabeledContent(cookingText("Portions"), value: output.portions.formatted())
                            }
                            Picker(cookingText("Location"), selection: $output.location) {
                                ForEach(["fridge","freezer","pantry"], id: \.self) { Text(cookingText($0)).tag($0) }
                            }
                            Toggle(cookingText("Set a use-first date"), isOn: $output.includeUseFirst)
                            if output.includeUseFirst {
                                DatePicker(ht("Use first by"), selection: $output.useFirstAt, displayedComponents: .date)
                            }
                            if canReserve, let targets = review.portionTargets, !targets.isEmpty,
                               Set(output.allocations.keys).isSubset(of: Set(targets.map(\.id))) {
                                allocationControls($output, targets: targets)
                            } else if !output.allocations.isEmpty {
                                Text(cookingText("Reservations are unavailable. Remove them to save this batch, or refresh to check access."))
                                    .foregroundStyle(Theme.warning)
                                Button(cookingText("Remove portion reservations")) { output.allocations = [:] }
                                    .accessibilityIdentifier("sharedCook.removeReservations")
                            }
                            Button(cookingText("Remove output"), role: .destructive) { outputs.removeAll { $0.id == output.id } }
                        }
                        if outputPortions > servings {
                            Text(cookingText("Counted leftovers exceed the actual servings.")).foregroundStyle(Theme.error)
                        } else if !outputs.isEmpty {
                            LabeledContent(cookingText("Servings outside these batches"), value: (servings - outputPortions).formatted())
                        }
                        Button(cookingText("Add counted leftovers")) { outputs.append(CookedOutput()) }.disabled(outputs.count >= 12)
                    } header: {
                        HistoryHeading(cookingText("Counted leftovers"), symbol: "takeoutbag.and.cup.and.straw")
                    }
                    saveSection(review)
                }
            } else if failed || !allowed {
                Text(cookingText("Refresh the meal and stock to continue."))
            } else { ProgressView() }
            if allowed {
                Button(cookingText("Refresh")) { Task { await load() } }
                if let notice = model.notice { Text(verbatim: notice) }
            }
        }
        .disabled(model.busy)
        .keyboardDoneAction(visible: input != nil, title: ht("Done"), identifier: "sharedCook.done") { input = nil }
        .navigationTitle(cookingText("Record cooking"))
        .task(id: allowed) { await load() }
        .onChange(of: paid) { _, current in
            if !current { portionReviewAvailable = false }
        }
        .task(id: seatDeadline) {
            guard let end = seatDeadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) } catch { return }
            if !paid { portionReviewAvailable = false }
        }
        .confirmationDialog(cookingText("Undo cooking changes?"), isPresented: $confirmUndo) {
            if let review, let done = review.completion {
                Button(cookingText("Undo cooking changes"), role: .destructive) {
                    Task { await submit("cook.undo", ["cookId": idValue(done.cookId)], review) }
                }
            }
        }
        .sheet(item: $resolution) { row in
            if allowed, let review, let done = review.completion, let need = review.needs.first(where: { $0.id == row.needId }) {
                NavigationStack {
                    WorkingForm {
                        HistoryHeading(need.name, symbol: "leaf")
                        lotPicker($resolveLot, choices: need.lots.filter { row.lotId == nil || $0.id == row.lotId },
                                  among: need.lots, placeholder: cookingText("Choose a lot"), id: "sharedCook.resolveLot")
                        if let lot = need.lots.first(where: { $0.id == resolveLot }) {
                            let unit = lot.quantity?.unit ?? need.quantity?.unit
                            amountField($resolveAmount)
                            if let unit { LabeledContent(cookingText("Unit"), value: cookingText(unit)) }
                            Toggle(cookingText("A later physical count already includes this use"), isOn: $included)
                            Button(cookingText("Resolve use")) {
                                guard let unit, let q = quantity(resolveAmount, unit: unit) else { return }
                                resolution = nil
                                Task { await submit("cook.resolve", ["cookId": idValue(done.cookId), "rowId": idValue(row.id),
                                    "lotId": idValue(lot.id), "headId": idValue(lot.headId), "quantity": q, "includedInCount": .bool(included)], review) }
                            }.buttonStyle(PrimaryAction(journal: true))
                                .disabled(unit.flatMap { quantity(resolveAmount, unit: $0) } == nil)
                        }
                    }.navigationTitle(cookingText("Resolve use"))
                    .keyboardDoneAction(visible: correctingAmount, title: ht("Done")) { correctingAmount = false }
                    .toolbar { Button(cookingText("Close")) { resolution = nil } }
                }
            }
        }
    }
    private func saveSection(_ review: SharedCookReview) -> some View {
        let usesReady = commandUses(review) != nil
        let namesReady = outputs.allSatisfy { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let allocationsReady = validAllocations(review)
        return Section {
            if !usesReady {
                Text(cookingText("Check the use, source and amount for each ingredient."))
            } else if !namesReady {
                Text(cookingText("Name each batch of leftovers."))
            } else if !allocationsReady, canReserve, outputPortions <= servings {
                Text(cookingText("Reduce the reservations to fit the portions in each batch."))
            }
            if canReserve, allocationsReady, let targets = review.portionTargets {
                ForEach(targets) { target in
                    let count = outputs.reduce(0) { $0 + ($1.allocations[target.id] ?? 0) }
                    if count > 0 {
                        LabeledContent([target.title, sharedMealScheduleText(target.day), target.group, target.ingredient]
                            .joined(separator: " · "), value: count.formatted())
                    }
                }
            }
            Button(cookingText("Save actual cooking")) { Task { await save(review) } }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("sharedCook.save")
                .disabled(!usesReady || !namesReady || !allocationsReady || model.pending != nil)
        } header: {
            HistoryHeading(cookingText("Review pantry changes"), symbol: "cabinet")
        } footer: {
            Text(cookingText("Saving updates shared stock. You can resolve unknown amounts later."))
        }
    }

    private func validAllocations(_ review: SharedCookReview) -> Bool {
        guard outputPortions <= servings else { return false }
        var totals: [UUID: Int] = [:]
        for out in outputs {
            guard out.allocations.values.reduce(0, +) <= out.portions else { return false }
            for (id, portions) in out.allocations {
                totals[id, default: 0] += portions
                guard canReserve, portions > 0, let target = review.portionTargets?.first(where: { $0.id == id }),
                      totals[id, default: 0] <= target.limit else { return false }
            }
        }
        return true
    }

    private func allocationControls(_ batch: Binding<CookedOutput>, targets: [SharedCookReview.PortionTarget]) -> some View {
        let output = batch.wrappedValue
        let unassigned = output.portions - output.allocations.values.reduce(0, +)
        return DisclosureGroup(cookingText("Reserve portions for people and days")) {
            if unassigned < 0 {
                Text(cookingText("Reduce the reservations to fit the portions in each batch.")).foregroundStyle(Theme.error)
            } else {
                LabeledContent(cookingText("Unassigned portions"), value: unassigned.formatted())
            }
            ForEach(targets) { target in
                let assigned = output.allocations[target.id] ?? 0
                let inOtherBatches = outputs.filter { $0.id != output.id }.reduce(0) { $0 + ($1.allocations[target.id] ?? 0) }
                let limit = max(assigned, min(assigned + unassigned, target.limit - inOtherBatches))
                let amount = Binding<Int>(get: { batch.wrappedValue.allocations[target.id] ?? 0 }, set: { value in
                    batch.wrappedValue.allocations[target.id] = value > 0 ? value : nil
                })
                Stepper(value: amount, in: 0...max(0, limit)) {
                    VStack(alignment: .leading) {
                        Text(verbatim: target.title + " · " + sharedMealScheduleText(target.day))
                        Text(verbatim: [target.group, target.ingredient, assigned.formatted()].joined(separator: " · "))
                    }
                }
            }
        }
    }

    @ViewBuilder private func ingredient(_ need: SharedCookReview.Need) -> some View {
        Section {
            ForEach($rows) { $row in
                if row.needID == need.id {
                    Picker(cookingText("Actual use"), selection: $row.mode) {
                        Text(cookingText("Choose actual use")).tag("")
                        Text(cookingText("Known amount")).tag("known")
                        Text(cookingText("Used, quantity or source not tracked")).tag("unknown")
                        Text(cookingText("Not used")).tag("notUsed")
                    }
                    if row.mode == "known" || row.mode == "unknown" {
                        lotPicker($row.lotID, choices: need.lots, among: need.lots,
                                  placeholder: cookingText(row.mode == "known" ? "Choose a lot" : "Source not tracked"),
                                  id: "sharedCook.lot." + row.id.uuidString)
                    }
                    if row.mode == "known", let lot = need.lots.first(where: { $0.id == row.lotID }), let count = lot.quantity {
                        amountField($row.amount, id: row.id)
                        Picker(cookingText("Unit"), selection: $row.unit) {
                            ForEach(units(count.unit), id: \.self) { Text(cookingText($0)).tag($0) }
                        }.onAppear { if !units(count.unit).contains(row.unit) { row.unit = count.unit } }
                        .onChange(of: lot.id) { _, _ in row.unit = count.unit }
                    }
                    if rows.filter({ $0.needID == need.id }).count > 1 {
                        Button(cookingText("Remove split"), role: .destructive) { rows.removeAll { $0.id == row.id } }
                    }
                }
            }
            Button(cookingText("Add another lot")) { rows.append(ActualUse(needID: need.id)) }.disabled(rows.count >= 200)
        } header: {
            VStack(alignment: .leading) {
                HistoryHeading(need.name, symbol: "leaf")
                if !need.groupNames.isEmpty { Text(verbatim: need.groupNames.joined(separator: " · ")) }
                if let q = need.quantity { Text(verbatim: cookingText("Planned amount") + " · " + physicalLabel(q)) }
            }
        }
    }
    private func amountField(_ text: Binding<String>, id: UUID? = nil) -> some View {
        let title = cookingText("Actual amount, such as 1/2")
        return WorkingField(title) {
            let field = TextField(title, text: text, prompt: Text("")).textFieldStyle(WorkingInputStyle())
            if let id { field.focused($input, equals: id) }
            else { field.focused($correctingAmount) }
        }
    }

    private func lotPicker(_ selection: Binding<UUID?>, choices: [SharedCookReview.Lot], among lots: [SharedCookReview.Lot],
                           placeholder: String, id: String) -> some View {
        let title = cookingText("Used from")
        let selected = choices.first { $0.id == selection.wrappedValue }
        return journalStackedMenu(title, value: selected.map { lotLabel($0, among: lots) } ?? placeholder, id: id) {
            Picker(title, selection: selection) {
                Text(placeholder).tag(nil as UUID?)
                ForEach(choices) { lot in Text(verbatim: lotLabel(lot, among: lots)).tag(Optional(lot.id)) }
            }.pickerStyle(.inline)
        }
    }

    private func load() async {
        let request = UUID()
        readID = request
        failed = false
        guard allowed else { review = nil; resolution = nil; rows = []; outputs = []; portionReviewAvailable = false; return }
        let requestedPortions = paid
        do {
            let next: SharedCookReview
            do {
                next = try await model.sharedCookReview(occurrence: occurrence, includePortions: requestedPortions)
            } catch ClientError.service(let status, _, _, _) where requestedPortions && [403, 503].contains(status) {
                guard allowed, readID == request, !Task.isCancelled else { return }
                portionReviewAvailable = false
                next = try await model.sharedCookReview(occurrence: occurrence)
            }
            guard allowed, readID == request, !Task.isCancelled else { return }
            // A change in seat eligibility alone must not erase ordinary cooking entries.
            if review?.base != next.base || review?.needs != next.needs || review?.completion != next.completion ||
                review?.title != next.title || review?.plannedPortions != next.plannedPortions {
                servings = min(1000, max(1, next.plannedPortions)); outputs = []
                rows = next.needs.map { ActualUse(needID: $0.id) }
            }
            review = next
            portionReviewAvailable = requestedPortions && paid && next.portionTargets != nil
        } catch {
            guard readID == request, !Task.isCancelled else { return }
            portionReviewAvailable = false; review = nil; failed = true
        }
    }
    private func idValue(_ id: UUID) -> JSONValue { .string(id.uuidString.lowercased()) }
    private func physicalLabel(_ quantity: SharedMealQuantity) -> String {
        let amount = quantity.amount
        let value = amount.denominator == 1 ? String(amount.numerator) : "\(amount.numerator)/\(amount.denominator)"
        return value + " " + cookingText(quantity.unit)
    }
    private func lotLabel(_ lot: SharedCookReview.Lot, among choices: [SharedCookReview.Lot]) -> String {
        let count = lot.quantity.map(physicalLabel) ?? cookingText("Count unknown")
        var label = [lot.name, cookingText(lot.location), count].joined(separator: " · ")
        if choices.contains(where: { $0.id != lot.id && $0.name == lot.name && $0.location == lot.location && $0.quantity == lot.quantity }) {
            label += " · " + String(lot.id.uuidString.prefix(8))
        }
        return label
    }
    private func units(_ unit: String) -> [String] {
        let groups = [["gram","kilogram","ounce","pound"],["milliliter","liter","fluidOunce","cup"],["count"]]
        return groups.first { $0.contains(unit) } ?? [unit]
    }
    private func quantity(_ input: String, unit: String) -> JSONValue? {
        let parts = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, let n = Int(parts[0]), (1...1_000_000_000).contains(n),
              let d = Int(parts.count == 1 ? "1" : String(parts[1])), (1...1_000_000_000).contains(d) else { return nil }
        return .object(["unit": .string(unit), "originalLiteral": .string(input),
                        "amount": .object(["numerator": .integer(n), "denominator": .integer(d)])])
    }
    private func commandUses(_ review: SharedCookReview) -> [JSONValue]? {
        var uses: [JSONValue] = [], pairs = Set<String>()
        for row in rows {
            guard let need = review.needs.first(where: { $0.id == row.needID }) else { return nil }
            var use: [String: JSONValue] = ["kind": .string(row.mode), "needId": idValue(row.needID), "rowId": idValue(row.id)]
            let lot = need.lots.first { $0.id == row.lotID }
            let pair = row.needID.uuidString + "/" + (lot?.id.uuidString ?? "")
            guard pairs.insert(pair).inserted else { return nil }
            switch row.mode {
            case "known":
                guard let lot, let count = lot.quantity, units(count.unit).contains(row.unit), let q = quantity(row.amount, unit: row.unit) else { return nil }
                use["lotId"] = idValue(lot.id); use["headId"] = idValue(lot.headId); use["quantity"] = q
            case "unknown": use["lotId"] = lot.map { idValue($0.id) } ?? .null; use["headId"] = lot.map { idValue($0.headId) } ?? .null
            case "notUsed": guard rows.filter({ $0.needID == row.needID }).count == 1 else { return nil }
            default: return nil
            }
            uses.append(.object(use))
        }
        return uses
    }
    private func save(_ review: SharedCookReview) async {
        guard let uses = commandUses(review), validAllocations(review),
              outputs.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return }
        let values = outputs.map { out -> JSONValue in
            var fields: [String: JSONValue] = ["lotId": idValue(out.id), "name": .string(out.name),
                "portions": .integer(out.portions), "location": .string(out.location)]
            if out.includeUseFirst { fields["useFirstAt"] = .string(out.useFirstAt.ISO8601Format()) }
            if !out.allocations.isEmpty {
                fields["allocations"] = .array(out.allocations.sorted { $0.key.uuidString < $1.key.uuidString }.map { id, portions in
                    .object(["needId": idValue(id), "portions": .integer(portions)])
                })
            }
            return .object(fields)
        }
        await submit("cook.complete", ["uses": .array(uses), "outputs": .array(values), "servings": .integer(servings)], review)
    }
    private func submit(_ kind: String, _ fields: [String: JSONValue], _ page: SharedCookReview) async {
        guard allowed, review == page, model.pending == nil else { return }
        await model.recordSharedCook(kind: kind, fields: fields, review: page)
        if allowed { await load() }
    }
}
