import SwiftUI
import CoreDomain

private extension ContributionSource {
    var journalMark: JournalSourceKind? {
        switch self {
        case .manual, .imported: .shoppingList
        case .meal, .protectedNeed: nil
        }
    }
}

private enum IngredientSheet: Identifiable {
    case line, contribution(UUID), link(UUID), protectedNeed, handle, trash, packs
    var id: String {
        switch self {
        case .line: return "line"
        case .contribution(let id): return "contribution-\(id)"
        case .link(let id): return "link-\(id)"
        case .protectedNeed: return "protected"
        case .handle: return "handle"
        case .trash: return "trash"
        case .packs: return "packs"
        }
    }
}

/// A shortcut to the same restoration as List history. A later edit or a list
/// switch retires the shortcut without discarding the item from Trash.
struct RemovedGrocery {
    private let workspace: UUID
    private let change: GroceryHistoryChange
    var key: String { change.key }
    var listID: UUID { change.sourceID }

    @MainActor init?(model: LedgerModel, lineID: UUID) {
        guard let workspace = model.sourceWorkspaceID, !model.isRecoveredCopy, let shop = model.shop,
              let line = shop.lines.first(where: { $0.id == lineID && $0.isTrashed }),
              !shop.contributions(forLineID: line.id).isEmpty else { return nil }
        self.workspace = workspace
        change = GroceryHistoryChange(shop: shop, line: line, workspaceRevision: model.revision)
    }

    @MainActor func item(in model: LedgerModel) -> ShoppingLine? {
        guard model.sourceWorkspaceID == workspace, model.revision == change.workspaceRevision,
              !model.isRecoveredCopy, let shop = model.shop, shop.id == change.sourceID,
              shop.revisionID == change.revision else { return nil }
        return shop.lines.first { $0.id == change.lineID && $0.isTrashed }
    }

    @MainActor func restore(in model: LedgerModel, authorize: @escaping @MainActor () -> Bool) async -> Bool {
        guard item(in: model) != nil, authorize() else { return false }
        return await change.save(in: model) { item(in: model) != nil && authorize() }
    }
}

struct RestoreGroceryButton: View {
    @ObservedObject var model: LedgerModel
    let removal: RemovedGrocery
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @AccessibilityFocusState private var focused: Bool

    private var source: ListCheckoutSource? {
        guard model.shop?.id == removal.listID, pickup.canEditHistory(of: model, list: removal.listID) else { return nil }
        return ListCheckoutSource.current(ledger: model, access: access, household: household, childPresented: child?.presented == true)
    }

    var body: some View {
        if let source, let shop = model.shop, let line = removal.item(in: model) {
            let title = ledgerFormat("Restore %@", line.name)
            let detail = GroceryHistoryStatus.restorePreview(for: line, in: shop)
            Button {
                Task {
                    _ = await removal.restore(in: model) {
                        scene == .active && UIApplication.shared.applicationState == .active && self.source == source
                    }
                }
            } label: {
                ShopActionLabel(title, detail: detail, systemImage: "arrow.uturn.backward")
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: detail))
            .accessibilityIdentifier("ledger.restoreRemoved")
            .accessibilityFocused($focused)
            .onAppear { if UIAccessibility.isVoiceOverRunning { focused = true } }
            .disabled(model.saving || model.hasPendingSave)
        }
    }
}

struct GroceryInTrash: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine

    var body: some View {
        let canRestore = !shop.contributions(forLineID: line.id).isEmpty
        let removal = model.shop?.id == shop.id ? RemovedGrocery(model: model, lineID: line.id) : nil
        ShopHeading(line.name,
                    detail: removal != nil ? ledgerText("Trash") : canRestore
                        ? shopText("In Trash. Restore this grocery from list history to edit it again.")
                        : shopText("In Trash. There are no remaining entries to restore."),
                    pose: .list)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ledger.inTrash")
        if let removal { RestoreGroceryButton(model: model, removal: removal) }
    }
}

struct LedgerIngredientView: View {
    @ObservedObject var model: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    let shopID: UUID
    let lineID: UUID
    @State private var sheet: IngredientSheet?
    // Presentation only: quantities and pack reviews always use the complete ledger.
    @State private var showProtectedNeeds = true
    private var shop: ShoppingLedger? { model.workspace.shops.first { $0.id == shopID } }
    private var line: ShoppingLine? { shop?.lines.first { $0.id == lineID } }
    private var detailTitle: String {
        shop?.contributions(forLineID: lineID).contains(where: { $0.source.isMeal }) == true
            ? ledgerText("Inspect ingredient") : tripText("Item details")
    }
    private enum Focus: Hashable { case status, sources }
    @AccessibilityFocusState private var focus: Focus?
    var body: some View {
        ScrollViewReader { reader in
            content(reader)
                .discardReminders(model: model, shopID: shopID)
        }
    }

