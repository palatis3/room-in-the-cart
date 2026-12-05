import SwiftUI
import CoreDomain

func tripText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ShoppingTrip")
}

func tripFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: tripText(key), locale: .current, arguments: arguments)
}

/// Use packs only when all of the requested amount is explained by the same
/// reviewed pack size. Keep ambiguous package descriptions in the source view.
struct TripMeasure {
    let need: Quantity
    let perPack: Rational?
    let package: BasketPackage?

    init?(_ shop: ShoppingLedger, line: ShoppingLine, packages: [BasketPackage]) {
        guard let need = try? shop.quantity(forLineID: line.id) else { return nil }
        self.init(need: need, packages: packages)
    }

    init(need: Quantity, packages: [BasketPackage]) {
        self.need = need
        if let first = packages.first, packages.allSatisfy({ $0.amountPerPack == first.amountPerPack && $0.unit == first.unit }),
           let size = try? Quantity(amount: first.amountPerPack, unit: first.unit, originalLiteral: "").converted(to: need.unit),
           size > .zero, let total = try? packages.reduce(Rational.zero, { try $0.adding(Rational($1.count).multiplied(by: size)) }),
           total == need.amount {
            perPack = size
            package = first
        } else { perPack = nil; package = nil }
    }

    var unit: String { perPack == nil ? need.unit.displayName : tripText("packs") }

    func display(_ amount: Rational) -> String {
        if let perPack, let count = try? amount.divided(by: perPack) {
            return tripFormat(count == .one ? "%@ pack" : "%@ packs", amountText(count))
        }
        return "\(amountText(amount)) \(need.unit.comparisonLabel(for: amount))"
    }

    func physicalAmount(_ literal: String) -> Rational? {
        guard let value = try? ListQuantityParser.numericAmount(literal), value > .zero else { return nil }
        guard let perPack else { return value }
        guard value.denominator == 1 else { return nil }
        return try? value.multiplied(by: perPack)
    }

    var packNote: String? {
        package.map { tripFormat("%@ %@ per pack", amountText($0.amountPerPack), $0.unit.comparisonLabel(for: $0.amountPerPack)) }
    }
}

extension ShoppingLine {
    var hasPartialTripPick: Bool { !isChecked && (tripPick != nil || packagePick != nil) }
}

extension ShoppingLedger {
    func pickReviewLabel(for line: ShoppingLine) -> String? {
        if outcomeAtCurrentStop(line) != nil { return tripFormat("Review stop for %@", line.name) }
        if line.hasPartialTripPick { return tripFormat("Review remaining amount for %@", line.name) }
        return nil
    }

    func stopOutcomeLabel(for line: ShoppingLine) -> String? {
        switch outcomeAtCurrentStop(line) {
        case .unavailable:
            let stop = currentStop.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return stop.isEmpty ? tripText("Couldn’t find it at this stop") : tripFormat("Couldn’t find it at %@", stop)
        case .deferred: return tripText("Left for next time")
        case nil: return nil
        }
    }

    /// Working rows show the remaining purchase. The detail retains the full pick history.
    func groceryRowAmount(_ line: ShoppingLine, measure: TripMeasure?) -> String? {
        guard let measure else { return shoppingRowQuantity(for: line) }
        func display(_ amount: Rational) -> String {
            measure.perPack == nil && measure.need.unit == .count ? amountText(amount) : measure.display(amount)
        }
        guard line.tripPick != nil && !line.isChecked else { return display(measure.need.amount) }
        guard let remaining = try? outstandingQuantity(forLineID: line.id) else { return ledgerQuantity(nil) }
        return tripFormat("%@ still needed", display(remaining.amount))
    }

    func tripAmountLabel(_ line: ShoppingLine, measure: TripMeasure?) -> String? {
        guard let measure else { return packagePickSummary(line) ?? shoppingRowQuantity(for: line) }
        guard let actual = line.tripPick?.amount, !line.isChecked,
              let picked = try? actual.converted(to: measure.need.unit),
              let remaining = try? outstandingQuantity(forLineID: line.id) else { return measure.display(measure.need.amount) }
        return tripFormat("%@ of %@ picked · %@ still needed", measure.display(picked),
                          measure.display(measure.need.amount), measure.display(remaining.amount))
    }
}

