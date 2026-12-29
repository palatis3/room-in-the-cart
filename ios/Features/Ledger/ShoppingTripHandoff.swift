import SwiftUI
import CoreDomain

/// An allowlist projection used by both selection and the plain-text handoff.
/// No source lines, personal notes, dinner names or price evidence leave here.
struct TripHandoffRow: Identifiable, Equatable {
    let id: UUID
    let name: String
    let amount: String?
    let packNote: String?

    static func outstanding(in shop: ShoppingLedger, excluding: Set<UUID> = []) -> [Self] {
        guard let rows = try? shop.shoppingKitRows() else { return [] }
        let sources = Dictionary(uniqueKeysWithValues: shop.lines.map { ($0.id, $0) })
        let packages = shop.itemPackages
        let contributions = Dictionary(grouping: shop.contributions.filter { $0.removedAt == nil }, by: \.lineID)
        return rows.compactMap { row in
            guard !excluding.contains(row.id), let line = sources[row.id], !line.isHandled, !line.isChecked, !line.isTrashed else { return nil }
            let measure = row.quantity.map { TripMeasure(need: $0, packages: packages[line.id] ?? []) }
            var amount: String?
            if let measure {
                var remaining = measure.need.amount
                if let pick = line.tripPick {
                    guard let picked = try? pick.amount.converted(to: measure.need.unit),
                          let rest = try? remaining.subtractingClampedToZero(picked) else { return nil }
                    remaining = rest
                }
                guard remaining > .zero else { return nil }
                amount = measure.display(remaining)
            } else if let pick = line.packagePick {
                let need = GroceryPackageCount(reviewedSources: contributions[line.id] ?? [])
                guard let remaining = need?.remaining(after: pick) else { return nil }
                amount = remaining.shoppingLabel
            } else {
                amount = ShoppingLedger.shoppingLabelWithoutTotal(for: line, sources: contributions[line.id] ?? [])
            }
            return Self(id: line.id, name: line.name, amount: amount, packNote: measure?.packNote)
        }
    }

    func text(includePack: Bool) -> String {
        [name, amount, includePack ? packNote : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Preview amounts use the same outstanding quantities that go into the copy.
private struct TripRemainingRow: View {
    let row: TripHandoffRow
    var stores: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let amount = row.amount {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: row.name).fixedSize()
                        Spacer(minLength: 0)
                        Text(verbatim: amount).fontWeight(.semibold).monospacedDigit().fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: row.name)
                        Text(verbatim: amount).fontWeight(.semibold).monospacedDigit()
                    }
                }
            } else {
                Text(verbatim: row.name)
            }
            if !stores.isEmpty {
                Text(verbatim: stores.joined(separator: " · ")).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// A list copy is a one-time selection. Keep the grocery name, empty space and
/// checkmark on one target, with the value and action of a single native toggle.
private struct TripCopySelectionStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 12) {
                configuration.label
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(configuration.isOn ? Theme.action : Theme.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
        }
    }
}