    private func content(_ reader: ScrollViewProxy) -> some View {
        JournalList {
            if let shop, let line, line.isTrashed {
                GroceryInTrash(model: model, shop: shop, line: line)
            } else if let shop, let line {
                let contributions = shop.contributions(forLineID: lineID)
                let typedItemBatches = shop.typedItemBatchIDs
                let primaryQuantitySource = shop.ordinaryQuantitySource(for: line, contributions: contributions,
                                                                   typedItemBatches: shop.directEntryBatchIDs)
                // Use the same single-item distinction as the source label. Imported
                // list rows keep their original wording beside the source quantity.
                let originalName: String? = primaryQuantitySource.flatMap { source in
                    if case .imported(let batchID) = source.source, !typedItemBatches.contains(batchID) { return nil }
                    guard source.originalText != line.name, QuickGrocery.plainName(source.originalText) != nil else { return nil }
                    return source.originalText
                }
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: line.name).marketJournalTitle(.title2)
                        if let originalName {
                            let caption = Text(ledgerText("Original wording")).foregroundStyle(Theme.secondary)
                            let value = Text(verbatim: originalName).fontWeight(.semibold)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) {
                                    caption
                                    Text(verbatim: "·").accessibilityHidden(true)
                                    value
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    caption
                                    value
                                }
                            }
                            .font(.subheadline)
                        }
                        if let amount = shop.shoppingRowQuantity(for: line) {
                            Text(verbatim: amount).font(.headline).monospacedDigit()
                                .accessibilityIdentifier("ledgerIngredientTotal")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .shopPaper()
                    .listRowInsets(EdgeInsets())
                    GroceryDiscardReminder(line: line)
                    if contributions.count > 1 {
                        Button {
                            reader.scrollTo("ledger.sourceBreakdown", anchor: .top)
                            if UIAccessibility.isVoiceOverRunning { focus = .sources }
                        } label: {
                            ShopActionLabel(quickGroceryText("See where this amount comes from"), systemImage: "list.bullet.indent")
                        }
                        .accessibilityIdentifier("ledgerIngredientSources")
                    }
                    if let primaryQuantitySource {
                        Button { sheet = .contribution(primaryQuantitySource.id) } label: { editQuantityLabel }
                            .accessibilityLabel(shopText("Edit quantity"))
                            .accessibilityValue(shopText("For this amount only"))
                            .accessibilityIdentifier("ledgerEditQuantityAndNotes")
                            .disabled(model.saving || model.hasPendingSave)
                    }
                    Button { sheet = .line } label: {
                        ShopActionLabel(quickGroceryText("Edit name, notes and department"),
                                        detail: shopText("Shown on your shopping list"), systemImage: "square.and.pencil")
                    }
                    .accessibilityLabel(quickGroceryText("Edit name, notes and department"))
                    .accessibilityValue(shopText("Shown on your shopping list"))
                    .accessibilityIdentifier("ledgerEditItemDetails")
                    .disabled(model.saving || model.hasPendingSave)
                    if !line.notes.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ledgerText("Visible notes")).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                            Text(verbatim: line.notes)
                        }
                    }
                    if let barcode = shop.importBatches.lazy.filter({ $0.undoneAt == nil })
                        .compactMap({ $0.preview.lines.first(where: { $0.proposedLineID == lineID })?.csvRecord?.barcode })
                        .first(where: { !$0.isEmpty }) {
                        LabeledContent(ledgerText("Barcode"), value: barcode)
                    }
                    let department = model.workspace.listLayout.department(for: line, in: shop)
                    if !department.isEmpty { LabeledContent(quickGroceryText("Department"), value: department) }

                }
                Section(tripText("For this trip")) {
                    if pickup.journeys.contains(where: { $0.id == shopID && ($0.basket?.current.lines.contains(where: { $0.id == lineID }) == true || $0.plannedNeeds.contains(where: { $0.orderLineID == lineID })) }) {
                        NavigationLink(pTr("Confirm pantry or freezer food")) {
                            PickupStockEntryView(model: pickup, title: line.name, shopID: shopID, ingredientID: lineID)
                        }
                    }
                    if !line.isTrashed && !line.isHandled {
                        if let workspaceID = model.sourceWorkspaceID,
                           let selection = currentSelection(shop: shop, workspaceID: workspaceID) {
                            if selection.isNoPurchase { Text(ledgerText("Use confirmed food at home · no purchase needed")) }
                            else if let offer = selection.selectedOffer {
                                Text(ledgerFormat("Reviewed pack choice: %@", offer.label))
                                if let basis = offer.confirmedConversion {
                                    Text(ComparisonConversion.readableText(for: basis))
                                }
                            }
                            if let stock = selection.request.confirmedAtHome { Text(ledgerFormat("Confirmed at home for this need: %@", ledgerQuantity(stock))) }
                            if !selection.isNoPurchase, let cost = selection.selectedResult.totalCost { Text(ledgerFormat("Item cost: %@", moneyText(cost))) }
                        } else if model.workspace.packSelections.contains(where: { $0.shopID == shopID && $0.lineID == lineID }) {
                            Text(ledgerText("Review the earlier pack choice again before changing this checkout."))
                        }
                        Button { sheet = .packs } label: {
                            ShopActionLabel(ledgerText("Choose whole packs for this item"), systemImage: "shippingbox")
                        }
                        .disabled(model.saving || model.hasPendingSave).accessibilityIdentifier("ledgerPackChoice")
                    }
                }
                if !model.isRecoveredCopy {
                    HomeItemCheckLink(item: line.name)
                    StapleProductLink(name: line.name)
                }
                PrivatePackagePhotoLink(model: model, shop: shop, line: line)
                NavigationLink(ledgerText("Staple for future pickups")) { StapleApprovalView(ledger: model, shop: shop, line: line) }
                TripItemSettingsLink(model: model, shop: shop, line: line)
                Section {
                    if contributions.contains(where: { $0.source.isProtected }) {
                        Toggle(ledgerText("Show protected needs"), isOn: $showProtectedNeeds)
                            .accessibilityIdentifier("ledgerShowProtectedNeeds")
                        if !showProtectedNeeds {
                            Text(ledgerText("Hidden protected needs still count toward the total and whole packs."))
                                .font(.footnote).foregroundStyle(Theme.secondary)
                        }
                    }
                    ForEach(contributions.filter { showProtectedNeeds || !$0.source.isProtected }, id: \.id) { contribution in
                        let source = ledgerSourceLabel(contribution, shop: shop, typedItemBatches: typedItemBatches)
                        VStack(alignment: .leading, spacing: 8) {
                            JournalSourceLabel(kind: contribution.source.journalMark, title: source).font(.headline)
                            Text(contribution.sourceQuantityLabel).monospacedDigit()
                            if originalName == nil {
                                Text(verbatim: contribution.originalText).font(.footnote).foregroundStyle(Theme.secondary)
                            }
                            if let pack = contribution.originalPack { LedgerPackLabelFacts(pack: pack) }
                            let displayedNote = ledgerEditableNote(contribution)
                            if !displayedNote.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(shopText("Notes for this amount")).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                                    Text(verbatim: displayedNote)
                                }
                            }
                            if !contribution.exclusions.isEmpty {
                                Text(ledgerFormat("Exclusions: %@", ledgerExclusionsText(contribution.exclusions)))
                            }
                            ForEach(shop.allocations.filter { $0.demandContributionID == contribution.id }, id: \.id) { link in
                                Text(ledgerFormat("Linked within existing quantity: %@", ledgerQuantity(link.quantity)))
                                    .font(.footnote)
                            }
                            if primaryQuantitySource?.id != contribution.id {
                                Button { sheet = .contribution(contribution.id) } label: { editQuantityLabel }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(quickGroceryFormat("Edit quantity and notes for %@", source))
                            }
                            if contribution.source.isMeal || contribution.source.isProtected {
                                Button { sheet = .link(contribution.id) } label: {
                                    ShopActionLabel(ledgerText("Link within an existing amount"), systemImage: "link")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(ledgerText("Link within an existing amount"))
                            }
                        }.padding(.vertical, 6).disabled(model.saving || model.hasPendingSave)
                    }
                } header: {
                    Text(ledgerText("Where this need came from"))
                        .accessibilityFocused($focus, equals: .sources)
                        .id("ledger.sourceBreakdown")
                }
                Section {
                    Button(ledgerText("Protect an amount for lunch or another need")) { sheet = .protectedNeed }
                    Button(ledgerText("Mark handled by someone")) { sheet = .handle }
                    if line.trashedAt == nil {
                        Button(ledgerText("Review removing this item"), role: .destructive) { sheet = .trash }
                    }
                }.disabled(model.saving || model.hasPendingSave)
                Section {
                    Text(ledgerText("Linking uses the amount already listed. Adding demand increases the list. A whole-pack choice keeps these ingredient needs and supplies the purchased amount at checkout review."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
            LedgerSaveStatus(model: model).accessibilityFocused($focus, equals: .status)
        }.scrollDismissesKeyboard(.interactively).navigationTitle(detailTitle)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $sheet) { destination in
                NavigationStack {
                    if let shop, let line {
                        switch destination {
                        case .line: LedgerLineEditor(model: model, shop: shop, line: line)
                        case .contribution(let id):
                            if let value = shop.contributions.first(where: { $0.id == id }) {
                                LedgerContributionEditor(model: model, shopID: shopID, contribution: value)
                            }
                        case .link(let id): LedgerLinkView(model: model, shop: shop, contributionID: id)
                        case .protectedNeed: LedgerProtectedNeedView(model: model, shop: shop, line: line)
                        case .handle: LedgerHandleView(model: model, shopID: shopID, lineID: lineID)
                        case .trash: LedgerTrashView(model: model, shop: shop, line: line, showsProtected: showProtectedNeeds)
                        case .packs: LedgerPackChoiceView(model: model, shopID: shopID, lineID: lineID)
                        }
                    }
                }
            }
            .onChange(of: model.error) { _, value in if value != nil { focus = .status } }
            .onChange(of: shopID) { _, _ in showProtectedNeeds = true }
            .onChange(of: lineID) { _, _ in showProtectedNeeds = true }
            .task {
                await pickup.load()
                if pickup.pantryIsActive { _ = await pickup.refreshPantryStock() }
            }
    }

    private var editQuantityLabel: some View {
        ShopActionLabel(shopText("Edit quantity"),
                        detail: shopText("For this amount only"), systemImage: "number")
    }

    private func currentSelection(shop: ShoppingLedger, workspaceID: UUID) -> LedgerPackSelection? {
        model.workspace.packSelections.reversed().first { selection in
            selection.shopID == shopID && selection.lineID == lineID &&
            pickup.isPackSelectionCurrent(selection, shop: shop, workspaceID: workspaceID,
                bindings: model.workspace.dinnerPlanning.portionBindings)
        }
    }

}