/// Resolve the visit and the line again before exposing its correction controls.
struct StopObservationReview: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let stopID: UUID
    let lineID: UUID
    let close: () -> Void

    var body: some View {
        Group {
            if let shop = model.shop, shop.id == shopID, shop.currentStop.id == stopID,
               let line = shop.lines.first(where: { $0.id == lineID }), shop.pickReviewLabel(for: line) != nil {
                TripItemDetail(model: model, shopID: shopID, lineID: lineID, onSaved: { _ in }) { _, _ in EmptyView() }
            } else {
                Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
            }
        }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Done"), action: close) } }
    }
}

struct TripItemDetail<SourceContent: View>: View {
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let lineID: UUID
    let onSaved: (UUID) -> Void
    var placeActions: InStorePlaceActions? = nil
    @ViewBuilder var sourceContent: (ShoppingLedger, ShoppingLine) -> SourceContent
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var authorize
    private var canEditRequest: Bool {
        authorize() && model.shop?.id == shopID && pickup.canEditPrivateShoppingList(shopID)
    }
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    @State private var amount = ""
    @State private var editingPart = false
    @State private var editingSource: LedgerContribution?
    @State private var reviewedRevision: UUID?

    init(model: LedgerModel, shopID: UUID, lineID: UUID, onSaved: @escaping (UUID) -> Void,
         placeActions: InStorePlaceActions? = nil, @ViewBuilder sourceContent: @escaping (ShoppingLedger, ShoppingLine) -> SourceContent) {
        self.model = model
        self.shopID = shopID
        self.lineID = lineID
        self.onSaved = onSaved
        self.placeActions = placeActions
        self.sourceContent = sourceContent
    }

