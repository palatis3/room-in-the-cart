import SwiftUI
import CoreDomain

/// A quick add is stored as an import. Its own confirmation already offers Undo.
struct QuickGroceryReceiptBatch: PreferenceKey {
    static let defaultValue: UUID? = nil
    static func reduce(value: inout UUID?, nextValue: () -> UUID?) {
        value = nextValue() ?? value
    }
}

private enum LedgerHomeSheet: Hashable, Identifiable {
    case twoHomes(workspace: UUID, shop: UUID)
    case newShop, entry, facts, history(UUID), layout, printList, familyGuide, householdSettings
    case firstEmptyList(workspace: UUID), firstBatch(workspace: UUID)
    case inStore(UUID), shareItems(UUID), shoppingCSV(UUID), kits(UUID?), pastTrip(UUID), standing
    case stopReview(shop: UUID, stop: UUID, line: UUID)
    case renameShop(id: UUID, title: String)
    case editLine(workspace: UUID, shop: UUID, line: UUID)
    case editAmount(workspace: UUID, shop: UUID, line: UUID, source: UUID)
    var id: Self { self }
}

/// Quick typing and pasting are the normal case. Preserve contextual captions
/// for meal needs, protected amounts, captured groceries and merged sources.
private func needsGrocerySource(_ sources: [LedgerContribution], directBatches: Set<UUID>) -> Bool {
    guard sources.count == 1, let source = sources.first, source.capture == nil,
          case .imported(let batchID) = source.source else { return true }
    return !directBatches.contains(batchID)
}

/// Undo is immediate while this batch is the last list change. Any later edit
/// must be reviewed against the original workspace and list revisions.
struct GroceryImportUndo {
    let workspaceID: UUID
    let workspaceRevision: Int64
    let shopID: UUID
    let shopRevision: UUID
    let batchID: UUID
    let count: Int
    let grocerySummary: String
    let needsReview: Bool

    init?(batch: LedgerImportBatch, shop: ShoppingLedger, layout: LedgerListLayout,
          workspaceID: UUID, workspaceRevision: Int64) {
        let active = shop.remainingEntries(in: batch)
        guard !active.isEmpty, batch.preview.shopID == shop.id else { return nil }
        self.workspaceID = workspaceID
        self.workspaceRevision = workspaceRevision
        shopID = shop.id
        shopRevision = shop.revisionID
        batchID = batch.id
        count = active.count
        // A reminder or a list-only department doesn't change the priced
        // revision. Undo can still take the grocery and that work with it.
        let listLayout = layout.layout(for: shop)
        let affected = Set(shop.contributions.lazy.filter { active.contains($0.id) }.map(\.lineID))
        let groceries = shop.lines.filter { affected.contains($0.id) }
        // Use current names from the affected rows only. The original paste
        // can include skipped lines, old names or an entry already removed.
        let names = groceries.prefix(3).map { line -> String in
            let name = line.name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return name.count > 36 ? String(name.prefix(35)) + "…" : name
        }
        grocerySummary = groceries.count > names.count
            ? shopFormat("%@ · %lld more", names.joined(separator: ", "), Int64(groceries.count - names.count))
            : names.formatted(.list(type: .and))
        needsReview = shop.revision - 1 != batch.preview.baseRevision || groceries.contains { line in
            line.id == shop.mainTripReasonID || line.emptyJug != nil ||
                listLayout.rowDepartments?[line.id.uuidString.lowercased()] != nil || listLayout.hasListEstimate(for: line.id)
        }
    }

    var title: String {
        ledgerFormat(count == 1 ? "Undo last import · %lld entry" : "Undo last import · %lld entries", Int64(count))
    }

    func isCurrent(in shop: ShoppingLedger, workspaceID: UUID?, workspaceRevision: Int64) -> Bool {
        self.workspaceID == workspaceID && self.workspaceRevision == workspaceRevision &&
            shop.id == shopID && shop.revisionID == shopRevision
    }

    func apply(to shop: inout ShoppingLedger, workspaceID: UUID?, workspaceRevision: Int64) throws {
        guard isCurrent(in: shop, workspaceID: workspaceID, workspaceRevision: workspaceRevision)
        else { throw LedgerError.stalePreview }
        try shop.undoImport(batchID: batchID)
    }
}

/// Immutable list inputs shared by search, check feedback and save-state updates.
/// Pantry coverage is live, so it is part of the last visible result's key.
@MainActor final class GroceryListSnapshot {
    let shop: ShoppingLedger
    let locale = Locale.current
    private let layout: LedgerListLayout
    private var last: (search: String, excluded: Set<UUID>, groups: [LedgerListLayout.Group], count: Int)?
    lazy var checked = shop.recentlyChecked.filter { !$0.isHandled }
    lazy var subtotal = shop.pickedCartSubtotal
    lazy var quantities = shop.quantityInputsByLine()
    lazy var exclusions = shop.listExclusions
    lazy var packages = shop.itemPackages
    lazy var typedBatches = shop.directEntryBatchIDs
    lazy var departments = layout.departmentChoices(in: shop)

    init(shop: ShoppingLedger, layout: LedgerListLayout) {
        self.shop = shop
        self.layout = layout
    }

    func rows(search: String, excluding excluded: Set<UUID>) -> (groups: [LedgerListLayout.Group], count: Int) {
        if let last, last.search == search, last.excluded == excluded { return (last.groups, last.count) }
        let groups = layout.groups(shop: shop, search: search, excluding: excluded)
        let count = search.isEmpty ? groups.reduce(0) { $0 + $1.lines.count }
            : layout.outstandingCount(in: shop, excluding: excluded)
        last = (search, excluded, groups, count)
        return (groups, count)
    }
}

