import CoreDomain
import SwiftUI

/// Keep the entered code, its interpretation and the scanner result together
/// when a temporary snapshot refresh removes and recreates the input rows.
struct PackLookupFields {
    var code = ""
    var kind = "manual"
    var retailer = ""
    var scan: CapturedBarcode?
    var submitShortcut = false

    mutating func accept(_ barcode: CapturedBarcode) {
        self = Self(code: barcode.displayValue, scan: barcode)
    }

    /// Committing a text field can write its current value a second time.
    /// Only a different code invalidates the scan and its lookup result.
    mutating func edit(_ text: String) -> Bool {
        guard code != text else { return false }
        kind = "manual"
        retailer = ""
        code = text
        scan = nil
        submitShortcut = false
        return true
    }
}

/// The caller decides whether a local miss can open an intake review. Lookup itself only reads.
private struct PackLookupInput<Results: View>: View {
    let workspaceID: UUID?
    let access: PantryDigestAccess?
    let authorized: () -> Bool
    @Binding var query: String
    @Binding var selected: ConfirmedPantryPack?
    @Binding var unmatched: CapturedBarcode?
    var onRead: (CapturedBarcode?) -> Void = { _ in }
    var hasRecordedBatch = false
    var returnToReview: UUID? = nil
    @AccessibilityFocusState private var reviewFocused: Bool
    var reviewUnmatched: ((CapturedBarcode, String, Bool, PantryDigestAccess) throws -> Void)? = nil
    var inPantry = false
    @Binding var input: PackLookupFields
    @ViewBuilder let results: () -> Results
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var memory = PantryDigestStore.shared.packMemory
    private var code: String { input.code }
    private var retailer: String { input.retailer }
    @State private var consent = false
    @State private var status: String?
    private var lastScan: CapturedBarcode? { input.scan }
    @StateObject private var liveCamera = LivePackageSession()
    private enum Field { case product, barcode, retailer }
    @FocusState private var field: Field?