    var body: some View {
        WorkingForm {
            if let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }) {
                let measure = TripMeasure(shop, line: line, packages: shop.itemPackages[lineID] ?? [])
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: line.name).marketJournalTitle(.title2).accessibilityAddTraits(.isHeader)
                        if let value = shop.tripAmountLabel(line, measure: measure) {
                            Text(value).font(.headline).monospacedDigit()
                        }
                        if let note = measure?.packNote { Text(note).font(.subheadline).foregroundStyle(Theme.secondary) }
                    }
                    sourceContent(shop, line)
                    if authorize(), let workspaceID = model.sourceWorkspaceID {
                        NavigationLink(quickGroceryText("Check pantry stock")) {
                            TripGroceryStock(model: model, workspaceID: workspaceID, shopID: shopID,
                                             lineID: lineID, shopRevision: shop.revisionID)
                        }
                        .accessibilityIdentifier("trip.stock.open")
                        ForEach(TripDinnerOrigin.origins(in: shop, lineID: lineID)) { origin in
                            NavigationLink(tripFormat("For %@", origin.meal.title)) {
                                TripDinnerOriginView(model: model, workspaceID: workspaceID, shopID: shopID,
                                                     lineID: lineID, mealID: origin.id, shopRevision: shop.revisionID)
                            }
                            .accessibilityIdentifier("trip.origin." + origin.id.uuidString)
                        }
                    }
                }
                if !line.isChecked, canEditRequest {
                    Section {
                        LedgerDepartmentPicker(model: model, shop: shop, line: line,
                            labels: model.workspace.listLayout.departmentChoices(in: shop), authorize: { canEditRequest })
                        if let source = shop.ordinaryQuantitySource(for: line, contributions: shop.contributions(forLineID: lineID),
                                                                   typedItemBatches: shop.directEntryBatchIDs) {
                            Button(tripText("Edit requested quantity")) { editingSource = source }
                                .disabled(model.saving || model.hasPendingSave)
                                .accessibilityIdentifier("trip.editRequestedQuantity")
                        }
                    }
                }
                if !line.isChecked && shop.outcomeAtCurrentStop(line) == nil {
                    if line.hasPartialTripPick {
                        Button(tripText("Pick the remaining amount")) { completePick(in: shop) }
                            .disabled(model.saving || model.hasPendingSave)
                            .accessibilityIdentifier("trip.pickRemaining")
                    }
                    if let measure {
                        let remaining = try? shop.outstandingQuantity(forLineID: lineID)
                        let value = measure.physicalAmount(amount).flatMap { $0 <= (remaining?.amount ?? .zero) ? $0 : nil }
                        partialPickSection(unit: measure.unit, maximum: remaining.map { measure.display($0.amount) }, wholePackages: measure.perPack != nil, keyboard: .numbersAndPunctuation, value: value, revision: shop.revisionID) { value, revision in
                            save(shop) { try $0.pickPart(lineID: lineID, amount: value, expectedRevision: revision) }
                        }
                    } else if let need = GroceryPackageCount(reviewedSources: shop.contributions(forLineID: lineID)),
                              let remaining = need.remaining(after: line.packagePick) {
                        let value = Int64(amount.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                            $0 > 0 && $0 <= remaining.count ? GroceryPackageCount(count: $0, kind: need.kind) : nil
                        }
                        partialPickSection(unit: need.kind.label(), maximum: remaining.shoppingLabel, wholePackages: true, keyboard: .numberPad, value: value, revision: shop.revisionID) { value, revision in
                            save(shop) { try $0.pickPackages(lineID: lineID, packages: value, expectedRevision: revision) }
                        }
                    }
                    Button(tripText("Couldn’t find it")) {
                        save(shop) { try $0.markUnavailable(lineID: lineID, expectedRevision: shop.revisionID) }
                    }.frame(minHeight: 44).accessibilityIdentifier("tripUnavailable")
                }
                if let reason = shop.stopOutcomeLabel(for: line) {
                    Label(reason, systemImage: "clock")
                }
                if line.tripUndo != nil {
                    Button(tripFormat("Undo for %@", line.name)) {
                        save(shop) { try $0.undoTripChange(lineID: lineID, expectedRevision: shop.revisionID) }
                    }.frame(minHeight: 44)
                }
                if line.tripUndo == nil, shop.outcomeAtCurrentStop(line) != nil {
                    Button(tripText("Return to picking")) {
                        save(shop) { try $0.resumePicking(lineID: lineID, expectedRevision: shop.revisionID) }
                    }
                }
                NavigationLink(tripText("Preferred stores")) {
                    TripStorePreferences(model: model, shop: shop, line: line)
                }
                TripItemSettingsLink(model: model, shop: shop, line: line)
                PrivatePackagePhotoLink(model: model, shop: shop, line: line)
                InStoreBudgetItemLink(model: model, shop: shop, line: line)
                placeActions
            }
            if model.hasPendingSave || model.error != nil {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: finish)
            }
        }.navigationTitle(tripText("Item details")).navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingSource) { source in
            NavigationStack {
                if canEditRequest, let shop = model.shop, shop.id == shopID,
                   let line = shop.lines.first(where: { $0.id == lineID }),
                   shop.ordinaryQuantitySource(for: line, contributions: shop.contributions(forLineID: lineID),
                                               typedItemBatches: shop.directEntryBatchIDs)?.id == source.id {
                    LedgerContributionEditor(model: model, shopID: shopID, contribution: source, authorize: { canEditRequest })
                }
            }
        }
        .keyboardDoneAction(visible: editing, title: quickGroceryText("Dismiss keyboard"), identifier: "tripPartKeyboardDone") { editing = false }
    }

    private func partialPickSection<Value>(unit: String, maximum: String?, wholePackages: Bool, keyboard: UIKeyboardType, value: Value?, revision: UUID,
                                           onSave: @escaping (Value, UUID) -> Void) -> some View {
        Section {
            if editingPart {
                workingTextField(tripFormat("Amount picked (%@)", unit), text: $amount)
                    .keyboardType(keyboard).focused($editing).accessibilityIdentifier("tripPartialAmount")
                if reviewedRevision != revision {
                    Text(tripText("The list changed. Reopen this item to check the amount."))
                        .font(.footnote)
                } else if value == nil, let maximum {
                    Text(wholePackages
                        ? tripFormat("Enter a whole number from 1 up to %@.", maximum)
                        : tripFormat("Enter an amount greater than zero, up to %@.", maximum))
                        .font(.footnote)
                        .accessibilityIdentifier("tripPartialAmountGuidance")
                }
                Button(tripText("Save picked amount")) {
                    guard let value, let reviewedRevision, revision == reviewedRevision else { return }
                    onSave(value, reviewedRevision)
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("tripSavePart")
                .disabled(value == nil || reviewedRevision != revision)
            } else {
                Button(tripText("Pick part")) {
                    reviewedRevision = revision
                    editingPart = true
                    editing = true
                }.frame(minHeight: 44).accessibilityIdentifier("tripPickPart")
            }
        }
    }

    private func completePick(in shop: ShoppingLedger) {
        Task {
            let saved = await model.change(key: "pick-remaining-\(lineID)", reviewedPantryBasis: nil,
                                          authorize: { authorize() && model.shop?.id == shopID }) { workspace in
                guard workspace.selectedShopID == shopID, let index = workspace.shops.firstIndex(where: { $0.id == shopID }),
                      workspace.shops[index].revisionID == shop.revisionID,
                      let current = workspace.shops[index].lines.first(where: { $0.id == lineID }),
                      current.hasPartialTripPick, !current.isTrashed, !current.isHandled, shop.outcomeAtCurrentStop(current) == nil,
                      !dinnerPantry.status(in: shop, ledger: model).excludedFromBuying.contains(lineID)
                else { throw LedgerError.stalePreview }
                try workspace.shops[index].setChecked(lineID: lineID, checked: true)
                workspace.listLayout.recordAislePick(for: lineID, in: workspace.shops[index])
            }
            if saved { finish() }
        }
    }

    private func save(_ shop: ShoppingLedger, _ edit: @escaping (inout ShoppingLedger) throws -> Void) {
        guard !model.hasPendingSave, !model.saving, authorize() else { return }
        Task {
            if await model.editShop(key: "trip-row-\(lineID)", shopID: shopID,
                authorize: { authorize() && model.shop?.id == shopID }, edit) { finish() }
        }
    }

    private func finish() { onSaved(lineID); dismiss() }
}

