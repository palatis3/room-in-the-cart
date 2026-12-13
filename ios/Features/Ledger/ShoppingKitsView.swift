import SwiftUI
import CoreDomain

struct ShoppingKitsView: View {
    @Environment(\.shoppingListAuthorization) private var authorize
    @ObservedObject var model: LedgerModel
    let shopID: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var toDelete: ShoppingKit?
    var body: some View {
        JournalList {
            if let shop = model.shop, shop.id == shopID {
                NavigationLink {
                    ShoppingKitEditor(model: model, shop: shop, original: nil)
                } label: {
                    ShopActionLabel(shoppingText("Save a kit from this list"), detail: ledgerText("Choose groceries you want to reuse together."), systemImage: "square.stack")
                }
                .accessibilityLabel(shoppingText("Save a kit from this list"))
                .disabled(model.saving || model.hasPendingSave)
            }
            if model.error != nil || model.hasPendingSave { LedgerSaveStatus(model: model) }
            ForEach(model.workspace.shoppingLists.kits) { kit in
                if let shop = model.shop, shop.id == shopID {
                    Section(kit.name) {
                        NavigationLink {
                            ShoppingKitReview(model: model, shop: shop, kit: kit)
                        } label: {
                            ShopActionLabel(shoppingText("Review for this pickup"), detail: preview(kit), systemImage: "basket")
                        }
                        NavigationLink { ShoppingKitEditor(model: model, shop: shop, original: kit) } label: {
                            Label(shoppingText("Edit kit"), systemImage: "pencil")
                                .frame(minHeight: 44)
                        }
                        Button(role: .destructive) { toDelete = kit } label: {
                            Label(shoppingText("Delete kit"), systemImage: "trash")
                                .frame(minHeight: 44)
                        }.disabled(model.saving || model.hasPendingSave)
                    }
                } else if model.shop == nil && shopID == nil {
                    Section(kit.name) {
                        ForEach(kit.rows) { row in
                            ShoppingIntentLabel(row: row)
                            if row.optional { Text(shoppingText("Optional")) }
                        }
                    }
                }
            }
        }.listStyle(.plain).navigationTitle(shoppingText("Shopping kits"))
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(ledgerText("Done")) { dismiss() } } }
        .confirmationDialog(shoppingText("Delete kit?"), isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete) { kit in
            Button(shoppingText("Delete kit"), role: .destructive) {
                Task { _ = await model.change(key: "delete-kit-\(kit.id)", reviewedPantryBasis: nil, authorize: authorize) { try $0.shoppingLists.deleteKit(kit) } }
            }
        } message: { kit in
            Text(verbatim: kit.name)
        }
    }

    private func preview(_ kit: ShoppingKit) -> String {
        let names = kit.rows.prefix(3).map(\.name)
        guard kit.rows.count > names.count else { return names.formatted(.list(type: .and)) }
        return shopFormat("%@ · %lld more", names.joined(separator: ", "), Int64(kit.rows.count - names.count))
    }
}

struct ShoppingIntentLabel: View {
    let row: ShoppingKitRow
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            GroceryNameAndAmount(name: row.name, amount: row.quantity.map { ledgerQuantity($0) })
            if !row.notes.isEmpty { Text(verbatim: row.notes).font(.subheadline).foregroundStyle(Theme.secondary) }
            if !row.exclusions.isEmpty {
                Text(ledgerFormat("Exclusions: %@", row.exclusions.joined(separator: ", ")))
                    .font(.subheadline)
            }
        }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
    }
}

private struct ShoppingKitEditor: View {
    @Environment(\.shoppingListAuthorization) private var authorize
    @ObservedObject var model: LedgerModel
    @State private var original: ShoppingKit?
    @State private var shop: ShoppingLedger
    @State private var draft: ShoppingKit
    @State private var selected: Set<UUID>
    @Environment(\.dismiss) private var dismiss

    init(model: LedgerModel, shop: ShoppingLedger, original: ShoppingKit?) {
        self.model = model
        _shop = State(initialValue: shop)
        _original = State(initialValue: original)
        var kit = original ?? ShoppingKit(name: "", rows: [])
        let existing = Set(kit.rows.map(\.id))
        let listRows = (try? shop.shoppingKitRows()) ?? []
        kit.rows.append(contentsOf: listRows.filter { !existing.contains($0.id) })
        _draft = State(initialValue: kit)
        _selected = State(initialValue: Set(original?.rows.map(\.id) ?? []))
    }

