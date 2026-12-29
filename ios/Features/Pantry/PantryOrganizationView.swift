import CoreDomain
import LocalStore
import SwiftUI
import UniformTypeIdentifiers

struct PantryNamedPlacesView: View {
    @ObservedObject var model: PantryModel
    let origin: UUID
    @State private var query = ""
    @State private var physical: InventoryLocation?
    @State private var exact: PantryPlace?
    @State private var choosingFilter = false
    @State private var renaming: PantryPlaceGroup?
    @State private var selection = Set<UUID>()
    @State private var destination: PantryPlace?
    private let initialLotID: UUID?
    @State private var review: PantryPutaway?
    @State private var undo: PantryPutaway?
    @State private var message: String?
    @FocusState private var searching: Bool

    init(model: PantryModel, origin: UUID, initialLot: InventoryLot? = nil, initialPlace: PantryPlace? = nil) {
        self.model = model
        self.origin = origin
        self.initialLotID = initialLot?.source.originID == origin ? initialLot?.id : nil
        if let lot = initialLot, lot.source.originID == origin {
            _physical = State(initialValue: lot.location)
            _selection = State(initialValue: [lot.id])
            _destination = State(initialValue: PantryPlace(location: lot.location, namedPlace: lot.namedPlace))
        } else if let initialPlace {
            _physical = State(initialValue: initialPlace.location)
            _exact = State(initialValue: initialPlace)
        }
    }

    private var filter: PantryShelfFilter {
        if let exact { return .place(exact) }
        if let physical { return .storage(physical) }
        return .all
    }

    private var filterBinding: Binding<PantryShelfFilter> {
        Binding(get: { filter }, set: { value in
            guard value != filter else { return }
            switch value {
            case .all: physical = nil; exact = nil
            case .storage(let type): physical = type; exact = nil
            case .place(let place): physical = place.location; exact = place
            }
            selection.removeAll()
            destination = nil
            message = nil
            query = ""
        })
    }