struct LedgerHomeView: View {
    @Environment(\.stapleProducts) private var staples
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let offersHouseholdSettings: Bool
    // Only the restored private Shop destination supplies a live checkout.
    // Recovered copies can have the same list IDs as the active workspace.
    private let openCheckout: ((ListCheckoutSource) -> Void)?
    var onShopSelected: ((UUID) -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var sheet: LedgerHomeSheet?
    @State private var showingShopPicker = false
    @State private var showingListOptions = false
    @State private var showingReuseOptions = false
    @Environment(\.cookingHandoffHousehold) private var handoffHousehold
    @State private var favoriteListID: UUID?
    @State private var stapleRecallShopID: UUID?
    private enum Focus: Hashable { case result, error, undo, empty, line(UUID), amount(UUID) }
    @State private var editedAmountID: UUID?
    @State private var recentRemoval: RemovedGrocery?
    private enum SearchAnchor { case empty }
    @State private var showingSearch = false
    @FocusState private var searchFocused: Bool
    @State private var submittedSearch = false
    @State private var quickReceiptBatch: UUID?
    @State private var undoReview: GroceryImportUndo?
    @State private var undoneImportID: UUID?
    @State private var addedLine: UUID?
    @State private var returnToLine: UUID?
    @State private var checkCue: GroceryCheckCue?
    @State private var checkCount = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @AccessibilityFocusState private var focus: Focus?

    init(model: LedgerModel, offersHouseholdSettings: Bool = false, openCheckout: ((ListCheckoutSource) -> Void)? = nil,
         onShopSelected: ((UUID) -> Void)? = nil) {
        self.model = model
        self.offersHouseholdSettings = offersHouseholdSettings
        self.openCheckout = openCheckout
        self.onShopSelected = onShopSelected
    }

    var body: some View {
        ledgerContent
            .discardReminders(model: model, shopID: model.shop?.id)
            .modifier(QuickGroceryKeyboardInset())
            .background(Theme.canvas)
            .toolbar {
                if offersHouseholdSettings, model.ready, !model.isRecoveredCopy,
                   dynamicTypeSize <= .xLarge, let shop = model.shop, shop.title == ledgerText("Shopping list") {
                    // The picker names the list. Give the navigation bar a separate job.
                    ToolbarItem(placement: .principal) {
                        Label(quickGroceryText("Private on this iPhone"), systemImage: "lock")
                            .labelStyle(.titleAndIcon).font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.secondary)
                    }
                }
                if model.ready, let shop = model.shop, dynamicTypeSize.isAccessibilitySize {
                    ToolbarItem(placement: .topBarTrailing) { searchButton }
                    ToolbarItem(placement: .topBarTrailing) { listOptions(shop) }
                }
                if model.ready, model.shop != nil, !model.search.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        importButton(compact: true)
                        reuseOptions(compact: true)
                    }
                }
            }
            .task { await model.open() }
            .navigationDestination(item: $favoriteListID) { shopID in
                if let handoffHousehold {
                    ShopFavoriteDinners(ledger: model, shopID: shopID, household: handoffHousehold)
                }
            }
            .navigationDestination(item: $stapleRecallShopID) { shopID in
                StapleRecallView(ledger: model, targetID: shopID)
            }
            .sheet(item: $sheet, onDismiss: {
                if let id = editedAmountID {
                    recentRemoval = RemovedGrocery(model: model, lineID: id)
                    if recentRemoval == nil, UIAccessibility.isVoiceOverRunning { focus = .amount(id) }
                }
                editedAmountID = nil
                if let addedLine {
                    returnToLine = addedLine
                    self.addedLine = nil
                }
            }) { destination in
                switch destination {
                case let .twoHomes(workspace, shop):
                    TwoHomeShoppingSheet(model: model, workspaceID: workspace, shopID: shop)
                case .shareItems(let id):
                    PrivateShoppingSheet(model: model) {
                        TripHandoffEntry(model: model, shopID: id)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(ledgerText("Close")) { sheet = nil }
                                        .accessibilityIdentifier("tripShare.close")
                                }
                            }
                    }
                case .shoppingCSV(let id):
                    PrivateShoppingSheet(model: model) { ShoppingCSVImportView(model: model, shopID: id) }
                case .inStore(let id):
                    PrivateShoppingSheet(model: model) {
                        InStoreShoppingView(model: model, shopID: id) { selected in
                            sheet = nil
                            onShopSelected?(selected)
                        }
                    }
                case .pastTrip(let id):
                    PrivateShoppingSheet(model: model) {
                        PreviousGroceryTrips(model: model, destinationID: id) { previous in
                            guard let saved = model.shop, saved.id == previous.id else { return }
                            let newIDs = Set(saved.lines.map(\.id)).subtracting(previous.lines.map(\.id))
                            revealAddedLine(in: saved, matching: newIDs)
                        }
                    }
                case .kits(let id):
                    PrivateShoppingSheet(model: model) { ShoppingKitsView(model: model, shopID: id) }
                case let .stopReview(shop, stop, line):
                    PrivateShoppingSheet(model: model) {
                        StopObservationReview(model: model, shopID: shop, stopID: stop, lineID: line) { sheet = nil }
                    }
                case .firstEmptyList(let workspace):
                    PrivateShoppingSheet(model: model) {
                        EmptyShoppingListForm(model: model, workspaceID: workspace, onShopSelected: onShopSelected)
                    }
                case .firstBatch(let workspace):
                    PrivateShoppingSheet(model: model) {
                        FirstListEntry(model: model, opensListAfterSave: true,
                                       authorizeEntry: { model.sourceWorkspaceID == workspace }) { id in
                            sheet = nil
                            onShopSelected?(id)
                        }
                    }
                case .layout, .history:
                    PrivateShoppingSheet(model: model) { existingSheet(destination) }
                case .standing:
                    PrivateShoppingSheet(model: model) { StandingListView(model: model) }
                default:
                    NavigationStack { existingSheet(destination) }
                }
            }
            .onChange(of: model.error) { _, error in if error != nil { focus = .error } }
            .environmentObject(model)
    }

    private var ledgerContent: some View {
        VStack(spacing: 0) {
            if let list = model.groceryList {
                let shop = list.shop
                let dinner = dinnerPantry.status(in: shop, ledger: model)
                let excluded = dinner.excludedFromBuying
                let (groups, outstanding) = list.rows(search: model.search, excluding: excluded)
                let count = groceryBuyingCount(outstanding, pending: dinner.pendingIDs.count)
                let checked = list.checked
                let subtotal = list.subtotal
                // Let long names and large text scroll instead of taking over the viewport.
                let inlineSummary = dynamicTypeSize.isAccessibilitySize || heightClass == .compact ||
                    (checked.first?.name.count ?? 0) > 60
                if dynamicTypeSize.isAccessibilitySize {
                    if searchExpanded {
                        searchField.padding(.horizontal)
                            .onAppear { if showingSearch { searchFocused = true } }
                    }
                } else { controls(shop, count: count, checked: checked.count, pending: !dinner.pendingIDs.isEmpty) }
                ScrollViewReader { reader in
                    // Let the rows grow with Dynamic Type while keeping the first grocery near the entry field.
                    JournalList(sectionSpacing: 8) {
                        if model.needsListSaveRecovery {
                            Section { LedgerSaveStatus(model: model).accessibilityFocused($focus, equals: .error) }
                        }
                        Section {
                            if dynamicTypeSize.isAccessibilitySize {
                                namedListHeading(shop, count: count)
                                    .buttonStyle(.borderless)
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Theme.canvas)
                            }
                            listEntry
                            tripActions(shop, remaining: outstanding)
                                .listRowInsets(dynamicTypeSize.isAccessibilitySize ? nil :
                                    EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Theme.canvas)
                            TripDepartureLink(model: model, shop: shop)
                            if inlineSummary, subtotal.picked > 0 {
                                basketSummary(shop, last: checked.first, subtotal: subtotal)
                                    .listRowBackground(Theme.selection)
                            }
                        }
                        if let recentRemoval, recentRemoval.item(in: model) != nil {
                            RestoreGroceryButton(model: model, removal: recentRemoval)
                                .id(recentRemoval.key)
                        }
                        grocerySections(in: list, groups: groups, dinner: dinner,
                                        hasExcludedLines: !excluded.isEmpty,
                                        hasCheckedItems: !checked.isEmpty)
                        if model.search.isEmpty {
                            // Undoing a whole import must not sit beside Undo for a single check.
                            Section { lastImportUndo(in: shop) }
                        }
                        if dynamicTypeSize.isAccessibilitySize {
                            Section {
                                if !checked.isEmpty { recentHistory(count: checked.count) }
                                if model.search.isEmpty { importButton(compact: false) }
                                reuseOptions()
                            }
                        }
                        Section {
                            factsSummary(shop)
                            if !model.isRecoveredCopy {
                                CouponFollowUpLink(model: model)
                                FlyerReviewLink(model: model, shop: shop, excluded: excluded)
                                HomeItemCheckLink(item: nil)
                            }
                            Button { sheet = .history(shop.id) } label: {
                                ShopActionLabel(ledgerText("Recently checked, Handled and Trash"), systemImage: "clock.arrow.circlepath")
                            }.accessibilityIdentifier("ledgerHistory")
                        }
                        if !model.needsListSaveRecovery {
                            Section { LedgerSaveStatus(model: model).accessibilityFocused($focus, equals: .result) }
                        }
                    }.listStyle(.plain)
                    .onChange(of: recentRemoval?.key) { _, key in
                        if let key { reader.scrollTo(key, anchor: .center) }
                    }
                    .onChange(of: undoneImportID) { _, batch in
                        guard let batch, model.search.isEmpty, scene == .active,
                              shop.importBatches.contains(where: { $0.id == batch && $0.undoneAt != nil })
                        else { return }
                        // Removing rows above Undo can leave the shopper several screens
                        // into pickup settings. Show the actual result of the change.
                        if let first = groups.first(where: { !$0.lines.isEmpty })?.lines.first {
                            reader.scrollTo(first.id, anchor: .center)
                            if UIAccessibility.isVoiceOverRunning { focus = .line(first.id) }
                        } else {
                            // Leave the entry field and the result of Undo together.
                            reader.scrollTo(SearchAnchor.empty, anchor: UnitPoint(x: 0.5, y: 0.85))
                            if UIAccessibility.isVoiceOverRunning { focus = .empty }
                        }
                    }
                    .onChange(of: submittedSearch) { _, _ in
                        guard !model.search.isEmpty else { return }
                        if let first = groups.first(where: { !$0.lines.isEmpty })?.lines.first {
                            reader.scrollTo(first.id, anchor: .top)
                        } else if let first = shop.search(model.search).first(where: { excluded.contains($0.id) }) {
                            reader.scrollTo(first.id, anchor: .top)
                        } else {
                            reader.scrollTo(SearchAnchor.empty, anchor: .top)
                        }
                    }
                    .onChange(of: returnToLine) { _, line in
                        guard let line else { return }
                        // A search or an aisle filter can change while a pick is
                        // saving. Only scroll to a row that is still displayed.
                        let visible = groups.lazy.flatMap(\.lines)
                        guard let target = visible.first(where: { $0.id == line })?.id ?? visible.first?.id else {
                            returnToLine = nil
                            focus = checked.isEmpty ? .empty : .undo
                            return
                        }
                        reader.scrollTo(target, anchor: .center)
                        Task { @MainActor in
                            await Task.yield()
                            guard returnToLine == line else { return }
                            focus = .line(target)
                            returnToLine = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .confirmationDialog(ledgerFormat("Reuse groceries for %@", privateListLabel(shop, among: model.workspace.shops)),
                                    isPresented: $showingReuseOptions, titleVisibility: .visible) {
                    reuseActions(shop)
                }
                if !inlineSummary, subtotal.picked > 0 {
                    basketSummary(shop, last: checked.first, subtotal: subtotal)
                        .padding(.horizontal).padding(.vertical, 6)
                        .background(Theme.selection)
                }
                // Bound the list to the tab's content area. Scrollable controls
                // can move completely above the translucent system tab bar.
                Theme.canvas.frame(height: 8)
                    .background(Theme.canvas.ignoresSafeArea(edges: .bottom))
                    .accessibilityHidden(true)
            } else if model.opening {
                ProgressView(ledgerText("Opening your pickups…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ShopHeading(ledgerText("Shopping list"), detail: quickGroceryText("Private on this iPhone"), pose: .list)
                        LedgerSaveStatus(model: model)
                        if model.ready, let workspace = model.sourceWorkspaceID {
                            LedgerQuickGroceryEntry(model: model)
                                .shopPaper()
                            Button { sheet = .firstBatch(workspace: workspace) } label: {
                                JournalActionLabel(ledgerText("Type or paste a list"), systemImage: "text.badge.plus")
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("ledgerImport")
                            .disabled(model.saving || model.hasPendingSave || model.hasPendingLedgerDeletion)
                            Button { sheet = .firstEmptyList(workspace: workspace) } label: {
                                ShopActionLabel(ledgerText("Create an empty list"), systemImage: "list.bullet.rectangle")
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("shop.createEmptyList")
                            .disabled(model.saving || model.hasPendingSave || model.hasPendingLedgerDeletion)
                            if !model.workspace.shoppingLists.kits.isEmpty {
                                Button { sheet = .kits(nil) } label: {
                                    ShopActionLabel(shoppingText("Shopping kits"), systemImage: "square.stack")
                                }.buttonStyle(.plain)
                            }
                            Button { sheet = .standing } label: {
                                ShopActionLabel(shoppingText("Standing list"), systemImage: "list.star")
                            }.buttonStyle(.plain)
                        } else {
                            Button(ledgerText("Try opening again")) { Task { await model.open() } }
                                .buttonStyle(PrimaryAction())
                        }
                    }.padding()
                }.frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func lastImportUndo(in shop: ShoppingLedger) -> some View {
        if let batch = shop.importBatches.last(where: { $0.undoneAt == nil }), batch.id != quickReceiptBatch,
           let workspaceID = model.sourceWorkspaceID,
           let request = GroceryImportUndo(batch: batch, shop: shop, layout: model.workspace.listLayout,
                                           workspaceID: workspaceID, workspaceRevision: model.revision) {
            Button(role: .destructive) {
                if request.needsReview { undoReview = request }
                else { undoImport(request) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: "arrow.uturn.backward").accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: request.title)
                        Text(verbatim: request.grocerySummary)
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }
                .font(.subheadline.weight(.medium)).foregroundStyle(Theme.error)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless).disabled(model.saving || model.hasPendingSave)
            .listRowInsets(dynamicTypeSize.isAccessibilitySize ? nil :
                EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowBackground(Theme.canvas)
            .listRowSeparator(.hidden)
            .accessibilityLabel(Text(verbatim: request.title))
            .accessibilityValue(Text(verbatim: request.grocerySummary))
            .accessibilityIdentifier("ledgerUndoImport")
            .alert(undoReview?.title ?? request.title, isPresented: Binding(
                get: { undoReview != nil }, set: { if !$0 { undoReview = nil } }
            ), presenting: undoReview) { pending in
                Button(shopText("Remove imported entries"), role: .destructive) { undoImport(pending) }
                Button(shopText("Keep entries"), role: .cancel) {}
            } message: { pending in
                let warning = shopText("The list has changed. Edits to these entries will be lost. Groceries with no entries left can’t be restored from Trash.")
                Text(verbatim: pending.grocerySummary + "\n\n" + warning)
            }
        }
    }

    private func undoImport(_ request: GroceryImportUndo) {
        Task {
            let saved = await model.editShop(key: "undo-\(request.batchID)", shopID: request.shopID) { current in
                guard model.workspace.selectedShopID == request.shopID else { throw LedgerError.stalePreview }
                try request.apply(to: &current, workspaceID: model.sourceWorkspaceID, workspaceRevision: model.revision)
            }
            guard saved else { focus = .error; return }
            if model.shop?.id == request.shopID, model.sourceWorkspaceID == request.workspaceID {
                undoneImportID = request.batchID
            }
        }
    }

    @ViewBuilder private func grocerySections(in list: GroceryListSnapshot, groups: [LedgerListLayout.Group],
                                            dinner: ShoppingDinnerPantry.Status, hasExcludedLines: Bool,
                                            hasCheckedItems: Bool) -> some View {
        let shop = list.shop
        let groceryRow = { (line: ShoppingLine) in
            row(line, list: list, groups: groups)
                .id(line.id)
        }
        if model.search.isEmpty {
            DinnerReservedPurchaseSection(shop: shop, excluding: dinner.excludedFromBuying)
        }
        DinnerPantryReviewSection(shopID: shop.id, reviews: dinner.pending,
            matching: model.search.isEmpty || dinner.pending.isEmpty ? nil : Set(shop.search(model.search).map(\.id)))
        if groups.allSatisfy({ $0.lines.isEmpty }) {
            Section(ledgerText("To buy")) {
                HStack(spacing: 12) {
                    if !dynamicTypeSize.isAccessibilitySize, !showsHeaderPear(shop) {
                        ShopPear(pose: !model.search.isEmpty ? .search : (hasCheckedItems ? .checked : .list), size: 56)
                    }
                    Text(model.search.isEmpty && (hasCheckedItems || hasExcludedLines) ? quickGroceryText("No active items.") :
                        ledgerText(model.search.isEmpty ? "Add your first grocery." : "No active items match your search."))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityFocused($focus, equals: .empty)
                }.id(SearchAnchor.empty)
            }
        } else {
            ForEach(groups) { group in
                Section(group.aisle.isEmpty ? ledgerText(model.workspace.listLayout.layout(for: shop).mode == .aisle ? "No aisle assigned" : "To buy") : group.aisle) {
                    ForEach(group.lines, content: groceryRow)
                }
            }
        }
        if !dinner.atHome.isEmpty {
            Section(dinnerText("Using food at home")) {
                DinnerCoveredGroceryGroups(shop: shop,
                    lines: shop.search(model.search).filter { dinner.atHome.contains($0.id) },
                    showReviewLinks: model.search.isEmpty)
            }
        }
        if !dinner.used.isEmpty {
            Section(dinnerText("Used for dinner")) {
                ForEach(shop.search(model.search).filter { dinner.used.contains($0.id) }) { line in
                    Label(line.name, systemImage: "fork.knife").id(line.id)
                }
            }
        }
    }

    @ViewBuilder private func existingSheet(_ destination: LedgerHomeSheet) -> some View {
        switch destination {
        case .inStore, .shareItems, .twoHomes, .shoppingCSV, .kits, .pastTrip, .standing, .stopReview, .firstEmptyList, .firstBatch: EmptyView()
        case .newShop: LedgerNewShopView(model: model, namingShoppingList: true, onShopSelected: onShopSelected)
        case let .renameShop(id, title):
            LedgerNewShopView(model: model, shopID: id, title: title, namingShoppingList: true)
        case let .editLine(workspaceID, shopID, lineID):
            if model.sourceWorkspaceID == workspaceID, let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID && !$0.isChecked && !$0.isTrashed && !$0.isHandled }) {
                LedgerLineEditor(model: model, shop: shop, line: line)
            } else {
                Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
            }
        case let .editAmount(workspace, shopID, lineID, sourceID):
            if model.sourceWorkspaceID == workspace, let shop = model.shop, shop.id == shopID,
               let line = shop.lines.first(where: { $0.id == lineID }),
               let source = shop.ordinaryQuantitySource(for: line, contributions: shop.contributions(forLineID: lineID),
                                                        typedItemBatches: shop.directEntryBatchIDs), source.id == sourceID {
                LedgerContributionEditor(model: model, shopID: shopID, contribution: source)
            } else {
                Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
            }
        case .entry:
            if let shop = model.shop {
                LedgerImportView(model: model, shopID: shop.id, onSaved: { shopID in
                    guard let saved = model.shop, saved.id == shopID, let batch = saved.importBatches.last,
                          batch.undoneAt == nil else { return }
                    let entries = Set(batch.contributionIDs)
                    let changed = Set(saved.contributions.lazy.filter { entries.contains($0.id) && $0.removedAt == nil }.map(\.lineID))
                    revealAddedLine(in: saved, matching: changed)
                })
            }
        case .facts:
            if let shop = model.shop { LedgerFactsView(model: model, shop: shop) }
        case .layout:
            if let shop = model.shop { LedgerLayoutEditor(model: model, shop: shop) }
        case .householdSettings:
            SettingsView(entry: .household)
        case .familyGuide:
            FamilyPermissionGuide { sheet = nil }
        case .printList:
            if let shop = model.shop { LargePrintList(shop: shop, layout: model.workspace.listLayout) }
        case .history(let shopID):
            LedgerHistoryView(model: model, shopID: shopID)
        }
    }

    private func namedListHeading(_ shop: ShoppingLedger, count: Text) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            shopPicker(shop)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    outstandingBadge(count).fixedSize()
                    Spacer(minLength: 0)
                    ShopPear(pose: headerPose(picked: !shop.inStorePickedLines.isEmpty), size: 42, acknowledgement: checkCount)
                }
                outstandingBadge(count)
            }
        }
    }

    private func outstandingBadge(_ count: Text) -> some View {
        count.font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(Theme.onSelection)
            .padding(.horizontal, 10).padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 2 : 6)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ledger.outstandingCount")
    }

    private func showsHeaderPear(_ shop: ShoppingLedger) -> Bool {
        dynamicTypeSize <= .large && heightClass != .compact && shop.title.count <= 18
    }

    private func headerPose(picked: Bool) -> ShopPear.Pose {
        model.search.isEmpty ? (picked ? .basket : .list) : .search
    }

    private func controls(_ shop: ShoppingLedger, count: Text, checked: Int, pending: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if showsHeaderPear(shop) {
                    ShopPear(pose: headerPose(picked: checked > 0), size: 44, acknowledgement: checkCount)
                }
                shopPicker(shop)
                Spacer(minLength: 0)
                if checked > 0 { recentHistory(count: checked) }
                listOptions(shop)
            }
            HStack(spacing: 12) {
                outstandingBadge(count)
                activeSearch(shortPrompt: pending || dynamicTypeSize >= .xLarge)
                    .frame(minWidth: 140)
            }
        }.padding(.horizontal).padding(.bottom, 6).background(Theme.canvas)
    }

    private func shopPicker(_ shop: ShoppingLedger) -> some View {
        let title = privateListLabel(shop, among: model.workspace.shops)
        return Button { showingShopPicker = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: title)
                    .font(Theme.editorialFont(dynamicTypeSize.isAccessibilitySize ? .headline : .title2))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.action)
                    .accessibilityHidden(true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title))
        .disabled(model.saving || model.hasPendingSave)
        .accessibilityIdentifier("ledgerShopPicker")
        .confirmationDialog(ledgerFormat("Current list: %@", title), isPresented: $showingShopPicker, titleVisibility: .visible) {
            ForEach(model.workspace.shops.filter { $0.id != shop.id }, id: \.id) { item in
                Button(privateListLabel(item, among: model.workspace.shops)) {
                    Task { await model.selectShop(item.id, onSelected: onShopSelected) }
                }
            }
            Button(ledgerText("Rename list")) { sheet = .renameShop(id: shop.id, title: shop.title) }
                .accessibilityIdentifier("ledgerRenameShop")
            Button(ledgerText("Create another list")) { sheet = .newShop }
                .accessibilityIdentifier("ledger.createAnotherList")
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
    }

    private func listOptions(_ shop: ShoppingLedger) -> some View {
        Button { showingListOptions = true } label: {
            Label(ledgerText("List options"), systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("ledgerListOptions")
        .confirmationDialog(ledgerText("List options"), isPresented: $showingListOptions, titleVisibility: .visible) {
            if dynamicTypeSize.isAccessibilitySize, !model.search.isEmpty {
                Button(ledgerText("Type or paste a list")) { sheet = .entry }
                    .disabled(model.saving || model.hasPendingSave)
                    .accessibilityIdentifier("ledgerImport")
            }
            Button(ledgerText("Import shopping CSV")) { sheet = .shoppingCSV(shop.id) }
                .accessibilityIdentifier("ledger.shoppingCSV")
            Button(tripText("Share selected items")) { sheet = .shareItems(shop.id) }
                .accessibilityIdentifier("tripShare.previewCopy")
            if !model.isRecoveredCopy, let workspace = model.sourceWorkspaceID {
                Button(twoHomeText("Shop for two homes")) {
                    sheet = .twoHomes(workspace: workspace, shop: shop.id)
                }.disabled(model.saving || model.hasPendingSave)
                    .accessibilityIdentifier("ledger.twoHomes")
            }
            if offersHouseholdSettings {
                Button(quickGroceryText("Household settings")) { sheet = .householdSettings }
                    .accessibilityIdentifier("ledger.householdSettings")
            }
            Button(GuardianCopy.text("Child permissions")) { sheet = .familyGuide }
            Button(ledgerText("List order and aisles")) { sheet = .layout }
            Button(ledgerText("List history")) { sheet = .history(shop.id) }
            Button(ledgerText("Pickup details")) { sheet = .facts }
                .disabled(model.saving || model.hasPendingSave)
            Button(ledgerText("Large-print list")) { sheet = .printList }
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
    }

    private func revealAddedLine(in shop: ShoppingLedger, matching ids: Set<UUID>) {
        let excluded = dinnerPantry.status(in: shop, ledger: model).excludedFromBuying
        let groups = model.workspace.listLayout.groups(shop: shop, search: model.search, excluding: excluded)
        addedLine = groups.lazy.flatMap(\.lines).first { ids.contains($0.id) }?.id
    }

    private var listEntry: some View {
        // Keep the field mounted across search changes. Its draft and keyboard
        // actions belong to this list even when the toolbar owns Paste and Reuse.
        let inline = model.search.isEmpty && !dynamicTypeSize.isAccessibilitySize
        let paste: (() -> Void)? = inline ? { sheet = .entry } : nil
        let reuse: (() -> Void)? = inline ? { showingReuseOptions = true } : nil
        return LedgerQuickGroceryEntry(model: model, compactList: true, openBatch: paste, onReuse: reuse)
            .onPreferenceChange(QuickGroceryReceiptBatch.self) { quickReceiptBatch = $0 }
            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 4, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(Theme.canvas)
    }

    private func reuseOptions(compact: Bool = false) -> some View {
        Button { showingReuseOptions = true } label: {
            if compact {
                Label(ledgerText("Reuse a list"), systemImage: "list.bullet.rectangle")
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            } else {
                smallActionLabel(ledgerText("Reuse a list"), systemImage: "list.bullet.rectangle")
            }
        }
        .disabled(model.saving || model.hasPendingSave)
        .accessibilityHint(ledgerText("Choose from saved kits, standing items or past trips."))
        .accessibilityIdentifier("ledger.reuseList")
    }

    @ViewBuilder private func reuseActions(_ shop: ShoppingLedger) -> some View {
        if model.workspace.shops.contains(where: { $0.id != shop.id }) {
            Button(shoppingText("Choose groceries from a previous trip")) { sheet = .pastTrip(shop.id) }
        }
        Button(shoppingText("Shopping kits")) { sheet = .kits(shop.id) }
        Button(shoppingText("Standing list")) { sheet = .standing }
        if let handoffHousehold, !model.isRecoveredCopy, !handoffHousehold.guardianChildOnly,
           handoffHousehold.projection?.grantId == nil, !model.workspace.dinnerFavorites.isEmpty {
            Button(favoriteText("Favorite dinners")) { favoriteListID = shop.id }
        }
        Button(ledgerText("Review prior staples")) { stapleRecallShopID = shop.id }
        Button(ledgerText("Cancel"), role: .cancel) {}
    }

    private var searchExpanded: Bool { showingSearch || !model.search.isEmpty }

    private var searchButton: some View {
        Button {
            if searchExpanded {
                searchFocused = false
                showingSearch = false
                model.search = ""
            } else {
                showingSearch = true
            }
        } label: {
            Label(ledgerText(searchExpanded ? "Close search" : "Search active items"),
                  systemImage: searchExpanded ? "xmark" : "magnifyingglass")
                .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityIdentifier("ledgerToggleSearch")
    }

    private var searchField: some View { activeSearch(shortPrompt: true) }

    private func activeSearch(shortPrompt: Bool) -> some View {
        let title = ledgerText("Search active items")
        let prompt = shortPrompt ? ledgerText("Search") : title
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.secondary).accessibilityHidden(true)
            TextField(title, text: $model.search, prompt: Text(prompt).foregroundStyle(Theme.secondary))
                .focused($searchFocused)
                .submitLabel(.search)
                .onSubmit { searchFocused = false; submittedSearch.toggle() }
                .textFieldStyle(.plain)
                .accessibilityLabel(title).accessibilityIdentifier("ledgerSearch")
            if !model.search.isEmpty {
                Button {
                    if dynamicTypeSize.isAccessibilitySize { showingSearch = true }
                    model.search = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(ledgerText("Clear search"))
                .accessibilityIdentifier("ledgerClearSearch")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .modifier(WorkingInputBorder(isFocused: searchFocused))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
    }

    private func smallActionLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func importButton(compact: Bool) -> some View {
        let title = ledgerText("Type or paste a list")
        return Button { sheet = .entry } label: {
            if compact {
                Label(title, systemImage: "text.badge.plus")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                smallActionLabel(dynamicTypeSize.isAccessibilitySize ? title : quickGroceryText("Paste a list"),
                                 systemImage: "text.badge.plus")
            }
        }
        .disabled(model.saving || model.hasPendingSave)
        .accessibilityLabel(title)
        .accessibilityHint(ledgerText("Review several groceries before adding them."))
        .accessibilityIdentifier("ledgerImport")
    }

    private func tripActions(_ shop: ShoppingLedger, remaining: Int) -> some View {
        let step = ShopPickingProgress(remaining: remaining, picked: shop.inStorePickedLines).nextStep
        let actions = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return actions {
            Button { sheet = .inStore(shop.id) } label: {
                HStack(spacing: 6) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: step == .basket ? "basket.fill" : "cart.fill").accessibilityHidden(true)
                    }
                    Text(verbatim: step?.title ?? shoppingText("Shop in store"))
                        .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(PrimaryAction())
            .accessibilityIdentifier("ledgerInStore")
            checkoutButton(shop)
        }
    }

    @ViewBuilder private func checkoutButton(_ shop: ShoppingLedger) -> some View {
        if let openCheckout, !model.isRecoveredCopy {
            ListCheckoutButton(ledger: model, shopID: shop.id, onReview: openCheckout)
        }
    }

    private func basketSummary(_ shop: ShoppingLedger, last: ShoppingLine?, subtotal: PickedCartSubtotal) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let last { checkedResult(last, shop: shop) }
            if subtotal.priced > 0 || last == nil {
                Text(verbatim: pickedSubtotalText(subtotal))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Theme.onSelection)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("ledger.priceCoverage")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
    }

    private func factsSummary(_ shop: ShoppingLedger) -> some View {
        Group {
            ListCostLink(model: model, shop: shop)
            pickupDetails(shop)
        }
    }

    private func pickupDetails(_ shop: ShoppingLedger) -> some View {
        Button { sheet = .facts } label: {
            VStack(alignment: .leading, spacing: 5) {
                Label(ledgerText("Pickup details"), systemImage: "slider.horizontal.3")
                    .font(.headline).foregroundStyle(Theme.action)
                Text(verbatim: shop.basis.branch.isEmpty ? ledgerText("Store not set") : shop.basis.branch)
                    .font(.body.weight(.medium)).foregroundStyle(Theme.ink)
                Text(shop.basis.mode.ledgerLabel + " · " + ledgerFormat("Currency: %@", shop.basis.currency.rawValue))
                if let date = shop.basis.slot { Text(ledgerDate(date, zone: shop.basis.timeZoneIdentifier)) }
                else { Text(ledgerText("Date not set")) }
                if let cap = shop.basis.cap {
                    Text("\(moneyText(cap)) · \(shop.basis.capScope.ledgerLabel)").monospacedDigit().foregroundStyle(Theme.ink)
                } else { Text(ledgerText("No spending cap entered")) }
            }
            .font(.subheadline).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("ledgerFacts")
            .disabled(model.saving || model.hasPendingSave)
    }

    private func recentHistory(count: Int) -> some View {
        Button { if let shop = model.shop { sheet = .history(shop.id) } } label: {
            HStack(spacing: 6) {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(ledgerText("Recently checked"))
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Image(systemName: "checkmark.circle.fill")
                }
                Text(count.formatted()).font(.subheadline.weight(.medium)).monospacedDigit()
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(ledgerText("Recently checked"))
        .accessibilityValue(count.formatted())
        .accessibilityIdentifier("ledgerRecentlyChecked")
    }

    private func checkedResult(_ line: ShoppingLine, shop: ShoppingLedger) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label(quickGroceryFormat("Checked %@", line.name), systemImage: "checkmark.circle.fill")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task {
                    guard await changeCheck(line, shop: shop, checked: false) else { focus = .error; return }
                    let visible = model.groceryList.map { list in
                        list.rows(search: model.search,
                                  excluding: dinnerPantry.status(in: list.shop, ledger: model).excludedFromBuying).groups
                    } ?? []
                    if visible.contains(where: { $0.lines.contains(where: { $0.id == line.id }) }) {
                        returnToLine = line.id
                    } else { focus = .result }
                }
            } label: { Text(quickGroceryText("Undo")).underline().frame(minWidth: 44, minHeight: 44) }
            .buttonStyle(.borderless).disabled(model.saving || model.hasPendingSave)
            .accessibilityLabel(quickGroceryFormat("Undo checking %@", line.name))
            .accessibilityIdentifier("ledgerUndoCheck")
            .accessibilityFocused($focus, equals: .undo)
        }.foregroundStyle(Theme.onSelection)
            .overlay { GroceryCheckInset(cue: checkCue, lineID: line.id) }
    }

    private func changeCheck(_ line: ShoppingLine, shop: ShoppingLedger, checked: Bool) async -> Bool {
        let saved = await model.changeGroceryCheck(line, in: shop, checked: checked)
        if saved {
            checkCue = checked && !reduceMotion && scene == .active ? GroceryCheckCue(lineID: line.id) : nil
            if checkCue != nil { checkCount += 1 }
        }
        return saved
    }

    private func row(_ line: ShoppingLine, list: GroceryListSnapshot, groups: [LedgerListLayout.Group]) -> some View {
        let shop = list.shop
        let exclusions = list.exclusions[line.id]
        let typedBatches = list.typedBatches
        let departmentChoices = list.departments
        let packages = list.packages[line.id] ?? []
        let measure = (try? list.quantities.quantity(for: line)).map { TripMeasure(need: $0, packages: packages) }
        let contributions = list.quantities.members[line.id] ?? []
        let source = shop.ordinaryQuantitySource(for: line, contributions: contributions, typedItemBatches: typedBatches)
        let quantity = shop.groceryRowAmount(line, measure: measure)
        let spokenAmount = shop.tripAmountLabel(line, measure: measure)
        let tripReason = shop.mainTripReasonID == line.id ? tripReminderText("Main reason for this trip") : ""
        let outcome = shop.stopOutcomeLabel(for: line)
        let review = shop.pickReviewLabel(for: line)
        let compact = dynamicTypeSize <= .xLarge
        let department = compact ? model.workspace.listLayout.department(for: line, in: shop) : ""
        let details = [outcome ?? "", spokenAmount ?? "", exclusions ?? "", line.notes, line.aisle, tripReason, model.isRecoveredCopy ? "" : (staples[line.name]?.spoken ?? "")].filter { !$0.isEmpty }.joined(separator: ", ")
        let editItem = {
            guard !model.saving, !model.hasPendingSave, model.shop?.id == shop.id,
                  let workspace = model.sourceWorkspaceID else { return }
            sheet = .editLine(workspace: workspace, shop: shop.id, line: line.id)
        }
        return HStack(alignment: .top, spacing: 6) {
            Button {
                if review != nil {
                    sheet = .stopReview(shop: shop.id, stop: shop.currentStop.id, line: line.id)
                    return
                }
                // Move focus in the order the shopper tapped, without repeating
                // the pantry check, search and aisle sort during this gesture.
                let visible = groups.flatMap { $0.lines.map(\.id) }
                let index = visible.firstIndex(of: line.id)
                let next = index.flatMap { index in
                    visible.dropFirst(index + 1).first ?? visible.prefix(index).last
                }
                Task {
                    guard await changeCheck(line, shop: shop, checked: true) else { focus = .error; return }
                    if UIAccessibility.isVoiceOverRunning, let next { returnToLine = next }
                    else if next == nil { focus = .undo }
                }
            } label: {
                ShoppingCheckSymbol(checked: false, reviewing: review != nil)
            }
            .buttonStyle(.borderless).disabled(model.saving || model.hasPendingSave)
            .accessibilityLabel(review ?? ledgerFormat("Check %@", line.name))
            .accessibilityValue([outcome, line.hasPartialTripPick ? spokenAmount : nil].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(review == nil ? ledgerText("Moves this item to Recently checked.") : tripText("Opens item details."))
            .accessibilityFocused($focus, equals: .line(line.id))
            .accessibilityIdentifier("ledgerCheck-\(line.id)")
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 4))
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    NavigationLink {
                        LedgerIngredientView(model: model, shopID: shop.id, lineID: line.id)
                            .onDisappear {
                                guard dynamicTypeSize.isAccessibilitySize, model.shop?.id == shop.id,
                                      model.shop?.lines.contains(where: {
                                          $0.id == line.id && !$0.isChecked && !$0.isTrashed && !$0.isHandled
                                      }) == true else { return }
                                returnToLine = line.id
                            }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            GroceryNameAndAmount(name: line.name, amount: source == nil || model.sourceWorkspaceID == nil ? quantity : nil)
                            if let outcome { Text(verbatim: outcome).foregroundStyle(Theme.secondary) }
                            TripRequestSummary(shop: shop, line: line)
                            if let exclusions { Text(verbatim: exclusions) }
                            if !model.isRecoveredCopy, let pin = staples[line.name] { StapleProductLabel(pin: pin) }
                            if !line.notes.isEmpty { Text(verbatim: line.notes).font(.subheadline) }
                            if !department.isEmpty {
                                // The adjacent picker announces the same value.
                                Text(verbatim: department).font(.footnote).foregroundStyle(Theme.secondary)
                                    .accessibilityHidden(true)
                            }
                        }.padding(.vertical, 4).fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .contentShape(Rectangle())
                    }.accessibilityLabel(ledgerFormat("Inspect %@", line.name))
                        .buttonStyle(.plain)
                        .accessibilityValue(Text(verbatim: details))
                        .accessibilityIdentifier("ledgerInspect-\(line.id)")
                        .accessibilityAction(named: Text(ledgerText("Edit item")), editItem)
                    if needsGrocerySource(contributions, directBatches: typedBatches) {
                        DinnerGrocerySourceCaption(shop: shop, line: line)
                            .foregroundStyle(Theme.secondary)
                    }
                    if !compact {
                        LedgerDepartmentPicker(model: model, shop: shop, line: line, labels: departmentChoices)
                    }
                }

                if let source, let workspace = model.sourceWorkspaceID {
                    GroceryAmountEditButton(amount: quantity, name: line.name, spokenAmount: spokenAmount) {
                        editedAmountID = line.id
                        sheet = .editAmount(workspace: workspace, shop: shop.id, line: line.id, source: source.id)
                    }
                    .accessibilityFocused($focus, equals: .amount(line.id))
                    .accessibilityIdentifier("ledgerEditAmount-\(line.id)")
                    .disabled(model.saving || model.hasPendingSave)
                }
                if compact {
                    LedgerDepartmentPicker(model: model, shop: shop, line: line, labels: departmentChoices, compact: true)
                        .frame(width: 44, height: 48)
                }
            }
        }
        .discardReminder(for: line)
        .listRowInsets(compact ? EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12) : nil)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 50 }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(action: editItem) {
                Label(ledgerText("Edit item"), systemImage: "pencil")
            }
            .tint(Theme.action)
            .disabled(model.saving || model.hasPendingSave)
            .accessibilityIdentifier("ledgerEditRow-\(line.id)")
        }
    }
}