    var body: some View {
        WorkingForm {
            WorkingField(shoppingText("Kit name")) {
                TextField("", text: $draft.name).textFieldStyle(WorkingInputStyle())
            }
            Section(shoppingText("Choose kit items")) {
                if draft.rows.isEmpty {
                    Text(shopText("Add groceries to this list before saving a kit.")).foregroundStyle(Theme.secondary)
                } else {
                    GrocerySelectionCount(selected: selected.count, total: draft.rows.count)
                    if selected.count > 100 {
                        Text(shopText("Choose up to 100 items per kit.")).foregroundStyle(Theme.warning)
                    }
                }
                ForEach($draft.rows) { $row in
                    Toggle(isOn: selection(row.id)) { ShoppingIntentLabel(row: row) }
                    if selected.contains(row.id) {
                        NavigationLink(shoppingFormat("Edit %@", row.name)) {
                            ShoppingKitItemEditor(row: $row)
                        }
                        Toggle(shoppingText("Optional on reuse"), isOn: $row.optional)
                            .accessibilityLabel(shoppingFormat("Optional on reuse: %@", row.name))
                    }
                }
            }
            LedgerSaveStatus(model: model, onRetried: { dismiss() })
            Button(shoppingText("Save kit")) {
                let chosen = ShoppingKit(id: draft.id, name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
                                         rows: draft.rows.filter { selected.contains($0.id) })
                Task {
                    if await model.change(key: "save-kit-\(draft.id)", reviewedPantryBasis: nil, authorize: authorize, { workspace in
                        guard workspace.selectedShopID == shop.id, workspace.shops.first(where: { $0.id == shop.id })?.revisionID == shop.revisionID else {
                            throw LedgerError.stalePreview
                        }
                        try workspace.shoppingLists.saveKit(chosen, replacing: original)
                    }) { dismiss() }
                }
            }.buttonStyle(PrimaryAction())
                .disabled(selected.isEmpty || selected.count > 100 || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.saving || model.hasPendingSave)
        }.navigationTitle(shoppingText("Edit shopping kit"))
    }

    private func selection(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { on in
            if on { selected.insert(id) } else { selected.remove(id) }
        })
    }
}

private struct ShoppingKitItemEditor: View {
    @Binding var row: ShoppingKitRow
    @State private var name: String
    @State private var notes: String
    @State private var exclusions: String
    @State private var amount: String
    @State private var unit: UnitOfMeasure
    @Environment(\.dismiss) private var dismiss

    init(row: Binding<ShoppingKitRow>) {
        _row = row
        let item = row.wrappedValue
        _name = State(initialValue: item.name)
        _notes = State(initialValue: item.notes)
        _exclusions = State(initialValue: item.exclusions.joined(separator: "\n"))
        _amount = State(initialValue: item.quantity.map { ledgerAmountInput($0.amount) } ?? "")
        _unit = State(initialValue: item.quantity?.unit ?? .count)
    }

    private var draft: ShoppingKitRow? {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { return nil }
        var copy = row
        copy.name = label
        copy.notes = notes
        copy.exclusions = exclusions.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        do {
            if amount != (row.quantity.map { ledgerAmountInput($0.amount) } ?? "") || unit != (row.quantity?.unit ?? .count) {
                copy.quantity = try LedgerEntry.quantity(amount, unit)
            }
            return copy
        } catch { return nil }
    }

    var body: some View {
        WorkingForm {
            WorkingField(shoppingText("Item name")) {
                TextField("", text: $name).textFieldStyle(WorkingInputStyle())
            }
            WorkingField(shoppingText("Quantity (optional)")) {
                TextField("", text: $amount).textFieldStyle(WorkingInputStyle())
            }
            Picker(shoppingText("Unit"), selection: $unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            WorkingField(shoppingText("Brand or notes")) {
                TextField("", text: $notes, axis: .vertical).textFieldStyle(WorkingInputStyle())
            }
            WorkingField(shoppingText("Exclusions, one per line")) {
                TextField("", text: $exclusions, axis: .vertical).textFieldStyle(WorkingInputStyle())
            }
            Button(ledgerText("Done")) {
                if let draft { row = draft; dismiss() }
            }.buttonStyle(PrimaryAction()).disabled(draft == nil)
        }.navigationTitle(row.name)
    }
}

private struct ShoppingKitReview: View {
    @Environment(\.shoppingListAuthorization) private var authorize
    @ObservedObject var model: LedgerModel
    @State private var shop: ShoppingLedger
    @State private var kit: ShoppingKit
    @State private var selected: Set<UUID>
    @Environment(\.dismiss) private var dismiss

