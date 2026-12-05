import SwiftUI
import CoreDomain

private enum LedgerHomeSheet: Hashable, Identifiable {
    case newShop, entry, facts, history, layout, printList, familyGuide, householdSettings
    case firstEmptyList(workspace: UUID), firstBatch(workspace: UUID)
    case inStore(UUID), shareItems(UUID), shoppingCSV(UUID), kits(UUID?), pastTrip(UUID), standing
    case stopReview(shop: UUID, stop: UUID, line: UUID)
    case renameShop(id: UUID, title: String)
    case editLine(workspace: UUID, shop: UUID, line: UUID)
    case editAmount(workspace: UUID, shop: UUID, line: UUID, source: UUID)
    var id: Self { self }
}

struct LedgerHomeView: View {
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let offersHouseholdSettings: Bool
    var onShopSelected: ((UUID) -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var sheet: LedgerHomeSheet?
    @State private var showingShopPicker = false
    @State private var showingListOptions = false
    @State private var showingReuseOptions = false
    @State private var stapleRecallShopID: UUID?
    private enum Focus: Hashable { case result, error, undo, line(UUID), amount(UUID) }
    @State private var editedAmountID: UUID?
    private enum SearchAnchor { case empty }
    @State private var showingSearch = false
    @FocusState private var searchFocused: Bool
    @State private var submittedSearch = false
    @State private var addedLine: UUID?
    @State private var returnToLine: UUID?
    @State private var checkCue: GroceryCheckCue?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @AccessibilityFocusState private var focus: Focus?

    init(model: LedgerModel, offersHouseholdSettings: Bool = false, onShopSelected: ((UUID) -> Void)? = nil) {
        self.model = model
        self.offersHouseholdSettings = offersHouseholdSettings
        self.onShopSelected = onShopSelected
    }

    var body: some View {
        ledgerContent
            .modifier(QuickGroceryKeyboardInset())
            .background(Theme.canvas)
            .toolbar {
                if model.ready, let shop = model.shop, dynamicTypeSize.isAccessibilitySize {
                    ToolbarItem(placement: .topBarTrailing) { searchButton }
                    ToolbarItem(placement: .topBarTrailing) { listOptions(shop) }
                }
                if model.ready, model.shop != nil, !model.search.isEmpty, !dynamicTypeSize.isAccessibilitySize {
                    ToolbarItem(placement: .topBarTrailing) {
                        importButton(compact: true)
                    }
                }
            }
            .task { await model.open() }
            .navigationDestination(item: $stapleRecallShopID) { shopID in
                StapleRecallView(ledger: model, targetID: shopID)
            }
            .sheet(item: $sheet, onDismiss: {
                if let id = editedAmountID, UIAccessibility.isVoiceOverRunning { focus = .amount(id) }
                editedAmountID = nil
                if let addedLine {
                    returnToLine = addedLine
                    self.addedLine = nil
                }
            }) { destination in
                switch destination {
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
                case .layout:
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
            if model.ready, let shop = model.shop {
                let dinner = dinnerPantry.status(in: shop, ledger: model)
                let excluded = dinner.excludedFromBuying
                let layout = model.workspace.listLayout
                let fullGroups = layout.groups(shop: shop, excluding: excluded)
                let outstanding = fullGroups.reduce(0) { $0 + $1.lines.count }
                let count = groceryBuyingCount(outstanding, pending: dinner.pendingIDs.count)
                if dynamicTypeSize.isAccessibilitySize {
                    if searchExpanded {
                        searchField.padding(.horizontal)
                            .onAppear { if showingSearch { searchFocused = true } }
                    }
                } else { controls(shop, count: count) }
                ScrollViewReader { reader in
                    let groups = model.search.isEmpty ? fullGroups : layout.groups(shop: shop, search: model.search, excluding: excluded)
                    JournalList {
                        if dynamicTypeSize.isAccessibilitySize {
                            Section {
                                namedListHeading(shop, count: count).buttonStyle(.borderless)
                            }
                        }
                        if model.error != nil || model.hasPendingSave {
                            Section { LedgerSaveStatus(model: model).accessibilityFocused($focus, equals: .error) }
                        }
                        Section {
                            LedgerQuickGroceryEntry(model: model)
                            Button { sheet = .inStore(shop.id) } label: {
                                Label(shoppingText("Shop in store"), systemImage: "cart")
                                    .font(.headline)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(minHeight: 44)
                            }.accessibilityIdentifier("ledgerInStore")
                        }
                        let checked = shop.recentlyChecked.filter { !$0.isHandled }
                        if let last = checked.first {
                            Section {
                                checkedResult(last, shop: shop)
                                    .listRowBackground(Theme.selection)
                                recentHistory(count: checked.count)
                            }
                        }
                        grocerySections(in: shop, groups: groups, dinner: dinner,
                                        hasExcludedLines: !excluded.isEmpty,
                                        hasCheckedItems: !checked.isEmpty)
                        if model.search.isEmpty {
                            Section(ledgerText("Add several groceries")) {
                                importButton(compact: false)
                                reuseOptions(shop)
                            }
                        }
                        Section {
                            TripDepartureLink(model: model, shop: shop)
                        }
                        Section {
                            factsSummary(shop)
                        }
                        Section {
                            Button { sheet = .history } label: {
                                Label(ledgerText("Recently checked, Handled and Trash"), systemImage: "clock.arrow.circlepath")
                                    .frame(minHeight: 44, alignment: .leading)
                            }.accessibilityIdentifier("ledgerHistory")
                        }
                        if model.error == nil && !model.hasPendingSave {
                            Section { LedgerSaveStatus(model: model).accessibilityFocused($focus, equals: .result) }
                        }
                    }.listStyle(.plain)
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
                        reader.scrollTo(line, anchor: .center)
                        Task { @MainActor in
                            await Task.yield()
                            guard returnToLine == line else { return }
                            focus = .line(line)
                            returnToLine = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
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
                        Text(ledgerText("Shopping list")).marketJournalTitle(.title2)
                        LedgerSaveStatus(model: model)
                        if model.ready, let workspace = model.sourceWorkspaceID {
                            LedgerQuickGroceryEntry(model: model)
                            Button { sheet = .firstBatch(workspace: workspace) } label: {
                                JournalActionLabel(ledgerText("Type or paste a list"), systemImage: "text.badge.plus")
                            }
                            .buttonStyle(.plain).accessibilityIdentifier("ledgerImport")
                            .disabled(model.saving || model.hasPendingSave || model.hasPendingLedgerDeletion)
                            Button(ledgerText("Create an empty list")) { sheet = .firstEmptyList(workspace: workspace) }
                                .buttonStyle(.bordered).accessibilityIdentifier("shop.createEmptyList")
                                .disabled(model.saving || model.hasPendingSave || model.hasPendingLedgerDeletion)
                            if !model.workspace.shoppingLists.kits.isEmpty {
                                Button(shoppingText("Shopping kits")) { sheet = .kits(nil) }
                            }
                            Button(shoppingText("Standing list")) { sheet = .standing }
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
        if let batch = shop.importBatches.last(where: { $0.undoneAt == nil }) {
            let entries = shop.remainingEntries(in: batch)
            if !entries.isEmpty {
                Button(role: .destructive) {
                    Task {
                        _ = await model.editShop(key: "undo-\(batch.id)", shopID: shop.id) { current in
                            guard current.revisionID == shop.revisionID else { throw LedgerError.stalePreview }
                            try current.undoImport(batchID: batch.id)
                        }
                        focus = model.error == nil ? .result : .error
                    }
                } label: {
                    Label(ledgerFormat(entries.count == 1 ? "Undo last import · %lld entry" : "Undo last import · %lld entries", Int64(entries.count)), systemImage: "arrow.uturn.backward")
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.borderless).disabled(model.saving || model.hasPendingSave)
                    .accessibilityIdentifier("ledgerUndoImport")
            }
        }
    }

    @ViewBuilder private func grocerySections(in shop: ShoppingLedger, groups: [LedgerListLayout.Group],
                                            dinner: ShoppingDinnerPantry.Status, hasExcludedLines: Bool,
                                            hasCheckedItems: Bool) -> some View {
        let exclusions = shop.listExclusions
        let packages = shop.itemPackages
        let typedBatches = shop.directEntryBatchIDs
        let departmentChoices = model.workspace.listLayout.departmentChoices(in: shop)
        let groceryRow = { (line: ShoppingLine) in
            row(line, shop: shop, packages: packages[line.id] ?? [], typedBatches: typedBatches,
                exclusions: exclusions[line.id], departmentChoices: departmentChoices)
                .id(line.id)
        }
        if model.search.isEmpty {
            DinnerReservedPurchaseSection(shop: shop, excluding: dinner.excludedFromBuying)
        }
        DinnerPantryReviewSection(shopID: shop.id, reviews: dinner.pending,
            matching: model.search.isEmpty || dinner.pending.isEmpty ? nil : Set(shop.search(model.search).map(\.id)))
        let firstBuyingID = groups.first(where: { !$0.lines.isEmpty })?.lines.first?.id
        if firstBuyingID == nil {
            Section(ledgerText("To buy")) {
                Text(model.search.isEmpty && (hasCheckedItems || hasExcludedLines) ? quickGroceryText("No active items.") :
                    ledgerText(model.search.isEmpty ? "Add your first grocery." : "No active items match your search."))
                    .foregroundStyle(Theme.secondary)
                    .id(SearchAnchor.empty)
                lastImportUndo(in: shop)
                if !hasCheckedItems { recentHistory(count: 0) }
            }
        } else {
            ForEach(groups) { group in
                Section(group.aisle.isEmpty ? ledgerText(model.workspace.listLayout.layout(for: shop).mode == .aisle ? "No aisle assigned" : "To buy") : group.aisle) {
                    if let first = group.lines.first, first.id == firstBuyingID {
                        groceryRow(first)
                        lastImportUndo(in: shop)
                        ForEach(group.lines.dropFirst(), content: groceryRow)
                    } else {
                        ForEach(group.lines, content: groceryRow)
                    }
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
        case .inStore, .shareItems, .shoppingCSV, .kits, .pastTrip, .standing, .stopReview, .firstEmptyList, .firstBatch: EmptyView()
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
        case .history:
            if let shop = model.shop { LedgerHistoryView(model: model, shopID: shop.id) }
        }
    }

    private func namedListHeading(_ shop: ShoppingLedger, count: Text) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            shopPicker(shop)
            count.font(.subheadline.weight(.medium)).monospacedDigit()
                .foregroundStyle(Theme.onSelection)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Theme.selection, in: RoundedRectangle(cornerRadius: 7))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ledger.outstandingCount")
        }
    }

    private func controls(_ shop: ShoppingLedger, count: Text) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                namedListHeading(shop, count: count)
                Spacer()
                listOptions(shop)
            }
            searchField
        }.padding(.horizontal).padding(.bottom, 10).background(Theme.canvas)
    }

    private func shopPicker(_ shop: ShoppingLedger) -> some View {
        Button { showingShopPicker = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: shop.title)
                    .font(.system(dynamicTypeSize.isAccessibilitySize ? .headline : .title2, design: .serif, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.action)
                    .accessibilityHidden(true)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: shop.title))
        .disabled(model.saving || model.hasPendingSave)
        .accessibilityIdentifier("ledgerShopPicker")
        .confirmationDialog(ledgerFormat("Current list: %@", shop.title), isPresented: $showingShopPicker, titleVisibility: .visible) {
            ForEach(model.workspace.shops.filter { $0.id != shop.id }, id: \.id) { item in
                Button(item.title) { Task { await model.selectShop(item.id, onSelected: onShopSelected) } }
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
            Button(tripText("Preview list copy")) { sheet = .shareItems(shop.id) }
                .accessibilityIdentifier("tripShare.previewCopy")
            if offersHouseholdSettings {
                Button(quickGroceryText("Household settings")) { sheet = .householdSettings }
                    .accessibilityIdentifier("ledger.householdSettings")
            }
            Button(GuardianCopy.text("Child permissions")) { sheet = .familyGuide }
            Button(ledgerText("List order and aisles")) { sheet = .layout }
            Button(ledgerText("List history")) { sheet = .history }
            Button(ledgerText("Large-print list")) { sheet = .printList }
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
    }

    private func revealAddedLine(in shop: ShoppingLedger, matching ids: Set<UUID>) {
        let excluded = dinnerPantry.status(in: shop, ledger: model).excludedFromBuying
        let groups = model.workspace.listLayout.groups(shop: shop, search: model.search, excluding: excluded)
        addedLine = groups.lazy.flatMap(\.lines).first { ids.contains($0.id) }?.id
    }

    private func reuseOptions(_ shop: ShoppingLedger) -> some View {
        Button { showingReuseOptions = true } label: {
            WorkingRouteLabel(ledgerText("Reuse a list"), detail: ledgerText("Choose from saved kits, standing items or past trips."),
                              systemImage: "list.bullet.rectangle")
        }
        .disabled(model.saving || model.hasPendingSave)
        .accessibilityIdentifier("ledger.reuseList")
        .confirmationDialog(ledgerFormat("Reuse groceries for %@", shop.title), isPresented: $showingReuseOptions, titleVisibility: .visible) {
            if model.workspace.shops.contains(where: { $0.id != shop.id }) {
                Button(shoppingText("Choose groceries from a previous trip")) { sheet = .pastTrip(shop.id) }
            }
            Button(shoppingText("Shopping kits")) { sheet = .kits(shop.id) }
            Button(shoppingText("Standing list")) { sheet = .standing }
            Button(ledgerText("Review prior staples")) { stapleRecallShopID = shop.id }
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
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

    private var searchField: some View {
        let title = ledgerText("Search active items")
        let prompt = dynamicTypeSize.isAccessibilitySize ? ledgerText("Search") : title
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
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { searchFocused = true })
    }

    private func importButton(compact: Bool) -> some View {
        let title = ledgerText("Type or paste a list")
        return Button { sheet = .entry } label: {
            if compact {
                Label(title, systemImage: "text.badge.plus")
                    .labelStyle(.iconOnly)
                    .frame(minWidth: 44, minHeight: 44)
            } else {
                WorkingRouteLabel(title, detail: ledgerText("Review several groceries before adding them."), systemImage: "text.badge.plus")
            }
        }
        .disabled(model.saving || model.hasPendingSave)
        .accessibilityIdentifier("ledgerImport")
    }

    private func factsSummary(_ shop: ShoppingLedger) -> some View {
        Button { sheet = .facts } label: {
            VStack(alignment: .leading, spacing: 7) {
                Label(ledgerText("Pickup details"), systemImage: "slider.horizontal.3").font(.headline)
                Text(shop.basis.branch.isEmpty ? ledgerText("Store not set") : shop.basis.branch)
                Text(shop.basis.mode.ledgerLabel + " · " + ledgerFormat("Currency: %@", shop.basis.currency.rawValue))
                if let date = shop.basis.slot { Text(ledgerDate(date, zone: shop.basis.timeZoneIdentifier)) }
                else { Text(ledgerText("Date not set")) }
                if let cap = shop.basis.cap {
                    Text("\(moneyText(cap)) · \(shop.basis.capScope.ledgerLabel)")
                } else { Text(ledgerText("No spending cap entered")) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("ledgerFacts")
            .disabled(model.saving || model.hasPendingSave)
    }

    private func recentHistory(count: Int) -> some View {
        Button { sheet = .history } label: {
            Label {
                Text(ledgerText("Recently checked"))
                Text(count.formatted()).foregroundStyle(Theme.secondary)
            } icon: { Image(systemName: "clock.arrow.circlepath") }
            .frame(minHeight: 44)
        }
        .accessibilityLabel(ledgerText("Recently checked"))
        .accessibilityValue(count.formatted())
        .accessibilityIdentifier("ledgerRecentlyChecked")
    }

    private func checkedResult(_ line: ShoppingLine, shop: ShoppingLedger) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label(quickGroceryFormat("Checked %@", line.name), systemImage: "checkmark.square.fill")
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                Task {
                    guard await changeCheck(line, shop: shop, checked: false) else { focus = .error; return }
                    let visible = model.shop.map { model.workspace.listLayout.groups(shop: $0, search: model.search, excluding: dinnerPantry.covered(in: $0, ledger: model)) } ?? []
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
        if saved { checkCue = checked && !reduceMotion && scene == .active ? GroceryCheckCue(lineID: line.id) : nil }
        return saved
    }

    private func row(_ line: ShoppingLine, shop: ShoppingLedger, packages: [BasketPackage], typedBatches: Set<UUID>,
                     exclusions: String?, departmentChoices: [String]) -> some View {
        let measure = TripMeasure(shop, line: line, packages: packages)
        let source = shop.ordinaryQuantitySource(for: line, contributions: shop.contributions(forLineID: line.id), typedItemBatches: typedBatches)
        let quantity = shop.groceryRowAmount(line, measure: measure)
        let spokenAmount = shop.tripAmountLabel(line, measure: measure)
        let tripReason = shop.mainTripReasonID == line.id ? tripReminderText("Main reason for this trip") : ""
        let outcome = shop.stopOutcomeLabel(for: line)
        let review = shop.pickReviewLabel(for: line)
        let details = [outcome ?? "", spokenAmount ?? "", exclusions ?? "", line.notes, line.aisle, tripReason].filter { !$0.isEmpty }.joined(separator: ", ")
        let editItem = {
            guard !model.saving, !model.hasPendingSave, model.shop?.id == shop.id,
                  let workspace = model.sourceWorkspaceID else { return }
            sheet = .editLine(workspace: workspace, shop: shop.id, line: line.id)
        }
        return HStack(alignment: .top, spacing: 10) {
            Button {
                if review != nil {
                    sheet = .stopReview(shop: shop.id, stop: shop.currentStop.id, line: line.id)
                    return
                }
                let visible = model.workspace.listLayout.groups(shop: shop, search: model.search, excluding: dinnerPantry.covered(in: shop, ledger: model)).flatMap(\.lines)
                let index = visible.firstIndex { $0.id == line.id }
                let next = index.flatMap { index in
                    visible.dropFirst(index + 1).first ?? visible.prefix(index).last
                }
                Task {
                    guard await changeCheck(line, shop: shop, checked: true) else { focus = .error; return }
                    if UIAccessibility.isVoiceOverRunning, let next { returnToLine = next.id }
                    else if next == nil { focus = .undo }
                }
            } label: {
                Image(systemName: review == nil ? "square" : "arrow.uturn.backward.circle").font(.title2.weight(.regular))
                    .foregroundStyle(Theme.controlEdge).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).disabled(model.saving || model.hasPendingSave)
            .accessibilityLabel(review ?? ledgerFormat("Check %@", line.name))
            .accessibilityValue([outcome, line.hasPartialTripPick ? spokenAmount : nil].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(review == nil ? ledgerText("Moves this item to Recently checked.") : tripText("Opens item details."))
            .accessibilityFocused($focus, equals: .line(line.id))
            .accessibilityIdentifier("ledgerCheck-\(line.id)")
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
            layout {
                VStack(alignment: .leading, spacing: 0) {
                    NavigationLink {
                        LedgerIngredientView(model: model, shopID: shop.id, lineID: line.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            GroceryNameAndAmount(name: line.name, amount: source == nil || model.sourceWorkspaceID == nil ? quantity : nil)
                            if let outcome { Text(verbatim: outcome).foregroundStyle(Theme.secondary) }
                            TripRequestSummary(shop: shop, line: line)
                            if let exclusions { Text(verbatim: exclusions) }
                            if !line.notes.isEmpty { Text(line.notes) }
                        }.padding(.vertical, 6).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.accessibilityLabel(ledgerFormat("Inspect %@", line.name))
                        .buttonStyle(.plain)
                        .accessibilityValue(Text(verbatim: details))
                        .accessibilityIdentifier("ledgerInspect-\(line.id)")
                        .accessibilityAction(named: Text(ledgerText("Edit item")), editItem)
                    DinnerGrocerySourceCaption(shop: shop, line: line)
                        .foregroundStyle(Theme.secondary)
                    LedgerDepartmentPicker(model: model, shop: shop, line: line, labels: departmentChoices)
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
            }
        }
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

extension LedgerModel {
    func changeGroceryCheck(_ line: ShoppingLine, in shop: ShoppingLedger, checked: Bool,
                            authorize: (@MainActor () -> Bool)? = nil) async -> Bool {
        await editShop(key: "check-\(line.id)", shopID: shop.id, authorize: authorize) { current in
            guard self.workspace.selectedShopID == shop.id, current.revisionID == shop.revisionID,
                  let source = current.lines.first(where: { $0.id == line.id }),
                  source.checkedAt == line.checkedAt, source.isChecked != checked, !source.isHandled, !source.isTrashed,
                  !checked || current.pickReviewLabel(for: source) == nil else {
                throw LedgerError.stalePreview
            }
            if !checked, source.tripUndo?.action == .pick {
                try current.undoTripChange(lineID: line.id, expectedRevision: shop.revisionID)
            } else {
                try current.setChecked(lineID: line.id, checked: checked)
            }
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
                Text(verbatim: amount ?? quickGroceryText("Set amount")).monospacedDigit().foregroundStyle(Theme.ink)
                Image(systemName: "pencil").font(.footnote).foregroundStyle(Theme.action)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 6)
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
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            Text(verbatim: name)
                .font(.headline).foregroundStyle(Theme.ink)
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
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let dinner: ShoppingDinnerPantry.Status
    let activeRows: [ShoppingLine]
    let showsListLink: Bool
    let authorize: @MainActor () -> Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    private enum Destination: Hashable, Identifiable {
        case detail(UUID), amount(line: UUID, source: UUID), stopReview(stop: UUID, line: UUID)
        var id: Self { self }
    }
    @State private var destination: Destination?
    @State private var editedAmountID: UUID?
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
         showsListLink: Bool, authorize: @escaping @MainActor () -> Bool) {
        self.model = model
        self.shop = shop
        self.dinner = dinner
        self.activeRows = activeRows
        self.showsListLink = showsListLink
        self.authorize = authorize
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
            if model.error != nil || model.hasPendingSave {
                LedgerSaveStatus(model: model, showsLastSave: false)
            }
            if !visible.isEmpty {
                Text(activeRows.isEmpty ? quickGroceryText("Recently checked groceries") : ledgerText("To buy"))
                    .marketJournalTitle(.title2)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }
            ForEach(visible) { line in
                let measure = TripMeasure(shop, line: line, packages: packages[line.id] ?? [])
                let outcome = shop.stopOutcomeLabel(for: line)
                let review = shop.pickReviewLabel(for: line)
                Divider()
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
                            if saved && !line.isChecked && UIAccessibility.isVoiceOverRunning {
                                UIAccessibility.post(notification: .announcement, argument: quickGroceryFormat("Checked %@", line.name))
                            }
                        }
                    } label: {
                        Image(systemName: review != nil ? "arrow.uturn.backward.circle" : (line.isChecked ? "checkmark.square.fill" : "square")).font(.title2)
                            .foregroundStyle(line.isChecked ? Theme.action : Theme.controlEdge)
                            .frame(width: 44, height: 48).contentShape(Rectangle())
                    }.accessibilityLabel(review ?? (line.isChecked ? shoppingFormat("Uncheck %@", line.name) : ledgerFormat("Check %@", line.name)))
                        .accessibilityValue([outcome, line.hasPartialTripPick ? shop.tripAmountLabel(line, measure: measure) : nil].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityAddTraits(line.isChecked ? .isSelected : [])
                        .accessibilityIdentifier("shop.check-\(line.id)")
                    let amount = shop.groceryRowAmount(line, measure: measure)
                    let source = shop.ordinaryQuantitySource(for: line,
                        contributions: shop.contributions(forLineID: line.id), typedItemBatches: typedItemBatches)
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                        : AnyLayout(HStackLayout(spacing: 4))
                    layout {
                        VStack(alignment: .leading, spacing: 0) {
                            Button { destination = .detail(line.id) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    GroceryNameAndAmount(name: line.name, amount: source == nil ? amount : nil)
                                    if let outcome { Text(verbatim: outcome).foregroundStyle(Theme.secondary) }
                                }.frame(minHeight: 48).contentShape(Rectangle())
                            }
                            .accessibilityLabel(ledgerFormat("Inspect %@", line.name))
                            .accessibilityValue([outcome, shop.tripAmountLabel(line, measure: measure)].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityIdentifier("shop.inspect-\(line.id)")
                            DinnerGrocerySourceCaption(shop: shop, line: line)
                                .foregroundStyle(Theme.secondary)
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
            if !visible.isEmpty { Divider() }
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
                        .frame(minHeight: 44)
                }.foregroundStyle(Theme.action)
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
            if let id = editedAmountID, authorize(), UIAccessibility.isVoiceOverRunning { focusedAmountID = id }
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
    private enum ResultFocus: Hashable { case failure, saved }
    @AccessibilityFocusState private var resultFocus: ResultFocus?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("ledgerError")
                    .accessibilityFocused($resultFocus, equals: .failure)
            }
            if model.saving {
                ProgressView(ledgerText("Saving…"))
            } else if model.hasPendingSave {
                // Keep each recovery action independent inside Form and List rows.
                Button(ledgerText("Retry save")) { Task { if await model.retrySave() { onRetried?() } } }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("ledgerRetrySave")
                Button(ledgerText("Discard unsaved change"), role: .destructive) { Task { await model.discardPendingSave() } }
                    .buttonStyle(.borderless)
            } else if showsLastSave, let savedAt = model.savedAt {
                Label(ledgerText("Saved on this iPhone"), systemImage: "checkmark.circle")
                    .accessibilityFocused($resultFocus, equals: .saved)
                Text(savedAt.formatted(date: .complete, time: .shortened)).font(.footnote)
            } else if showsLastSave && model.ready { Text(ledgerText("Local to this iPhone")).font(.footnote) }
        }.fixedSize(horizontal: false, vertical: true)
            .onChange(of: model.error) { _, error in if error != nil { resultFocus = .failure } }
            .onChange(of: model.saving) { _, saving in if !saving && model.error == nil { resultFocus = .saved } }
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
    private let originalTitle: String
    private let onShopSelected: ((UUID) -> Void)?
    private let proposeList: ((String, Currency) -> Void)?
    private let authorize: (@MainActor () -> Bool)?
    @FocusState private var editingName: Bool
    @State private var title: String

    init(model: LedgerModel, shopID: UUID? = nil, title: String = "", namingShoppingList: Bool = false,
         currencyList: CurrencyList? = nil, proposeList: ((String, Currency) -> Void)? = nil, authorize: (@MainActor () -> Bool)? = nil, onShopSelected: ((UUID) -> Void)? = nil) {
        self.model = model
        self.currencyList = currencyList
        _currency = State(initialValue: currencyList?.currency ?? .groceryDefault())
        self.namingShoppingList = namingShoppingList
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
        WorkingForm {
            WorkingField(namingShoppingList ? dinnerText("Shopping list name (required)") : ledgerText("Pickup name (required)")) {
                TextField(namingShoppingList ? dinnerText("Shopping list name (required)") : ledgerText("Pickup name"), text: $title, prompt: Text(verbatim: "—"), axis: .vertical)
                    .focused($editingName).accessibilityIdentifier("ledgerShopName")
            }.contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { editingName = true })
                .disabled(model.saving || model.hasPendingSave)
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
            if model.saving || model.hasPendingSave || model.error != nil {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: { dismiss() })
            }
            Button(originalID == nil ? createLabel : ledgerText("Save name")) {
                Task { await save() }
            }.buttonStyle(PrimaryAction())
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.saving || model.hasPendingSave)
                .accessibilityIdentifier(originalID == nil ? "ledgerCreateShop" : "ledgerSaveShopName")
        }.keyboardDoneAction(visible: editingName, title: ledgerText("Done"), identifier: "ledger.shopName.done") { editingName = false }
            .scrollDismissesKeyboard(.interactively).workingSurface()
            .navigationTitle(originalID == nil ? createLabel : ledgerText(namingShoppingList ? "Rename list" : "Rename pickup"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ledgerText("Cancel")) {
                        if let currencyList { currencyList.cancel() } else { dismiss() }
                    }.disabled(model.saving)
                }
            }
            .interactiveDismissDisabled(model.saving)
    }

    private func save() async {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, authorize?() != false else { return }
        editingName = false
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
            if await model.editShop(key: "rename-\(id)", shopID: id, { shop in
                guard model.workspace.selectedShopID == id, shop.title == originalTitle else { throw LedgerError.stalePreview }
                shop.title = name
            }) { dismiss() }
        } else if await model.startShop(title: name, currency: currency,
                                        authorize: authorize, onSelected: onShopSelected) {
            dismiss()
        }
    }
}

/// Include stable context when two saved lists carry the same title.
func privateListLabel(_ shop: ShoppingLedger, among shops: [ShoppingLedger]) -> String {
    guard shops.filter({ $0.title == shop.title }).count > 1 else { return shop.title }
    let branch = shop.basis.branch
    if !branch.isEmpty, shops.filter({ $0.title == shop.title && $0.basis.branch == branch }).count == 1 {
        return shop.title + " · " + branch
    }
    return shop.title + " · " + shop.id.uuidString.prefix(8)
}

extension PickupModel {
    func canEditPrivateShoppingList(_ id: UUID) -> Bool {
        guard ready, !saving, !hasPendingSave else { return false }
        guard let journey = journeys.first(where: { $0.id == id }) else { return true }
        return journey.closedAt == nil && (journey.basket == nil || journey.basket?.phase == .draft)
    }
}

extension LedgerWorkspace {
    /// Reading a restored list's history does not require selecting it for shopping.
    var checkedGroceryHistorySource: (shop: ShoppingLedger, latest: ShoppingLine?)? {
        let latest = shops.compactMap { shop in
            shop.lines.lazy.filter { $0.isChecked && !$0.isHandled && !$0.isTrashed }
                .max { ($0.checkedAt ?? .distantPast) < ($1.checkedAt ?? .distantPast) }
                .map { (shop: shop, line: $0) }
        }.max { ($0.line.checkedAt ?? .distantPast) < ($1.line.checkedAt ?? .distantPast) }
        if let latest { return (latest.shop, latest.line) }
        return (shops.first { $0.id == selectedShopID } ?? shops.first).map { ($0, nil) }
    }
}

struct CheckedGroceriesHistoryLink: View {
    @ObservedObject var model: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var opened: Target?

    private struct Target: Identifiable, Equatable {
        let id: UUID
        let generation: UUID
        let owner: CapturePrivateIdentity
    }
    private var target: Target? {
        guard scene == .active, model.firstListStore != nil, let workspace = model.sourceWorkspaceID,
              !model.workspace.shops.isEmpty, UIApplication.shared.isProtectedDataAvailable,
              child?.presented != true, household.projection?.grantId == nil,
              let owner = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return Target(id: workspace, generation: access.generation, owner: owner)
    }

    var body: some View {
        Group {
            if let current = target, let source = model.workspace.checkedGroceryHistorySource {
                Button { opened = current } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(quickGroceryText("Recently checked groceries")).font(.headline)
                            if let latest = source.latest, let checkedAt = latest.checkedAt {
                                Text(verbatim: latest.name).foregroundStyle(Theme.ink)
                                Text(verbatim: privateListLabel(source.shop, among: model.workspace.shops))
                                    .font(.footnote).foregroundStyle(Theme.secondary)
                                Text(checkedAt, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                                    .font(.footnote).foregroundStyle(Theme.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "checklist").foregroundStyle(Theme.action).accessibilityHidden(true)
                    }
                    .padding(.vertical, 4)
                }
                .privacySensitive()
                .accessibilityIdentifier("records.checkedGroceries")
            }
        }
        .sheet(item: $opened) { original in
            PrivateShoppingSheet(model: model) {
                if target == original, let source = model.workspace.checkedGroceryHistorySource {
                    LedgerHistoryView(model: model, shopID: source.shop.id, chooseCheckedList: true, authorize: { target == original })
                } else {
                    Text(captureText("Unlock your private workspace to review this source."))
                }
            }
        }
    }
}

struct LedgerHistoryView: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    var chooseCheckedList = false
    var authorize: @MainActor () -> Bool = { true }
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var privateSession
    @State private var selectedSource: UUID?
    @State private var buyAgain: BuyAgainSource?
    private enum Focus: Hashable { case result }
    @AccessibilityFocusState private var focus: Focus?
    private var shop: ShoppingLedger? { model.workspace.shops.first { $0.id == (selectedSource ?? shopID) } }
    private var sources: [ShoppingLedger] {
        model.workspace.shops.filter { $0.id == shop?.id || $0.lines.contains { $0.isChecked && !$0.isHandled && !$0.isTrashed } }
    }
    var body: some View {
        JournalList {
            LedgerSaveStatus(model: model).accessibilityFocused($focus, equals: .result)
            if authorize(), let shop {
                if chooseCheckedList {
                    Picker(tripText("Checked on list"), selection: Binding(get: { shop.id }, set: { selectedSource = $0 })) {
                        ForEach(sources) { list in Text(verbatim: privateListLabel(list, among: model.workspace.shops)).tag(list.id) }
                    }
                    .accessibilityIdentifier("history.checked.source")
                }
                let checked = shop.recentlyChecked.filter { !$0.isHandled }
                if checked.isEmpty && (chooseCheckedList || (shop.handled.isEmpty && shop.trash.isEmpty)) {
                    Text(ledgerText("No items in this list’s history yet.")).foregroundStyle(Theme.secondary)
                } else {
                    if !checked.isEmpty { historySection("Recently checked", lines: checked, kind: 0) }
                    if !chooseCheckedList && !shop.handled.isEmpty { historySection("Handled", lines: shop.handled, kind: 1) }
                    if !chooseCheckedList && !shop.trash.isEmpty { historySection("Trash", lines: shop.trash, kind: 2) }
                }
            }
        }.navigationTitle(chooseCheckedList ? quickGroceryText("Recently checked groceries") : ledgerText("List history"))
            .task {
                if chooseCheckedList {
                    if selectedSource == nil { selectedSource = shopID }
                    await pickup.load()
                }
            }
            .sheet(item: $buyAgain) { original in
                PrivateShoppingSheet(model: model) {
                    CheckedGroceryBuyAgain(model: model, original: original, authorized: authorize) { buyAgain = nil }
                }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { dismiss() } } }
    }
    private func historySection(_ title: String, lines: [ShoppingLine], kind: Int) -> some View {
        Section(ledgerText(title)) {
            ForEach(lines, id: \.id) { line in
                let canRestore = kind != 2 || !(shop?.contributions(forLineID: line.id).isEmpty ?? true)
                let label = VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: line.name).marketJournalTitle(.headline)
                    if let who = line.handledBy { Text(ledgerFormat("Handled by %@", who)) }
                    if line.dinnerAtHomeAt != nil { Text(dinnerText("Already at home for this dinner")) }
                    if let date = line.trashedAt ?? line.handledAt ?? line.dinnerAtHomeAt ?? line.checkedAt {
                        Text(date, format: .dateTime.year().month(.abbreviated).day().hour().minute())
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    if !canRestore {
                        Text(ledgerText("All sources for this item were removed. Add a new item if you need it again."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }.padding(.vertical, 5)
                if chooseCheckedList {
                    label
                    if let shop, model.workspace.shops.contains(where: { $0.id != shop.id && pickup.canEditPrivateShoppingList($0.id) }) {
                        Button(tripFormat("Buy %@ again", line.name)) { buyAgain = BuyAgainSource(shop: shop, line: line) }
                            .accessibilityIdentifier("history.buyAgain-" + line.id.uuidString)
                    }
                } else {
                    NavigationLink { LedgerIngredientView(model: model, shopID: shopID, lineID: line.id) } label: { label }
                }
                Button(ledgerText(kind == 2 ? "Restore" : "Reopen")) {
                    guard let shop else { return }
                    let editable: @MainActor () -> Bool = {
                        authorize() && (!chooseCheckedList || (privateSession() && pickup.canEditPrivateShoppingList(shop.id)))
                    }
                    let revision = shop.revisionID
                    Task {
                        _ = await model.editShop(key: "restore-\(line.id)", shopID: shop.id, authorize: editable) { ledger in
                            guard ledger.revisionID == revision else { throw LedgerError.stalePreview }
                            if kind == 2 { try ledger.restore(lineID: line.id) }
                            else if kind == 1 { try ledger.reopen(lineID: line.id) }
                            else { try ledger.setChecked(lineID: line.id, checked: false) }
                        }
                        focus = .result
                    }
                }.disabled(model.saving || model.hasPendingSave || !canRestore || (chooseCheckedList && shop.map { !pickup.canEditPrivateShoppingList($0.id) } == true)).frame(minHeight: 44)
                    .accessibilityLabel(ledgerFormat(kind == 2 ? "Restore %@" : "Reopen %@", line.name))
            }
        }
    }
}

private struct BuyAgainSource: Identifiable {
    let shop: ShoppingLedger
    let line: ShoppingLine
    var id: UUID { line.id }
}

private struct CheckedGroceryBuyAgain: View {
    @ObservedObject var model: LedgerModel
    let original: BuyAgainSource
    let authorized: @MainActor () -> Bool
    let close: () -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var canRead
    @State private var destinationID: UUID?
    @State private var reviewed: ShoppingLedger?

    private var sourceCurrent: Bool {
        canRead() && authorized() && model.workspace.shops.first { $0.id == original.shop.id }?.revisionID == original.shop.revisionID
    }
    private var choices: [ShoppingLedger] {
        model.workspace.shops.filter { $0.id != original.shop.id && pickup.canEditPrivateShoppingList($0.id) }
    }

    var body: some View {
        WorkingForm {
            if sourceCurrent {
                Section(tripFormat("Checked on %@", privateListLabel(original.shop, among: model.workspace.shops))) {
                    Text(verbatim: original.line.name).font(.headline)
                    if let date = original.line.checkedAt { Text(date, format: .dateTime.year().month().day().hour().minute()) }
                }
                if let reviewed {
                    Section(shoppingFormat("Add to %@", privateListLabel(reviewed, among: model.workspace.shops))) {
                        if let row = original.shop.previousGroceryRows.first(where: { $0.id == original.id }) {
                            Text(verbatim: row.name)
                            if !row.exclusions.isEmpty { Text(ledgerFormat("Exclusions: %@", row.exclusions.joined(separator: ", "))) }
                            if row.overlaps(in: reviewed).contains(where: { !$0.isChecked && !$0.isHandled }) {
                                Text(tripText("Already on this list. Adding it creates a separate grocery."))
                            }
                        }
                        Text(tripText("Set the new quantity on the receiving list."))
                        Button(shoppingText("Add selected items")) { Task { await apply(reviewed) } }
                            .disabled(!isCurrent(reviewed) || model.saving || model.hasPendingSave)
                            .accessibilityIdentifier("history.buyAgain.apply")
                        Button(tripText("Choose another list")) { self.reviewed = nil }
                    }
                } else {
                    Picker(tripText("Receiving list"), selection: $destinationID) {
                        Text(tripText("Choose a list")).tag(UUID?.none)
                        ForEach(choices) { list in Text(verbatim: privateListLabel(list, among: model.workspace.shops)).tag(Optional(list.id)) }
                    }.pickerStyle(.menu).accessibilityIdentifier("history.buyAgain.destination")
                    Button(tripText("Review grocery")) { reviewed = choices.first { $0.id == destinationID } }
                        .disabled(!choices.contains { $0.id == destinationID })
                        .accessibilityIdentifier("history.buyAgain.review")
                }
            } else { Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details.")) }
            LedgerSaveStatus(model: model, onRetried: close)
        }
        .navigationTitle(tripText("Buy again"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Close"), action: close) } }
    }

    private func isCurrent(_ target: ShoppingLedger) -> Bool {
        sourceCurrent && choices.first(where: { $0.id == target.id })?.revisionID == target.revisionID
    }

    private func apply(_ target: ShoppingLedger) async {
        let saved = await model.change(key: "buy-again-\(original.id)-\(target.revisionID)", reviewedPantryBasis: nil,
                              authorize: { isCurrent(target) }) { workspace in
            try workspace.buyCheckedGroceryAgain(lineID: original.id, from: original.shop.id, sourceRevision: original.shop.revisionID,
                                                 to: target.id, destinationRevision: target.revisionID)
        }
        if saved { close() }
    }
}
