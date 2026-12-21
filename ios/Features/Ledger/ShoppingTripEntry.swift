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
        return "\(amountText(amount)) \(need.unit.ledgerLabel(for: amount))"
    }

    func physicalAmount(_ literal: String) -> Rational? {
        guard let value = try? ListQuantityParser.numericAmount(literal), value > .zero else { return nil }
        guard let perPack else { return value }
        guard value.denominator == 1 else { return nil }
        return try? value.multiplied(by: perPack)
    }

    var packNote: String? {
        package.map { tripFormat("%@ %@ per pack", amountText($0.amountPerPack), $0.unit.ledgerLabel(for: $0.amountPerPack)) }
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

/// The inline preview, keyboard shortcut and full form all validate the same draft.
private struct PartialPickDraft {
    enum Selection {
        case amount(Rational)
        case packages(GroceryPackageCount)
    }

    let unit: String
    let maximum: String
    let wholePackages: Bool
    let keyboard: UIKeyboardType
    let selection: Selection?
    let pickLabel: String?
    let preview: String?

    init?(shop: ShoppingLedger, line: ShoppingLine, measure: TripMeasure?, input: String) {
        guard !line.isChecked, shop.outcomeAtCurrentStop(line) == nil else { return nil }
        if let measure, let remaining = try? shop.outstandingQuantity(forLineID: line.id) {
            unit = measure.unit
            maximum = measure.display(remaining.amount)
            wholePackages = measure.perPack != nil
            keyboard = .numbersAndPunctuation
            let value = measure.physicalAmount(input).flatMap { $0 <= remaining.amount ? $0 : nil }
            selection = value.map(Selection.amount)
            pickLabel = value.map { shopFormat("Pick %@", measure.display($0)) }
            preview = value.flatMap { try? remaining.amount.subtracting($0) }.map {
                $0 == .zero ? shopText("This completes the pick.") : shopFormat("Still needed after this pick · %@", measure.display($0))
            }
        } else if let need = GroceryPackageCount(reviewedSources: shop.contributions(forLineID: line.id)),
                  let remaining = need.remaining(after: line.packagePick) {
            unit = need.kind.label()
            maximum = remaining.shoppingLabel
            wholePackages = true
            keyboard = .numberPad
            let value = Int64(input.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                $0 > 0 && $0 <= remaining.count ? GroceryPackageCount(count: $0, kind: need.kind) : nil
            }
            selection = value.map(Selection.packages)
            pickLabel = value.map { shopFormat("Pick %@", $0.shoppingLabel) }
            preview = value.map { pick in
                let rest = GroceryPackageCount(count: remaining.count - pick.count, kind: need.kind)
                return rest.count == 0 ? shopText("This completes the pick.") : shopFormat("Still needed after this pick · %@", rest.shoppingLabel)
            }
        } else {
            return nil
        }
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
    @State private var submittingPart = false
    @State private var editingSource: LedgerContribution?
    @State private var reviewedRevision: UUID?

    init(model: LedgerModel, shopID: UUID, lineID: UUID, onSaved: @escaping (UUID) -> Void,
         placeActions: InStorePlaceActions? = nil, partialRevision: UUID? = nil,
         @ViewBuilder sourceContent: @escaping (ShoppingLedger, ShoppingLine) -> SourceContent) {
        self.model = model
        self.shopID = shopID
        self.lineID = lineID
        self.onSaved = onSaved
        self.placeActions = placeActions
        _editingPart = State(initialValue: partialRevision != nil)
        _reviewedRevision = State(initialValue: partialRevision)
        self.sourceContent = sourceContent
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                itemForm
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                        // Center the field once the keyboard and its action row have their final height.
                        // Leave room for the current limit or the picked amount preview below it.
                        if editing && editingPart { scroll.scrollTo("tripPartialAmount", anchor: .center) }
                    }
            }
            if editing && editingPart { partialKeyboardActions }
        }
        .navigationTitle(tripText("Item details")).navigationBarTitleDisplayMode(.inline)
    }

    private var itemForm: some View {
        WorkingForm {
            if let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }) {
                let measure = TripMeasure(shop, line: line, packages: shop.itemPackages[lineID] ?? [])
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: line.name).marketJournalTitle(.title2)
                        if let value = shop.tripAmountLabel(line, measure: measure) {
                            Text(verbatim: value).font(.headline).monospacedDigit()
                        }
                        if let note = measure?.packNote { Text(note).font(.subheadline).foregroundStyle(Theme.secondary) }
                        if let reason = shop.stopOutcomeLabel(for: line) {
                            Label(reason, systemImage: "clock").font(.subheadline.weight(.medium))
                        } else if line.isChecked {
                            Label(shelfText("In your basket"), systemImage: "basket.fill")
                                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.action)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    sourceContent(shop, line)
                }
                let pantry = dinnerPantry.status(in: shop, ledger: model)
                if pantry.pendingIDs.contains(line.id) {
                    DinnerPantryReviewSection(shopID: shopID, reviews: pantry.pending, matching: [line.id])
                } else if pantry.covered.contains(line.id) {
                    Text(dinnerText(pantry.used.contains(line.id) ? "Used for dinner" : "Using food at home"))
                } else {
                    pickControls(in: shop, line: line, measure: measure)
                }
                if authorize(), let workspaceID = model.sourceWorkspaceID {
                    Section {
                        NavigationLink {
                            TripGroceryStock(model: model, workspaceID: workspaceID, shopID: shopID,
                                             lineID: lineID, shopRevision: shop.revisionID)
                        } label: {
                            ShopActionLabel(quickGroceryText("Check pantry stock"), systemImage: "cabinet")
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
                            Button { editingSource = source } label: {
                                ShopActionLabel(tripText("Edit requested quantity"), systemImage: "pencil")
                            }
                            .disabled(model.saving || model.hasPendingSave)
                            .accessibilityIdentifier("trip.editRequestedQuantity")
                        }
                    }
                }
                Section {
                    NavigationLink {
                        TripStorePreferences(model: model, shop: shop, line: line)
                    } label: {
                        ShopActionLabel(tripText("Preferred stores"), detail: line.preferredStores?.formatted(.list(type: .or)),
                                        systemImage: "storefront")
                    }
                    TripItemSettingsLink(model: model, shop: shop, line: line)
                    PrivatePackagePhotoLink(model: model, shop: shop, line: line)
                    InStoreBudgetItemLink(model: model, shop: shop, line: line)
                }
                placeActions
            } else if let shop = model.shop, shop.id == shopID,
                      let line = shop.lines.first(where: { $0.id == lineID && $0.isTrashed }) {
                GroceryInTrash(model: model, shop: shop, line: line)
            }
            if model.hasPendingSave || model.error != nil {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: finish)
            }
        }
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
    }

    private var partialKeyboardActions: some View {
        HStack {
            if let shop = model.shop, shop.id == shopID, shop.revisionID == reviewedRevision,
               !dinnerPantry.status(in: shop, ledger: model).excludedFromBuying.contains(lineID),
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isTrashed && !$0.isHandled }),
               let draft = PartialPickDraft(shop: shop, line: line,
                                            measure: TripMeasure(shop, line: line, packages: shop.itemPackages[lineID] ?? []),
                                            input: amount),
               let label = draft.pickLabel {
                Button { savePart(draft, in: shop) } label: {
                    Text(verbatim: label).fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityIdentifier("tripSavePartAboveKeyboard")
                .disabled(submittingPart || model.saving || model.hasPendingSave)
            }
            Spacer(minLength: 6)
            Button { editing = false } label: {
                Image(systemName: "keyboard.chevron.compact.down")
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(quickGroceryText("Dismiss keyboard"))
            .accessibilityIdentifier("tripPartKeyboardDone")
        }
        .font(.body.weight(.semibold)).padding(.horizontal).background(.bar)
    }

    private func pickControls(in shop: ShoppingLedger, line: ShoppingLine, measure: TripMeasure?) -> some View {
        Section {
            if !line.isChecked && shop.outcomeAtCurrentStop(line) == nil {
                if line.hasPartialTripPick && !editingPart {
                    Button(tripText("Pick the remaining amount")) { completePick(in: shop) }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("trip.pickRemaining")
                }
                if let draft = PartialPickDraft(shop: shop, line: line, measure: measure, input: amount) {
                    partialPick(draft, in: shop, additional: line.hasPartialTripPick)
                }
                if !editingPart {
                    Button {
                        save(shop) { try $0.markUnavailable(lineID: lineID, expectedRevision: shop.revisionID) }
                    } label: {
                        ShopActionLabel(tripText("Couldn’t find it"), systemImage: "magnifyingglass")
                    }
                    .accessibilityHint(shopText("Keeps it on the list for another stop."))
                    .accessibilityIdentifier("tripUnavailable")
                }
            }
            if !editingPart && line.canUndoInStore {
                Button {
                    save(shop) { try $0.undoInStore(lineID: lineID, expectedRevision: shop.revisionID) }
                } label: {
                    ShopActionLabel(tripFormat("Undo for %@", line.name),
                                    detail: line.tripUndo?.action == .addFind ? shopText("Moves this added grocery to Trash.") : nil,
                                    systemImage: "arrow.uturn.backward")
                }
                .accessibilityIdentifier("trip.undo")
            } else if !editingPart && line.tripUndo == nil && shop.outcomeAtCurrentStop(line) != nil {
                Button(tripText("Return to picking")) {
                    save(shop) { try $0.resumePicking(lineID: lineID, expectedRevision: shop.revisionID) }
                }.frame(minHeight: 44)
            }
        }
        .disabled(model.saving || model.hasPendingSave)
    }

    @ViewBuilder private func partialPick(_ draft: PartialPickDraft, in shop: ShoppingLedger, additional: Bool) -> some View {
        if editingPart {
            let title = additional ? shopFormat("Additional amount picked (%@)", draft.unit) : tripFormat("Amount picked (%@)", draft.unit)
            WorkingField(title, onTitleTap: { editing = true }) {
                TextField(title, text: $amount, prompt: Text(verbatim: ""))
                    .textFieldStyle(WorkingInputStyle())
                    .keyboardType(draft.keyboard).focused($editing)
                    .onAppear { editing = true }
                    .accessibilityIdentifier("tripPartialAmount")
            }
            .id("tripPartialAmount")
            if reviewedRevision != shop.revisionID && !submittingPart && !model.saving && !model.hasPendingSave {
                Text(tripText("The list changed. Reopen this item to check the amount."))
                    .font(.footnote).foregroundStyle(Theme.warning)
            } else if let preview = draft.preview {
                Text(verbatim: preview).font(.subheadline.weight(.semibold)).monospacedDigit()
                    .accessibilityIdentifier("tripPartialPreview")
            } else {
                Text(draft.wholePackages
                    ? tripFormat("Enter a whole number from 1 up to %@.", draft.maximum)
                    : tripFormat("Enter an amount greater than zero, up to %@.", draft.maximum))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("tripPartialAmountGuidance")
            }
            Button(tripText("Save picked amount")) {
                savePart(draft, in: shop)
            }.buttonStyle(PrimaryAction()).accessibilityIdentifier("tripSavePart")
            .disabled(draft.selection == nil || reviewedRevision != shop.revisionID || submittingPart)
            Button(ledgerText("Cancel")) {
                editing = false
                editingPart = false
                amount = ""
                reviewedRevision = nil
            }.frame(minHeight: 44).accessibilityIdentifier("trip.cancelPartial")
        } else {
            Button {
                reviewedRevision = shop.revisionID
                editingPart = true
                editing = true
            } label: {
                ShopActionLabel(tripText("Pick part"), systemImage: "circle.lefthalf.filled")
            }.accessibilityIdentifier("tripPickPart")
        }
    }

    private func savePart(_ draft: PartialPickDraft, in shop: ShoppingLedger) {
        guard !submittingPart, !model.saving, !model.hasPendingSave, authorize(),
              let selection = draft.selection, let reviewedRevision, reviewedRevision == shop.revisionID else { return }
        submittingPart = true
        editing = false
        Task {
            let saved = await model.editShop(key: "trip-row-\(lineID)", shopID: shopID,
                authorize: { authorize() && model.shop?.id == shopID }) { current in
                guard current.revisionID == reviewedRevision, current.id == shopID,
                      !dinnerPantry.status(in: current, ledger: model).excludedFromBuying.contains(lineID)
                else { throw LedgerError.stalePreview }
                switch selection {
                case let .amount(value):
                    try current.pickPart(lineID: lineID, amount: value, expectedRevision: reviewedRevision)
                case let .packages(value):
                    try current.pickPackages(lineID: lineID, packages: value, expectedRevision: reviewedRevision)
                }
            }
            if saved { finish() } else { submittingPart = false }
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
                authorize: { authorize() && model.shop?.id == shopID }, { current in
                    guard current.revisionID == shop.revisionID,
                          !dinnerPantry.status(in: current, ledger: model).excludedFromBuying.contains(lineID)
                    else { throw LedgerError.stalePreview }
                    try edit(&current)
                }) { finish() }
        }
    }

    private func finish() {
        editingPart = false
        onSaved(lineID)
        dismiss()
    }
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
             reviewedRevision: UUID, stop: ShoppingStop, preferThisStore: Bool = true) throws -> UUID {
        guard shop.revisionID == reviewedRevision, shop.currentStop == stop else { throw LedgerError.stalePreview }
        var updated = shop
        let id: UUID
        switch self {
        case .needed: id = try updated.addManualLine(name: name, quantity: quantity)
        case .picked: id = try updated.addInStoreFind(name: name, quantity: quantity, expectedRevision: reviewedRevision)
        }
        if preferThisStore && !stop.name.isEmpty {
            try updated.setPreferredStores([stop.name], lineID: id, expectedRevision: updated.revisionID)
        }
        shop = updated
        return id
    }
}