extension ShoppingLedger {
    /// Plain private list entry, including more than one line pasted into a typed field.
    var directEntryBatchIDs: Set<UUID> {
        Set(importBatches.lazy.filter {
            $0.undoneAt == nil && ($0.source == .typed || $0.source == .paste)
        }.map(\.id))
    }

    func ordinaryQuantitySource(for line: ShoppingLine,
                                contributions: [LedgerContribution], typedItemBatches: Set<UUID>) -> LedgerContribution? {
        guard !line.isTrashed, !line.isHandled, !line.isChecked, contributions.count == 1,
              line.tripPick == nil, line.packagePick == nil, let source = contributions.first, source.capture == nil,
              !allocations.contains(where: { $0.supplyContributionID == source.id || $0.demandContributionID == source.id })
        else { return nil }
        switch source.source {
        case .manual: return source
        case .imported(let batchID) where typedItemBatches.contains(batchID): return source
        default: return nil
        }
    }
}

/// The writing area keeps its ruled margin separate from the wrapping text.
/// The native field supplies the accessible title and keyboard behavior.
private struct GroceryNotePage: View {
    let title: String
    @Binding var text: String
    let focus: FocusState<String?>.Binding
    let identifier: String
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let active = focus.wrappedValue == "notes"
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "pencil.line").foregroundStyle(Theme.action)
                }
                Text(verbatim: title).marketJournalTitle(.headline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityRepresentation { EmptyView() }
            TextField(title, text: $text, prompt: Text(shopText("For example, extra ripe")).foregroundStyle(Theme.secondary),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(2...6)
                .focused(focus, equals: "notes")
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
            Rectangle().fill(Theme.action.opacity(0.24)).frame(height: 1)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        .shopPaper()
        .overlay {
            RoundedRectangle(cornerRadius: 23, style: .continuous)
                .strokeBorder(active ? Theme.focus : Theme.controlEdge, lineWidth: active || contrast == .increased ? 2 : 1)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { focus.wrappedValue = "notes" })
    }
}