/// Resolve source contributions inside the selected shop, including merged groceries.
struct TripDinnerOrigin: Identifiable {
    var id: UUID { meal.id }
    let meal: MealOccurrence
    let ingredients: [LedgerContribution]

    static func origins(in shop: ShoppingLedger, lineID: UUID) -> [Self] {
        var sources: [UUID: [LedgerContribution]] = [:]
        for contribution in shop.contributions(forLineID: lineID) {
            if case .meal(let id) = contribution.source { sources[id, default: []].append(contribution) }
        }
        return shop.mealOccurrences.compactMap { meal in
            guard !meal.isHidden, meal.removedAt == nil, let matches = sources[meal.id] else { return nil }
            let ids = Set(meal.ingredientContributionIDs)
            return Self(meal: meal, ingredients: matches.filter { ids.contains($0.id) })
        }
    }
}

private struct TripDinnerOriginView: View {
    @ObservedObject var model: LedgerModel
    let workspaceID: UUID
    let shopID: UUID
    let lineID: UUID
    let mealID: UUID
    let shopRevision: UUID
    @Environment(\.shoppingListAuthorization) private var authorize

    var body: some View {
        WorkingForm {
            if authorize(), model.sourceWorkspaceID == workspaceID, let shop = model.shop,
               shop.id == shopID, shop.revisionID == shopRevision,
               let origin = TripDinnerOrigin.origins(in: shop, lineID: lineID).first(where: { $0.id == mealID }) {
                Section {
                    Text(verbatim: origin.meal.title).font(.headline)
                    if let day = origin.meal.scheduledDay { Text(dinnerDay(day)) }
                    Text(dinnerFormat("Servings: %@", origin.meal.servings.description))
                }
                Section(quickGroceryText("Planned ingredients for this grocery")) {
                    if origin.ingredients.isEmpty {
                        Text(quickGroceryText("The dinner is linked. The exact ingredient is unavailable."))
                    }
                    ForEach(origin.ingredients) { ingredient in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: ingredient.productName).font(.headline)
                            Text(ledgerQuantity(ingredient.quantity))
                            if !ingredient.originalText.isEmpty && ingredient.originalText != ingredient.productName {
                                Text(verbatim: ingredient.originalText).foregroundStyle(Theme.secondary)
                            }
                        }.accessibilityElement(children: .combine)
                    }
                }
            } else {
                Text(tripText("The list changed. Reopen this item to check the amount."))
            }
        }
        .navigationTitle(quickGroceryText("Planned dinner"))
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }
}