    var body: some View {
        JournalList {
            if model.permitsOrganization(in: origin), let snapshot = model.snapshot {
                if let message { Text(message).font(.headline).foregroundStyle(Theme.ink) }
                if let review {
                    Section(pantryText("Review place change")) {
                        if review.rows.count > 1 {
                            Text(pantryFormat("%lld batches selected", Int64(review.rows.count))).font(.headline)
                        }
                        ForEach(review.rows) { row in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(verbatim: row.name).marketJournalTitle(.title3)
                                if let lot = snapshot.lots.first(where: { $0.id == row.id && $0.revision == row.revision }) {
                                    Text(verbatim: pantryBatchCount(lot.count, estimate: lot.countWording))
                                    if review.rows.contains(where: { $0.name == row.name && $0.id != row.id }) {
                                        Text(verbatim: lot.packageBatchLabel).font(.subheadline)
                                    }
                                }
                                placeReadout(pantryText("Current place"), path: pantryPlacePath(review.storage, row.before),
                                             id: "pantry.organize.current." + row.id.uuidString)
                                Divider()
                                placeReadout(pantryText("New place"), path: pantryPlacePath(review.storage, review.destination),
                                             id: "pantry.organize.new." + row.id.uuidString)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pantryPaper()
                        }
                        Text(pantryText("Only the place label changes. The storage type and amount stay the same."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                        Button(pantryText(review.destination == nil ? "Remove place label" : "Save new place")) {
                            Task { await save(review, undoing: false) }
                        }
                        .buttonStyle(PrimaryAction())
                        .accessibilityIdentifier("pantry.organize.save")
                        .disabled(!model.canEdit || snapshot.state != review.basis)
                        if snapshot.state != review.basis { Text(pantryText("Pantry changed. Review your selection again.")) }
                        Button(pantryText("Cancel")) { self.review = nil }
                    }
                } else {
                    if let undo {
                        let conflicts = undo.rows.filter { row in
                            snapshot.lots.first { $0.id == row.id }?.revision != row.revision + 1
                        }
                        Section(pantryText("Last location change")) {
                            if conflicts.isEmpty {
                                if snapshot.state.revision != undo.basis.revision + 1 {
                                    Text(pantryText("The pantry changed after put-away. These selected location labels can still be restored."))
                                }
                                Button { Task { await save(undo, undoing: true) } } label: {
                                    Label(pantryText("Undo location labels"), systemImage: "arrow.uturn.backward")
                                }
                                .accessibilityIdentifier("pantry.organize.undo")
                                .disabled(!model.canEdit)
                            } else {
                                Text(pantryText("These batches changed after put-away. Undo is unavailable."))
                                ForEach(conflicts) { Text(verbatim: $0.name) }
                            }
                        }
                    }
                    if let initialLotID, let lot = snapshot.lots.first(where: { $0.id == initialLotID }) {
                        Section {
                            PantryBatchHeading(lot: lot, showsBatchIdentifier: false)
                        }
                    } else {
                        Section {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondary).accessibilityHidden(true)
                                workingTextField(pantryText("Search food, storage or drawer"), text: $query)
                                    .autocorrectionDisabled()
                                    .focused($searching).submitLabel(.search)
                                    .textFieldStyle(WorkingInputStyle())
                                if !query.isEmpty {
                                    Button { query = "" } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(pantryText("Clear search"))
                                }
                            }
                            Button { searching = false; choosingFilter = true } label: {
                                PantryRouteLabel(pantryText("Filter by location"), detail: filter.title, systemImage: "line.3.horizontal.decrease.circle")
                            }
                            .accessibilityIdentifier("pantry.organize.filter")
                            if let exact, query.isEmpty, selection.isEmpty,
                               let group = PantryPlaceGroup(place: exact, lots: snapshot.lots, basis: snapshot.state) {
                                placeActions(group)
                            }
                            let matches = matchingLots(snapshot.lots)
                            if matches.isEmpty {
                                Text(pantryText("No matching foods")).foregroundStyle(Theme.secondary)
                            }
                            let names = Dictionary(grouping: matches, by: { $0.name.lowercased() })
                            ForEach(matches) { lot in
                                batchChoice(lot, repeated: names[lot.name.lowercased(), default: []].count > 1)
                            }
                        } header: {
                            Text(pantryText("Find food")).marketJournalTitle(.title3)
                        } footer: {
                            Text(pantryText("Select up to 64 batches of the same storage type."))
                        }
                    }
                    if !selection.isEmpty, let physical {
                        Section(pantryText("Change shelf or drawer")) {
                            Text(selection.count == 1 ? pantryText("1 batch selected")
                                 : pantryFormat("%lld batches selected", Int64(selection.count)))
                                .font(.headline).monospacedDigit().foregroundStyle(Theme.action)
                                .accessibilityIdentifier("pantry.organize.selectedCount")
                            PantryPlacePicker(selection: $destination, lots: snapshot.lots,
                                              id: "pantry.organize.place", restrictedTo: physical)
                            if let destination, destination.namedPlace == nil,
                               snapshot.lots.contains(where: { selection.contains($0.id) && $0.namedPlace != nil }) {
                                Text(pantryText("Saving without a name removes the label and keeps the storage type."))
                                    .font(.footnote).foregroundStyle(Theme.secondary)
                            }
                            Button(pantryText("Review place change")) { stage(snapshot) }
                                .buttonStyle(PrimaryAction())
                                .accessibilityIdentifier("pantry.organize.review")
                                .disabled(!model.canEdit || !hasChange(in: snapshot))
                            DisclosureGroup(pantryText("Move to another storage type")) {
                                ForEach(snapshot.lots.filter { selection.contains($0.id) }) { lot in
                                    NavigationLink {
                                        PantryLotEntryView(model: model, lotID: lot.id,
                                            accessAllowed: model.permitsOrganization(in: origin))
                                    } label: {
                                        VStack(alignment: .leading) {
                                            Text(verbatim: lot.name)
                                            Text(verbatim: pantryPlacePath(lot.location, lot.namedPlace)).font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(pantryText("Named pantry places")).privacySensitive()
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $choosingFilter) {
            if model.permitsOrganization(in: origin), let snapshot = model.snapshot {
                PantryShelfSelection(selected: filterBinding, lots: snapshot.lots)
            }
        }
        .sheet(item: $renaming) { group in
            if model.permitsOrganization(in: origin), model.snapshot?.state == group.basis {
                PantryPlaceRename(group: group) { label in
                    renaming = nil
                    stage(group, destination: label)
                }
            }
        }
        .onChange(of: model.snapshot?.state.revision) { _, _ in
            guard let physical, let snapshot = model.snapshot, snapshot.state.workspaceID == origin else { return }
            if renaming != nil {
                renaming = nil
                message = pantryText("Pantry changed. Review your selection again.")
            }
            if case .storage = filter.retainingPlace(in: snapshot.lots) { exact = nil }
            selection.formIntersection(snapshot.lots.filter { $0.location == physical && filter.includes($0) }.map(\.id))
        }
        .onChange(of: model.generation) { _, _ in
            review = nil; undo = nil; selection.removeAll(); message = nil; query = ""; destination = nil
            choosingFilter = false; renaming = nil; exact = nil; physical = nil
        }
    }

    @ViewBuilder private func placeActions(_ group: PantryPlaceGroup) -> some View {
        if group.allowsAll {
            Button {
                searching = false
                renaming = group
            } label: {
                JournalActionLabel(pantryTodayText("Rename place") + " · " + group.count, systemImage: "pencil")
            }
            .buttonStyle(.plain).disabled(!model.canEdit).accessibilityIdentifier("pantry.organize.rename")
            Button(pantryTodayText("Remove label from all batches")) { stage(group, destination: nil) }
                .disabled(!model.canEdit).accessibilityIdentifier("pantry.organize.remove")
        } else {
            Text(pantryTodayText("More than 64 batches use this place. Select up to 64 at a time to change their label."))
                .foregroundStyle(Theme.secondary)
        }
    }

    private func stage(_ group: PantryPlaceGroup, destination: InventoryNamedPlace?) {
        guard model.canEdit, model.permitsOrganization(in: origin), let snapshot = model.snapshot,
              exact == group.place, query.isEmpty, selection.isEmpty else { return }
        do {
            review = try group.proposal(destination, lots: snapshot.lots, current: snapshot.state)
            message = nil
        } catch { message = pantryText("Pantry changed. Review your selection again.") }
    }

    private func matchingLots(_ lots: [InventoryLot]) -> [InventoryLot] {
        lots.filter { lot in
            guard lot.source.originID == origin, filter.includes(lot) else { return false }
            return query.isEmpty || lot.name.localizedStandardContains(query) ||
                pantryPlacePath(lot.location, lot.namedPlace).localizedStandardContains(query)
        }
    }

    private func batchChoice(_ lot: InventoryLot, repeated: Bool) -> some View {
        let chosen = selection.contains(lot.id)
        return Button {
            searching = false
            if chosen {
                selection.remove(lot.id)
                if selection.isEmpty { destination = nil }
            } else if selection.count < 64 {
                selection.insert(lot.id)
                if physical == nil { physical = lot.location }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(Theme.action).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: lot.name).font(.headline).foregroundStyle(Theme.ink)
                    Text(verbatim: pantryBatchCount(lot.count, estimate: lot.countWording))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.ink).monospacedDigit()
                    Text(verbatim: pantryPlacePath(lot.location, lot.namedPlace))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if repeated { Text(verbatim: lot.packageBatchLabel).font(.subheadline) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            .multilineTextAlignment(.leading)
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .disabled(!chosen && selection.count >= 64)
    }

    private func placeReadout(_ title: String, path: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
            Text(verbatim: path).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: path))
        .accessibilityIdentifier(id)
    }

    private func hasChange(in snapshot: PantryRepository.Snapshot) -> Bool {
        guard let destination, destination.location == physical else { return false }
        return snapshot.lots.contains { selection.contains($0.id) && $0.namedPlace != destination.namedPlace }
    }

    private func stage(_ snapshot: PantryRepository.Snapshot) {
        do {
            guard let physical, let destination, destination.location == physical else { return }
            review = try PantryPutaway(storage: physical, destination: destination.namedPlace, selection: selection,
                                       lots: snapshot.lots, basis: snapshot.state)
            message = nil
        } catch { message = pantryText("Choose a different place or check its name.") }
    }

    private func save(_ change: PantryPutaway, undoing: Bool) async {
        guard model.canEdit, model.permitsOrganization(in: origin), let basis = model.snapshot?.state,
              change.basis.workspaceID == origin, undoing || basis == change.basis else { return }
        let token = model.generation
        do {
            try await model.saveOrganization(change.edits(undo: undoing), basis: undoing ? basis : change.basis)
            guard model.generation == token, model.permitsOrganization(in: origin) else { return }
            undo = undoing ? nil : change
            review = nil
            destination = nil
            selection.removeAll()
            if let initialLotID, let lot = model.snapshot?.lots.first(where: { $0.id == initialLotID }) {
                physical = lot.location
                selection.insert(lot.id)
                destination = PantryPlace(location: lot.location, namedPlace: lot.namedPlace)
            }
            message = pantryText("Saved")
        } catch {
            guard model.generation == token, model.permitsOrganization(in: origin) else { return }
            await model.load()
            guard model.generation == token, model.permitsOrganization(in: origin) else { return }
            message = pantryText("Pantry changed. Review your selection again.")
        }
    }
}

extension PantryCSVField {
    var title: String {
        switch self {
        case .item: pantryText("Food name")
        case .lot: pantryText("Lot identifier")
        case .quantity: pantryText("Quantity")
        case .unit: pantryText("Unit")
        case .date: pantryText("Date as written")
        case .location: pantryText("Storage location")
        case .barcode: pantryText("Barcode")
        case .category: pantryText("Category")
        case .note: pantryText("Note")
        }
    }
}

struct PantrySpreadsheetEvidenceView: View {
    let evidence: InventorySpreadsheetRow
    var body: some View {
        DisclosureGroup(pantryText("Original spreadsheet row")) {
            LabeledContent(pantryText("Source spreadsheet"), value: evidence.sourceName)
            Text(verbatim: evidence.label)
            if evidence.rowKey.hasPrefix("lot-") {
                LabeledContent(PantryCSVField.lot.title, value: String(evidence.rowKey.dropFirst(4)))
            }
            ForEach(Array([
                (PantryCSVField.quantity, evidence.quantity), (.unit, evidence.unit), (.date, evidence.date),
                (.location, evidence.location), (.barcode, evidence.barcode), (.category, evidence.category),
                (.note, evidence.note)
            ].enumerated()), id: \.offset) { _, field in
                if !field.1.isEmpty { LabeledContent(field.0.title, value: field.1) }
            }
        }
    }
}

struct PantryCSVImportView: View {
    @ObservedObject var model: PantryModel
    let origin: UUID
    @State private var choosingFile = false
    @State private var table: GroceryCSVTable?
    @State private var mapping: [PantryCSVField: Int] = [:]
    @State private var sourceName = ""
    @State private var fallback: InventoryLocation = .cupboard
    @State private var preview: PantryCSVPreview?
    @State private var showEveryRow = false
    @State private var message: String?
    @State private var saving = false
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var editingSource: Bool

    var body: some View {
        JournalList {
            if model.permitsOrganization(in: origin), let snapshot = model.snapshot {
                if let message { Text(message) }
                if let preview { reviewSection(preview) }
                else {
                    Section {
                        if table == nil {
                            Text(pantryText("Choose a file with one row per batch. You can review the columns before saving."))
                                .fixedSize(horizontal: false, vertical: true)
                                .pantryPaper()
                                .listRowSeparator(.hidden)
                        }
                        Button { choosingFile = true } label: {
                            Label(pantryText("Choose a pantry CSV"), systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(PrimaryAction())
                        if let table {
                            WorkingField(pantryText("Source spreadsheet"), onTitleTap: { editingSource = true }) {
                                workingTextField(pantryText("Source spreadsheet"), text: $sourceName)
                                    .textFieldStyle(WorkingInputStyle())
                                    .focused($editingSource).autocorrectionDisabled().submitLabel(.done)
                            }
                            Text(pantryText("Keep this source name when importing an updated file."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            Text(pantryText("Match the columns")).marketJournalTitle(.title3)
                            ForEach(PantryCSVField.allCases) { field in
                                Picker(field.title, selection: Binding(get: { mapping[field] ?? -1 }, set: {
                                    mapping[field] = $0 == -1 ? nil : $0
                                })) {
                                    Text(pantryText("Skip column")).tag(-1)
                                    ForEach(table.headers.indices, id: \.self) { i in Text(verbatim: table.headers[i]).tag(i) }
                                }
                            }
                            Picker(pantryText("Storage for unrecognized or empty locations"), selection: $fallback) {
                                ForEach(InventoryLocation.allCases, id: \.self) { Text(pantryLocationName($0)).tag($0) }
                            }
                            Text(pantryText("Use a unique lot column when updating or reordering rows. Without one, keep rows in their original order."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            Button(pantryText("Preview pantry import")) {
                                do {
                                    preview = try .init(table: table, mapping: mapping, sourceName: sourceName,
                                        defaultLocation: fallback, basis: snapshot.state, lots: snapshot.lots)
                                    showEveryRow = false
                                    message = nil
                                } catch { message = pantryText("Choose a food name column and map each column once.") }
                            }.buttonStyle(PrimaryAction()).disabled(!model.canEdit)
                        }
                    }
                }
            }
        }
        .navigationTitle(pantryText("Import pantry CSV")).privacySensitive()
        .scrollDismissesKeyboard(.interactively)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.commaSeparatedText, .tabSeparatedText, .plainText]) { result in
            guard model.canEdit, model.permitsOrganization(in: origin) else { clear(); return }
            guard case .success(let url) = result else { return }
            do {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                var data = Data()
                while let bytes = try handle.read(upToCount: min(65_536, GroceryCSVTable.maximumBytes + 1 - data.count)),
                      !bytes.isEmpty {
                    data.append(bytes)
                    if data.count > GroceryCSVTable.maximumBytes { throw GroceryCSVTable.ReadError.tooLarge }
                }
                let value = try GroceryCSVTable(data: data)
                table = value; mapping = PantryCSVField.suggest(value.headers)
                sourceName = url.deletingPathExtension().lastPathComponent; preview = nil; message = nil
            } catch {
                clear()
                message = pantryText("Could not read this spreadsheet. Use a UTF-8 CSV with a header row.")
            }
        }
        .onDisappear { saveTask?.cancel() }
        .onChange(of: model.generation) { _, _ in saveTask?.cancel(); clear() }
    }

    @ViewBuilder private func reviewSection(_ value: PantryCSVPreview) -> some View {
        Section(pantryText("Review pantry import")) {
            Text(pantryText("New lots have an unknown count. Dates and amounts are kept as written until you check the food. Changed rows update source details only."))
                .font(.subheadline).fixedSize(horizontal: false, vertical: true).pantryPaper()
            ForEach(Array((showEveryRow ? value.rows[...] : value.rows.prefix(5))), id: \.id) { row in
                VStack(alignment: .leading) {
                    Text(verbatim: pantryFormat("Row %lld", Int64(row.id)) + " · " + row.source.label)
                        .font(.headline)
                    Text(verbatim: status(row.status) + " · " + pantryLocationName(row.location))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    ForEach(row.issues, id: \.self) { issue in
                        Text(issueMessage(issue)).font(.subheadline).foregroundStyle(Theme.warning)
                    }
                    PantrySpreadsheetEvidenceView(evidence: row.source)
                }
            }
            if value.rows.count > 5 {
                Button(pantryText(showEveryRow ? "Show first five rows" : "Show all rows")) { showEveryRow.toggle() }
            }
            Text(pantryFormat("%lld additions · %lld changed · %lld already imported · %lld skipped",
                              Int64(value.rows.filter { $0.status == .add }.count),
                              Int64(value.rows.filter { $0.status == .update }.count),
                              Int64(value.rows.filter { $0.status == .unchanged }.count),
                              Int64(value.rows.filter { $0.status == .invalid || $0.status == .conflicting }.count)))
                .font(.headline).monospacedDigit()
            Button(pantryText("Save reviewed pantry rows")) {
                saveTask = Task { await save(value) }
            }
            .buttonStyle(PrimaryAction())
            .disabled(saving || !model.canEdit || value.changes.isEmpty || model.snapshot?.state != value.basis)
            Button(pantryText("Back to column mapping")) { preview = nil }.disabled(saving)
        }
    }

    private func issueMessage(_ issue: PantryCSVPreview.Issue) -> String {
        switch issue {
        case .columns: pantryText("The number of fields differs from the header.")
        case .label: pantryText("The food name is empty.")
        case .lotKey: pantryText("The lot identifier is empty or repeated.")
        case .bounds: pantryText("A mapped field is too long or contains invalid text.")
        case .unknownPlace: pantryText("The location wording is unrecognized. The selected storage type will be used.")
        case .ambiguousDate: pantryText("The day and month are ambiguous. The original date is kept as text.")
        }
    }

    private func status(_ value: PantryCSVPreview.Status) -> String {
        switch value {
        case .add: pantryText("New lot")
        case .update: pantryText("Update original wording")
        case .unchanged: pantryText("Already imported")
        case .invalid: pantryText("Skipped: missing, duplicate or invalid field")
        case .conflicting: pantryText("Skipped: this row previously identified another lot")
        }
    }

    private func save(_ value: PantryCSVPreview) async {
        guard !saving, let initial = model.snapshot?.state, initial == value.basis else { return }
        saving = true
        defer { saving = false; saveTask = nil }
        var basis = initial
        let changes = value.changes
        do {
            for first in stride(from: 0, to: changes.count, by: 32) {
                try Task.checkCancellation()
                let rows = changes[first..<min(first + 32, changes.count)]
                let edits = try rows.map { try PantryCSVPreview.edit($0, origin: origin) }
                try await model.saveOrganization(edits, basis: basis)
                guard let next = model.snapshot?.state, next.workspaceID == origin,
                      next.revision == basis.revision + 1 else { throw InventoryError.stale }
                basis = next
            }
            clear()
            message = pantryText("Pantry import saved.")
        } catch {
            await model.load()
            preview = nil
            message = pantryText("Review the file again. Rows already saved will be recognized.")
        }
    }

    private func clear() {
        table = nil; preview = nil; mapping = [:]; sourceName = ""; message = nil; showEveryRow = false
    }
}