struct LedgerLineEditor: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var notes: String
    @State private var aisle: String
    @State private var remember = false
    @State private var baseRevision: Int64
    @State private var workspaceID: UUID?
    @State private var originalDepartment: String
    @FocusState private var focusedField: String?
    private var hasEdits: Bool { name != line.name || notes != line.notes || aisle != originalDepartment || remember }
    init(model: LedgerModel, shop: ShoppingLedger, line: ShoppingLine) {
        self.model = model; self.shop = shop; self.line = line
        let department = model.workspace.listLayout.department(for: line, in: shop)
        _name = State(initialValue: line.name); _notes = State(initialValue: line.notes)
        _aisle = State(initialValue: department); _originalDepartment = State(initialValue: department)
        _baseRevision = State(initialValue: model.revision)
        _workspaceID = State(initialValue: model.sourceWorkspaceID)
    }
    private var renamingLinkedIngredient: Bool {
        guard name != line.name else { return false }
        let sources = Set(shop.contributions(forLineID: line.id).filter { $0.source.isMeal && $0.productName != name }.map(\.id))
        guard !sources.isEmpty else { return false }
        return shop.mealOccurrences.contains { meal in
            meal.recipeSteps?.contains { step in
                step.ingredientIndices.contains { index in
                    meal.ingredientContributionIDs.indices.contains(index) && sources.contains(meal.ingredientContributionIDs[index])
                }
            } == true
        }
    }

    var body: some View {
        WorkingForm {
            Section {
                WorkingField(ledgerText("Item name")) {
                    TextField(ledgerText("Item name"), text: $name, prompt: Text(verbatim: ""))
                        .textFieldStyle(WorkingInputStyle())
                        .focused($focusedField, equals: "name")
                        .submitLabel(.done).onSubmit { focusedField = nil }
                        .accessibilityIdentifier("ledgerEditItemName")
                }
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { focusedField = "name" })
                if renamingLinkedIngredient {
                    Text(shopText("Renaming this ingredient removes its links to recipe steps."))
                        .font(.footnote).foregroundStyle(Theme.warning)
                }
                GroceryNotePage(title: ledgerText("Visible notes"), text: $notes, focus: $focusedField,
                                identifier: "ledger.visibleNotes")
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 12, trailing: 10))
            } header: {
                Text(verbatim: shop.title).marketJournalTitle(.headline)
            } footer: {
                Text(shopText("The name and visible notes apply to the whole item."))
            }
            .disabled(model.saving || model.hasPendingSave)
            Section {
                WorkingField(quickGroceryText("Department"), onTitleTap: { focusedField = "department" }) {
                    TextField(quickGroceryText("Department"), text: $aisle, prompt: Text(verbatim: ""), axis: .vertical)
                        .textFieldStyle(WorkingInputStyle())
                        .focused($focusedField, equals: "department")
                }
                if !shop.currentStop.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Picker(ledgerText("Department assignment"), selection: $remember) {
                        Text(ledgerText("This row")).tag(false)
                        Text(ledgerText("Remember at this store")).tag(true)
                    }
                    if remember {
                        Text(verbatim: shop.currentStop.name).font(.footnote)
                    }
                }
            }.disabled(model.saving || model.hasPendingSave)
            GroceryEditStatus(model: model, hasEdits: hasEdits, onRetried: { dismiss() })
        }.scrollDismissesKeyboard(.interactively).workingSurface().navigationTitle(ledgerText("Edit item"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) } }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                GroceryEditorActions(showKeyboardAction: focusedField != nil, keyboardID: "ledgerEditItemDone",
                                     dismissKeyboard: { focusedField = nil }) {
                    Button(ledgerText("Save item"), action: save)
                        .buttonStyle(PrimaryAction(journal: true))
                        .disabled(!hasEdits || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.saving || model.hasPendingSave)
                }
            }
            .interactiveDismissDisabled(model.saving)
    }

    private func save() {
        focusedField = nil
        Task {
            let saved = await model.change(key: "line-\(line.id)", reviewedPantryBasis: nil, authorize: {
                workspaceID != nil && model.sourceWorkspaceID == workspaceID &&
                    model.revision == baseRevision && model.shop?.id == shop.id
            }) { workspace in
                guard model.revision == baseRevision, workspace.selectedShopID == shop.id,
                      let index = workspace.shops.firstIndex(where: { $0.id == shop.id }),
                      let source = workspace.shops[index].lines.first(where: { $0.id == line.id }) else { throw LedgerError.stalePreview }
                if name != source.name || notes != source.notes {
                    try workspace.shops[index].updateLine(lineID: line.id, name: name, notes: notes, aisle: source.aisle)
                }
                if remember || aisle != originalDepartment {
                    let current = workspace.shops[index]
                    guard let edited = current.lines.first(where: { $0.id == line.id }) else { throw LedgerError.stalePreview }
                    try workspace.listLayout.setDepartment(aisle, for: edited, in: current, remember: remember)
                }
            }
            if saved { dismiss() }
        }
    }
}

private struct GroceryEditorActions<Action: View>: View {
    let showKeyboardAction: Bool
    let keyboardID: String
    let dismissKeyboard: () -> Void
    @ViewBuilder let action: () -> Action
    @State private var softwareKeyboardVisible = false

