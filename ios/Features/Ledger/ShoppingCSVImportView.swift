import SwiftUI
import UniformTypeIdentifiers
import CoreDomain

struct ShoppingCSVImportView: View {
    @ObservedObject var model: LedgerModel
    let shopID: UUID
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.dismiss) private var dismiss
    @State private var choosingFile = false
    @State private var table: GroceryCSVTable?
    @State private var mapping: [ShoppingCSVColumn: Int] = [:]
    @State private var review: ShoppingCSVReview?
    @State private var selected: Set<Int> = []
    @State private var showAll = false
    @State private var message: String?
    @AccessibilityFocusState private var reviewFocused: Bool

    init(model: LedgerModel, shopID: UUID) {
        self.model = model
        self.shopID = shopID
    }

    var body: some View {
        ScrollViewReader { scroll in
            if authorize(), let shop = model.shop, shop.id == shopID {
                WorkingForm {
                    Section {
                        ShopHeading(shop.title, detail: ledgerText("Match the columns, then choose which rows to add."))
                            .listRowInsets(EdgeInsets())
                        Button { choosingFile = true } label: {
                            ShopActionLabel(ledgerText("Choose a shopping CSV"), systemImage: "folder")
                        }
                    }
                    if let table { columns(table, shop: shop) }
                    if let message { Text(message).foregroundStyle(Theme.warning) }
                    if let review, review.baseRevision == shop.revision {
                        rows(review, destination: shop.title)
                    }
                }
                .task(id: review?.id) {
                    guard let id = review?.id else { return }
                    await Task.yield()
                    guard !Task.isCancelled, review?.id == id else { return }
                    scroll.scrollTo(id, anchor: .top)
                    reviewFocused = true
                }
                .onChange(of: model.error) { _, error in
                    if error != nil, review != nil { scroll.scrollTo("csv.saveStatus", anchor: .center) }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let review, review.baseRevision == shop.revision {
                        Button(ledgerText("Add selected CSV rows")) { save(review) }
                            .buttonStyle(PrimaryAction())
                            .accessibilityValue(selectionCount(review))
                            .disabled(selected.isEmpty || model.saving || model.hasPendingSave)
                            .padding(.horizontal).padding(.vertical, 8)
                            .background(.bar)
                    }
                }
            } else {
                ContentUnavailableView(ledgerText("Draft unavailable"), systemImage: "lock",
                    description: Text(ledgerText("Reopen the private shopping list to check the current workspace.")))
            }
        }
        .disabled(model.saving)
        .navigationTitle(ledgerText("Import shopping CSV"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Close")) { dismiss() } } }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            guard authorize(), model.shop?.id == shopID else { return }
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: GroceryCSVTable.maximumBytes + 1) ?? Data()
                let parsed = try GroceryCSVTable(data: bytes)
                guard parsed.rows.count <= StagedListImport.maximumLines else { throw GroceryCSVTable.ReadError.tooLarge }
                table = parsed; mapping = ShoppingCSVColumn.suggestedMapping(parsed.headers)
                review = nil; selected = []; message = nil; showAll = false
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch {
                table = nil; review = nil; selected = []
                message = ledgerText("Choose a UTF-8 CSV with one header row, up to 1,000 items and 2 MB. Check its separators and quotes.")
            }
        }
        .onChange(of: model.shop?.revisionID) { _, _ in
            if let review, model.shop?.importBatches.contains(where: { $0.id == review.id && $0.undoneAt == nil }) == true {
                dismiss()
            } else if review != nil {
                review = nil; selected = []
                message = ledgerText("The list changed. Preview the CSV again.")
            }
        }
    }

    private func columns(_ table: GroceryCSVTable, shop: ShoppingLedger) -> some View {
        Section(ledgerText("Match spreadsheet columns")) {
            ForEach(ShoppingCSVColumn.allCases, id: \.self) { field in
                Picker(label(field), selection: Binding(get: { mapping[field] ?? -1 }, set: { index in
                    mapping[field] = index < 0 ? nil : index
                    review = nil; selected = []; message = nil
                })) {
                    Text(ledgerText("Unmapped")).tag(-1)
                    ForEach(table.headers.indices, id: \.self) { index in
                        Text(verbatim: "\(index + 1) · \(table.headers[index])").tag(index)
                    }
                }
            }
            let valid = mapping[.item] != nil && Set(mapping.values).count == mapping.count
            if !valid {
                Text(ledgerText("Choose a distinct column for each field, including the item name."))
                    .font(.footnote).foregroundStyle(Theme.warning)
            }
            Button(ledgerText("Preview CSV rows")) { prepare(table, shop: shop) }
                .frame(minHeight: 44)
                .disabled(!valid)
        }
    }

    private func selectionCount(_ review: ShoppingCSVReview) -> String {
        ledgerFormat("%lld selected of %lld rows", Int64(selected.count), Int64(review.rows.count))
    }

    private func rows(_ review: ShoppingCSVReview, destination: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(ledgerText("Review CSV rows")).marketJournalTitle(.title3)
                    .accessibilityFocused($reviewFocused)
                Text(ledgerFormat("Adding to %@", destination))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Text(selectionCount(review)).font(.headline).monospacedDigit()
                let flagged = review.rows.filter { $0.status != .ready }.count
                if flagged > 0 {
                    Text(ledgerFormat("%lld rows need review or were already imported", Int64(flagged)))
                        .font(.subheadline).foregroundStyle(Theme.warning)
                }
                Text(ledgerText("Matching names start unchecked. Select one only to add a separate item. A quantity without a unit counts as individual items."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .shopPaper()
            .listRowInsets(EdgeInsets())
            .id(review.id)
            if model.saving || model.hasPendingSave || model.error != nil {
                LedgerSaveStatus(model: model, showsLastSave: false, onRetried: { dismiss() })
                    .id("csv.saveStatus")
            }
            if review.rows.count > 5 {
                Button(ledgerText(showAll ? "Show first five rows" : "Show all CSV rows")) { showAll.toggle() }
            }
            ForEach(Array(review.rows.prefix(showAll ? review.rows.count : 5))) { row in
                if row.status == .ready || row.status == .matchingName {
                    Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { checked in
                        if checked { selected.insert(row.id) } else { selected.remove(row.id) }
                    })) { rowLabel(row) }
                    .toggleStyle(LabeledRowToggleStyle())
                } else {
                    rowLabel(row)
                }
            }
        }
    }

    private func prepare(_ table: GroceryCSVTable, shop: ShoppingLedger) {
        do {
            let result = try ShoppingCSVReview(table: table, mapping: mapping, shop: shop)
            review = result
            selected = Set(result.rows.filter { $0.status == .ready }.map(\.id))
            showAll = false; message = nil
        } catch {
            review = nil; selected = []
            message = ledgerText("Choose a distinct column for each field, including the item name.")
        }
    }

    private func save(_ review: ShoppingCSVReview) {
        let selection = selected
        Task {
            let saved = await model.editShop(key: "shopping-csv-\(review.id)", shopID: shopID,
                authorize: { authorize() && model.shop?.id == shopID }) { current in
                _ = try review.apply(selected: selection, to: &current)
            }
            if saved { dismiss() }
        }
    }

    private func rowLabel(_ row: ShoppingCSVReview.Row) -> some View {
        let record = row.record
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "\(row.id). \(record.item)").font(.headline)
            if !record.quantityText.isEmpty || !record.unitText.isEmpty {
                LabeledContent(label(.quantity), value: [record.quantityText, record.unitText].filter { !$0.isEmpty }.joined(separator: " "))
            }
            if !record.category.isEmpty { LabeledContent(label(.category), value: record.category) }
            if !record.note.isEmpty { LabeledContent(label(.note), value: record.note) }
            if !record.barcode.isEmpty { LabeledContent(label(.barcode), value: record.barcode) }
            Group {
                switch row.status {
                case .ready: EmptyView()
                case .matchingName: Text(ledgerText("Matching name on this list or in this file"))
                case .previouslyImported: Text(ledgerText("Already imported on this list"))
                case .wrongColumnCount: Text(ledgerText("Column count differs from the header"))
                case .invalidFields: Text(ledgerText("Missing item name or field exceeds its limit"))
                case .invalidQuantity: Text(ledgerText("Check the quantity and unit in the source file"))
                }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(row.status == .previouslyImported ? Theme.secondary : Theme.warning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func label(_ field: ShoppingCSVColumn) -> String {
        switch field {
        case .item: return ledgerText("Item name")
        case .category: return ledgerText("Department")
        case .note: return ledgerText("Notes")
        case .quantity: return ledgerText("Quantity")
        case .unit: return ledgerText("Unit")
        case .barcode: return ledgerText("Barcode")
        }
    }
}