/// Keep the symbol inside the check button at the largest text sizes. The
/// neighboring grocery name and the full touch target are independent of it.
private struct ShoppingCheckSymbol: View {
    let checked: Bool
    let reviewing: Bool
    @ScaledMetric(relativeTo: .title2) private var diameter: CGFloat = 22

    var body: some View {
        let size = min(diameter, 36)
        Image(systemName: reviewing ? "arrow.uturn.backward.circle" : (checked ? "checkmark.circle.fill" : "circle"))
            .resizable().scaledToFit()
            .foregroundStyle(checked ? Theme.action : Theme.controlEdge)
            .frame(width: size, height: size)
            .frame(width: 44, height: 48).contentShape(Rectangle())
    }
}

struct ListCheckoutSource: Equatable {
    let workspace: UUID
    let generation: UUID
    let owner: CapturePrivateIdentity
    let shopID: UUID

    @MainActor static func current(ledger: LedgerModel, access: WorkspaceAccess, household: HouseholdModel,
                                   childPresented: Bool) -> Self? {
        guard !ledger.isRecoveredCopy, ledger.firstListStore != nil, let workspace = ledger.sourceWorkspaceID,
              let shopID = ledger.workspace.selectedShopID, ledger.shop?.id == shopID,
              UIApplication.shared.isProtectedDataAvailable, !childPresented, !household.guardianChildOnly,
              household.projection?.grantId == nil,
              let owner = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Self(workspace: workspace, generation: access.generation, owner: owner, shopID: shopID)
    }
}