    private var closingKeyboard: Bool { softwareKeyboardVisible && !showKeyboardAction }

    var body: some View {
        HStack(spacing: 12) {
            if showKeyboardAction || closingKeyboard {
                Button(action: dismissKeyboard) {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel(quickGroceryText("Dismiss keyboard"))
                .accessibilityIdentifier(keyboardID)
                // Reserve the exact scaled label width so Save stays still during dismissal.
                .disabled(closingKeyboard)
                .opacity(closingKeyboard ? 0 : 1)
                .accessibilityHidden(closingKeyboard)
                .allowsHitTesting(!closingKeyboard)
            }
            action()
        }
        .padding(.horizontal)
        .padding(.vertical, 4)
        .background(.bar)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if showKeyboardAction { softwareKeyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            softwareKeyboardVisible = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            softwareKeyboardVisible = false
        }
        .task(id: closingKeyboard) {
            // Interrupted interactive dismissal can omit the final hide event.
            guard closingKeyboard else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !Task.isCancelled, closingKeyboard else { return }
            softwareKeyboardVisible = false
        }
    }
}

private struct GroceryEditStatus: View {
    @ObservedObject var model: LedgerModel
    let hasEdits: Bool
    let onRetried: () -> Void

    var body: some View {
        if model.saving || model.hasPendingSave || model.error != nil {
            LedgerSaveStatus(model: model, showsLastSave: false, onRetried: onRetried)
        } else if hasEdits {
            Text(quickGroceryText("Unsaved edits")).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("ledgerUnsavedItem")
        }
    }
}

enum GroceryEntryUnit: Hashable {
    case measure(UnitOfMeasure)
    case package(GroceryPackageCount.Kind)

    init(_ contribution: LedgerContribution) {
        if let packages = contribution.reviewedPackages { self = .package(packages.kind) }
        else { self = .measure(contribution.quantity?.unit ?? .count) }
    }

    var displayName: String {
        switch self {
        case .measure(let measure): measure.displayName
        case .package(let kind): kind.label()
        }
    }

    var invalidAmountMessage: String {
        switch self {
        case .package: quickGroceryText("Enter a positive whole number of packages, or leave the quantity blank.")
        case .measure: ledgerText("Enter a nonnegative amount with up to six decimal places, or leave it unknown.")
        }
    }

    @MainActor func parse(_ text: String) throws -> (quantity: Quantity?, packages: GroceryPackageCount?) {
        switch self {
        case .package(let kind):
            guard let count = try LedgerEntry.rational(text) else { return (nil, nil) }
            guard count.denominator == 1, count > .zero else { throw EntryError.invalidNumber }
            return (nil, GroceryPackageCount(count: count.numerator, kind: kind))
        case .measure(let measure):
            return (try LedgerEntry.quantity(text, measure), nil)
        }
    }
}

struct GroceryUnitPicker: View {
    @Binding var unit: GroceryEntryUnit
    let allowsPackages: Bool

    var body: some View {
        Picker(ledgerText("Unit"), selection: $unit) {
            Text(UnitOfMeasure.count.displayName).tag(GroceryEntryUnit.measure(.count))
            if allowsPackages {
                ForEach(GroceryPackageCount.Kind.allCases, id: \.self) { kind in
                    Text(kind.label()).tag(GroceryEntryUnit.package(kind))
                }
            }
            ForEach(UnitOfMeasure.allCases.filter { $0 != .count }, id: \.self) { unit in
                Text(unit.displayName).tag(GroceryEntryUnit.measure(unit))
            }
        }
        .accessibilityValue(Text(verbatim: unit.displayName))
    }
}

private extension LedgerContribution {
    var editableAmount: String {
        if let packages = reviewedPackages { return String(packages.count) }
        return quantity.map { ledgerAmountInput($0.amount) } ?? ""
    }
}

/// A grocery entered directly can go to recoverable Trash. Removing an actual
/// recipe or allocation source has different consequences and stays explicit.
enum GroceryEntryRemoval: Equatable {
    case trash(String), removeLastSource(String), removeSource

    init(source: LedgerContribution, in shop: ShoppingLedger) {
        let entries = shop.contributions(forLineID: source.lineID)
        guard entries.count == 1, entries.first?.id == source.id,
              let line = shop.lines.first(where: { $0.id == source.lineID }) else {
            self = .removeSource
            return
        }
        // A picked or checked grocery may no longer qualify for a quick edit.
        // Its last manual or imported source must still be retained for Restore.
        if source.source.canSupplyExistingQuantity {
            self = .trash(line.name)
        } else {
            self = .removeLastSource(line.name)
        }
    }

    var name: String? {
        switch self {
        case .trash(let name), .removeLastSource(let name): name
        case .removeSource: nil
        }
    }

    var consequence: String {
        switch self {
        case .trash: shopText("This moves the item to Trash. You can restore it with its quantity and notes.")
        case .removeLastSource: shopText("Removing the only entry also removes this item. You won’t be able to restore it from Trash.")
        case .removeSource: ledgerText("Other sources remain saved. Needs linked to this quantity may require another source.")
        }
    }

    var confirmTitle: String {
        if case .trash = self { return ledgerText("Move item to Trash") }
        return shopText("Remove entry")
    }

