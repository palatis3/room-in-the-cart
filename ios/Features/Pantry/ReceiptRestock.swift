import CoreDomain
import LocalStore
import SwiftUI

private func restockText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ReceiptRestock")
}

/// A new shopping need carries the chosen food name only. Receipt quantities, payments and stock
/// belong to the historical purchase. Reuse the ledger's import identity for a retry.
struct ReceiptRestockPreview {
    struct Destination: Equatable {
        let id: UUID
        let title: String
        let revision: UUID
        init(_ shop: ShoppingLedger) {
            id = shop.id
            title = shop.title
            revision = shop.revisionID
        }
    }
    let destination: Destination
    var title: String { destination.title }
    let additions: [String]
    let alreadyListed: [String]
    let draft: StagedListImport?
    let decisions: [UUID: ImportResolution]

    static func foodName(_ row: ReviewedReceiptDecision) -> String? {
        guard let name = row.selectableItemName, name.utf8.count <= 512 else { return nil }
        return name
    }

    static func make(rows: [ReviewedReceiptDecision], selected: Set<UUID>, shop: ShoppingLedger) throws -> Self {
        guard !selected.isEmpty, selected.isSubset(of: Set(rows.map(\.id))) else { throw LedgerError.stalePreview }
        let names = try rows.sorted(by: { $0.ordinal < $1.ordinal }).filter { selected.contains($0.id) }.map { row in
            guard let name = foodName(row) else { throw LedgerError.stalePreview }
            return name
        }
        return try make(names: names, shop: shop)
    }

    /// Both receipt and pantry reviews add names only, never an inferred quantity from the label.
    static func make(names: [String], shop: ShoppingLedger) throws -> Self {
        let openNames = Set(shop.lines.lazy.filter { !$0.isTrashed && !$0.isChecked && !$0.isHandled }.map { PantryRestockReview.normalized($0.name) })
        var seen = Set<String>()
        var additions: [String] = [], alreadyListed: [String] = []
        for name in names {
            guard !name.isEmpty, name.utf8.count <= 512, !name.contains(where: \.isNewline) else { throw LedgerError.stalePreview }
            let normalized = PantryRestockReview.normalized(name)
            guard seen.insert(normalized).inserted else { continue }
            if openNames.contains(normalized) { alreadyListed.append(name) } else { additions.append(name) }
        }
        guard !additions.isEmpty else {
            return Self(destination: Destination(shop), additions: [], alreadyListed: alreadyListed, draft: nil, decisions: [:])
        }
        var draft = try shop.stageImport(text: additions.joined(separator: "\n"), source: .selectedText)
        draft.lines = zip(draft.lines, additions).map { source, name in
            StagedImportLine(id: source.id, proposedLineID: source.proposedLineID, originalText: name,
                name: name, quantity: nil, unresolvedReason: "Review the quantity and unit.", duplicateLineIDs: [])
        }
        draft = try shop.refreshImportMatches(draft)
        let decisions = Dictionary(uniqueKeysWithValues: draft.lines.map { ($0.id, ImportResolution.addNew) })
        return Self(destination: Destination(shop), additions: additions, alreadyListed: alreadyListed, draft: draft, decisions: decisions)
    }
}

private struct ReceiptRestockScope: Equatable, Identifiable {
    let id: UUID
    let accessGeneration: UUID
    let adult: CapturePrivateIdentity
    let state: InventoryState
    let ledgerID: UUID
}

struct ReceiptRestockLink: View {
    @ObservedObject var model: PantryModel
    let header: ReviewedReceiptHeader
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var presented: ReceiptRestockScope?