private struct ListCheckoutButton: View {
    @ObservedObject var ledger: LedgerModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var pickup: PickupModel
    let shopID: UUID
    let onReview: (ListCheckoutSource) -> Void
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    private var source: ListCheckoutSource? {
        guard canReviewPrivateCheckout(ledger: ledger, pickup: pickup), ledger.shop?.id == shopID else { return nil }
        return ListCheckoutSource.current(ledger: ledger, access: access, household: household, childPresented: child?.presented == true)
    }

    var body: some View {
        if let source {
            Button {
                guard scene == .active, UIApplication.shared.applicationState == .active,
                      self.source == source, pickup.canEditPrivateShoppingList(shopID),
                      !ledger.saving, !ledger.hasPendingSave else { return }
                onReview(source)
            } label: {
                Group {
                    if typeSize.isAccessibilitySize {
                        Text(tr("Review checkout"))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Theme.action)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.controlEdge) }
                    } else {
                        Label(tr("Review checkout"), systemImage: "list.clipboard")
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(ledger.saving || ledger.hasPendingSave || !pickup.canEditPrivateShoppingList(shopID))
            .accessibilityIdentifier("ledger.reviewCheckout")
        }
    }
}

private struct GroceryAmountEditButton: View {
    let amount: String?
    let name: String
    let spokenAmount: String?
    let edit: () -> Void