    func apply(source: LedgerContribution, to shop: inout ShoppingLedger) throws {
        guard shop.lines.contains(where: { $0.id == source.lineID && !$0.isTrashed }),
              shop.contributions(forLineID: source.lineID).contains(source),
              self == Self(source: source, in: shop) else { throw LedgerError.stalePreview }
        if case .trash = self {
            try shop.trash(lineID: source.lineID)
        } else {
            try shop.removeContribution(contributionID: source.id)
        }
    }
}

struct LedgerContributionEditor: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let contribution: LedgerContribution
    let authorize: (@MainActor () -> Bool)?
    let forCheckout: Bool
    private let onFinish: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var amount: String
    @State private var unit: GroceryEntryUnit
    @State private var notes: String
    @State private var validation: String?
    @State private var confirmingRemoval = false
    @State private var reviewedRevision: UUID?
    @State private var reviewedWorkspace: UUID?
    private var currentShop: ShoppingLedger? { model.shop.flatMap { $0.id == shopID ? $0 : nil } }
    private var sourceLabel: String? { currentShop.map { ledgerSourceLabel(contribution, shop: $0) } }

    private var removal: GroceryEntryRemoval? {
        currentShop.map { GroceryEntryRemoval(source: contribution, in: $0) }
    }
    @FocusState private var focusedField: String?
    private var hasEdits: Bool {
        amount != contribution.editableAmount || unit != GroceryEntryUnit(contribution) || notes != ledgerEditableNote(contribution)
    }

    init(model: LedgerModel, shopID: UUID, contribution: LedgerContribution,
         forCheckout: Bool = false, authorize: (@MainActor () -> Bool)? = nil, onFinish: (() -> Void)? = nil) {
        self.onFinish = onFinish
        self.forCheckout = forCheckout
        self.authorize = authorize
        self.model = model; self.shopID = shopID; self.contribution = contribution
        _reviewedRevision = State(initialValue: model.shop?.revisionID)
        _reviewedWorkspace = State(initialValue: model.sourceWorkspaceID)
        _amount = State(initialValue: contribution.editableAmount)
        _unit = State(initialValue: GroceryEntryUnit(contribution))
        _notes = State(initialValue: ledgerEditableNote(contribution))
    }
    var body: some View {
        WorkingForm {
            Section {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: contribution.productName)
                            .marketJournalTitle(.title2)
                            .accessibilityIdentifier("ledgerContributionName")
                        if forCheckout {
                            if let restrictions = currentShop?.listExclusions[contribution.lineID] {
                                Text(verbatim: restrictions).font(.subheadline.weight(.medium))
                            }
                            Text(shopText("Saving updates this grocery on your shopping list."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        } else if let sourceLabel {
                            Text(verbatim: sourceLabel + " · " + contribution.sourceQuantityLabel)
                                .font(.subheadline.weight(.medium)).monospacedDigit()
                        }
                        if contribution.originalText != contribution.productName {
                            Text(verbatim: ledgerFormat("Original wording: %@", contribution.originalText))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !typeSize.isAccessibilitySize { ShopPear(pose: .list, size: 68) }
                }
                LedgerAmountField(amount: $amount, amountFocus: ($focusedField, "amount"), amountLabel: forCheckout ? shopText("Amount to buy") : shoppingText("Quantity (optional)"))
                    .textFieldStyle(WorkingInputStyle())
                GroceryUnitPicker(unit: $unit, allowsPackages: !forCheckout && contribution.canEditPackageCount)
                    .accessibilityIdentifier("ledgerContributionUnit")
                if let validation { Text(validation).foregroundStyle(Theme.warning) }
                if !forCheckout {
                    GroceryNotePage(title: shopText("Notes for this amount"), text: $notes, focus: $focusedField,
                                    identifier: "ledgerContributionNotes")
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 10, bottom: 12, trailing: 10))
                }
            } footer: {
                if !forCheckout { Text(shopText("For notes that show on your list, edit the item instead.")) }
            }
            .disabled(model.saving || model.hasPendingSave)
            GroceryEditStatus(model: model, hasEdits: hasEdits, onRetried: { finish() })
            if !forCheckout, let removal {
                Button(removal.name == nil ? shopText("Remove only this entry") : shopText("Remove this item from the list"),
                       role: .destructive) { confirmingRemoval = true }
                    .foregroundStyle(Theme.error)
                    .disabled(model.saving || model.hasPendingSave)
            }
        }.scrollDismissesKeyboard(.interactively).workingSurface().navigationTitle(forCheckout ? quickGroceryText("Set amount") : quickGroceryText("Quantity and notes"))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if forCheckout { focusedField = "amount" } }
            .onChange(of: amount) { _, _ in validation = nil }
            .onChange(of: unit) { _, _ in validation = nil }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { finish() }.disabled(model.saving) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                GroceryEditorActions(showKeyboardAction: focusedField != nil, keyboardID: "ledgerContributionDone",
                                     dismissKeyboard: { focusedField = nil }) {
                    Button(forCheckout ? shopText("Update shopping list") : ledgerText("Save changes"), action: save)
                        .buttonStyle(PrimaryAction(journal: true))
                        .disabled(!hasEdits || model.saving || model.hasPendingSave ||
                                  (forCheckout && amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        .accessibilityIdentifier("ledgerSaveContributionChanges")
                }
            }
            .interactiveDismissDisabled(model.saving)
            .alert(removal?.name.map { shopFormat("Remove %@ from your shopping list?", $0) } ??
                shopText("Remove only this entry?"), isPresented: $confirmingRemoval) {
                if let removal {
                    Button(removal.confirmTitle, role: .destructive) {
                        Task {
                            if await model.editShop(key: "remove-source-\(contribution.id)", shopID: shopID, authorize: authorize, { current in
                                try checkReview(current)
                                try removal.apply(source: contribution, to: &current)
                            }) { finish() }
                        }
                    }
                }
                Button(ledgerText("Cancel"), role: .cancel) {}
            } message: {
                Text(verbatim: [sourceLabel, contribution.sourceQuantityLabel,
                    removal?.consequence]
                    .compactMap { $0 }.joined(separator: " · "))
            }
    }

    private func checkReview(_ current: ShoppingLedger) throws {
        guard let reviewedWorkspace, model.sourceWorkspaceID == reviewedWorkspace,
              model.shop?.id == shopID, current.revisionID == reviewedRevision,
              current.lines.contains(where: { $0.id == contribution.lineID && !$0.isTrashed }),
              current.contributions(forLineID: contribution.lineID).contains(contribution)
        else { throw LedgerError.stalePreview }
    }

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }

    private func save() {
        let quantity: Quantity?
        let packages: GroceryPackageCount?
        if amount == contribution.editableAmount && unit == GroceryEntryUnit(contribution) {
            (quantity, packages) = (contribution.quantity, contribution.reviewedPackages)
        } else {
            do { (quantity, packages) = try unit.parse(amount) }
            catch {
                validation = forCheckout ? shopText("Enter an amount greater than zero.") : unit.invalidAmountMessage
                focusedField = "amount"
                UIAccessibility.post(notification: .announcement, argument: validation)
                return
            }
        }
        if forCheckout && (quantity?.amount ?? .zero) <= .zero {
            validation = shopText("Enter an amount greater than zero.")
            focusedField = "amount"
            UIAccessibility.post(notification: .announcement, argument: validation)
            return
        }
        let savedNotes = notes == ledgerEditableNote(contribution) ? contribution.notes : notes
        focusedField = nil
        Task {
            let saved = await model.editShop(key: "contribution-\(contribution.id)", shopID: shopID, authorize: authorize) { current in
                try checkReview(current)
                try current.updateContribution(contributionID: contribution.id, quantity: quantity, notes: savedNotes, reviewedPackages: packages)
            }
            if saved { finish() }
        }
    }
}