    var body: some View {
        Section {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 10) {
                    if inPantry {
                        PantryPear(pose: .searching, size: 54).accessibilityHidden(true)
                    } else {
                        PantrySectionIcon("magnifyingglass")
                    }
                    Text(pantryText(inPantry ? "Search your pantry by name or barcode." : "Find a pack"))
                        .marketJournalTitle(.title3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .listRowSeparator(.hidden, edges: .bottom)
            }
            HStack(spacing: 6) {
                TextField(pantryText("Product name"), text: $query)
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .product)
                    .accessibilityIdentifier("pack.find.name")
                    .submitLabel(.search).onSubmit { field = nil }
                    .onChange(of: query) { _, _ in clearResult() }
                if !query.isEmpty {
                    Button {
                        query = ""
                        field = .product
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(pantryText("Clear product name"))
                }
            }
            .listRowSeparator(.hidden, edges: .bottom)
            TextField(pantryText("Barcode"), text: Binding(get: { input.code }, set: { text in
                if input.edit(text) { clearResult() }
            }))
                .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                .focused($field, equals: .barcode)
                .accessibilityIdentifier("pack.find.code").autocorrectionDisabled().textInputAutocapitalization(.never)
                .submitLabel(.search).onSubmit(submitBarcode)
                .onChange(of: input.submitShortcut, initial: true) { _, requested in
                    guard requested, inPantry, authorized(), access?.authorized() == true else { return }
                    input.submitShortcut = false
                    submitBarcode()
                }
            if lastScan == nil && code.count == 8 && code.allSatisfy(\.isNumber) {
                Picker(pantryText("Barcode format"), selection: $input.kind) {
                    Text(pantryText("Unknown")).tag("manual")
                    Text(verbatim: "UPC-E").tag("UPC-E")
                    Text(verbatim: "EAN-8").tag("EAN-8")
                }.onChange(of: input.kind) { _, _ in clearResult() }
            }
            if let candidate = lastScan ?? typed, candidate.lookupScope == .retailer {
                TextField(pantryText("Retailer for this code"), text: Binding(get: { input.retailer }, set: { text in
                    guard input.retailer != text else { return }
                    input.retailer = text
                    clearResult()
                }))
                    .textFieldStyle(WorkingInputStyle())
                    .focused($field, equals: .retailer)
                    .accessibilityIdentifier("pack.find.retailer")
                    .submitLabel(.search).onSubmit(submitBarcode)
            }
            if (lastScan ?? typed) != nil {
                Button(action: submitBarcode) {
                    Label(pantryText("Find barcode"), systemImage: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("pack.find.resolve")
            }
            if let status, selected == nil, !hasRecordedBatch {
                Text(status)
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !hasRecordedBatch, reviewUnmatched != nil, let unmatched, let access, authorized(), access.authorized(),
               unmatched.associationKey(retailer: retailer) != nil {
                let title = pantryText(unmatched.catalogGTIN == nil ? "Review this package" : "Find the package name and size")
                Button {
                    openReview(unmatched, access: access)
                } label: {
                    Label(title, systemImage: "barcode.viewfinder")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(pantryFormat("%@, %@", title, query.isEmpty ? unmatched.value : query))
                .accessibilityFocused($reviewFocused)
                .accessibilityIdentifier("pack.find.review")
                .onChange(of: returnToReview) { _, request in
                    if request != nil, authorized(), access.authorized() { reviewFocused = true }
                }
            }
        } header: {
            if typeSize.isAccessibilitySize { Text(pantryText("Find a pack")) }
        }
        // Show the requested batches before photo controls and the recent pack list.
        results()
        Section {
            LivePackageButton(session: liveCamera, workspaceID: workspaceID, authorized: authorized,
                              scanNext: lastScan != nil || unmatched != nil || selected != nil,
                              typeBarcode: typeBarcode)
            PantryProductPhotoInput(workspaceID: workspaceID, consent: $consent, authorized: authorized, add: { source in
                guard source.barcodes.count == 1, let code = source.barcodes.first else {
                    input = PackLookupFields(); clearResult()
                    status = pantryText("Choose a photo of one barcode or type the code."); return
                }
                input.accept(code); resolve(code)
            }, revoke: { input = PackLookupFields(); clearResult() })
        }
        .modifier(LivePackagePresentation(session: liveCamera, authorized: authorized, typeBarcode: typeBarcode,
            destination: .lookup { code in input.accept(code); resolve(code) }))
        .onChange(of: memory.generation) { _, _ in
            if let unmatched { resolve(unmatched) }
        }
        if let access, authorized(), access.authorized(), let recent = try? memory.recent(access.scope) {
            let matches = recent.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            if !matches.isEmpty {
                Section(pantryText("Recent confirmed packs")) {
                    ForEach(matches.prefix(30), id: \.key) { pack in
                        Button {
                            guard authorized(), access.authorized() else { return }
                            field = nil
                            input = PackLookupFields()
                            clearResult()
                            selected = pack
                        } label: {
                            PantryRouteLabel(pack.name, detail: pantryQuantity(pack.size), systemImage: "barcode")
                        }
                        .accessibilityLabel(pack.label)
                        .accessibilityIdentifier("pack.find.recent." + pack.id.uuidString)
                    }
                }
            }
        }
    }
    private func typeBarcode() { input = PackLookupFields(); clearResult(); field = .barcode }
    private var typed: CapturedBarcode? {
        let raw = code.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : .init(symbology: raw.count == 8 ? input.kind : "manual", value: raw)
    }
    private func openReview(_ barcode: CapturedBarcode, access: PantryDigestAccess) {
        guard let reviewUnmatched, authorized(), workspaceID == access.scope.origin else { return }
        do {
            try reviewUnmatched(barcode, retailer, lastScan == nil, access)
        } catch ProductBatchError.pendingPackSave {
            status = pantryText("Open Scan products to finish your pending pack save first.")
        } catch PantryDigestFailure.changed {
            resolve(barcode)
        } catch {
            status = pantryText("The pending pack save could not be opened.")
        }
    }
    private func clearResult() {
        selected = nil; unmatched = nil; status = nil; onRead(nil)
    }
    private func submitBarcode() {
        guard authorized(), let candidate = lastScan ?? typed else { return }
        if candidate.associationKey(retailer: retailer) != nil { field = nil }
        resolve(candidate)
    }

    private func resolve(_ code: CapturedBarcode) {
        guard authorized() else { return }
        clearResult()
        if let access, access.authorized() {
            do {
                selected = try memory.match(code, retailer: retailer, scope: access.scope)
                if selected == nil { unmatched = code }
                onRead(code)
            } catch {
                status = pantryText("The match changed. Reopen this pack to review it.")
                return
            }
        }
        guard selected == nil else { return }
        if code.lookupScope == .checkDigitsOrFormat {
            status = pantryText("Check the barcode digits and format, or search for the food by name.")
        } else if code.lookupScope == .retailer && retailer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            status = pantryText("Enter the retailer for a saved barcode match, or search by food name.")
        } else if code.catalogGTIN != nil, reviewUnmatched != nil, access?.authorized() == true {
            status = pantryText("No saved package matches this barcode.")
        } else {
            status = pantryText("No confirmed match. Search by product name or check the retailer.")
        }
    }
}

struct PantryPackFind: View {
    @ObservedObject var model: PantryModel
    let origin: UUID
    let allowsPackageReview: Bool
    var initialBarcode = ""
    @State private var seededBarcode = false
    var recoveredAccess: (@MainActor () -> Bool)? = nil
    private struct PackageReview: Identifiable {
        let batch: PantryProductBatch
        let access: PantryDigestAccess
        var id: UUID { batch.id }
    }
    @Environment(\.pantryDigestAccess) private var access
    @Environment(\.scenePhase) private var scene
    @State private var barcodeFields = PackLookupFields()
    @State private var query = ""
    @State private var selected: ConfirmedPantryPack?
    @State private var unmatched: CapturedBarcode?
    @State private var lookupScope: PantryDigestAccess?
    @State private var readCode: CapturedBarcode?
    @State private var review: PackageReview?
    @State private var selectedSavedLot: PantrySavedLotRoute?
    @State private var returnToReview: UUID?
    @AccessibilityFocusState private var resultFocused: Bool
    private enum Anchor { case results }
    private var canReview: Bool { allowsPackageReview && model.canEdit && scene == .active && scoped != nil }
    private var authorized: Bool { model.phase == .ready && model.snapshot?.state.workspaceID == origin }
    private var scoped: PantryDigestAccess? { recoveredAccess == nil && access?.scope.origin == origin && access?.authorized() == true ? access : nil }
    private var presentationScope: PantryDigestScope? {
        guard recoveredAccess == nil else { return nil }
        if let review { return review.access.forPackReview(current: access, scene: scene, saving: model.busy)?.scope }
        guard let access, access.scope.origin == origin, access.canPresent() else { return nil }
        return access.scope
    }
    var body: some View {
        ScrollViewReader { scroll in
            lookupForm
                .onChange(of: selected) { _, pack in
                    guard let pack else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard authorized, scoped != nil, selected == pack,
                              batchResults(recorded: recordedBarcodeBatches) != nil else { return }
                        scroll.scrollTo(Anchor.results, anchor: .top)
                        resultFocused = true
                    }
                }
        }
    }

    private var lookupForm: some View {
        WorkingForm {
            if authorized, let recoveredAccess, recoveredAccess() {
                // A recovered shelf has no access to private barcode memory or the camera.
                Section(pantryText("Find by food name")) {
                    TextField(pantryText("Product name"), text: $query)
                        .textFieldStyle(WorkingInputStyle())
                        .submitLabel(.search).autocorrectionDisabled()
                        .accessibilityIdentifier("pack.find.name")
                }
                matchingBatches(recorded: [])
            } else if authorized, scoped != nil {
                let recorded = recordedBarcodeBatches
                PackLookupInput(workspaceID: origin, access: scoped, authorized: { authorized && scene == .active },
                    query: $query, selected: $selected, unmatched: $unmatched, onRead: { readCode = $0 }, hasRecordedBatch: !recorded.isEmpty, returnToReview: returnToReview,
                    reviewUnmatched: canReview ? startReview : nil, inPantry: true, input: $barcodeFields) {
                        matchingBatches(recorded: recorded)
                    }
                    .id(presentationScope?.owner)
            }
        }.privacySensitive().navigationTitle(pantryText("Find a package in Pantry"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .pantrySavedLotNavigation(model: model, selection: $selectedSavedLot)
        .sheet(item: $review, onDismiss: {
            if canReview, unmatched != nil, recordedBarcodeBatches.isEmpty { returnToReview = UUID() }
        }) { review in
            NavigationStack {
                PantryProductBatchView(model: model, lookupBatch: review.batch, access: review.access) {
                    if self.review?.id == review.id { self.review = nil }
                }
            }
                .environment(\.pantryDigestAccess, review.access.forPackReview(current: access, scene: scene, saving: model.busy))
        }
        .onChange(of: presentationScope, initial: true) { _, newScope in
            // During an authorized save the private snapshot briefly refreshes. Keep the
            // query so Back returns to the same scan, with the newly verified amounts.
            if newScope == nil, model.busy, let prior = lookupScope, prior.awaitingSnapshot() { return }
            if newScope != lookupScope?.scope {
                selected = nil; unmatched = nil; readCode = nil; query = ""
                barcodeFields = PackLookupFields()
            }
            if !seededBarcode, let newScope, newScope.origin == origin, scoped != nil {
                barcodeFields = PackLookupFields(code: initialBarcode, submitShortcut: !initialBarcode.isEmpty)
                seededBarcode = true
            }
            lookupScope = scoped
            if review?.access.scope != newScope { review = nil }
        }
    }

    @ViewBuilder private func matchingBatches(recorded: [InventoryLot]) -> some View {
        if let result = batchResults(recorded: recorded) {
            Section {
                if result.exact.isEmpty && result.lots.isEmpty { Text(pantryText("No recorded batches.")).accessibilityIdentifier("pack.find.noBatches") }
                if let number = readCode?.gs1?.lot, selected != nil || !recorded.isEmpty {
                    Text(pantryFormat(result.exact.isEmpty ? "No recorded batch matches lot %@. Showing this product’s batches." : "Matches for lot %@ appear first.", number))
                }
                ForEach(result.exact + result.lots) { lot in
                    Group {
                        if let recoveredAccess {
                            NavigationLink {
                                PantryLotEntryView(model: model, lotID: lot.id, accessAllowed: authorized && recoveredAccess(),
                                                   recoveredHistoryAccess: recoveredAccess)
                                    .environment(\.pantryDigestAccess, nil)
                            } label: { PackLotLabel(lot: lot, access: nil) }
                        } else if let scoped {
                            PantrySavedLotLink(model: model, lotID: lot.id, scope: scoped.scope, selection: $selectedSavedLot) {
                                PackLotLabel(lot: lot, access: scoped)
                            }
                        }
                    }.accessibilityIdentifier("pack.find.lot." + lot.id.uuidString)
                }
            } header: {
                Text(verbatim: result.title).marketJournalTitle(.title3)
                    .accessibilityFocused($resultFocused)
                    .id(Anchor.results)
            }
        }
    }

    // A counted package may have an unknown pack size. Local stickers additionally require a saved retailer match.
    private var recordedBarcodeBatches: [InventoryLot] {
        guard allowsPackageReview, scoped != nil, let readCode, readCode.catalogGTIN != nil,
              let gtin = readCode.canonicalGTIN else { return [] }
        let lots = model.snapshot?.lots ?? []
        let codes = PantryPackageLookup.codes(for: lots)
        return lots.filter { codes[$0.id]?.canonicalGTIN == gtin }
    }

    private func batchResults(recorded: [InventoryLot]) -> (title: String, exact: [InventoryLot], lots: [InventoryLot])? {
        let lots = model.snapshot?.lots ?? []
        let title: String
        let candidates: [InventoryLot]
        if let selected, let scoped,
           (try? PantryDigestStore.shared.packMemory.match(selected.barcode, retailer: selected.retailer, scope: scoped.scope)) == selected {
            title = selected.label
            let recordedIDs = Set(recorded.map(\.id))
            candidates = lots.filter { $0.foodID == selected.id || recordedIDs.contains($0.id) }
        } else if !recorded.isEmpty {
            title = pantryText("Batches with this barcode")
            candidates = recorded
        } else {
            let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return (name, [], lots.filter { $0.name.localizedStandardContains(name) })
        }
        let ranked = PantryPackageLookup.ranked(candidates, for: readCode, among: lots)
        return (title, ranked.exact, ranked.other)
    }

    private func startReview(_ barcode: CapturedBarcode, retailer: String, typed: Bool, access: PantryDigestAccess) throws {
        guard authorized, scoped?.scope == access.scope else { throw PantryDigestFailure.changed }
        let batch = try PantryDigestStore.shared.packMemory.reviewUnmatched(barcode, retailer: retailer, productName: query,
            typed: typed, access: access, canEdit: canReview)
        review = PackageReview(batch: batch, access: access)
    }
}

enum PantryPackageLookup {
    static func ranked(_ candidates: [InventoryLot], for code: CapturedBarcode?, among lots: [InventoryLot])
        -> (exact: [InventoryLot], other: [InventoryLot]) {
        guard let code, let gtin = code.canonicalGTIN, let number = code.gs1?.lot else { return ([], candidates) }
        let codes = codes(for: lots)
        let exact = candidates.filter { codes[$0.id]?.canonicalGTIN == gtin && codes[$0.id]?.gs1?.lot == number }
        let ids = Set(exact.map(\.id))
        return (exact, candidates.filter { !ids.contains($0.id) })
    }

    /// A split portion can retain the original package identity without a barcode of its own.
    static func codes(for lots: [InventoryLot]) -> [UUID: CapturedBarcode] {
        let indexed = Dictionary(uniqueKeysWithValues: lots.map { ($0.id, $0) })
        var codes: [UUID: CapturedBarcode] = [:]
        var resolved = Set<UUID>()
        for lot in lots where !resolved.contains(lot.id) {
            var current = lot
            var visited = Set<UUID>()
            var code: CapturedBarcode?
            while visited.insert(current.id).inserted {
                code = current.packageCode ?? codes[current.id]
                if code != nil || resolved.contains(current.id) { break }
                guard let id = current.splitFromLotID, let parent = indexed[id],
                      parent.foodID == lot.foodID, parent.source.originID == lot.source.originID else { break }
                current = parent
            }
            resolved.formUnion(visited)
            if let code { for id in visited { codes[id] = code } }
        }
        return codes
    }
}

extension PantryDigestAccess {
    // The lookup's environment can still be nil just after its snapshot returns.
    // The access that opened this sheet rechecks its owner and generation on every call.
    @MainActor func forPackReview(current: Self?, scene: ScenePhase, saving: Bool) -> Self? {
        if let current, current.scope != scope { return nil }
        let live = current ?? self
        switch scene {
        case .active:
            guard (authorized() && live.authorized()) || (saving && awaitingSnapshot() && live.awaitingSnapshot()) else { return nil }
        case .inactive:
            guard current != nil, retainsPresentation(), live.retainsPresentation() else { return nil }
        default:
            return nil
        }
        return live
    }
}

extension InventoryLot {
    var packageBatchLabel: String { batchLabel(includeCount: true) }

    fileprivate func batchLabel(includeCount: Bool) -> String {
        var pieces: [String] = []
        if let manufacturer = packageCode?.gs1?.lot { pieces.append(pantryFormat("Lot %@", manufacturer)) }
        if let ordinal = intakeOrdinal {
            pieces.append(pantryFormat("Batch %@ in this intake", (ordinal + 1).formatted()))
            if includeCount { pieces.append(pantryCount(count, estimate: countWording)) }
        }
        if pieces.isEmpty { pieces.append(pantryFormat("Batch %@", String(id.uuidString.suffix(8)))) }
        return pieces.joined(separator: " · ")
    }
}

struct PackLotLabel: View {
    let lot: InventoryLot
    let access: PantryDigestAccess?
    @Environment(\.locale) private var locale
    private func day(_ value: MealDay) -> String { PantryVoiceDateEvidence.formatted(value, locale: locale) }
    @ObservedObject private var store = PantryDigestStore.shared
    @ObservedObject private var printed = PantryDigestStore.shared.packageDates
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(lot.name).font(Theme.editorialFont(.title3))
            Text(pantryPlacePath(lot.location, lot.namedPlace) + " · " + pantryCount(lot.count, estimate: lot.countWording))
                .font(.body.weight(.medium)).monospacedDigit().foregroundStyle(Theme.action)
            Text(lot.batchLabel(includeCount: false)).font(.subheadline).foregroundStyle(Theme.secondary)
            if let access, access.authorized(), access.scope.origin == lot.source.originID {
                if let label = try? printed.load(access.scope, lot: lot.id) {
                    if let chosen = label.verifiedDay {
                        Text(label.sourceLabel + " · " + label.meaning.label + " · " + day(chosen))
                    }
                    if let original = label.originalPrintedWording {
                        LabeledContent(pantryText("Original printed wording"), value: original)
                    }
                }
                if let doc = try? store.document(access.scope) {
                    if let range = doc.currentGuideRange(for: lot) {
                        Text("USDA FoodKeeper · " + range.qualityWindowTitle + " · " + range.qualityWindowDays(day))
                    }
                    if let rule = doc.rules.first(where: { $0.lotID == lot.id && $0.revision == lot.revision && $0.source == nil }) {
                        Text(pantryText("Personal check day") + " · " + day(rule.day))
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

enum PackRebuyDraft {
    enum LineMatch { case exact, unconfirmed, different }
    static func match(_ line: ShoppingLine, pack: ConfirmedPantryPack?, shop: ShoppingLedger) -> LineMatch {
        guard let pack else { return .unconfirmed }
        let sources = shop.contributions(forLineID: line.id)
        var confirmed = false
        var unconfirmed = false
        for source in sources {
            if let size = source.originalPack?.amountPerPack ?? source.capture?.amountPerPack,
               (try? size.converted(to: pack.size.unit)) != pack.size.amount { return .different }
            if case .imported(let batchID) = source.source,
               let batch = shop.importBatches.first(where: { $0.id == batchID && $0.undoneAt == nil }),
               let prior = batch.preview.lines.first(where: { $0.id == source.id })?.pantryProductLink {
                guard prior == pack.id else { return .different }
                confirmed = true
            } else { unconfirmed = true }
        }
        return confirmed && !unconfirmed ? .exact : .unconfirmed
    }

    static func canIncrease(_ line: ShoppingLine, pack: ConfirmedPantryPack?, shop: ShoppingLedger, confirmedUnlinked: Bool) -> Bool {
        switch match(line, pack: pack, shop: shop) {
        case .different: false
        case .exact: true
        case .unconfirmed: pack == nil || confirmedUnlinked
        }
    }

    static func stage(name: String, count: Int64, pack: ConfirmedPantryPack?, shop: ShoppingLedger, id: UUID) throws -> StagedListImport {
        guard (1...10_000).contains(count) else { throw ProductBatchError.invalid }
        let literal = String(count) + " × " + (pack?.label ?? name)
        let amount: Quantity
        if let pack {
            amount = Quantity(amount: try pack.size.amount.multiplied(by: Rational(count)), unit: pack.size.unit, originalLiteral: literal)
        } else { amount = Quantity(amount: try Rational(count), unit: .count, originalLiteral: literal) }
        let row = StagedImportLine(id: UUID(), proposedLineID: UUID(), originalText: literal, name: name, quantity: amount,
            unresolvedReason: nil, duplicateLineIDs: [], originalPack: pack.map { .init(count: Int(count), amountPerPack: $0.size) },
            pantryProductLink: pack?.id)
        var draft = try shop.stageImport(text: literal, source: .typed, importID: id)
        draft.lines = [row]
        return try shop.refreshImportMatches(draft)
    }
}

struct ShopPackLookupEntry: View {
    @ObservedObject var ledger: LedgerModel
    let shopID: UUID
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.shoppingListAuthorization) private var authorize
    @Environment(\.pantryDigestAccess) private var access
    @State private var barcodeFields = PackLookupFields()
    @State private var query = ""
    @State private var selected: ConfirmedPantryPack?
    @State private var count = ""
    @State private var preview: StagedListImport?
    @State private var confirmedUnlinked = false
    @State private var target: UUID?
    @State private var status: String?
    @State private var operationID = UUID()
    private var scoped: PantryDigestAccess? {
        guard let access, access.authorized(), pickup.pantryReadIsCurrent, access.scope.origin == pickup.pantrySnapshot?.state.workspaceID else { return nil }
        return access
    }
    private var presentationScope: PantryDigestScope? {
        guard let access, access.canPresent(), pickup.pantryReadIsCurrent,
              access.scope.origin == pickup.pantrySnapshot?.state.workspaceID else { return nil }
        return access.scope
    }
    private var name: String { selected?.name ?? query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func current() -> Bool {
        guard authorize(), ledger.shop?.id == shopID else { return false }
        guard let selected else { return true }
        guard let scoped else { return false }
        return (try? PantryDigestStore.shared.packMemory.match(selected.barcode, retailer: selected.retailer, scope: scoped.scope)) == selected
    }
    var body: some View {
        WorkingForm {
            if authorize(), let shop = ledger.shop, shop.id == shopID {
                if let preview, let line = preview.lines.first, current() {
                    Section(pantryText("Review shopping change")) {
                        Text(selected?.label ?? name).font(.headline)
                        if let selected { Text(count + " × " + pantryQuantity(selected.size)) }
                        if let amount = line.quantity { Text(pantryFormat("Add %@", pantryQuantity(amount))) }
                        Picker(pantryText("Shopping line"), selection: $target) {
                            Text(pantryText("Add a new line")).tag(nil as UUID?)
                            ForEach(shop.importMatchOptions(for: preview, decisions: [:])[line.id] ?? [], id: \.lineID) { option in
                                if option.canAdd, let row = shop.lines.first(where: { $0.id == option.lineID }),
                                   PackRebuyDraft.match(row, pack: selected, shop: shop) != .different {
                                    Text(pantryFormat("Increase %@ · %@", row.name, shop.shoppingRowQuantity(for: row) ?? "—")).tag(Optional(row.id))
                                }
                            }
                        }
                        let targetLine = target.flatMap { id in shop.lines.first(where: { $0.id == id }) }
                        if let targetLine, selected != nil, PackRebuyDraft.match(targetLine, pack: selected, shop: shop) == .unconfirmed {
                            Toggle(pantryText("I checked that this list line means this exact pack."), isOn: $confirmedUnlinked)
                        }
                        Button(pantryText("Add to my list")) {
                            Task {
                                guard current(), self.preview == preview else { return }
                                let choice = target.map(ImportResolution.addToLine) ?? .addNew
                                let didSave = await ledger.editShop(key: "buyConfirmedPack", shopID: shopID, authorize: current) { shop in
                                    if let target {
                                        guard let row = shop.lines.first(where: { $0.id == target }),
                                              PackRebuyDraft.canIncrease(row, pack: selected, shop: shop, confirmedUnlinked: confirmedUnlinked) else { throw LedgerError.incompatibleMatch }
                                    }
                                    _ = try shop.commitImport(preview, decisions: [line.id: choice])
                                }
                                if didSave { self.preview = nil; count = ""; operationID = UUID(); status = pantryText("Shopping list updated.") }
                                else { status = pantryText("Review the current list before trying again.") }
                                UIAccessibility.post(notification: .announcement, argument: status)
                            }
                        }.buttonStyle(PrimaryAction()).disabled(ledger.saving || ledger.hasPendingSave ||
                            targetLine.map { !PackRebuyDraft.canIncrease($0, pack: selected, shop: shop, confirmedUnlinked: confirmedUnlinked) } == true)
                        Button(pantryText("Edit")) { self.preview = nil }
                    }
                } else {
                    PackLookupInput(workspaceID: presentationScope?.origin, access: scoped, authorized: { authorize() },
                        query: $query, selected: $selected, unmatched: .constant(nil), input: $barcodeFields) { EmptyView() }
                    if !name.isEmpty, current() {
                        Section(selected?.label ?? name) {
                            let lines = shop.lines.filter { !$0.isTrashed && !$0.isHandled && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame && PackRebuyDraft.match($0, pack: selected, shop: shop) != .different }
                            if lines.isEmpty { Text(pantryText("No matching lines on this list.")) }
                            ForEach(lines) { line in
                                let quantity = try? shop.outstandingQuantity(forLineID: line.id)
                                VStack(alignment: .leading) {
                                    LabeledContent(line.name, value: pantryQuantity(quantity))
                                    if selected != nil, PackRebuyDraft.match(line, pack: selected, shop: shop) == .unconfirmed {
                                        Text(pantryText("Same name · pack not confirmed")).font(.caption)
                                    }
                                }
                            }
                            if let selected, let scoped {
                                let lots = pickup.pantrySnapshot?.lots.filter { $0.foodID == selected.id } ?? []
                                if lots.isEmpty { Text(pantryText("No recorded batches.")) }
                                ForEach(lots) { lot in PackLotLabel(lot: lot, access: scoped) }
                            }
                            TextField(pantryText("Packages to add"), text: $count).keyboardType(.numberPad)
                            Button(pantryText("Buy this pack again")) { prepare(shop) }
                                .disabled(Int(count).map { !(1...10_000).contains($0) } ?? true)
                        }
                    }
                }
                if let status { Text(status) }
            }
        }.privacySensitive().navigationTitle(pantryText("Buy this pack again"))
        .onChange(of: target) { _, _ in confirmedUnlinked = false }
        .onChange(of: presentationScope) { _, _ in
            barcodeFields = PackLookupFields()
            selected = nil; query = ""; preview = nil; target = nil; status = nil
        }
    }
    private func prepare(_ shop: ShoppingLedger) {
        guard current(), let number = Int64(count), (1...10_000).contains(number) else { return }
        do {
            preview = try PackRebuyDraft.stage(name: name, count: number, pack: selected, shop: shop, id: operationID)
            target = nil; confirmedUnlinked = false; status = nil
        } catch { status = pantryText("Review the current list before trying again.") }
    }
}