private struct TripStorePreferences: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    @State private var stores: String
    @FocusState private var editing: Bool
    @State private var reviewedRevision: UUID

    init(model: LedgerModel, shop: ShoppingLedger, line: ShoppingLine) {
        self.model = model; self.shop = shop; self.line = line
        _reviewedRevision = State(initialValue: shop.revisionID)
        _stores = State(initialValue: (line.preferredStores ?? []).joined(separator: "\n"))
    }

    var body: some View {
        WorkingForm {
            Text(verbatim: line.name).font(.headline)
            WorkingField(tripText("Store names, one per line")) {
                TextField(tripText("Store names, one per line"), text: $stores, prompt: Text(verbatim: ""), axis: .vertical)
                    .textFieldStyle(WorkingInputStyle())
                    .lineLimit(2...10)
                    .focused($editing)
                    .accessibilityIdentifier("tripPreferredStoreNames")
            }
            Text(tripText("Leave blank for any store. Add several stores if either one works.")).font(.footnote)
            Button(tripText("Save stores")) {
                let values = stores.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                Task {
                    if await model.editShop(key: "trip-stores-\(line.id)", shopID: shop.id,
                        authorize: { authorize() && model.shop?.id == shop.id }, { current in
                            try current.setPreferredStores(values, lineID: line.id, expectedRevision: reviewedRevision)
                        }) { dismiss() }
                }
            }.buttonStyle(PrimaryAction()).disabled(model.saving || model.hasPendingSave)
            if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model, onRetried: { dismiss() }) }
        }.navigationTitle(tripText("Preferred stores"))
        .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "tripPreferredStoresKeyboardDone") { editing = false }
    }
}

enum StoreSearchAddIntent: String, CaseIterable {
    case needed, picked

    var title: String {
        tripText(self == .needed ? "Still need this" : "Already in my basket")
    }

    var saveTitle: String {
        tripText(self == .needed ? "Add to list" : "Add to picked items")
    }

    func add(name: String, quantity: Quantity?, to shop: inout ShoppingLedger,
             reviewedRevision: UUID, stop: ShoppingStop) throws -> UUID {
        guard shop.revisionID == reviewedRevision, shop.currentStop == stop else { throw LedgerError.stalePreview }
        var updated = shop
        let id: UUID
        switch self {
        case .needed: id = try updated.addManualLine(name: name, quantity: quantity)
        case .picked: id = try updated.addInStoreFind(name: name, quantity: quantity, expectedRevision: reviewedRevision)
        }
        if !stop.name.isEmpty {
            try updated.setPreferredStores([stop.name], lineID: id, expectedRevision: updated.revisionID)
        }
        shop = updated
        return id
    }
}

struct StoreSearchScope: View {
    let shop: ShoppingLedger

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tripFormat("Shopping list · %@", shop.title))
            Text(tripFormat("Store · %@", shop.currentStop.name.isEmpty ? tripText("No store named") : shop.currentStop.name))
        }
        .font(.subheadline).foregroundStyle(Theme.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("inStoreSearch.scope")
    }
}