struct LedgerQuantityFields: View {
    @Binding var amount: String
    @Binding var unit: UnitOfMeasure
    var amountFocus: (binding: FocusState<String?>.Binding, id: String)? = nil
    var amountLabel: String? = nil

    var body: some View {
        LedgerAmountField(amount: $amount, amountFocus: amountFocus, amountLabel: amountLabel)
        Picker(ledgerText("Unit"), selection: $unit) {
            ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
    }
}

private struct LedgerAmountField: View {
    @Binding var amount: String
    let amountFocus: (binding: FocusState<String?>.Binding, id: String)?
    let amountLabel: String?

    @ViewBuilder private var amountField: some View {
        let title = amountLabel ?? ledgerText("Amount, unknown if blank")
        let field = TextField(title, text: $amount, prompt: amountLabel == nil ? nil : Text(verbatim: "—"))
            .keyboardType(.numbersAndPunctuation)
        if let amountFocus { field.focused(amountFocus.binding, equals: amountFocus.id) }
        else { field }
    }

    var body: some View {
        if let amountLabel {
            let row = WorkingField(amountLabel) { amountField }
            if let amountFocus {
                row.dinnerInputRow(amountFocus.binding, field: amountFocus.id)
                    .id(amountFocus.id)
            } else {
                row
            }
        } else { amountField }
    }
}

private struct LedgerLinkView: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let contributionID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var supplyID: UUID?
    @State private var amount = ""
    @State private var unit: UnitOfMeasure = .count
    @State private var validation: String?
    @FocusState private var focus: String?
    var body: some View {
        WorkingForm {
            Section {
                if let source = shop.contributions.first(where: { $0.id == contributionID }) {
                    GroceryNameAndAmount(name: source.productName, amount: source.sourceQuantityLabel)
                }
                Text(ledgerText("Use part of an amount already listed. For example, linking six taco wraps within twelve listed wraps keeps twelve on the list."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Picker(ledgerText("Existing contribution"), selection: $supplyID) {
                    Text(ledgerText("Choose an existing amount")).tag(Optional<UUID>.none)
                    ForEach(shop.contributions.filter { $0.id != contributionID && $0.removedAt == nil && $0.source.canSupplyExistingQuantity }, id: \.id) { supply in
                        Text("\(supply.productName) · \(ledgerQuantity(supply.quantity))").tag(Optional(supply.id))
                    }
                }
                LedgerQuantityFields(amount: $amount, unit: $unit, amountFocus: ($focus, "amount"))
            }.disabled(model.saving || model.hasPendingSave)
            Button(ledgerText("Link within existing quantity")) {
                do {
                    guard let supplyID, let quantity = try LedgerEntry.quantity(amount, unit) else {
                        validation = ledgerText("Choose an existing amount and enter the quantity to link."); return
                    }
                    Task { if await model.editShop(key: "link-\(contributionID)", shopID: shop.id, { try $0.linkContribution(contributionID: contributionID, within: supplyID, quantity: quantity) }) { dismiss() } }
                } catch { validation = ledgerText("Enter a nonnegative amount with up to six decimal places, or leave it unknown.") }
            }.buttonStyle(PrimaryAction(journal: true)).disabled(model.saving || model.hasPendingSave)
            if let validation { Text(validation).foregroundStyle(Theme.warning) }
            LedgerSaveStatus(model: model, onRetried: { dismiss() })
        }.scrollDismissesKeyboard(.interactively).workingSurface().navigationTitle(ledgerText("Link existing quantity"))
            .keyboardDoneAction(visible: focus != nil, title: ledgerText("Done")) { focus = nil }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) } }
            .interactiveDismissDisabled(model.saving)
    }
}