struct TripHandoffEntry: View {
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dynamicTypeSize) private var typeSize
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var access: WorkspaceAccess
    @State private var selected: Set<UUID> = []
    @State private var includePack: Set<UUID> = []
    @State private var preview: Preview?
    @State private var sharing = false
    private struct Preview { let revision: UUID; let rows: [TripHandoffRow]; let text: String }

    init(model: LedgerModel, shopID: UUID) {
        self.model = model
        self.shopID = shopID
    }

    var body: some View {
        Group {
            if authorize(), let shop = model.shop, shop.id == shopID {
                let status = dinnerPantry.status(in: shop, ledger: model)
                let rows = TripHandoffRow.outstanding(in: shop, excluding: status.excludedFromBuying)
                if let preview, preview.revision == shop.revisionID, preview.rows == rows {
                    WorkingForm {
                        Section(tripText("Message preview")) {
                            Text(verbatim: preview.text)
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .shopPaper()
                                .accessibilityIdentifier("tripShareBody")
                            Text(tripText("The recipient can read this copy without the app. Later changes stay on your list."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        Button(tripText("Choose how to send")) {
                            if authorize(), model.shop?.id == shopID, model.shop?.revisionID == preview.revision,
                               !model.saving, !model.hasPendingSave { sharing = true }
                        }.buttonStyle(PrimaryAction())
                        .disabled(model.saving || model.hasPendingSave)
                        Button(tripText("Edit selection")) { self.preview = nil }
                    }
                    .sheet(isPresented: $sharing) {
                        if authorize(), model.shop?.id == shopID, preview.rows == rows, model.shop?.revisionID == preview.revision {
                            PickupActivitySheet(text: preview.text) { _, _ in sharing = false }
                        }
                    }
                } else {
                    selectionForm(shop, status: status, rows: rows)
                }
            }
        }
        .privacySensitive()
        .navigationTitle(tripText("Share selected items")).navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.shop.map { dinnerPantry.status(in: $0, ledger: model).excludedFromBuying }) { _, excluded in
            selected.subtract(excluded ?? [])
            includePack.subtract(excluded ?? [])
            preview = nil
            sharing = false
        }
        .onChange(of: model.shop?.revisionID) { _, _ in preview = nil; sharing = false }
    }

    private func selectionForm(_ shop: ShoppingLedger, status: ShoppingDinnerPantry.Status,
                               rows: [TripHandoffRow]) -> some View {
        let count = rows.lazy.filter { selected.contains($0.id) }.count
        return WorkingForm {
            ShopHeading(shop.title, detail: shopText("Send a dated copy of the items you select. Your notes and prices stay private."), pose: .share)
            DinnerPantryReviewSection(shopID: shop.id, reviews: status.pending)
            if let client = GuestErrandClient.approved, !model.isRecoveredCopy, !household.guardianChildOnly,
               household.projection?.grantId == nil, let workspace = model.sourceWorkspaceID,
               let persona = CapturePrivateIdentity.current(access: access, household: household)?.mealFeedbackOwner {
                NavigationLink {
                    GuestErrandView(model: model, vault: GuestErrandVault(workspace: workspace, shop: shopID,
                                    origin: client.origin, persona: persona),
                                    revision: shop.revisionID, ids: rows.filter { selected.contains($0.id) }.map(\.id))
                } label: {
                    ShopActionLabel(errandText("Preview or manage a helper link"), systemImage: "link")
                }
            }
            if !rows.isEmpty {
                NavigationLink {
                    DepartmentHandoffView(model: model, shopID: shopID)
                } label: {
                    ShopActionLabel(tripText("Send checklist copies by department"), systemImage: "person.2")
                }
                Section {
                    ForEach(rows) { row in
                        Toggle(isOn: binding(row.id, in: $selected)) {
                            TripRemainingRow(row: row).accessibilityLabel(row.text(includePack: false))
                        }
                        if selected.contains(row.id), let pack = row.packNote {
                            Toggle(tripFormat("Include %@", pack), isOn: binding(row.id, in: $includePack))
                                .font(.subheadline).padding(.leading, 12)
                                .accessibilityLabel(Text(verbatim: tripFormat("Include %@", pack) + ", " + row.name))
                        }
                    }
                } header: {
                    Text(tripText("Select outstanding items"))
                }
                .toggleStyle(TripCopySelectionStyle())
                if typeSize.isAccessibilitySize { previewAction(shop, rows: rows, count: count) }
            } else if status.pending.isEmpty {
                Text(shoppingText("No items left to pick."))
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !typeSize.isAccessibilitySize && !rows.isEmpty {
                previewAction(shop, rows: rows, count: count).padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
        }
    }

    private func previewAction(_ shop: ShoppingLedger, rows: [TripHandoffRow], count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(shopFormat("Selected · %lld of %lld", Int64(count), Int64(rows.count)))
                .font(.subheadline.weight(.semibold)).monospacedDigit()
            Button(tripText("Preview message")) {
                let content = rows.filter { selected.contains($0.id) }.map { $0.text(includePack: includePack.contains($0.id)) }
                guard authorize(), !content.isEmpty, model.shop?.id == shopID, model.shop?.revisionID == shop.revisionID else { return }
                let date = Date().formatted(date: .long, time: .omitted)
                let text = ([tripFormat("Shopping list copy · %@", date)] + content).joined(separator: "\n")
                preview = Preview(revision: shop.revisionID, rows: rows, text: text)
            }.buttonStyle(PrimaryAction()).disabled(count == 0)
        }
    }

    private func binding(_ id: UUID, in set: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) }, set: { checked in
            if checked { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }
}

struct TripNextStoreEntry: View {
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    @State private var name = ""
    @FocusState private var editing: Bool
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss

    init(model: LedgerModel, shopID: UUID) {
        self.model = model
        self.shopID = shopID
    }

    var body: some View {
        WorkingForm {
            if authorize(), let shop = model.shop, shop.id == shopID {
                let status = dinnerPantry.status(in: shop, ledger: model)
                let store = name.trimmingCharacters(in: .whitespacesAndNewlines)
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: shop.title).marketJournalTitle(.title2)
                        if !shop.currentStop.name.isEmpty {
                            Text(shopFormat("Current stop · %@", shop.currentStop.name))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                    }
                    WorkingField(tripText("Store name"), onTitleTap: { editing = true }) {
                        TextField(tripText("Store name"), text: $name, prompt: Text(verbatim: ""))
                            .textFieldStyle(WorkingInputStyle())
                            .focused($editing).submitLabel(.done)
                    }
                    let stores = Set(shop.lines.flatMap { $0.preferredStores ?? [] } + [shop.currentStop.name])
                        .filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                    if !stores.isEmpty {
                        Menu(tripText("Choose a saved store")) {
                            ForEach(stores, id: \.self) { saved in Button(saved) { name = saved; editing = false } }
                        }
                    }
                    if store.utf8.count > 512 {
                        Text(shopText("Use a shorter store name.")).foregroundStyle(Theme.error)
                    }
                    if !store.isEmpty {
                        Text(shopText("Starting a new stop keeps your picks. Items you couldn’t find can appear again."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    Button(tripText("Start this stop")) {
                        editing = false
                        Task {
                            if await model.editShop(key: "trip-stop-\(shop.id)", shopID: shop.id,
                                authorize: { authorize() && model.shop?.id == shopID }, { current in
                                    try current.startShoppingStop(named: store, expectedRevision: shop.revisionID)
                                }) { dismiss() }
                        }
                    }.buttonStyle(PrimaryAction()).disabled(store.isEmpty || store.utf8.count > 512 || model.saving || model.hasPendingSave)
                }
                if model.hasPendingSave || model.error != nil { LedgerSaveStatus(model: model, onRetried: { dismiss() }) }
                NavigationLink {
                    SkippedStoreView(model: model, shopID: shopID, suggested: store)
                } label: {
                    ShopActionLabel(tripText("Preview skipping a store"), systemImage: "map")
                }
                .accessibilityIdentifier("trip.skipPreview")
                remainingItems(shop, store: store, excluding: status.excludedFromBuying)
            }
        }.navigationTitle(tripText("Next store")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "tripStoreKeyboardDone") { editing = false }
    }

    @ViewBuilder private func remainingItems(_ shop: ShoppingLedger, store: String, excluding: Set<UUID>) -> some View {
        let byID = Dictionary(uniqueKeysWithValues: shop.lines.map { ($0.id, $0) })
        let rows = TripHandoffRow.outstanding(in: shop, excluding: excluding).filter { row in
            guard let line = byID[row.id] else { return false }
            return !shop.isLeftForNextTrip(line) && line.eligibleForStop(named: store)
        }
        let titles = [tripText("Unassigned groceries"), tripText("Store-specific items"), tripText("Either store")]
        let groups = Dictionary(grouping: rows) { min(byID[$0.id]?.preferredStores?.count ?? 0, 2) }
        if !store.isEmpty {
            Text(shopFormat("To pick at %@ · %lld", store, Int64(rows.count))).font(.headline).monospacedDigit()
        }
        ForEach([1, 2, 0], id: \.self) { group in
            if let choices = groups[group] {
                Section(titles[group]) {
                    ForEach(choices) { row in
                        TripRemainingRow(row: row, stores: byID[row.id]?.preferredStores ?? [])
                    }
                }
            }
        }
    }
}

/// Compares only the shopper's explicitly selected stops. Store preferences describe
/// where a line was listed, never stock or a route the shopper has agreed to take.
struct SkippedStorePreview {
    enum Group: CaseIterable {
        case stranded, alternatives, outsidePlan, unassigned
        var title: String {
            switch self {
            case .stranded: tripText("Would lose its last planned store")
            case .alternatives: tripText("Still has a planned store")
            case .outsidePlan: tripText("Already outside the plan")
            case .unassigned: tripText("Unassigned groceries")
            }
        }
    }
    struct Item: Identifiable {
        let row: TripHandoffRow
        let stores: [String]
        var id: UUID { row.id }
    }
    private(set) var groups: [Group: [Item]] = [:]

    init?(shop: ShoppingLedger, remaining: Set<String>, skipping: String, excluding: Set<UUID>) {
        let planned = Set(remaining.map { $0.lowercased() })
        let skipped = skipping.lowercased()
        guard !skipped.isEmpty, planned.contains(skipped) else { return nil }
        let lines = Dictionary(uniqueKeysWithValues: shop.lines.map { ($0.id, $0) })
        for row in TripHandoffRow.outstanding(in: shop) {
            guard !excluding.contains(row.id), let line = lines[row.id], !shop.isLeftForNextTrip(line) else { continue }
            let assigned = line.preferredStores ?? []
            let matched = assigned.filter { planned.contains($0.lowercased()) }
            let other = matched.filter { $0.lowercased() != skipped }
            let group: Group
            if assigned.isEmpty { group = .unassigned }
            else if !other.isEmpty { group = .alternatives }
            else if !matched.isEmpty { group = .stranded }
            else { group = .outsidePlan }
            groups[group, default: []].append(Item(row: row, stores: group == .alternatives ? other : assigned))
        }
    }
}

private struct SkippedStoreView: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    let suggested: String
    @Environment(\.shoppingListAuthorization) private var authorize
    @State private var entered: [String] = []
    @State private var remaining = Set<String>()
    @State private var skipping = ""
    @State private var newStore = ""
    @FocusState private var editing: Bool
    private var pantry = ShoppingDinnerPantry()

    init(model: LedgerModel, shopID: UUID, suggested: String) {
        self.model = model
        self.shopID = shopID
        self.suggested = suggested
    }

    var body: some View {
        WorkingForm {
            if authorize(), let shop = model.shop, shop.id == shopID {
                let candidates = storeChoices(shop)
                let selected = candidates.filter { remaining.contains($0.lowercased()) }
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: shop.title).marketJournalTitle(.title2)
                        Text(tripText("Choose only the stops you still plan to visit. This preview leaves your list and current stop unchanged."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    ForEach(candidates, id: \.self) { name in
                        Toggle(isOn: selection(for: name)) { Text(verbatim: name) }
                            .frame(minHeight: 44)
                    }
                    let name = newStore.trimmingCharacters(in: .whitespacesAndNewlines)
                    WorkingField(tripText("Another planned store"), onTitleTap: { editing = true }) {
                        TextField(tripText("Another planned store"), text: $newStore, prompt: Text(verbatim: ""))
                            .textFieldStyle(WorkingInputStyle())
                            .focused($editing).submitLabel(.done)
                    }
                    if name.utf8.count > 512 { Text(shopText("Use a shorter store name.")).foregroundStyle(Theme.error) }
                    Button(tripText("Include this store")) {
                        if !candidates.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) { entered.append(name) }
                        remaining.insert(name.lowercased())
                        newStore = ""
                        editing = false
                    }
                    .disabled(name.isEmpty || name.utf8.count > 512)
                } header: { Text(tripText("Remaining planned stops")) }
                if !selected.isEmpty {
                    Section {
                        Picker(tripText("Preview skipping"), selection: $skipping) {
                            Text(tripText("Choose a stop")).tag("")
                            ForEach(selected, id: \.self) { name in Text(verbatim: name).tag(name.lowercased()) }
                        }
                        .accessibilityIdentifier("trip.skipChoice")
                    } footer: { Text(tripText("Based on your store preferences. Store stock is unknown.")) }
                }
                if selected.contains(where: { $0.lowercased() == skipping }) {
                    let status = pantry.status(in: shop, ledger: model)
                    let excluded = status.excludedFromBuying
                    if let result = SkippedStorePreview(shop: shop, remaining: Set(selected), skipping: skipping, excluding: excluded) {
                        ForEach(SkippedStorePreview.Group.allCases, id: \.self) { group in
                            let items = result.groups[group] ?? []
                            if !items.isEmpty || group == .stranded {
                                Section(group.title) {
                                    if items.isEmpty { Text(tripText("No groceries would lose a planned store.")).font(.headline) }
                                    ForEach(items) { item in
                                        TripRemainingRow(row: item.row, stores: item.stores)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }.navigationTitle(tripText("Preview skipping a store")).navigationBarTitleDisplayMode(.inline)
        .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "tripSkipKeyboardDone") { editing = false }
    }

    private func storeChoices(_ shop: ShoppingLedger) -> [String] {
        let names = shop.lines.filter { !$0.isTrashed && !$0.isHandled }.flatMap { $0.preferredStores ?? [] }
            + [shop.currentStop.name, suggested] + entered
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func selection(for store: String) -> Binding<Bool> {
        let key = store.lowercased()
        return Binding(get: { remaining.contains(key) }, set: { included in
            if included { remaining.insert(key) }
            else {
                remaining.remove(key)
                if skipping == key { skipping = "" }
            }
        })
    }
}

/// A local, one-time snapshot of reviewed rows. No connected permissions or claims are created.
struct DepartmentChecklist: Equatable, Identifiable {
    let department: String
    let rows: [TripHandoffRow]
    var id: String { department }
    var title: String { department.isEmpty ? ledgerText("No aisle assigned") : department }

    static func outstanding(in shop: ShoppingLedger, layout: LedgerListLayout, excluding: Set<UUID>) -> [Self] {
        let rows = Dictionary(uniqueKeysWithValues: TripHandoffRow.outstanding(in: shop, excluding: excluding).map { ($0.id, $0) })
        var grouped: [String: [TripHandoffRow]] = [:]
        var order: [String] = []
        for line in layout.groups(shop: shop, excluding: excluding).flatMap(\.lines) {
            guard let row = rows[line.id], shop.outcomeAtCurrentStop(line) == nil,
                  line.eligibleForStop(named: shop.currentStop.name) else { continue }
            let department = layout.department(for: line, in: shop).trimmingCharacters(in: .whitespacesAndNewlines)
            if grouped[department] == nil { order.append(department) }
            grouped[department, default: []].append(row)
        }
        return order.map { Self(department: $0, rows: grouped[$0] ?? []) }
    }

    static func copy(for selected: Set<UUID>, from sections: [Self], heading: String, date: Date) -> String? {
        var lines: [String] = []
        for section in sections {
            let rows = section.rows.filter { selected.contains($0.id) }
            if !rows.isEmpty {
                lines.append(section.title)
                lines += rows.map { $0.text(includePack: false) }
            }
        }
        guard !lines.isEmpty else { return nil }
        return ([heading, date.formatted(date: .long, time: .shortened)] + lines).joined(separator: "\n")
    }
}

private struct DepartmentHandoffView: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    @Environment(\.shoppingListAuthorization) private var authorize
    @State private var assignments: [UUID: Int] = [:]
    @State private var preview: DatedPair?
    @State private var sharing: Int?
    private var pantry = ShoppingDinnerPantry()

    init(model: LedgerModel, shopID: UUID) {
        self.model = model
        self.shopID = shopID
    }

    private struct DatedPair {
        let revision: UUID
        let sections: [DepartmentChecklist]
        let first: String
        let second: String
    }
    private func label(_ slot: Int) -> String {
        slot == 1 ? tripText("First shopper") : tripText("Second shopper")
    }

    var body: some View {
        WorkingForm {
            if authorize(), let shop = model.shop, shop.id == shopID {
                let status = pantry.status(in: shop, ledger: model)
                let sections = DepartmentChecklist.outstanding(in: shop, layout: model.workspace.listLayout,
                    excluding: status.excludedFromBuying)
                Group {
                    if let preview, preview.revision == shop.revisionID, preview.sections == sections {
                        Text(tripText("Each copy is dated. Later changes require a new selection."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        ForEach(1...2, id: \.self) { slot in
                            Section(label(slot)) {
                                Text(verbatim: slot == 1 ? preview.first : preview.second)
                                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .shopPaper()
                                Button {
                                    guard authorize(), model.shop?.id == shopID, model.shop?.revisionID == preview.revision,
                                          !model.saving, !model.hasPendingSave else { return }
                                    sharing = slot
                                } label: {
                                    ShopActionLabel(tripText("Choose how to send"), systemImage: "square.and.arrow.up")
                                }
                                .accessibilityValue(label(slot))
                                .disabled(model.saving || model.hasPendingSave)
                            }
                        }
                        Button(tripText("Edit selection")) { self.preview = nil }
                    } else {
                        DinnerPantryReviewSection(shopID: shop.id, reviews: status.pending)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: shop.title).marketJournalTitle(.title2)
                            if !shop.currentStop.name.isEmpty {
                                Text(shopFormat("Current stop · %@", shop.currentStop.name)).font(.subheadline)
                            }
                            Text(tripText("Choose departments for each shopper. Each person gets a dated copy. Changes they make won’t update your list."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        if sections.isEmpty && status.pending.isEmpty {
                            Text(tripText("Nothing else to pick at this stop."))
                        } else if sections.count == 1 {
                            Text(shopText("You need two departments to split checklists. Go back to share individual items."))
                        } else if sections.count > 1 {
                            assignmentsForm(shop, sections: sections)
                        }
                    }
                }
                .onChange(of: sections) { _, _ in reset() }
                .onChange(of: shop.revisionID) { _, _ in reset() }
                .sheet(isPresented: Binding(get: { sharing != nil }, set: { if !$0 { sharing = nil } })) {
                    if authorize(), model.shop?.id == shopID, let slot = sharing, let preview,
                       preview.sections == sections, preview.revision == model.shop?.revisionID {
                        PickupActivitySheet(text: slot == 1 ? preview.first : preview.second) { _, _ in sharing = nil }
                    }
                }
            }
        }.navigationTitle(tripText("Split by department")).navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
    }

    @ViewBuilder private func assignmentsForm(_ shop: ShoppingLedger, sections: [DepartmentChecklist]) -> some View {
        ForEach(sections) { section in
            Section {
                Picker(tripText("Shopper"), selection: Binding(get: {
                    section.rows.first.flatMap { assignments[$0.id] } ?? 0
                }, set: { slot in
                    for row in section.rows { assignments[row.id] = slot == 0 ? nil : slot }
                })) {
                    Text(tripText("Leave out")).tag(0)
                    Text(label(1)).tag(1)
                    Text(label(2)).tag(2)
                }
                .accessibilityLabel(Text(verbatim: tripText("Shopper") + ", " + section.title))
                ForEach(section.rows) { row in TripRemainingRow(row: row) }
            } header: {
                Text(verbatim: section.title).textCase(nil)
            }
        }
        let first = ids(1)
        let second = ids(2)
        Section {
            if first.isEmpty || second.isEmpty {
                Text(shopText("Choose at least one department for each shopper."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            Button(tripText("Preview both checklists")) {
                let date = Date()
                guard authorize(), model.shop?.id == shopID, model.shop?.revisionID == shop.revisionID,
                      let a = DepartmentChecklist.copy(for: first, from: sections, heading: label(1), date: date),
                      let b = DepartmentChecklist.copy(for: second, from: sections, heading: label(2), date: date) else { return }
                preview = DatedPair(revision: shop.revisionID, sections: sections, first: a, second: b)
            }.buttonStyle(PrimaryAction()).disabled(first.isEmpty || second.isEmpty)
        }
    }

    private func ids(_ slot: Int) -> Set<UUID> { Set(assignments.compactMap { $0.value == slot ? $0.key : nil }) }
    private func reset() { assignments = [:]; preview = nil; sharing = nil }
}