    private var scope: ReceiptRestockScope? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.projection?.grantId == nil, header.purchaseDay != nil, model.permitsReceiptCopy(header),
              let state = model.snapshot?.state, let ledgerID = ledger.sourceWorkspaceID,
              ledger.ready, !ledger.hasPendingLedgerDeletion, pickup.ready, pickup.sourceWorkspaceID == state.workspaceID,
              let adult = CapturePrivateIdentity.current(access: access, household: household) else { return nil }
        return .init(id: model.generation, accessGeneration: access.generation, adult: adult, state: state, ledgerID: ledgerID)
    }

    var body: some View {
        Group {
            if let scope {
                Button { presented = scope } label: {
                    HistoryRouteLabel(restockText("Shop again from this receipt"), symbol: "cart.badge.plus",
                                      tint: DinnerTint.sage)
                }
                .accessibilityIdentifier("receipt.restock.open")
                .sheet(item: $presented) { review in
                    NavigationStack {
                        if self.scope == review {
                            ReceiptRestockEditor(model: model, header: header, state: review.state, authorized: { self.scope == review })
                        } else {
                            Text(putawayText("This receipt is unavailable."))
                        }
                    }
                }
            }
        }
        .onChange(of: scope) { _, current in if current != presented { presented = nil } }
    }
}

private struct ReceiptRestockEditor: View {
    private(set) var dates = ReceiptDateDisplay()
    @ObservedObject var model: PantryModel
    let header: ReviewedReceiptHeader
    let state: InventoryState
    let authorized: @MainActor () -> Bool
    @EnvironmentObject private var ledger: LedgerModel
    @EnvironmentObject private var pickup: PickupModel
    @EnvironmentObject private var navigation: NavigationRestorationModel
    @EnvironmentObject private var access: WorkspaceAccess
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [ReviewedReceiptDecision] = []
    @State private var selected = Set<UUID>()
    @State private var destination: UUID?
    @State private var newList = ShoppingLedger(title: ledgerText("Shopping list"))
    @State private var preview: ReceiptRestockPreview?
    @State private var savedTo: ReceiptRestockPreview.Destination?
    @State private var loading = true
    @State private var applying = false
    @State private var problem: String?
    private enum Focus: Hashable { case source, saved, problem }
    @AccessibilityFocusState private var focus: Focus?

    private var openShops: [ShoppingLedger] {
        ledger.workspace.shops.filter { pickup.canEditPrivateShoppingList($0.id) }
    }
    private var choices: [ShoppingLedger] { ledger.workspace.shops.isEmpty ? [newList] : openShops }
    private var target: ShoppingLedger? { choices.first { $0.id == destination } }

    var body: some View {
        ScrollViewReader { reader in
            form
                .onChange(of: preview != nil) { _, _ in
                    if problem == nil { reveal(.source, using: reader) }
                }
                .onChange(of: savedTo) { _, saved in
                    if saved != nil { reveal(.saved, using: reader) }
                }
                .onChange(of: problem) { _, message in
                    if message != nil { reveal(.problem, using: reader) }
                }
        }
        .privacySensitive().navigationTitle(restockText("Shop again"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(pantryText(savedTo == nil && preview?.additions.isEmpty != true ? "Cancel" : "Done")) { dismiss() }.disabled(applying) } }
        .interactiveDismissDisabled(applying)
        .task { await load() }
    }

    private func reveal(_ target: Focus, using reader: ScrollViewProxy) {
        reader.scrollTo(target, anchor: .top)
        focus = target
    }