private struct LedgerProtectedNeedView: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    @Environment(\.dismiss) private var dismiss
    @State private var purpose = ""
    @State private var amount = ""
    @State private var unit: UnitOfMeasure = .count
    @State private var supplyID: UUID?
    @State private var validation: String?
    @FocusState private var focus: String?
    var body: some View {
        WorkingForm {
            Section {
                GroceryNameAndAmount(name: line.name, amount: shop.shoppingRowQuantity(for: line))
                TextField(ledgerText("Who or what this is for"), text: $purpose, axis: .vertical)
                    .focused($focus, equals: "purpose")
                LedgerQuantityFields(amount: $amount, unit: $unit, amountFocus: ($focus, "amount"))
                Picker(ledgerText("How to reserve it"), selection: $supplyID) {
                    Text(ledgerText("Add a new amount")).tag(Optional<UUID>.none)
                    ForEach(shop.contributions(forLineID: line.id).filter { $0.source.canSupplyExistingQuantity }, id: \.id) { contribution in
                        Text(ledgerFormat("Within %@", ledgerQuantity(contribution.quantity))).tag(Optional(contribution.id))
                    }
                }.accessibilityIdentifier("ledgerProtectedReservation")
            }.disabled(model.saving || model.hasPendingSave)
            Button(ledgerText("Save protected need")) {
                do {
                    guard let quantity = try LedgerEntry.quantity(amount, unit), !purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        validation = ledgerText("Enter the protected quantity and who or what it is for."); return
                    }
                    Task { if await model.editShop(key: "protected-\(line.id)", shopID: shop.id, { _ = try $0.addProtectedNeed(name: line.name, quantity: quantity, purpose: purpose, within: supplyID) }) { dismiss() } }
                } catch { validation = ledgerText("Enter a nonnegative amount with up to six decimal places, or leave it unknown.") }
            }.buttonStyle(PrimaryAction(journal: true)).disabled(model.saving || model.hasPendingSave)
            if let validation { Text(validation).foregroundStyle(Theme.warning) }
            LedgerSaveStatus(model: model, onRetried: { dismiss() })
        }.scrollDismissesKeyboard(.interactively).workingSurface().navigationTitle(ledgerText("Protect a need"))
            .keyboardDoneAction(visible: focus != nil, title: ledgerText("Done")) { focus = nil }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) } }
            .interactiveDismissDisabled(model.saving)
    }
}

private struct LedgerHandleView: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let lineID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var who = ""
    @FocusState private var focused: Bool
    var body: some View {
        WorkingForm {
            if let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID }) {
                GroceryNameAndAmount(name: line.name, amount: shop.shoppingRowQuantity(for: line))
            }
            Text(ledgerText("Handling records who took care of this need. Checking only records list progress."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            TextField(ledgerText("Handled by"), text: $who).disabled(model.saving || model.hasPendingSave)
                .focused($focused)
                .accessibilityIdentifier("ledgerHandledBy")
            Button(ledgerText("Mark handled")) {
                Task { if await model.editShop(key: "handle-\(lineID)", shopID: shopID, { try $0.handle(lineID: lineID, by: who) }) { dismiss() } }
            }.buttonStyle(PrimaryAction(journal: true)).disabled(who.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.saving)
            LedgerSaveStatus(model: model, onRetried: { dismiss() })
        }.scrollDismissesKeyboard(.interactively).workingSurface().navigationTitle(ledgerText("Handle this need"))
            .keyboardDoneAction(visible: focused, title: ledgerText("Done")) { focused = false }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) } }
            .interactiveDismissDisabled(model.saving)
    }
}

private struct LedgerTrashView: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    let showsProtected: Bool
    @State private var reviewedRevision: UUID
    @State private var reviewedWorkspace: UUID?
    @Environment(\.dismiss) private var dismiss

    init(model: LedgerModel, shop: ShoppingLedger, line: ShoppingLine, showsProtected: Bool) {
        self.model = model
        self.shop = shop
        self.line = line
        self.showsProtected = showsProtected
        _reviewedRevision = State(initialValue: shop.revisionID)
        _reviewedWorkspace = State(initialValue: model.sourceWorkspaceID)
    }

    var body: some View {
        JournalList {
            if model.sourceWorkspaceID == reviewedWorkspace, reviewedWorkspace != nil,
               let live = model.shop, live.id == shop.id, live.revisionID == reviewedRevision {
                reviewSections
            } else if model.hasPendingSave || model.saving {
                LedgerSaveStatus(model: model, onRetried: { dismiss() })
            } else {
                Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
            }
        }.scrollDismissesKeyboard(.interactively).navigationTitle(ledgerText("Review item removal"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) } }
            .interactiveDismissDisabled(model.saving)
    }

    @ViewBuilder private var reviewSections: some View {
        Section {
            GroceryNameAndAmount(name: line.name, amount: shop.shoppingRowQuantity(for: line))
            Text(ledgerText("This item will leave the active list. Its sources remain saved, and you can restore it from Trash in its original position."))
        }
        Section(ledgerText("Active needs affected")) {
            let affected = shop.contributions(forLineID: line.id)
            if !showsProtected && affected.contains(where: { $0.source.isProtected }) {
                Text(ledgerText("Hidden protected needs still count toward the total and whole packs."))
            }
            ForEach(affected.filter { showsProtected || !$0.source.isProtected }, id: \.id) { need in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: ledgerSourceLabel(need, shop: shop)).font(.headline)
                    Text(verbatim: need.productName)
                    Text(verbatim: need.sourceQuantityLabel)
                    Text(ledgerText("This need will remain unresolved until you restore or replace the item."))
                }
            }
        }
        Section {
            Button(ledgerText("Move item to Trash"), role: .destructive) {
                Task {
                    if await model.editShop(key: "trash-\(line.id)", shopID: shop.id, { current in
                        guard let reviewedWorkspace, model.sourceWorkspaceID == reviewedWorkspace,
                              model.shop?.id == shop.id, current.revisionID == reviewedRevision
                        else { throw LedgerError.stalePreview }
                        try current.trash(lineID: line.id)
                    }) { dismiss() }
                }
            }.disabled(model.saving).frame(minHeight: 44)
            LedgerSaveStatus(model: model, onRetried: { dismiss() })
        }
    }
}