struct StoreSearchScope: View {
    let shop: ShoppingLedger
    var preferThisStore = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tripFormat("Shopping list · %@", shop.title)).fontWeight(.semibold).foregroundStyle(Theme.ink)
            if preferThisStore && !shop.currentStop.name.isEmpty {
                Text(shopFormat("Preferred store · %@", shop.currentStop.name))
            } else {
                Text(tripFormat("Store · %@", shop.currentStop.name.isEmpty ? tripText("No store named") : shop.currentStop.name))
            }
        }
        .font(.subheadline).foregroundStyle(Theme.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("inStoreSearch.scope")
    }
}

struct TripFindEntry: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let searchIntent: StoreSearchAddIntent?
    let onSaved: (UUID) -> Void
    @State private var intent: StoreSearchAddIntent
    @State private var name: String
    @State private var amount = ""
    @State private var reviewedRevision: UUID
    @State private var reviewedStop: ShoppingStop
    @State private var reviewedWorkspace: UUID?
    @State private var submittedID: UUID?
    @State private var matchedName = ""
    @State private var matches: [ShoppingSearchResult] = []
    @State private var reviewingAll = false
    @State private var separateConfirmed = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var unit: UnitOfMeasure = .count
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    private enum Field: Hashable { case name, amount }
    @FocusState private var field: Field?

    init(model: LedgerModel, shop: ShoppingLedger, searchIntent: StoreSearchAddIntent? = nil,
         prefill: String = "", onSaved: @escaping (UUID) -> Void) {
        self.model = model
        self.shop = shop
        self.searchIntent = searchIntent
        self.onSaved = onSaved
        _intent = State(initialValue: searchIntent ?? .picked)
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

    private var isCurrent: Bool {
        currentScope && model.shop?.revisionID == reviewedRevision && shop.revisionID == reviewedRevision
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && matchedName == trimmedName && (matches.isEmpty || separateConfirmed)
            && validAmount && isCurrent && !model.saving && !model.hasPendingSave
    }

    var body: some View {
        let amountTitle = tripText(intent == .needed ? "Amount needed (optional)" : "Amount picked (optional)")
        let title = searchIntent?.title ?? quickGroceryText("Add a grocery")
        WorkingForm {
            Section {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(title)
                        .marketJournalTitle(.title2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("tripFindHeading")
                }
                if !dynamicTypeSize.isAccessibilitySize { StoreSearchScope(shop: shop, preferThisStore: searchIntent != nil) }
                WorkingField(tripText("Grocery name"), onTitleTap: { field = .name }) {
                    TextField(tripText("Grocery name"), text: $name, prompt: Text(verbatim: ""))
                        .textFieldStyle(WorkingInputStyle()).focused($field, equals: .name)
                        .submitLabel(.next).onSubmit { field = .amount }
                        .accessibilityIdentifier("tripFindName")
                }
                if searchIntent == nil { intentChoices }
                WorkingField(amountTitle, onTitleTap: { field = .amount }) {
                    TextField(amountTitle, text: $amount, prompt: Text(verbatim: ""))
                        .textFieldStyle(WorkingInputStyle())
                        .keyboardType(.numbersAndPunctuation)
                        .focused($field, equals: .amount)
                        .accessibilityIdentifier("tripFindAmount")
                }
                if !validAmount {
                    Text(shopText("Enter a positive amount or leave it blank."))
                        .font(.footnote).foregroundStyle(Theme.warning)
                }
                Picker(tripText("Unit"), selection: $unit) {
                    ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.accessibilityIdentifier("tripFindUnit")
                if dynamicTypeSize.isAccessibilitySize { StoreSearchScope(shop: shop, preferThisStore: searchIntent != nil) }
            }
            .disabled(model.saving || model.hasPendingSave)
            if !matches.isEmpty && matchedName == trimmedName {
                Section(tripText("Already on this list")) {
                    ForEach(matches.prefix(3), id: \.line.id) { match in
                        existingGrocery(match.line)
                    }
                    if matches.count > 3 {
                        let more = shopFormat("More matches · %lld", Int64(matches.count - 3))
                        DisclosureGroup(more, isExpanded: $reviewingAll) {
                            ForEach(matches.dropFirst(3), id: \.line.id) { match in
                                existingGrocery(match.line)
                            }
                        }.disclosureGroupStyle(LabeledFormDisclosureStyle(label: more, identifier: "tripFind.moreMatches"))
                    }
                    Toggle(tripText("Add as a separate grocery"), isOn: $separateConfirmed)
                        .toggleStyle(LabeledRowToggleStyle())
                        .disabled(model.saving || model.hasPendingSave)
                        .accessibilityIdentifier("inStoreSearch.confirmSeparate")
                }
            }
            if !isCurrent {
                Text(tripText("The list changed. Reopen this item to check the amount."))
                    .foregroundStyle(Theme.warning)
            }
            Button(intent.saveTitle) { save() }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier("tripFindSave")
                .disabled(!canSave)
            if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model, onRetried: finish) }
        }
        .navigationTitle(dynamicTypeSize.isAccessibilitySize ? "" : title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: trimmedName, initial: true) { _, label in
            // Check the whole list, including other stops. Keep the result
            // while editing amount or unit, with the reviewed revision pinned.
            separateConfirmed = false
            reviewingAll = false
            var results = label.isEmpty ? [] : shop.searchResults(label, department: {
                model.workspace.listLayout.department(for: $0, in: shop)
            })
            // A direct name match takes priority over mentions in notes and
            // departments when only the first few matches are visible.
            if results.count > 3, let exact = results.firstIndex(where: {
                $0.line.name.compare(label, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }), exact > 0 {
                results.swapAt(exact, 0)
            }
            matches = results
            matchedName = label
        }
        .keyboardDoneAction(visible: field != nil, title: ledgerText("Done"), identifier: "tripFindKeyboardDone") { field = nil }
    }

    private var intentChoices: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            ForEach(StoreSearchAddIntent.allCases, id: \.self) { option in
                let selected = option == intent
                Button {
                    if !selected {
                        separateConfirmed = false
                        intent = option
                    }
                } label: {
                    Label(option.title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(selected ? Theme.onSelection : Theme.ink)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(selected ? Theme.selection : Theme.surface, in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("tripFind.intent." + option.rawValue)
            }
        }
    }

    private func existingGrocery(_ line: ShoppingLine) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: line.name).font(.headline)
            if line.isHandled { Text(tripText("Handled on this list")) }
            else if line.isChecked { Text(shelfText("In your basket")) }
            else if let reason = shop.stopOutcomeLabel(for: line) { Text(reason) }
            if line.hasPartialTripPick {
                let measure = TripMeasure(shop, line: line, packages: [])
                if let picked = shop.tripAmountLabel(line, measure: measure) { Text(verbatim: picked).monospacedDigit() }
            }
            if let stores = line.preferredStores, !stores.isEmpty {
                Text(verbatim: stores.formatted(.list(type: .or)))
            }
            if !line.notes.isEmpty { Text(verbatim: line.notes).foregroundStyle(Theme.secondary) }
        }
        .font(.subheadline).accessibilityElement(children: .combine)
    }

    private func save() {
        guard authorize(), canSave else { return }
        let label = trimmedName
        let choice = intent
        let preferThisStore = searchIntent != nil
        let quantity = (try? ListQuantityParser.numericAmount(amount)).map { Quantity(amount: $0, unit: unit, originalLiteral: amount) }
        Task {
            if await model.editShop(key: "trip-find-\(shop.id)", shopID: shop.id, authorize: { authorize() && currentScope }, { current in
                submittedID = try choice.add(name: label, quantity: quantity, to: &current, reviewedRevision: reviewedRevision,
                                             stop: reviewedStop, preferThisStore: preferThisStore)
            }) { finish() }
        }
    }

    private func finish() {
        guard currentScope, let submittedID, model.shop?.lines.contains(where: { $0.id == submittedID }) == true else { return }
        onSaved(submittedID)
        dismiss()
    }
}