    var body: some View {
        Button(action: edit) {
            HStack(spacing: 6) {
                Text(verbatim: amount ?? quickGroceryText("Set amount"))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                Image(systemName: "pencil").font(.footnote.weight(.medium)).accessibilityHidden(true)
            }
            .foregroundStyle(Theme.action)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Theme.action.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .frame(minWidth: 48, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(quickGroceryText("Edit quantity and notes"))
        .accessibilityValue([name, spokenAmount].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Keep the shopping amount beside the name where space permits. An amount can be
/// absent on an ordinary typed grocery, or carry a meaningful unresolved state.
struct GroceryNameAndAmount: View {
    let name: String
    let amount: String?
    var opensDetails = false
    var checked = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: name).font(.headline).foregroundStyle(Theme.ink)
                    .strikethrough(checked, color: Theme.secondary)
                if opensDetails && !typeSize.isAccessibilitySize {
                    Image(systemName: "chevron.forward").font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondary).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let amount {
                Text(verbatim: amount).font(.body).monospacedDigit()
                    .foregroundStyle(Theme.ink)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
    }
}

struct ShopGroceryPreview: View {
    @Environment(\.stapleProducts) private var staples
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let dinner: ShoppingDinnerPantry.Status
    let activeRows: [ShoppingLine]
    let showsListLink: Bool
    let authorize: @MainActor () -> Bool
    let didCheck: @MainActor () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    private enum Destination: Hashable, Identifiable {
        case detail(UUID), amount(line: UUID, source: UUID), stopReview(stop: UUID, line: UUID)
        var id: Self { self }
    }
    @State private var destination: Destination?
    @State private var editedAmountID: UUID?
    @State private var recentRemoval: RemovedGrocery?
    @AccessibilityFocusState private var focusedAmountID: UUID?
    @Environment(\.scenePhase) private var scene
    @State private var retainedIDs: [UUID] = []
    @State private var measuredHeights: [UUID: CGFloat] = [:]
    @State private var retainedHeights: [UUID: CGFloat] = [:]

    private struct RowHeights: PreferenceKey {
        static let defaultValue: [UUID: CGFloat] = [:]
        static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
            value.merge(nextValue()) { _, latest in latest }
        }
    }

    init(model: LedgerModel, shop: ShoppingLedger, dinner: ShoppingDinnerPantry.Status, activeRows: [ShoppingLine],
         showsListLink: Bool, authorize: @escaping @MainActor () -> Bool, didCheck: @escaping @MainActor () -> Void) {
        self.model = model
        self.shop = shop
        self.dinner = dinner
        self.activeRows = activeRows
        self.showsListLink = showsListLink
        self.authorize = authorize
        self.didCheck = didCheck
    }

    private func releaseRows() {
        retainedIDs = []
        retainedHeights = [:]
    }

    private func previewRows(active: [ShoppingLine]) -> [ShoppingLine] {
        guard !retainedIDs.isEmpty else { return Array(active.prefix(4)) }
        // Keep only IDs in view state. Every name, amount and check comes from the current shop.
        let retained = retainedIDs.compactMap { id in
            shop.lines.first { $0.id == id && !$0.isTrashed && !$0.isHandled }
        }
        let ids = Set(retained.map(\.id))
        return retained + active.lazy.filter { !ids.contains($0.id) }.prefix(4 - retained.count)
    }

    var body: some View {
        let visible = previewRows(active: activeRows).filter { !dinner.excludedFromBuying.contains($0.id) }
        let packages = shop.itemPackages
        let typedItemBatches = shop.directEntryBatchIDs
        VStack(alignment: .leading, spacing: 0) {
            if model.needsListSaveRecovery {
                LedgerSaveStatus(model: model, showsLastSave: false)
            }
            if let recentRemoval, recentRemoval.item(in: model) != nil {
                RestoreGroceryButton(model: model, removal: recentRemoval)
                    .padding(.vertical, 6)
            }
            if !visible.isEmpty {
                Text(activeRows.isEmpty ? quickGroceryText("Recently checked groceries") : shopText("List preview"))
                    .marketJournalTitle(.title3)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(visible) { line in
                    let measure = TripMeasure(shop, line: line, packages: packages[line.id] ?? [])
                    let outcome = shop.stopOutcomeLabel(for: line)
                    let review = shop.pickReviewLabel(for: line)
                    if line.id != visible.first?.id { Divider().padding(.leading, 50) }
                    HStack(alignment: .top, spacing: 6) {
                        Button {
                            if review != nil {
                                destination = .stopReview(stop: shop.currentStop.id, line: line.id)
                                return
                            }
                            if retainedIDs.isEmpty {
                                retainedIDs = visible.map(\.id)
                                retainedHeights = measuredHeights
                            }
                            Task {
                                let saved = await model.changeGroceryCheck(line, in: shop, checked: !line.isChecked, authorize: authorize)
                                guard saved, !line.isChecked, authorize(), model.shop?.id == shop.id else { return }
                                didCheck()
                                if UIAccessibility.isVoiceOverRunning {
                                    UIAccessibility.post(notification: .announcement, argument: quickGroceryFormat("Checked %@", line.name))
                                }
                            }
                        } label: {
                            ShoppingCheckSymbol(checked: line.isChecked, reviewing: review != nil)
                        }.accessibilityLabel(review ?? (line.isChecked ? shoppingFormat("Uncheck %@", line.name) : ledgerFormat("Check %@", line.name)))
                            .accessibilityValue([outcome, line.hasPartialTripPick ? shop.tripAmountLabel(line, measure: measure) : nil].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityAddTraits(line.isChecked ? .isSelected : [])
                            .accessibilityIdentifier("shop.check-\(line.id)")
                        let amount = shop.groceryRowAmount(line, measure: measure)
                        let contributions = shop.contributions(forLineID: line.id)
                        let source = shop.ordinaryQuantitySource(for: line, contributions: contributions, typedItemBatches: typedItemBatches)
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                            : AnyLayout(HStackLayout(spacing: 4))
                        layout {
                            VStack(alignment: .leading, spacing: 0) {
                                Button { destination = .detail(line.id) } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        GroceryNameAndAmount(name: line.name, amount: source == nil ? amount : nil,
                                                             opensDetails: true, checked: line.isChecked)
                                        if !model.isRecoveredCopy, let pin = staples[line.name] { StapleProductLabel(pin: pin) }
                                        if !line.notes.isEmpty {
                                            Text(verbatim: line.notes).font(.subheadline).foregroundStyle(Theme.secondary)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        if line.hasPartialTripPick {
                                            let picked = line.packagePick?.packages.shoppingLabel ?? line.tripPick.map { pQuantity($0.amount) }
                                            if let picked {
                                                Text(verbatim: shelfFormat("Picked · %@", picked))
                                                    .font(.subheadline.weight(.medium)).monospacedDigit()
                                                    .foregroundStyle(Theme.secondary)
                                            }
                                        }
                                        if let outcome { Text(verbatim: outcome).foregroundStyle(Theme.secondary) }
                                    }.frame(minHeight: 48).contentShape(Rectangle())
                                }
                                .accessibilityLabel(ledgerFormat("Inspect %@", line.name))
                                .accessibilityValue([outcome, shop.tripAmountLabel(line, measure: measure), line.notes.isEmpty ? nil : line.notes, model.isRecoveredCopy ? nil : staples[line.name]?.spoken]
                                    .compactMap { $0 }.joined(separator: ", "))
                                .accessibilityIdentifier("shop.inspect-\(line.id)")
                                if needsGrocerySource(contributions, directBatches: typedItemBatches) {
                                    DinnerGrocerySourceCaption(shop: shop, line: line)
                                        .foregroundStyle(Theme.secondary)
                                }
                            }
                            if let source {
                                GroceryAmountEditButton(amount: amount, name: line.name, spokenAmount: shop.tripAmountLabel(line, measure: measure)) {
                                    editedAmountID = line.id
                                    destination = .amount(line: line.id, source: source.id)
                                }
                                .accessibilityFocused($focusedAmountID, equals: line.id)
                                .accessibilityIdentifier("shop.editAmount-\(line.id)")
                            }
                        }
                    }
                    .discardReminder(for: line)
                    .padding(.vertical, 3)
                    .frame(minHeight: retainedHeights[line.id], alignment: .top)
                    .background {
                        GeometryReader { geometry in
                            Color.clear.preference(key: RowHeights.self, value: [line.id: geometry.size.height])
                        }
                        .accessibilityHidden(true).allowsHitTesting(false)
                    }
                    .disabled(model.saving || model.hasPendingSave)
                }
            }
            .padding(.leading, 4).padding(.trailing, 10)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            if !showsListLink, activeRows.count > visible.count, !visible.isEmpty, retainedIDs.isEmpty {
                Text(quickGroceryFormat("Showing %lld of %lld to buy. Open the shopping list for the rest.",
                                        Int64(visible.count), Int64(activeRows.count)))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                    .accessibilityIdentifier("shop.previewCount")
            }
            if !activeRows.isEmpty, !visible.isEmpty, visible.allSatisfy(\.isChecked) {
                Button(quickGroceryText("Show next groceries"), action: releaseRows)
                    .frame(minHeight: 44).foregroundStyle(Theme.action)
            }
            if !dinner.pending.isEmpty {
                Text(dinnerText("Review before buying"))
                    .marketJournalTitle(.headline)
                    .padding(.top, 8)
                ForEach(dinner.pending) { review in
                    VStack(alignment: .leading) {
                        Text(verbatim: review.mealTitle).font(.headline)
                        Text(verbatim: review.lines.map(\.name).formatted(.list(type: .and)))
                        DinnerShoppingCheckLink(shopID: shop.id, occurrenceID: review.id, linkedProducts: true)
                    }
                }
            }
            if !dinner.atHome.isEmpty {
                DisclosureGroup(dinnerText("Using food at home")) {
                    ForEach(shop.lines.filter { dinner.atHome.contains($0.id) }) { line in
                        DinnerPurchaseLine(shop: shop, line: line).padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 6)
            }
            if showsListLink {
                RestorableShoppingListLink {
                    Label(activeRows.count > 4 ? quickGroceryFormat("View all %lld groceries", Int64(activeRows.count)) :
                            quickGroceryText("View shopping list"), systemImage: "list.bullet")
                        .frame(minHeight: 44)
                }
                .foregroundStyle(Theme.action)
            }
            if let last = shop.recentlyChecked.first(where: { !$0.isHandled }) {
                Button {
                    Task {
                        _ = await model.changeGroceryCheck(last, in: shop, checked: false, authorize: authorize)
                    }
                } label: {
                    Label(quickGroceryFormat("Undo checking %@", last.name), systemImage: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                        .background(Theme.action.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .contentShape(Rectangle())
                }.foregroundStyle(Theme.action)
                    .padding(.top, 6)
                    .disabled(model.saving || model.hasPendingSave)
                    .accessibilityIdentifier("shop.undoCheck")
            }
        }
        .buttonStyle(.plain)
        .onPreferenceChange(RowHeights.self) { measuredHeights = $0 }
        .onDisappear(perform: releaseRows)
        .onChange(of: scene) { _, phase in if phase == .background { releaseRows() } }
        .onChange(of: shop.importBatches.last?.id) { _, _ in releaseRows() }
        .onChange(of: typeSize) { _, _ in releaseRows() }
        .sheet(item: $destination, onDismiss: {
            if let id = editedAmountID, authorize() {
                recentRemoval = RemovedGrocery(model: model, lineID: id)
                if recentRemoval == nil, UIAccessibility.isVoiceOverRunning { focusedAmountID = id }
            }
            editedAmountID = nil
        }) { target in
            PrivateShoppingSheet(model: model) {
                if let current = model.shop, current.id == shop.id {
                    switch target {
                    case let .detail(id):
                        LedgerIngredientView(model: model, shopID: current.id, lineID: id)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button(ledgerText("Close")) { destination = nil }
                                }
                            }
                    case let .stopReview(stop, line):
                        StopObservationReview(model: model, shopID: current.id, stopID: stop, lineID: line) { destination = nil }
                    case let .amount(lineID, sourceID):
                        if let line = current.lines.first(where: { $0.id == lineID }),
                           let source = current.ordinaryQuantitySource(for: line, contributions: current.contributions(forLineID: lineID),
                                                                       typedItemBatches: current.directEntryBatchIDs), source.id == sourceID {
                            LedgerContributionEditor(model: model, shopID: current.id, contribution: source)
                        } else {
                            Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
                        }
                    }
                }
            }
        }
    }
}

struct LedgerSaveStatus: View {
    @ObservedObject var model: LedgerModel
    var showsLastSave = true
    var onRetried: (() -> Void)? = nil
    var expectedSaveKey: String? = nil
    private enum ResultFocus: Hashable { case failure, saved }
    @AccessibilityFocusState private var resultFocus: ResultFocus?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("ledgerError")
                    .accessibilityFocused($resultFocus, equals: .failure)
                    .onAppear { if expectedSaveKey != nil { resultFocus = .failure } }
            }
            if model.saving {
                ProgressView(ledgerText("Saving…"))
            } else if model.hasPendingSave {
                // Keep each recovery action independent inside Form and List rows.
                Button {
                    Task {
                        guard expectedSaveKey == nil || model.pendingSaveKey == expectedSaveKey else { return }
                        if await model.retrySave() { onRetried?() }
                    }
                } label: {
                    Text(ledgerText("Retry save")).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("ledgerRetrySave")
                Button(role: .destructive) {
                    Task {
                        guard expectedSaveKey == nil || model.pendingSaveKey == expectedSaveKey else { return }
                        await model.discardPendingSave()
                    }
                } label: {
                    Text(ledgerText("Discard unsaved change")).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
            } else if showsLastSave, let savedAt = model.savedAt {
                Label(ledgerText("Saved on this iPhone"), systemImage: "checkmark.circle")
                    .accessibilityFocused($resultFocus, equals: .saved)
                Text(savedAt.formatted(date: .complete, time: .shortened)).font(.footnote)
            } else if showsLastSave && model.ready { Text(ledgerText("Local to this iPhone")).font(.footnote) }
        }.fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.error) { _, error in if expectedSaveKey == nil && error != nil { resultFocus = .failure } }
            .onChange(of: model.saving) { _, saving in if showsLastSave && !saving && model.error == nil { resultFocus = .saved } }
    }
}

private struct EmptyShoppingListForm: View {
    @ObservedObject var model: LedgerModel
    let workspaceID: UUID
    let onShopSelected: ((UUID) -> Void)?
    @Environment(\.shoppingListAuthorization) private var authorized

    var body: some View {
        LedgerNewShopView(model: model, title: ledgerText("Shopping list"), namingShoppingList: true,
                          authorize: { authorized() && model.sourceWorkspaceID == workspaceID && model.shop == nil },
                          onShopSelected: onShopSelected)
    }
}

struct LedgerNewShopView: View {
    struct CurrencyList {
        let currency: Currency
        let cancel: () -> Void
        let submit: (String, Currency) -> Void
    }

    @ObservedObject var model: LedgerModel
    @Environment(\.dismiss) private var dismiss
    private let originalID: UUID?
    @State private var currency: Currency
    private let currencyList: CurrencyList?
    private let namingShoppingList: Bool
    private let dinnerPlanning: Bool
    private let originalTitle: String
    private let onShopSelected: ((UUID) -> Void)?
    private let proposeList: ((String, Currency) -> Void)?
    private let authorize: (@MainActor () -> Bool)?
    @FocusState private var editingName: Bool
    @State private var title: String
    @Environment(\.scenePhase) private var scene
    @State private var keyboardVisible = false
    @State private var pendingNameSave: NameSave?
    @State private var nameSaveTask: Task<Void, Never>?

    private struct NameSave {
        let id = UUID()
        let title: String
        let shopID: UUID?
        let workspaceID: UUID?
        let currency: Currency
        let authorize: (@MainActor () -> Bool)?
    }

    init(model: LedgerModel, shopID: UUID? = nil, title: String = "", namingShoppingList: Bool = false, dinnerPlanning: Bool = false,
         currencyList: CurrencyList? = nil, proposeList: ((String, Currency) -> Void)? = nil, authorize: (@MainActor () -> Bool)? = nil, onShopSelected: ((UUID) -> Void)? = nil) {
        self.model = model
        self.currencyList = currencyList
        _currency = State(initialValue: currencyList?.currency ?? .groceryDefault())
        self.namingShoppingList = namingShoppingList
        self.dinnerPlanning = dinnerPlanning
        self.onShopSelected = onShopSelected
        self.proposeList = proposeList
        self.authorize = authorize
        originalID = shopID
        originalTitle = title
        _title = State(initialValue: title)
    }

    private var createLabel: String {
        namingShoppingList ? dinnerText("Create shopping list") : ledgerText("Start pickup")
    }

    var body: some View {
        VStack(spacing: 0) {
            if editingName || pendingNameSave != nil {
                FocusedDoneBar(title: ledgerText("Done"), identifier: "ledger.shopName.done",
                               containerIdentifier: "ledger.shopName.keyboardBar") { editingName = false }
                    .disabled(pendingNameSave != nil)
            }
            nameForm
        }
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if editingName { keyboardVisible = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            keyboardVisible = false
            if let request = pendingNameSave { scheduleSave(request, waitingForHide: false) }
        }
        .onChange(of: editingName) { _, focused in
            if focused && pendingNameSave != nil { cancelPendingNameSave() }
        }
        .onChange(of: scene) { _, phase in
            if phase != .active { cancelPendingNameSave() }
        }
        .onDisappear { cancelPendingNameSave() }
    }

    private var nameForm: some View {
        WorkingForm {
            if dinnerPlanning {
                Section {
                    WorkingField(dinnerText("Shopping list name (required)")) {
                        TextField("", text: $title, prompt: Text(dinnerText("For example, Weekend groceries")).foregroundStyle(Theme.secondary))
                            .submitLabel(.done)
                            .onSubmit { editingName = false }
                            .textFieldStyle(WorkingInputStyle())
                            .focused($editingName).accessibilityIdentifier("ledgerShopName")
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { editingName = true })
                    .disabled(model.saving || model.hasPendingSave)
                } header: {
                    DinnerSectionTitle(dinnerText("Where should the groceries go?"), symbol: "basket")
                } footer: {
                    Text(dinnerText("You’ll choose the night and review ingredients next. The list stays even if you cancel the dinner."))
                        .foregroundStyle(Theme.secondary)
                }
            } else {
                WorkingField(namingShoppingList ? dinnerText("Shopping list name (required)") : ledgerText("Pickup name (required)")) {
                    TextField(namingShoppingList ? dinnerText("Shopping list name (required)") : ledgerText("Pickup name"), text: $title, prompt: Text(verbatim: "—"), axis: .vertical)
                        .focused($editingName).accessibilityIdentifier("ledgerShopName")
                }.contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { editingName = true })
                    .disabled(model.saving || model.hasPendingSave)
            }
            if let currencyList {
                Text(shelfFormat("List currency · %@", currencyList.currency.rawValue))
                    .accessibilityIdentifier("ledger.fixedCurrency")
                Text(ledgerText("After creating this list, choose Reuse a list to bring groceries from a previous trip. Set quantities and prices on the new list."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            } else if originalID == nil {
                if proposeList != nil {
                    Text(dinnerText("This list will be created when you confirm the dinner or groceries."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
                GroceryCurrencyPicker(selection: $currency)
                    .accessibilityIdentifier("ledgerShopCurrency")
                    .disabled(model.saving || model.hasPendingSave)
            }
            if model.needsListSaveRecovery {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: { dismiss() })
            }
            Button(originalID == nil ? createLabel : ledgerText("Save name")) {
                requestSave()
            }.buttonStyle(PrimaryAction())
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.saving || model.hasPendingSave || pendingNameSave != nil)
                .accessibilityIdentifier(originalID == nil ? "ledgerCreateShop" : "ledgerSaveShopName")
        }.shoppingSaveProgress(model.saving)
            .scrollDismissesKeyboard(.interactively).workingSurface()
            .navigationTitle(originalID == nil ? createLabel : ledgerText(namingShoppingList ? "Rename list" : "Rename pickup"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Cancel")) {
                        cancelPendingNameSave()
                        if let currencyList { currencyList.cancel() } else { dismiss() }
                    }.disabled(model.saving)
                }
            }
            .interactiveDismissDisabled(model.saving)
    }

    private func cancelPendingNameSave() {
        nameSaveTask?.cancel()
        nameSaveTask = nil
        pendingNameSave = nil
        keyboardVisible = false
    }

    private func requestSave() {
        guard pendingNameSave == nil, !model.saving, !model.hasPendingSave else { return }
        let access = model.captureWriteAuthorization(authorize)
        guard access?() != false else { return }
        let request = NameSave(title: title, shopID: model.workspace.selectedShopID,
                               workspaceID: model.sourceWorkspaceID, currency: currency, authorize: access)
        // Keep the form mounted while UIKit finishes closing the software
        // keyboard. Hardware keyboard users can proceed immediately.
        let waitForKeyboard = editingName && keyboardVisible
        pendingNameSave = request
        scheduleSave(request, waitingForHide: waitForKeyboard)
        editingName = false
    }

    private func scheduleSave(_ request: NameSave, waitingForHide: Bool) {
        nameSaveTask?.cancel()
        nameSaveTask = Task { @MainActor in
            if waitingForHide {
                // A normal didHide replaces this task immediately. An interrupted
                // keyboard must not leave the form permanently waiting for UIKit.
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled, pendingNameSave?.id == request.id else { return }
            pendingNameSave = nil
            nameSaveTask = nil
            keyboardVisible = false
            guard !editingName else { return }
            await save(request)
        }
    }

    private func save(_ request: NameSave) async {
        let name = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, title == request.title, currency == request.currency,
              scene == .active, !model.saving, !model.hasPendingSave,
              model.sourceWorkspaceID == request.workspaceID, model.workspace.selectedShopID == request.shopID,
              request.authorize?() != false else { return }
        if let proposeList {
            proposeList(name, currency)
            dismiss()
            return
        }
        if let currencyList {
            currencyList.submit(name, currencyList.currency)
            return
        }
        if let id = originalID {
            if await model.editShop(key: "rename-\(id)", shopID: id, authorize: request.authorize, { shop in
                guard model.workspace.selectedShopID == id, shop.title == originalTitle else { throw LedgerError.stalePreview }
                shop.title = name
            }) { dismiss() }
        } else if await model.startShop(title: name, currency: currency,
                                        authorize: request.authorize, onSelected: onShopSelected) {
            dismiss()
        }
    }
}

/// Prefer the store for matching titles. If the store is also ambiguous, use
/// the saved list order, which stays the same when the shopper switches lists.
func privateListLabel(_ shop: ShoppingLedger, among shops: [ShoppingLedger]) -> String {
    let matching = shops.filter { $0.title == shop.title }
    guard matching.count > 1, let index = shops.firstIndex(where: { $0.id == shop.id }) else { return shop.title }
    let stores = Set(matching.map(\.basis.branch))
    if stores.count == matching.count && !stores.contains("") {
        return shop.title + " · " + shop.basis.branch
    }
    let number = shopFormat("List %lld", Int64(index + 1))
    return [shop.title, shop.basis.branch, number].filter { !$0.isEmpty }.joined(separator: " · ")
}

extension PickupModel {
    func canEditHistory(of ledger: LedgerModel, list id: UUID) -> Bool {
        // A recovered archive can reuse live list IDs but has no live pickup.
        guard ledger.firstListStore != nil, ledger.workspace.shops.contains(where: { $0.id == id }) else { return false }
        return ledger.isRecoveredCopy || canEditPrivateShoppingList(id)
    }

    func canEditPrivateShoppingList(_ id: UUID) -> Bool {
        guard ready, !saving, !hasPendingSave else { return false }
        guard let journey = journeys.first(where: { $0.id == id }) else { return true }
        return journey.closedAt == nil && (journey.basket == nil || journey.basket?.phase == .draft)
    }
}

extension LedgerWorkspace {
    /// A preview is a suggestion only. The sheet pins its list ID at presentation.
    var checkedGroceryHistorySource: (shop: ShoppingLedger, latest: ShoppingLine?)? {
        // Match recentlyChecked's newest-first order without sorting every
        // list. Equal timestamps keep their first stored line and list.
        let latest = shops.compactMap { shop in
            shop.lines.lazy.filter { $0.isChecked && !$0.isHandled && !$0.isTrashed }
                .max { ($0.checkedAt ?? .distantPast) < ($1.checkedAt ?? .distantPast) }
                .map { (shop: shop, line: $0) }
        }.max { ($0.line.checkedAt ?? .distantPast) < ($1.line.checkedAt ?? .distantPast) }
        if let latest { return (latest.shop, latest.line) }
        let selected = shops.first { $0.id == selectedShopID }
        let withHistory = shops.filter { $0.lines.contains { $0.isHandled || $0.isTrashed } }
        return (withHistory.first { $0.id == selectedShopID } ?? withHistory.first ?? selected ?? shops.first)
            .map { ($0, nil) }
    }
}

enum GroceryHistoryStatus: Equatable {
    case open, checked, handled, trash

    init(_ line: ShoppingLine, restoring: Bool = false) {
        if line.isTrashed && !restoring { self = .trash }
        else if line.isHandled { self = .handled }
        else if line.isChecked { self = .checked }
        else { self = .open }
    }

    private func returnsToDinner(_ line: ShoppingLine, in shop: ShoppingLedger) -> Bool {
        self == .open && shop.contributions(forLineID: line.id).contains {
            if case .meal = $0.source { return true }
            return false
        }
    }

    func title(for line: ShoppingLine, in shop: ShoppingLedger) -> String {
        returnsToDinner(line, in: shop) ? ledgerText("Back on the list") : title
    }

    static func restorePreview(for line: ShoppingLine, in shop: ShoppingLedger) -> String {
        let destination = GroceryHistoryStatus(line, restoring: true)
        if destination.returnsToDinner(line, in: shop) {
            return ledgerText("This item will return to the list.")
        }
        return ledgerFormat("Restores to %@.", destination.title)
    }

    var title: String {
        switch self {
        case .open: ledgerText("To buy")
        case .checked: ledgerText("Recently checked")
        case .handled: ledgerText("Handled")
        case .trash: ledgerText("Trash")
        }
    }
}

/// Keep only IDs across async boundaries. The durable head supplies the names and outcome.
struct GroceryHistoryChange {
    let key = "list-history-" + UUID().uuidString
    let sourceID: UUID
    let revision: UUID
    let lineID: UUID
    let status: GroceryHistoryStatus
    let expectedStatus: GroceryHistoryStatus
    let workspaceRevision: Int64

    init(shop: ShoppingLedger, line: ShoppingLine, workspaceRevision: Int64) {
        self.workspaceRevision = workspaceRevision
        sourceID = shop.id
        revision = shop.revisionID
        lineID = line.id
        status = GroceryHistoryStatus(line)
        expectedStatus = status == .trash ? GroceryHistoryStatus(line, restoring: true) : .open
    }

    func confirmedLine(in shop: ShoppingLedger, at revision: Int64) -> ShoppingLine? {
        guard shop.id == sourceID, revision > workspaceRevision, revision - 1 == workspaceRevision,
              let line = shop.lines.first(where: { $0.id == lineID }),
              GroceryHistoryStatus(line) == expectedStatus else { return nil }
        return line
    }

    func apply(to shop: inout ShoppingLedger) throws {
        guard shop.id == sourceID, shop.revisionID == revision,
              let line = shop.lines.first(where: { $0.id == lineID }), GroceryHistoryStatus(line) == status
        else { throw LedgerError.stalePreview }
        switch status {
        case .trash: try shop.restore(lineID: lineID)
        case .checked: try shop.setChecked(lineID: lineID, checked: false)
        case .handled: try shop.reopen(lineID: lineID)
        case .open: throw LedgerError.stalePreview
        }
    }

    @MainActor func save(in model: LedgerModel, authorize: @escaping @MainActor () -> Bool) async -> Bool {
        guard !model.saving, !model.hasPendingSave, model.revision == workspaceRevision,
              let workspace = model.sourceWorkspaceID else { return false }
        return await model.editShop(key: key, shopID: sourceID, authorize: {
            authorize() && model.sourceWorkspaceID == workspace &&
                model.workspace.shops.first { $0.id == sourceID }?.revisionID == revision
        }, apply)
    }
}

/// Keep the heading with its authorized rows. A setup route alone doesn't imply a live shelf.
struct GroceriesAndFoodHistorySection: View {
    @ObservedObject var model: LedgerModel
    @ObservedObject var pickup: PickupModel
    @Environment(\.pantryDigestAccess) private var pantryAccess
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var opened: Target?
    @AccessibilityFocusState private var linkFocused: Bool

    private struct Scope: Equatable {
        let workspace: UUID
        let generation: UUID
        let owner: CapturePrivateIdentity
    }
    private struct Target: Identifiable {
        let id: UUID
        let scope: Scope
        let presentation: ListHistoryPresentation
    }
    private var scope: Scope? {
        guard scene == .active, UIApplication.shared.applicationState == .active,
              model.firstListStore != nil, let workspace = model.sourceWorkspaceID,
              UIApplication.shared.isProtectedDataAvailable, !household.guardianChildOnly,
              child?.presented != true, household.projection?.grantId == nil,
              let owner = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Scope(workspace: workspace, generation: access.generation, owner: owner)
    }

    var body: some View {
        let source = scope == nil ? nil : model.workspace.checkedGroceryHistorySource
        let shelf = PantryFoodHistoryBasis.current(pickup: pickup, access: pantryAccess, scene: scene)
        Group {
            if source != nil || shelf != nil {
                Section {
                    if let current = scope, let source {
                        checkedLink(source.shop, latest: source.latest, scope: current)
                    }
                    PantryFoodUseHistoryLink(pickup: pickup)
                } header: {
                    HistoryHeading(recordsText("Groceries and food"), symbol: "basket")
                }
            }
        }
        .onChange(of: scope) { _, current in
            if opened?.scope != current { opened = nil }
        }
    }

    private func checkedLink(_ shop: ShoppingLedger, latest: ShoppingLine?, scope current: Scope) -> some View {
        let name = privateListLabel(shop, among: model.workspace.shops)
        let groups = ledgerText("Recently checked, Handled and Trash")
        let detail = latest.map { line in
            let date = line.checkedAt?.formatted(date: .abbreviated, time: .shortened)
            return [quickGroceryFormat("Checked %@", line.name), name, date].compactMap { $0 }.joined(separator: " · ")
        } ?? (name + " · " + groups)
        return Button {
            guard scope == current else { return }
            opened = Target(id: shop.id, scope: current, presentation: ListHistoryPresentation())
        } label: {
            HStack {
                HistoryRouteLabel(ledgerText("List history"), detail: detail, symbol: "checklist", tint: DinnerTint.sage)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.secondary).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .privacySensitive()
        .accessibilityHint(latest == nil ? "" : groups)
        .accessibilityIdentifier("records.checkedGroceries")
        .accessibilityFocused($linkFocused)
        // Present from a single, stable row. A Section distributes modifiers to its children.
        .sheet(item: $opened, onDismiss: {
            if scope != nil, UIAccessibility.isVoiceOverRunning { linkFocused = true }
        }) { original in
            PrivateShoppingSheet(model: model) {
                if scope == original.scope {
                    LedgerHistoryView(model: model, shopID: original.id, chooseCheckedList: true,
                                      authorize: { scope == original.scope }, presentation: original.presentation)
                } else {
                    Text(captureText("Unlock your private workspace to review this source."))
                }
            }
        }
    }
}

/// A wrapping list of names keeps long branch labels readable at accessibility sizes.
private struct HistoryListChooser: View {
    @ObservedObject var model: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.shoppingListAuthorization) private var session
    let selected: UUID?
    var buyingFrom: UUID? = nil
    let authorize: @MainActor () -> Bool
    let select: (UUID) -> Void

    var body: some View {
        JournalList {
            if session(), authorize() {
                ForEach(model.workspace.shops) { shop in
                    if buyingFrom == nil || (shop.id != buyingFrom && pickup.canEditPrivateShoppingList(shop.id)) {
                        Button {
                            guard session(), authorize(), model.workspace.shops.contains(where: { $0.id == shop.id }),
                                  buyingFrom == nil || (shop.id != buyingFrom && pickup.canEditPrivateShoppingList(shop.id))
                            else { return }
                            select(shop.id)
                            dismiss()
                        } label: {
                            HStack {
                                Text(verbatim: privateListLabel(shop, among: model.workspace.shops))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if selected == shop.id { Image(systemName: "checkmark").accessibilityHidden(true) }
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(selected == shop.id ? .isSelected : [])
                    }
                }
            } else {
                Text(ledgerText("This list is no longer available. Close history and choose another list."))
            }
        }
        .navigationTitle(tripText("Choose a list")).navigationBarTitleDisplayMode(.inline)
    }
}

// Keep the selected list and its save outcome for the life of this sheet.
// Publishing a ledger write can reconstruct the private navigation stack.
// A new presentation, including one in a different workspace, starts empty.
@MainActor @Observable final class ListHistoryPresentation {
    var selectedSource: UUID?
    var submitting = false
    var pendingAction: GroceryHistoryChange?
    var resultRevision: Int64?
    var focusNextResult = false
    var result: String?
}

struct LedgerHistoryView: View {
    @ObservedObject var model: LedgerModel
    @Environment(\.dynamicTypeSize) private var typeSize
    let shopID: UUID
    var chooseCheckedList = false
    var authorize: @MainActor () -> Bool = { true }
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.shoppingListAuthorization) private var privateSession
    @State var presentation = ListHistoryPresentation()
    @State private var buyAgain: BuyAgainSource?
    @AccessibilityFocusState private var resultFocused: Bool
    private var sourceID: UUID { presentation.selectedSource ?? shopID }
    private var allowed: Bool {
        privateSession() && authorize() && model.firstListStore != nil && (chooseCheckedList || model.workspace.selectedShopID == shopID)
    }
    private var shop: ShoppingLedger? {
        guard allowed else { return nil }
        return model.workspace.shops.first { $0.id == sourceID }
    }
    private var busy: Bool { presentation.submitting || model.saving || model.hasPendingSave || model.hasPendingPantryProjection }

    var body: some View {
        ScrollViewReader { reader in
            JournalList {
                if let shop {
                    sourceHeading(shop)
                    feedback
                    history(shop)
                } else {
                    Text(ledgerText("This list is no longer available. Close history and choose another list."))
                        .accessibilityIdentifier("history.sourceUnavailable")
                }
            }
            .onChange(of: presentation.result) { _, message in
                if message != nil { reader.scrollTo("history.result", anchor: .top) }
            }
            .onChange(of: model.error) { _, error in
                if error != nil && presentation.pendingAction != nil { reader.scrollTo("history.save", anchor: .top) }
            }
        }
        .navigationTitle(ledgerText("List history")).navigationBarTitleDisplayMode(.inline)
        .task { if allowed && !model.isRecoveredCopy { await pickup.load() } }
        .onChange(of: sourceID) { _, _ in
            presentation.result = nil
            presentation.pendingAction = nil
            buyAgain = nil
        }
        .sheet(item: $buyAgain) { original in
            PrivateShoppingSheet(model: model) {
                CheckedGroceryBuyAgain(model: model, original: original, authorized: { allowed }) { message in
                    buyAgain = nil
                    if let message, allowed { show(message) }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(ledgerText("Done")) { dismiss() }.disabled(model.saving)
            }
        }
        .interactiveDismissDisabled(presentation.submitting || model.saving)
        .privacySensitive()
    }

    @ViewBuilder private func sourceHeading(_ shop: ShoppingLedger) -> some View {
        let name = privateListLabel(shop, among: model.workspace.shops)
        if chooseCheckedList && model.workspace.shops.count > 1 {
            NavigationLink {
                HistoryListChooser(model: model, selected: shop.id, authorize: { allowed }) { id in
                    presentation.selectedSource = id
                }
            } label: {
                HistoryRouteLabel(name, detail: ledgerText("Change list for history only"), symbol: "list.bullet.rectangle")
            }
            .disabled(busy)
            .accessibilityIdentifier("history.checked.source")
        } else {
            Text(verbatim: name).marketJournalTitle(.headline)
                .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("history.checked.source")
        }
    }

    @ViewBuilder private var feedback: some View {
        if model.saving || model.hasPendingSave || (presentation.pendingAction != nil && model.error != nil) {
            if model.hasPendingSave && (presentation.pendingAction == nil || model.pendingSaveKey != presentation.pendingAction?.key) {
                Text(ledgerText("Finish the pending save before changing list history."))
            } else {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: {
                    if let action = presentation.pendingAction { finish(action) }
                }, expectedSaveKey: presentation.pendingAction?.key)
                .id("history.save")
            }
        } else if let result = presentation.result, presentation.resultRevision == model.revision {
            Text(verbatim: result)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Theme.onSelection)
                .listRowBackground(Theme.selection)
                .accessibilityIdentifier("history.result")
                .accessibilityFocused($resultFocused)
                .id("history.result")
                .onAppear {
                    guard presentation.focusNextResult else { return }
                    presentation.focusNextResult = false
                    if UIAccessibility.isVoiceOverRunning { resultFocused = true }
                }
        }
    }

    @ViewBuilder private func history(_ shop: ShoppingLedger) -> some View {
        let checked = shop.recentlyChecked.filter { !$0.isHandled }
        let handled = shop.handled
        let trash = shop.trash
        let editable = pickup.canEditHistory(of: model, list: shop.id)
        let repeatable = chooseCheckedList && !model.isRecoveredCopy && model.workspace.shops.contains {
            $0.id != shop.id && pickup.canEditPrivateShoppingList($0.id)
        }
        if checked.isEmpty && handled.isEmpty && trash.isEmpty {
            if presentation.result == nil || presentation.resultRevision != model.revision {
                HistoryPanel(ledgerText("No items in this list’s history yet."),
                             detail: ledgerText("Items appear here when you check them off, mark them handled or move them to Trash."),
                             pose: .book, tint: DinnerTint.sage)
            }
        } else {
            if !editable && !busy {
                Text(ledgerText("You can review this list, but you can’t reopen or restore its items right now."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if !checked.isEmpty { historySection(.checked, lines: checked, in: shop, editable: editable, repeatable: repeatable) }
            if !handled.isEmpty { historySection(.handled, lines: handled, in: shop, editable: editable) }
            if !trash.isEmpty { historySection(.trash, lines: trash, in: shop, editable: editable) }
        }
    }

    private func historySection(_ status: GroceryHistoryStatus, lines: [ShoppingLine], in shop: ShoppingLedger,
                                editable: Bool, repeatable: Bool = false) -> some View {
        Section {
            ForEach(lines) { line in
                let canRestore = status != .trash || !shop.contributions(forLineID: line.id).isEmpty
                let label = itemLabel(line, in: shop, status: status, canRestore: canRestore)
                if chooseCheckedList || model.isRecoveredCopy || !editable {
                    label
                } else {
                    NavigationLink { LedgerIngredientView(model: model, shopID: shop.id, lineID: line.id) } label: { label }
                }
                let reopen = ledgerFormat(status == .trash ? "Restore %@" : "Reopen %@", line.name)
                let actions = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(spacing: 10))
                actions {
                    Button {
                        change(GroceryHistoryChange(shop: shop, line: line, workspaceRevision: model.revision))
                    } label: {
                        historyAction(repeatable ? ledgerText("Reopen") : reopen, symbol: "arrow.uturn.backward", tint: DinnerTint.lavender)
                    }
                    .accessibilityLabel(reopen)
                    .disabled(busy || !editable || !canRestore)
                    if repeatable {
                        Button {
                            presentation.result = nil
                            buyAgain = BuyAgainSource(shop: shop, line: line, workspaceRevision: model.revision)
                        } label: {
                            historyAction(tripText("Buy again"), symbol: "cart.badge.plus", tint: DinnerTint.sage)
                        }
                        .accessibilityLabel(tripFormat("Buy %@ again", line.name))
                        .accessibilityHint(ledgerText("Choose another list and review a separate grocery."))
                        .disabled(busy)
                        .accessibilityIdentifier("history.buyAgain-" + line.id.uuidString)
                    }
                }
                .font(.body.weight(.medium))
                .buttonStyle(.borderless)
                .listRowSeparator(.hidden, edges: .top)
            }
        } header: {
            ShopValuePair {
                HistoryHeading(status.title, symbol: status == .trash ? "trash" : status == .handled ? "hand.raised" : "checkmark.circle")
                Text(lines.count.formatted()).font(.headline).monospacedDigit().foregroundStyle(Theme.secondary)
            }
        }
    }

    private func historyAction(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: symbol).accessibilityHidden(true)
            }
            Text(verbatim: title).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
        .background(tint, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private func itemLabel(_ line: ShoppingLine, in shop: ShoppingLedger, status: GroceryHistoryStatus, canRestore: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: line.name).marketJournalTitle(.headline)
            if status == .checked {
                if let packages = shop.packagePickSummary(line) {
                    Text(verbatim: packages)
                } else if let amount = try? shop.pickedQuantity(forLineID: line.id) {
                    Text(shelfFormat("Picked · %@", ledgerQuantity(amount)))
                }
                if let price = shop.priceForCurrentPick(lineID: line.id)?.includedTotal {
                    Text(shelfFormat("Picked line total · %@", moneyText(price)))
                        .fontWeight(.semibold).monospacedDigit().foregroundStyle(Theme.ink)
                }
            }
            if let who = line.handledBy { Text(ledgerFormat("Handled by %@", who)) }
            if line.dinnerAtHomeAt != nil { Text(dinnerText("Already at home for this dinner")) }
            if let date = line.trashedAt ?? line.handledAt ?? line.dinnerAtHomeAt ?? line.checkedAt {
                Text(date, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if !canRestore {
                Text(ledgerText("All sources for this item were removed. Add a new item if you need it again."))
            } else if status == .trash {
                Text(GroceryHistoryStatus.restorePreview(for: line, in: shop))
            } else {
                if status == .handled {
                    Text(ledgerText("Reopening clears the handling decision and any checkmark, returning this item to the list."))
                } else {
                    Text(ledgerText("Reopening unchecks this item and returns it to the list."))
                }
                if line.tripPick != nil || line.packagePick != nil || line.pickedPrice != nil ||
                    line.stopObservation != nil || line.tripUndo != nil {
                    Text(ledgerText("This also clears the amount picked, its price, any decision at this stop and the option to undo the pick."))
                        .foregroundStyle(Theme.warning)
                }
            }
        }
        .font(.subheadline).fixedSize(horizontal: false, vertical: true).padding(.vertical, 5)
    }

    private func change(_ action: GroceryHistoryChange) {
        guard !busy, allowed, sourceID == action.sourceID else { return }
        presentation.submitting = true
        presentation.result = nil
        presentation.pendingAction = action
        let generation = access.generation
        Task {
            defer { presentation.submitting = false }
            let saved = await action.save(in: model) {
                allowed && access.generation == generation && pickup.canEditHistory(of: model, list: action.sourceID)
            }
            guard allowed, sourceID == action.sourceID, presentation.pendingAction?.key == action.key else { return }
            if saved { finish(action) }
            else if model.error == nil && !model.hasPendingSave {
                show(ledgerText("This list changed. Check the item and try again."))
            }
        }
    }

    private func finish(_ action: GroceryHistoryChange) {
        presentation.pendingAction = nil
        guard let shop, let line = action.confirmedLine(in: shop, at: model.revision) else {
            show(ledgerText("Saved. The list changed again. Check the current item before making another change."))
            return
        }
        show(ledgerFormat(action.status == .trash ? "Restored %@ to %@ · %@" : "Reopened %@ on %@ · %@",
                          line.name, privateListLabel(shop, among: model.workspace.shops), GroceryHistoryStatus(line).title(for: line, in: shop)))
    }

    private func show(_ message: String) {
        presentation.resultRevision = model.revision
        presentation.focusNextResult = true
        presentation.result = message
    }
}

private struct BuyAgainSource: Identifiable {
    let id: UUID
    let shopID: UUID
    let revision: UUID
    let workspaceRevision: Int64

    init(shop: ShoppingLedger, line: ShoppingLine, workspaceRevision: Int64) {
        self.workspaceRevision = workspaceRevision
        id = line.id
        shopID = shop.id
        revision = shop.revisionID
    }
}

private struct CheckedGroceryBuyAgain: View {
    @ObservedObject var model: LedgerModel
    let original: BuyAgainSource
    let authorized: @MainActor () -> Bool
    let close: (String?) -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var canRead
    @State private var destinationID: UUID?
    @State private var reviewedRevision: UUID?
    @State private var saveKey: String?

    private var source: ShoppingLedger? {
        guard canRead(), authorized(), !model.isRecoveredCopy, model.revision == original.workspaceRevision else { return nil }
        return model.workspace.shops.first { $0.id == original.shopID && $0.revisionID == original.revision }
    }
    private var destination: ShoppingLedger? {
        guard let destinationID, destinationID != original.shopID, pickup.canEditPrivateShoppingList(destinationID)
        else { return nil }
        return model.workspace.shops.first { $0.id == destinationID }
    }
    private var busy: Bool { model.saving || model.hasPendingSave || model.hasPendingPantryProjection }

    var body: some View {
        WorkingForm {
            if let source, let line = source.lines.first(where: { $0.id == original.id }),
               GroceryHistoryStatus(line) == .checked,
               let row = source.previousGroceryRows.first(where: { $0.id == original.id }) {
                let list = tripFormat("Checked on %@", privateListLabel(source, among: model.workspace.shops))
                let date = line.checkedAt?.formatted(date: .abbreviated, time: .shortened)
                HistoryPanel(line.name, detail: [list, date].compactMap { $0 }.joined(separator: " · "),
                             pose: .basket, tint: DinnerTint.sage)
                if let reviewedRevision {
                    if let destination, destination.revisionID == reviewedRevision {
                        review(row, in: destination)
                    } else {
                        Text(ledgerText("This list changed. Check the item and try again."))
                    }
                    Button(tripText("Choose another list")) { self.reviewedRevision = nil }
                        .disabled(busy).frame(minHeight: 44)
                } else {
                    NavigationLink {
                        HistoryListChooser(model: model, selected: destinationID, buyingFrom: source.id,
                                           authorize: { self.source != nil }) { destinationID = $0 }
                    } label: {
                        HistoryRouteLabel(tripText("Receiving list"),
                                          detail: destination.map { privateListLabel($0, among: model.workspace.shops) }
                                              ?? tripText("Choose a list"), symbol: "list.bullet.rectangle")
                    }
                    .disabled(busy).accessibilityIdentifier("history.buyAgain.destination")
                    Button(tripText("Review grocery")) { reviewedRevision = destination?.revisionID }
                        .buttonStyle(PrimaryAction()).disabled(destination == nil || busy)
                        .accessibilityIdentifier("history.buyAgain.review")
                }
                if model.saving || (saveKey != nil && model.error != nil) {
                    if !model.hasPendingSave || (saveKey != nil && model.pendingSaveKey == saveKey) {
                        LedgerSaveStatus(model: model, showsLastSave: false, onRetried: { finish() }, expectedSaveKey: saveKey)
                    }
                }
            } else {
                Text(ledgerText("This list changed. Check the item and try again."))
            }
        }
        .navigationTitle(tripText("Buy again")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(ledgerText("Close")) { close(nil) }.disabled(model.saving)
            }
        }
        .interactiveDismissDisabled(model.saving)
        .privacySensitive()
    }

    private func review(_ row: ShoppingKitRow, in target: ShoppingLedger) -> some View {
        Section {
            Text(verbatim: row.name).font(.headline)
            if !row.exclusions.isEmpty { Text(ledgerFormat("Exclusions: %@", row.exclusions.joined(separator: ", "))) }
            if row.overlaps(in: target).contains(where: { !$0.isChecked && !$0.isHandled }) {
                Text(tripText("Already on this list. Adding it creates a separate grocery."))
                    .foregroundStyle(Theme.warning).fontWeight(.medium)
            }
            Text(ledgerText("Only the name and exclusions carry over. Set the new quantity on the receiving list."))
            Button {
                let id = target.id, revision = target.revisionID
                Task { await apply(to: id, revision: revision) }
            } label: {
                Text(ledgerFormat("Add %@", row.name))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(PrimaryAction()).disabled(busy)
            .accessibilityIdentifier("history.buyAgain.apply")
        } header: {
            HistoryHeading(shoppingFormat("Add to %@", privateListLabel(target, among: model.workspace.shops)), symbol: "cart.badge.plus")
        }
    }

    private func apply(to id: UUID, revision: UUID) async {
        guard !busy, source != nil, destination?.id == id, destination?.revisionID == revision,
              reviewedRevision == revision else { return }
        let key = "buy-again-" + UUID().uuidString
        saveKey = key
        let saved = await model.change(key: key, reviewedPantryBasis: nil, authorize: {
            source != nil && pickup.canEditPrivateShoppingList(id) &&
                model.workspace.shops.first { $0.id == id }?.revisionID == revision
        }) { workspace in
            try workspace.buyCheckedGroceryAgain(lineID: original.id, from: original.shopID, sourceRevision: original.revision,
                                                 to: id, destinationRevision: revision)
        }
        if saved { finish() }
    }

    private func finish() {
        guard canRead(), authorized(), model.revision == original.workspaceRevision + 1,
              let source = model.workspace.shops.first(where: { $0.id == original.shopID && $0.revisionID == original.revision }),
              let line = source.lines.first(where: { $0.id == original.id }),
              let list = model.workspace.shops.first(where: { $0.id == destinationID })
        else { close(ledgerText("Saved. Check the receiving list before adding this item again.")); return }
        close(ledgerFormat("Added %@ to %@.", line.name, privateListLabel(list, among: model.workspace.shops)))
    }
}