    private var form: some View {
        WorkingForm {
            if authorized(), let savedTo {
                Section {
                    HistoryPanel(String(format: restockText("Added to %@"), listLabel(savedTo)),
                                 detail: pantryText("Set quantities on your shopping list."),
                                 pose: .checked, tint: DinnerTint.sage, acknowledgement: preview?.additions.count)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("receipt.restock.saved")
                        .accessibilityFocused($focus, equals: .saved)
                        .id(Focus.saved)
                    openListButton(savedTo, requiresRevision: false)
                        .buttonStyle(PrimaryAction())
                    if let preview {
                        ForEach(preview.additions, id: \.self) { name in
                            Text(verbatim: name).font(.headline)
                        }
                    }
                }
            } else if authorized() {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: header.merchant).marketJournalTitle(.title3)
                        Text(dates.storedPurchaseDay(header.purchaseDay, recordedAt: header.date))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        if preview == nil {
                            ReceiptPerforation()
                            Text(restockText("Choose food names for a new shopping need. Set amounts on your list."))
                                .font(.subheadline)
                        }
                    }
                    .receiptSlip()
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused($focus, equals: .source)
                    .id(Focus.source)
                }
                if loading {
                    ProgressView(pantryText("Working…"))
                } else if let preview {
                    Section {
                        if preview.additions.isEmpty { Text(restockText("No new items to add.")) }
                        ForEach(preview.additions, id: \.self) { Text(verbatim: $0).font(.headline) }
                    } header: {
                        let name = listLabel(preview.destination)
                        HistoryHeading(preview.additions.isEmpty ? name : String(format: restockText("Will add to %@"), name),
                                       symbol: preview.additions.isEmpty ? "list.bullet" : "cart.badge.plus")
                    }
                    if !preview.alreadyListed.isEmpty {
                        Section {
                            ForEach(preview.alreadyListed, id: \.self) { Text(verbatim: $0) }
                        } header: {
                            HistoryHeading(restockText("Already on this list"), symbol: "list.bullet")
                        }
                    }
                    if preview.additions.isEmpty {
                        openListButton(preview.destination, requiresRevision: true)
                    }
                    Button(restockText("Change selection")) { self.preview = nil; problem = nil }
                        .disabled(applying || ledger.hasPendingSave).frame(minHeight: 44)
                    if preview.draft != nil {
                        Button(restockText("Add to shopping list")) { Task { await apply(preview) } }
                            .buttonStyle(PrimaryAction())
                            .disabled(applying || ledger.saving || ledger.hasPendingSave || pickup.saving || pickup.hasPendingSave)
                            .accessibilityIdentifier("receipt.restock.apply")
                    }
                } else if !rows.isEmpty {
                    if choices.isEmpty {
                        Text(restockText("Open a new shopping list in Shop, then return to this receipt."))
                    } else {
                        Picker(restockText("Shopping list"), selection: $destination) {
                            Text(restockText("Choose a list")).tag(UUID?.none)
                            ForEach(choices) { shop in Text(verbatim: privateListLabel(shop, among: choices)).tag(Optional(shop.id)) }
                        }
                        if ledger.workspace.shops.isEmpty { Text(restockText("Your first list will be created when you add these items.")) }
                        Section {
                            ForEach(rows) { row in
                                Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { isOn in
                                    if isOn { selected.insert(row.id) } else { selected.remove(row.id) }
                                })) { Text(verbatim: row.name).fixedSize(horizontal: false, vertical: true) }
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("receipt.restock.food.\(row.ordinal)")
                            }
                        } header: {
                            HistoryHeading(pantryFormat("Selected lines · %@ of %@", selected.count.formatted(), rows.count.formatted()),
                                           symbol: "checklist")
                        }
                        Button(restockText("Review shopping items")) {
                            guard let target, authorized() else { return }
                            do { preview = try .make(rows: rows, selected: selected, shop: target); problem = nil }
                            catch { problem = restockText("The selection changed. Review the items again.") }
                        }
                        .buttonStyle(PrimaryAction())
                        .disabled(selected.isEmpty || target == nil).accessibilityIdentifier("receipt.restock.review")
                    }
                } else if problem == nil {
                    Text(restockText("This receipt has no food names to add to a shopping list."))
                }
            }
            if authorized(), let problem {
                Text(problem).foregroundStyle(Theme.warning)
                    .accessibilityFocused($focus, equals: .problem)
                    .id(Focus.problem)
                if rows.isEmpty && savedTo == nil {
                    Button(pantryText("Try again")) { Task { await load() } }.disabled(loading).frame(minHeight: 44)
                }
            }
        }
    }

    private func listLabel(_ reviewed: ReceiptRestockPreview.Destination) -> String {
        guard let current = ledger.workspace.shops.first(where: { $0.id == reviewed.id }) else { return reviewed.title }
        return privateListLabel(current, among: ledger.workspace.shops)
    }

    private func openListButton(_ reviewed: ReceiptRestockPreview.Destination, requiresRevision: Bool) -> some View {
        Button(String(format: restockText("Open %@"), listLabel(reviewed))) {
            Task {
                let actor = access.localActorID
                guard !applying, let workspace = ledger.sourceWorkspaceID else { return }
                let current: @MainActor () -> Bool = {
                    authorized() && access.localActorID == actor && ledger.sourceWorkspaceID == workspace &&
                    pickup.ready && !pickup.saving && !pickup.hasPendingSave &&
                    openShops.contains { $0.id == reviewed.id && (!requiresRevision || $0.revisionID == reviewed.revision) }
                }
                guard current() else { problem = restockText("The selection changed. Review the items again."); return }
                applying = true
                defer { applying = false }
                if ledger.shop?.id != reviewed.id { await ledger.selectShop(reviewed.id, authorize: current) }
                guard current(), ledger.shop?.id == reviewed.id else {
                    problem = ledger.error ?? restockText("The selection changed. Review the items again.")
                    return
                }
                dismiss()
                navigation.setPath([.shoppingList(actorID: actor, workspaceID: workspace, shopID: reviewed.id)], for: .shop)
                navigation.select(.shop)
            }
        }
        .disabled(applying || ledger.saving || ledger.hasPendingSave || pickup.saving || pickup.hasPendingSave)
        .accessibilityIdentifier("receipt.restock.destination")
    }

    private func load() async {
        guard authorized() else { return }
        loading = true
        defer { loading = false }
        do {
            guard try await model.savedReceipt(id: header.id) == header else { throw LedgerError.stalePreview }
            var collected: [ReviewedReceiptDecision] = []
            var page: [ReviewedReceiptDecision]
            repeat {
                try Task.checkCancellation()
                guard authorized() else { throw LedgerError.stalePreview }
                page = try await model.currentPurchaseDecisions(header, after: collected.last?.id, expected: state)
                collected.append(contentsOf: page)
            } while page.count == 50
            guard authorized(), !Task.isCancelled else { return }
            rows = collected.filter { ReceiptRestockPreview.foodName($0) != nil }.sorted { $0.ordinal < $1.ordinal }
            destination = choices.first(where: { $0.id == ledger.workspace.selectedShopID })?.id ?? (choices.count == 1 ? choices.first?.id : nil)
            problem = nil
        } catch {
            if authorized(), !Task.isCancelled { problem = putawayText("Could not load receipt decisions.") }
        }
    }

    private func apply(_ review: ReceiptRestockPreview) async {
        guard !applying, authorized(), let draft = review.draft, let shop = target,
              shop.id == draft.shopID, shop.title == review.title, shop.revision == draft.baseRevision else {
            preview = nil; problem = restockText("The selection changed. Review the items again."); return
        }
        applying = true
        defer { applying = false }
        do {
            guard try await model.savedReceipt(id: header.id) == header, authorized() else { throw LedgerError.stalePreview }
        } catch {
            preview = nil
            problem = putawayText("This receipt is unavailable.")
            return
        }
        let creating = shop.id == newList.id
        // Capture the original destination. The ledger calls this closure again after encoding and
        // before committing, including on a pending-save retry.
        let check: @MainActor () -> Bool = {
            authorized() && !pickup.saving && !pickup.hasPendingSave &&
            (creating ? ledger.workspace.shops.isEmpty : openShops.contains { $0.id == shop.id && $0.title == review.title && $0.revisionID == shop.revisionID })
        }
        let saved = await ledger.change(key: "receipt-restock-\(draft.id)", reviewedPantryBasis: nil, authorize: check) { workspace in
            if creating {
                guard workspace.shops.isEmpty else { throw LedgerError.stalePreview }
                var first = shop
                try first.commitImport(draft, decisions: review.decisions)
                workspace.shops.append(first)
                workspace.selectedShopID = first.id
            } else {
                guard let index = workspace.shops.firstIndex(where: { $0.id == shop.id }) else { throw LedgerError.stalePreview }
                try workspace.shops[index].commitImport(draft, decisions: review.decisions)
            }
        }
        guard authorized() else { return }
        if saved { savedTo = review.destination }
        else if ledger.hasPendingSave { problem = restockText("This save is unconfirmed. Check the pending change in Shop before adding again.") }
        else { preview = nil; problem = restockText("The list could not be updated. Review your selection again.") }
    }
}