    init(model: LedgerModel, shop: ShoppingLedger, kit: ShoppingKit) {
        self.model = model
        _shop = State(initialValue: shop)
        _kit = State(initialValue: kit)
        _selected = State(initialValue: Set(kit.rows.filter { !$0.optional && $0.overlaps(in: shop).isEmpty }.map(\.id)))
    }

    var body: some View {
        WorkingForm {
            Section(shoppingFormat("Add to %@", privateListLabel(shop, among: model.workspace.shops))) {
                GrocerySelectionCount(selected: selected.count, total: kit.rows.count)
                ForEach(kit.rows) { row in
                    let overlaps = row.overlaps(in: shop)
                    Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { on in
                        if on { selected.insert(row.id) } else { selected.remove(row.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 5) {
                            ShoppingIntentLabel(row: row)
                            if row.optional { Text(shoppingText("Optional")).font(.subheadline).foregroundStyle(Theme.secondary) }
                            ForEach(overlaps) { line in
                                Text(shoppingFormat("Already on list: %@ · %@", line.name, ledgerQuantity(try? shop.quantity(forLineID: line.id))))
                            }
                            if !overlaps.isEmpty { Text(shoppingText("Select to add a separate row.")).font(.subheadline).foregroundStyle(Theme.secondary) }
                        }
                    }
                }
            }
            LedgerSaveStatus(model: model, onRetried: { dismiss() })
            Button(shoppingText("Add selected items")) {
                Task {
                    if await model.change(key: "apply-kit-\(kit.id)-\(shop.revisionID)", reviewedPantryBasis: nil, authorize: authorize, { workspace in
                        try workspace.applyKit(kit, selected: selected, shopID: shop.id, revision: shop.revisionID)
                    }) { dismiss() }
                }
            }.buttonStyle(PrimaryAction()).disabled(selected.isEmpty || model.saving || model.hasPendingSave)
        }.navigationTitle(kit.name)
    }
}

struct PreviousGroceryTrips: View {
    @ObservedObject var model: LedgerModel
    let destinationID: UUID
    let onSaved: (ShoppingLedger) -> Void
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    private struct SelectedTrip {
        let source: ShoppingLedger
        let destination: ShoppingLedger
    }
    @State private var selected: SelectedTrip?

    private var editable: Bool {
        authorize() && model.shop?.id == destinationID && pickup.canEditPrivateShoppingList(destinationID)
    }

    var body: some View {
        if let selected {
            PreviousGroceriesReview(model: model, source: selected.source, destination: selected.destination,
                                    editable: { editable }, finish: finish)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { self.selected = nil } label: {
                            Label(shoppingText("Previous trips"), systemImage: "chevron.backward")
                        }
                    }
                }
        } else {
            tripList
        }
    }