struct TripFindEntry: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let searchIntent: StoreSearchAddIntent?
    let onSaved: (UUID) -> Void
    @State private var name: String
    @State private var amount = ""
    @State private var reviewedRevision: UUID
    @State private var reviewedStop: ShoppingStop
    @State private var reviewedWorkspace: UUID?
    @State private var submittedID: UUID?
    @State private var separateConfirmed = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var unit: UnitOfMeasure = .count
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool

    init(model: LedgerModel, shop: ShoppingLedger, searchIntent: StoreSearchAddIntent? = nil,
         prefill: String = "", onSaved: @escaping (UUID) -> Void) {
        self.model = model
        self.shop = shop
        self.searchIntent = searchIntent
        self.onSaved = onSaved
        _name = State(initialValue: prefill)
        _reviewedRevision = State(initialValue: shop.revisionID)
        _reviewedStop = State(initialValue: shop.currentStop)
        _reviewedWorkspace = State(initialValue: model.sourceWorkspaceID)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var currentScope: Bool {
        reviewedWorkspace != nil && model.sourceWorkspaceID == reviewedWorkspace &&
            model.shop?.id == shop.id && model.shop?.currentStop == reviewedStop
    }
    private var validAmount: Bool {
        amount.isEmpty || (try? ListQuantityParser.numericAmount(amount)).map { $0 > .zero } == true
    }

    var body: some View {
        let matches = searchIntent != nil && !trimmedName.isEmpty
            ? shop.searchResults(trimmedName, department: { model.workspace.listLayout.department(for: $0, in: shop) }) : []
        let isCurrent = currentScope && shop.revisionID == reviewedRevision
        let amountTitle = tripText(searchIntent == .needed ? "Amount needed (optional)" : "Amount picked (optional)")
        let title = searchIntent?.title ?? tripText("Add a find")
        WorkingForm {
            if dynamicTypeSize.isAccessibilitySize {
                Text(title)
                    .marketJournalTitle(.title2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("tripFindHeading")
            }
            WorkingField(tripText("Grocery name")) {
                TextField(tripText("Grocery name"), text: $name, prompt: Text(verbatim: ""))
                    .textFieldStyle(WorkingInputStyle()).focused($editing).accessibilityIdentifier("tripFindName")
            }
            WorkingField(amountTitle) {
                TextField(amountTitle, text: $amount, prompt: Text(verbatim: ""))
                    .textFieldStyle(WorkingInputStyle())
                    .keyboardType(.numbersAndPunctuation)
                    .focused($editing)
                    .accessibilityIdentifier("tripFindAmount")
            }
            Picker(tripText("Unit"), selection: $unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.accessibilityIdentifier("tripFindUnit")
            if !matches.isEmpty {
                Section(tripText("Already on this list")) {
                    ForEach(matches, id: \.line.id) { match in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: match.line.name).font(.headline)
                            if match.line.isChecked { Text(shelfText("In your basket")) }
                            if let stores = match.line.preferredStores, !stores.isEmpty {
                                Text(verbatim: stores.formatted(.list(type: .or)))
                            }
                            if !match.line.notes.isEmpty { Text(verbatim: match.line.notes).font(.subheadline) }
                        }.accessibilityElement(children: .combine)
                    }
                    Toggle(tripText("Add as a separate grocery"), isOn: $separateConfirmed)
                        .accessibilityIdentifier("inStoreSearch.confirmSeparate")
                }
            }
            if searchIntent != nil { StoreSearchScope(shop: shop) }
            if !isCurrent {
                Text(tripText("The list changed. Reopen this item to check the amount."))
                    .foregroundStyle(Theme.warning)
            }
            Button(searchIntent?.saveTitle ?? tripText("Add to picked items")) { save() }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier("tripFindSave")
                .disabled(trimmedName.isEmpty || !validAmount || !isCurrent || (!matches.isEmpty && !separateConfirmed) ||
                          model.saving || model.hasPendingSave)
            if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model, onRetried: finish) }
        }
        .navigationTitle(dynamicTypeSize.isAccessibilitySize ? "" : title)
        .navigationBarTitleDisplayMode(dynamicTypeSize.isAccessibilitySize ? .inline : .automatic)
        .onChange(of: name) { _, _ in separateConfirmed = false }
        .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "tripFindKeyboardDone") { editing = false }
    }

    private func save() {
        guard authorize(), currentScope, !model.saving, !model.hasPendingSave else { return }
        let label = trimmedName
        let quantity = (try? ListQuantityParser.numericAmount(amount)).map { Quantity(amount: $0, unit: unit, originalLiteral: amount) }
        Task {
            if await model.editShop(key: "trip-find-\(shop.id)", shopID: shop.id, authorize: { authorize() && currentScope }, { current in
                if let searchIntent {
                    submittedID = try searchIntent.add(name: label, quantity: quantity, to: &current,
                                                       reviewedRevision: reviewedRevision, stop: reviewedStop)
                } else {
                    submittedID = try current.addInStoreFind(name: label, quantity: quantity, expectedRevision: reviewedRevision)
                }
            }) { finish() }
        }
    }

    private func finish() {
        guard currentScope, let submittedID, model.shop?.lines.contains(where: { $0.id == submittedID }) == true else { return }
        onSaved(submittedID)
        dismiss()
    }
}