    private var tripList: some View {
        JournalList {
            if !pickup.ready { ProgressView() }
            else if editable, let destination = model.shop {
                Section(shoppingFormat("Add to %@", privateListLabel(destination, among: model.workspace.shops))) {
                    ForEach(model.workspace.shops.reversed().filter { $0.id != destinationID && $0.lines.contains { !$0.isTrashed } }) { source in
                        if #available(iOS 18, *) {
                            NavigationLink {
                                PreviousGroceriesReview(model: model, source: source, destination: destination,
                                                        editable: { editable }, finish: finish)
                            } label: { tripLabel(source) }
                                .accessibilityIdentifier("previousGroceries.trip-\(source.id)")
                        } else {
                            // iOS 17 can loop resolving a view-based push from the private list sheet.
                            Button { selected = SelectedTrip(source: source, destination: destination) } label: {
                                tripLabel(source)
                            }.accessibilityIdentifier("previousGroceries.trip-\(source.id)")
                        }
                    }
                    if !model.workspace.shops.contains(where: { $0.id != destinationID && $0.lines.contains { !$0.isTrashed } }) {
                        Text(shoppingText("No other trips contain groceries."))
                    }
                }
            } else { Text(shoppingText("Choose an open shopping list to add groceries.")) }
        }
        .navigationTitle(shoppingText("Previous trips"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Close")) { dismiss() } } }
        .task { await pickup.load() }
    }

    private func finish(previousDestination: ShoppingLedger) {
        onSaved(previousDestination)
        dismiss()
    }

    private func tripLabel(_ source: ShoppingLedger) -> some View {
        VStack(alignment: .leading) {
            let title = privateListLabel(source, among: model.workspace.shops)
            Text(verbatim: title).font(.headline).foregroundStyle(Theme.ink)
            if !source.basis.branch.isEmpty, title == source.title {
                Text(verbatim: source.basis.branch).foregroundStyle(Theme.secondary)
            }
            if let date = source.basis.slot ?? source.revisions.last?.createdAt {
                Text(date, style: .date).font(.subheadline).foregroundStyle(Theme.secondary)
            }
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
    }
}

private struct GrocerySelectionCount: View {
    let selected: Int
    let total: Int

    var body: some View {
        Label(ledgerFormat("%lld selected of %lld rows", Int64(selected), Int64(total)), systemImage: "checkmark.square")
            .font(.subheadline.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.onSelection)
            .listRowBackground(Theme.selection)
    }
}

private struct PreviousGroceriesReview: View {
    @ObservedObject var model: LedgerModel
    @State private var source: ShoppingLedger
    @State private var destination: ShoppingLedger
    @State private var rows: [ShoppingKitRow]
    @State private var overlaps: Set<UUID>
    @State private var priorNotes: [UUID: String]
    @State private var selected = Set<UUID>()
    let editable: @MainActor () -> Bool
    let finish: @MainActor (ShoppingLedger) -> Void

    init(model: LedgerModel, source: ShoppingLedger, destination: ShoppingLedger,
         editable: @escaping @MainActor () -> Bool, finish: @escaping @MainActor (ShoppingLedger) -> Void) {
        self.model = model
        _source = State(initialValue: source)
        _destination = State(initialValue: destination)
        let rows = source.previousGroceryRows
        _rows = State(initialValue: rows)
        _overlaps = State(initialValue: ShoppingKitRow.overlaps(rows, in: destination))
        _priorNotes = State(initialValue: Dictionary(uniqueKeysWithValues: source.lines.filter { !$0.notes.isEmpty }.map { ($0.id, $0.notes) }))
        self.editable = editable
        self.finish = finish
    }

    var body: some View {
        WorkingForm {
            if model.shop?.revisionID == destination.revisionID,
               model.workspace.shops.first(where: { $0.id == source.id })?.revisionID == source.revisionID, editable() {
                Section(shoppingFormat("Add to %@", privateListLabel(destination, among: model.workspace.shops))) {
                    Text(shoppingText("Choose names and exclusions. Set this trip’s quantities on your list."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    GrocerySelectionCount(selected: selected.count, total: rows.count)
                    ForEach(rows) { row in
                        Button {
                            if !selected.insert(row.id).inserted { selected.remove(row.id) }
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(row.id) ? Theme.action : Theme.controlEdge)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading) {
                                    Text(verbatim: row.name).font(.headline)
                                    if let note = priorNotes[row.id] { Text(shoppingFormat("Previous note: %@", note)).font(.footnote) }
                                    if !row.exclusions.isEmpty { Text(ledgerFormat("Exclusions: %@", row.exclusions.joined(separator: ", "))) }
                                    if overlaps.contains(row.id) {
                                        Text(shoppingText("Already on this list. Select to add a separate row.")).font(.footnote)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected.contains(row.id) ? .isSelected : [])
                        .accessibilityIdentifier("previousGroceries.row-\(row.id)")
                    }
                }
                Button(shoppingText("Add selected items")) {
                    let ids = selected
                    Task {
                        if await model.change(key: "previous-groceries-\(destination.id)-\(destination.revisionID)",
                                              reviewedPantryBasis: nil, authorize: editable, { workspace in
                            try workspace.addPreviousGroceries(from: source.id, sourceRevision: source.revisionID, selected: ids,
                                                               to: destination.id, destinationRevision: destination.revisionID)
                        }) { finish(destination) }
                    }
                }.buttonStyle(PrimaryAction()).disabled(selected.isEmpty || model.saving || model.hasPendingSave)
                    .accessibilityIdentifier("previousGroceries.add")
            } else { Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details.")) }
            LedgerSaveStatus(model: model, onRetried: { finish(destination) })
        }.navigationTitle(source.title)
    }
}
