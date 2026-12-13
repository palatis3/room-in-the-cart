import CoreDomain
import LocalStore
import PhotosUI
import SwiftUI

struct PantryProductBatchView: View {
    @ObservedObject var model: PantryModel
    @State private var batch: PantryProductBatch
    @StateObject private var catalogScope = BatchCatalogScope()
    @Environment(\.pantryDigestAccess) private var access
    @ObservedObject private var memory = PantryDigestStore.shared.packMemory
    @State private var atHome = true
    @State private var retailer = ""
    @State private var typedKind = "manual"
    private struct InputFeedback: Identifiable {
        enum Result { case added(UUID), repeated(UUID, CapturedBarcode), message(String) }
        var id = UUID()
        let result: Result
    }
    @State private var inputFeedback: InputFeedback?
    @AccessibilityFocusState private var feedbackFocused: Bool
    @State private var createdLotIDs = Set<UUID>()
    @State private var savedRows: [UUID: UUID] = [:]
    @State private var selectedSavedLot: PantrySavedLotRoute?
    @State private var merchant = ""
    @State private var purchaseTimeZone = TimeZone.current
    @State private var date = Calendar.current.startOfDay(for: Date())
    @State private var confirmed = false
    @State private var photoConsent = false
    @State private var editingCount = false
    @MainActor private final class ProductSelection: ObservableObject {
        @Published var row: PantryProductBatch.Candidate?
    }
    @StateObject private var selection = ProductSelection()
    @StateObject private var liveCamera = LivePackageSession()
    @State private var reviewingLookup = false
    @State private var review: PantryReceiptReview?
    @State private var preparationID: UUID?
    @State private var restoreReviewFocus = false
    private enum ReviewFocus: Hashable { case opener, confirmation, product(Int) }
    @AccessibilityFocusState private var reviewFocus: ReviewFocus?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var result: String?
    private let launchShelf: PantryShelfCount?
    private let didFinishWithLot: ((UUID) -> Void)?
    private let lookupAccess: PantryDigestAccess?
    private let closeLookup: (() -> Void)?
    @State private var savedLotID: UUID?
    @State private var initialAccess: PantryDigestAccess?
    @Environment(\.scenePhase) private var scene
    @State private var restoredRows: [ReviewedPackSave.Row] = []
    @State private var recovery: ReviewedPackSave?
    @State private var recoveryReadFailed = false
    @State private var offeredDraft: StoredPantryScanDraft?
    @State private var draftVersion: UUID?
    @State private var directlySavedDraft: StoredPantryScanDraft?
    @State private var inspectedDraft = false
    @State private var draftWriteFailed = false
    @State private var draftChangedElsewhere = false
    @State private var saved = false
    @State private var working = false
    @State private var code = ""
    @State private var name = ""
    @FocusState private var focus: String?
    @Environment(\.dismiss) private var dismiss

    init(model: PantryModel, workspaceID: UUID, sourceShelf: PantryShelfCount? = nil, didFinishWithLot: ((UUID) -> Void)? = nil) {
        launchShelf = sourceShelf
        lookupAccess = nil
        closeLookup = nil
        self.didFinishWithLot = didFinishWithLot
        self.model = model
        _batch = State(initialValue: PantryProductBatch(workspaceID: workspaceID, sourceShelf: sourceShelf))
    }
    init(model: PantryModel, lookupBatch: PantryProductBatch, access: PantryDigestAccess, close: @escaping () -> Void) {
        self.model = model
        launchShelf = nil
        lookupAccess = access
        closeLookup = close
        didFinishWithLot = nil
        var unplaced = lookupBatch
        unplaced.locateNewRows(from: 0, on: nil)
        _batch = State(initialValue: unplaced)
        _initialAccess = State(initialValue: access)
        _reviewingLookup = State(initialValue: true)
    }

    private var confirmationText: String {
        guard atHome else { return pantryText("I received these packages and checked the date and usable quantities.") }
        if batch.candidates.contains(where: { $0.included && $0.onePackageUnknown }) {
            return pantryText("I checked these packages and the amounts shown.")
        }
        return pantryText("I checked these physical packages and usable amounts.")
    }

    private var authorized: Bool {
        scene == .active && model.phase == .ready && model.snapshot?.state.workspaceID == batch.workspaceID &&
            (lookupAccess?.authorized() ?? true) &&
            (initialAccess == nil || (access?.scope == initialAccess?.scope && access?.authorized() == true))
    }
    private var canPresent: Bool {
        if authorized { return true }
        guard model.phase == .ready, model.snapshot?.state.workspaceID == batch.workspaceID,
              let access, access.scope.origin == batch.workspaceID,
              initialAccess == nil || access.scope == initialAccess?.scope else { return false }
        return access.retainsPresentation()
    }

    private var activeShelf: PantryShelfCount? {
        guard atHome, let shelf = batch.sourceShelf, shelf == launchShelf,
              shelf.isActive(in: .shared, access: access, workspace: batch.workspaceID) else { return nil }
        return shelf
    }

    private var canCapture: Bool {
        authorized && !working && review == nil && !saved && !reviewingLookup &&
            !draftChangedElsewhere && !recoveryReadFailed && recovery == nil && offeredDraft == nil
    }

    private var scanDraft: PantryScanDraft {
        PantryScanDraft(batch: batch, atHome: atHome, merchant: merchant, retailer: retailer, purchaseDate: date, purchaseZone: purchaseTimeZone)
    }

    var body: some View {
        Group { content }
            .pantrySavedLotNavigation(model: model, selection: $selectedSavedLot)
            .task(id: access?.scope) { inspectPending() }
            .onChange(of: scene) { _, phase in
                if phase == .background { invalidateReview() }
            }
            .onChange(of: scanDraft) { _, _ in persistDraft() }
            .onChange(of: reviewingLookup) { _, editing in if !editing { persistDraft() } }
    }

    @ViewBuilder private var content: some View {
        if reviewingLookup, !draftChangedElsewhere, offeredDraft == nil, recovery == nil, !recoveryReadFailed, inspectedDraft, authorized, let row = batch.candidates.first {
            candidateEditor(row, finishEditing: { reviewingLookup = false }, cancelLookup: closeLookup, current: { authorized })
        } else {
            batchForm
        }
    }

    private var batchForm: some View {
        ScrollViewReader { reader in
            VStack(spacing: 0) {
                if review != nil, canPresent {
                    // This stays outside the scrolling form and the reserved review
                    // footprint. The native toolbar reduces this target to 36 points.
                    Button(action: cancelReview) {
                        Label(pantryText(typeSize.isAccessibilitySize ? "Cancel" : "Cancel review"), systemImage: "chevron.backward")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minWidth: 44, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(pantryText("Cancel review"))
                    .accessibilityIdentifier("productBatch.cancelReview")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal).padding(.vertical, 4).background(Theme.surface)
                    Divider()
                }
                batchFields.onChange(of: inputFeedback?.id) { _, id in
                    guard let id, authorized else { return }
                    reader.scrollTo(id, anchor: .top)
                    if !liveCamera.presented { feedbackFocused = true }
                }
                if showsReviewFooter {
                    reviewFooter {
                        reader.scrollTo("packageConfirmation", anchor: .center)
                        reviewFocus = .confirmation
                    }
                }
            }
        }
        .disabled(working || !authorized)
        .navigationTitle(review == nil ? pantryText("Scan products") : visibleReviewTitle)
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive().scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: focus != nil, title: pantryText("Done"), identifier: "productBatch.keyboardDone") { focus = nil }
        .toolbar {
            if review == nil {
                ToolbarItem(placement: .cancellationAction) { Button(pantryText("Cancel"), action: closeBatch).disabled(working) }
            }
        }
        .interactiveDismissDisabled(working)
        .accessibilityHidden(liveCamera.presented)
        .modifier(LivePackagePresentation(session: liveCamera, authorized: { canCapture },
            typeBarcode: { focus = "code" }, destination: .batch(stageLiveScan)))
        .sheet(item: $selection.row) { selected in
            NavigationStack {
                if authorized, let row = batch.candidates.first(where: { $0.id == selected.id }) {
                    candidateEditor(row, focusCount: editingCount, finishEditing: { selection.row = nil }, current: {
                        authorized && selection.row?.id == selected.id && batch.candidates.contains { $0.id == selected.id }
                    })
                }
            }
        }
        .onChange(of: batch.candidates) { _, _ in confirmed = false }
        .onChange(of: merchant) { _, _ in confirmed = false }
        .onChange(of: date) { old, new in if !Calendar.current.isDate(old, inSameDayAs: new) { confirmed = false } }
        .onChange(of: canPresent) { _, allowed in
            if !allowed {
                invalidateReview()
                selection.row = nil
                let scope = catalogScope.id
                Task { await PantryProductCatalog.shared.close(scope: scope) }
            }
        }
    }

    private var batchFields: some View {
        WorkingForm {
            if !canPresent {
                if working, model.busy, model.phase == .ready, scene == .active, let initialAccess,
                   initialAccess.scope.origin == batch.workspaceID, model.snapshot?.state.workspaceID == batch.workspaceID,
                   initialAccess.awaitingSnapshot() {
                    ProgressView(pantryText("Working…")).accessibilityIdentifier("productBatch.refreshing")
                } else {
                    Text(pantryText("Unlock the authorized private workspace to view pantry food."))
                }
            } else if recoveryReadFailed {
                Text(pantryText("The pending pack save could not be opened."))
                Button(pantryText("Retry")) { inspectPending() }
            } else if let recovery, review == nil {
                Section(pantryText("Finish the reviewed pack save")) {
                    ForEach(recovery.rows) { row in
                        VStack(alignment: .leading) { Text(row.name).font(.headline); Text(row.description) }
                    }
                    Button(pantryText("Retry exact save")) { recover(recovery) }.buttonStyle(PrimaryAction())
                    if model.snapshot?.state.revision != recovery.batch.expectedRevision {
                        Button(pantryText("Review current pantry")) { recover(recovery, discardIfStale: true) }
                    }
                }
            } else if draftChangedElsewhere {
                Text(pantryText("This scan changed in another window. Reopen Scan products to see the current draft."))
                Button(pantryText("Close"), action: closeBatch).accessibilityIdentifier("productBatch.closeChangedDraft")
            } else if let offeredDraft {
                Section {
                    let count = offeredDraft.value.batch.candidates.count
                    let title = count == 1 ? pantryText("Continue 1 scanned item") : pantryFormat("Continue %lld scanned items", Int64(count))
                    Button(title) {
                        resume(offeredDraft)
                    }.buttonStyle(PrimaryAction()).accessibilityIdentifier("productBatch.resume")
                    Button(pantryText("Discard unfinished scan"), role: .destructive) { discard(offeredDraft) }
                        .accessibilityIdentifier("productBatch.discardDraft")
                    Text(pantryText("Unfinished scans stay on this device for seven days."))
                }
            } else if saved {
                HStack(spacing: 12) {
                    if !typeSize.isAccessibilitySize {
                        PantryPear(pose: .saved, size: 56).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(pantryText("Product batch saved.")).marketJournalTitle(.title2)
                            .accessibilityIdentifier("productBatch.saved")
                        LabeledContent(pantryText("New pantry batches"), value: createdLotIDs.count.formatted())
                            .font(.subheadline.weight(.medium)).monospacedDigit()
                            .accessibilityIdentifier("productBatch.newLotCount")
                    }
                }
                .pantryPaper()
                if !restoredRows.isEmpty {
                    ForEach(restoredRows) { row in
                        savedRow(id: row.lotID, code: row.barcode, dateWording: row.reviewedDateWording,
                                 ordinal: row.ordinal)
                    }
                } else {
                    ForEach(batch.candidates.filter(\.included)) { row in
                        if let id = savedRows[row.id] {
                            savedRow(id: id, code: row.barcode, dateWording: row.reviewedDateWording,
                                     ordinal: row.ordinal)
                        }
                    }
                }
                if restoredRows.isEmpty { savedReceiptLinks }
                Button(pantryText("Done")) {
                    finish(with: savedLotID)
                }.buttonStyle(PrimaryAction()).accessibilityIdentifier("productBatch.done")
            } else if let review {
                Section {
                    if atHome {
                        ForEach(batch.candidates.filter(\.included)) { row in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(row.name).marketJournalTitle(.title2)
                                Text(row.reviewEvidenceLine).font(.subheadline).foregroundStyle(Theme.secondary)
                                barcodeLookupNote(row.barcode)
                                if !row.onePackageUnknown {
                                    Text(pantryText("Amount usable") + " · " + pantryPrintedQuantity(row.usable.isEmpty ? row.total?.description ?? "" : row.usable, unit: row.unit))
                                        .font(.headline).monospacedDigit()
                                } else if let wording = row.reviewedDateWording {
                                    LabeledContent(pantryText("Printed wording to review"), value: wording)
                                }
                                Label(pantryPlacePath(row.location, row.namedPlace), systemImage: "mappin")
                                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pantryPaper()
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("productBatch.reviewItem." + String(row.ordinal))
                            .accessibilityFocused($reviewFocus, equals: .product(row.ordinal))
                        }
                    }
                    ForEach(review.facts) { row in
                        let candidate = batch.candidates.first { $0.ordinal == row.ordinal }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.name).marketJournalTitle(.title2)
                            Text(verbatim: candidate?.reviewEvidenceLine ?? row.originalLine)
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            barcodeLookupNote(candidate?.barcode)
                            Text(pantryFormat("Received %@", pantryQuantity(row.received)))
                            Text(pantryFormat("Usable %@", pantryQuantity(row.usable)))
                                .font(.headline).monospacedDigit()
                            switch row.stock {
                            case .added(let location):
                                Text(pantryText("Add a separate physical batch"))
                                Text(verbatim: pantryPlacePath(location, review.newPlaces[row.lineID]))
                            case .linked:
                                Text(pantryText("Link evidence to the delivered batch. Its pantry count stays the same."))
                                if let delivery = candidate?.linkedDelivery {
                                    Text(PantryReceiptDelivery.label(for: delivery.lot, purchase: delivery.purchase))
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .pantryPaper()
                        .accessibilityElement(children: .combine)
                        .accessibilityFocused($reviewFocus, equals: .product(row.ordinal))
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        if !atHome {
                            let merchant = review.facts.first?.merchant ?? ""
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) {
                                    Text(verbatim: merchant).fontWeight(.semibold)
                                    Spacer(minLength: 0)
                                    Text(date, format: .dateTime.year().month().day())
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: merchant).fontWeight(.semibold)
                                    Text(date, format: .dateTime.year().month().day())
                                }
                            }
                            .environment(\.timeZone, purchaseTimeZone)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        Button(pantryText(atHome ? "Save pantry count" : "Save received products")) { commit(review) }
                            .buttonStyle(PrimaryAction())
                            .accessibilityIdentifier("productBatch.commit")
                    }
                }.disabled(working)
                .task(id: review.id) {
                    guard authorized, self.review?.id == review.id else { return }
                    if let ordinal = atHome ? batch.candidates.first(where: \.included)?.ordinal : review.facts.first?.ordinal {
                        reviewFocus = .product(ordinal)
                    }
                }
                .transition(reduceMotion ? .identity : .opacity)
            } else {
                if let shelf = activeShelf {
                    Text(pantryFormat("Counting in %@", shelf.defaultPlace.path))
                        .font(.headline).accessibilityIdentifier("productBatch.shelf")
                }
                Section {
                    if typeSize.isAccessibilitySize {
                        packageSource.pickerStyle(.inline)
                    } else {
                        packageSource
                    }
                } footer: {
                    Text(pantryText("Choose Counted at home for food you already have."))
                }
                intakeFields
                if !batch.candidates.isEmpty {
                    Section(pantryText("Products to review")) {
                        draftProgress
                        ForEach(batch.candidates) { row in
                            productRow(row)
                                .accessibilityIdentifier("productBatch.row." + String(row.ordinal))
                            if let change = batch.lastIncrement, change.rowID == row.id, let code = row.barcode,
                               inputFeedback?.id != change.interaction || batch.repeatCount(rowID: row.id, scanned: code, requiresStockChoice: needsStockChoice) == nil {
                                Button(pantryFormat("Undo last package of %@", row.name)) {
                                    saveCountChange(rowID: row.id) { try $0.undoIncrement(change) }
                                }.accessibilityIdentifier("productBatch.undoEarlier")
                            }
                            if row.included && (row.total != nil || row.onePackageUnknown) {
                                Button(pantryText("Separate batches")) { separate(row) }
                                    .accessibilityIdentifier("pack.separate." + String(row.ordinal))
                                    .accessibilityLabel(pantryFormat("Separate batches of %@", row.name))
                            }
                        }
                    }
                    if batch.candidates.allSatisfy({ !$0.included }), let linked = batch.candidates.first(where: { $0.receiptLinkSaved }),
                       let existing = linked.existingReceipt {
                        savedReceiptLinks
                        Button(pantryText("Done")) { finish(with: existing.lotID) }.buttonStyle(PrimaryAction())
                    } else {
                        Section(pantryText("Record these packages")) {
                            if !atHome {
                                TextField(pantryText("Store or branch"), text: $merchant)
                                    .focused($focus, equals: "merchant")
                                    .textFieldStyle(WorkingInputStyle())
                                    .accessibilityIdentifier("productBatch.merchant")
                                ReceiptDatePicker(title: pantryText("Purchase date"), identifier: "productBatch.purchaseDate", date: $date)
                                    .environment(\.timeZone, purchaseTimeZone)
                            }
                            packageConfirmation
                        }
                    }
                }
            }
            if authorized, draftWriteFailed {
                Text(pantryText("The unfinished scan could not be saved."))
                Button(pantryText("Retry")) { persistDraft() }
            }
            if authorized, let result { Text(result).accessibilityIdentifier("productBatch.status") }
        }
    }

    private var scanButton: some View {
        LivePackageButton(session: liveCamera, workspaceID: batch.workspaceID,
            authorized: { canCapture },
            acceptsTypedLabel: true, scanNext: !batch.candidates.isEmpty,
            typeBarcode: { focus = "code" })
    }

    @ViewBuilder private var intakeFields: some View {
        Section {
            if let inputFeedback {
                // Keep both next steps in the same row when large text pushes
                // the scan action below the viewport.
                VStack(alignment: .leading, spacing: 12) {
                    feedbackCard(inputFeedback)
                    Divider()
                    scanButton
                }
                .buttonStyle(.borderless)
                .fixedSize(horizontal: false, vertical: true)
                .id(inputFeedback.id)
            } else {
                if batch.candidates.isEmpty && !typeSize.isAccessibilitySize {
                    HStack(spacing: 12) {
                        PantrySectionIcon("shippingbox")
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pantryText("Add a product")).marketJournalTitle(.title2)
                            Text(pantryText("Name and count your packages before saving."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .listRowSeparator(.hidden, edges: .bottom)
                }
                scanButton
            }
        } header: {
            if inputFeedback != nil {
                Text(pantryText("Latest product"))
            } else if typeSize.isAccessibilitySize || !batch.candidates.isEmpty {
                Text(pantryText("Add a product"))
            }
        }
        Section {
            TextField(pantryText("Barcode, if available"), text: $code).focused($focus, equals: "code")
                .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                .autocorrectionDisabled().textInputAutocapitalization(.never).accessibilityIdentifier("productBatch.code")
                .submitLabel(.next).onSubmit { focus = "name" }
                .listRowSeparator(.hidden, edges: .bottom)
            if code.count == 8 && code.allSatisfy(\.isNumber) {
                Picker(pantryText("Barcode format"), selection: $typedKind) {
                    Text(pantryText("Unknown")).tag("manual")
                    Text(verbatim: "UPC-E").tag("UPC-E")
                    Text(verbatim: "EAN-8").tag("EAN-8")
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                let title = pantryText("Product name or label text")
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
                TextEditor(text: $name)
                    .scrollContentBackground(.hidden)
                    .foregroundStyle(Theme.ink)
                    .frame(minHeight: 64)
                    .focused($focus, equals: "name")
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("productBatch.label")
            }
            .pantryPaper()
            .overlay {
                if focus == "name" {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.focus, lineWidth: 2)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }
            }
            .listRowSeparator(.hidden, edges: .bottom)
            Button {
                do {
                    let start = batch.candidates.count
                    let kind = code.count == 8 ? typedKind : "manual"
                    let raw = code.trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = try batch.addManual(name: name, code: raw, symbology: kind)
                    showIntake(start: start, barcode: raw.isEmpty ? nil : CapturedBarcode(symbology: kind, value: raw))
                    code = ""; name = ""; focus = nil
                } catch { showIntakeError() }
            } label: {
                Label(pantryText("Add typed product"), systemImage: "plus.circle")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("productBatch.add")
        } header: {
            Text(pantryText("Enter package details")).marketJournalTitle(.headline)
        }
        Section {
            if let access, access.scope.origin == batch.workspaceID, access.authorized(),
               let recent = try? memory.recent(access.scope), !recent.isEmpty {
                DisclosureGroup(pantryText("Recent confirmed packs")) {
                    ForEach(recent.prefix(20), id: \.key) { pack in
                        Button(pack.label) {
                            let code = pack.barcode.gs1.map { CapturedBarcode(symbology: "manual", value: $0.gtin) } ?? pack.barcode
                            retailer = pack.retailer
                            scanned(code)
                        }
                    }
                }
            }
            PantryProductPhotoInput(workspaceID: batch.workspaceID, consent: $photoConsent,
                authorized: { authorized && review == nil && !saved }, add: { source in
                let start = batch.candidates.count
                _ = try batch.addPhoto(source)
                showIntake(start: start, barcode: source.barcodes.count == 1 ? source.barcodes.first : nil)
            }, revoke: { batch.revokePhotos(); inputFeedback = nil; confirmed = false })
        }
    }

    // A navigation aid only. The model still validates the original draft at review and save.
    @ViewBuilder private var draftProgress: some View {
        let included = batch.candidates.filter(\.included)
        let deliveries = atHome ? [] : model.productDeliveries
        let unfinished = included.filter { row in
            if row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            if atHome { return row.place == nil || (try? row.homeCount()) == nil }
            guard let treatment = try? row.treatment(deliveries: deliveries, workspaceID: batch.workspaceID),
                  (try? row.usableQuantity()) != nil else { return true }
            return treatment == .add && row.place == nil
        }
        if included.count > 1 {
            let ready = included.count - unfinished.count
            VStack(alignment: .leading, spacing: 8) {
                Text(pantryFormat("%1$@ of %2$@ products ready", ready.formatted(), included.count.formatted()))
                    .font(.headline).monospacedDigit()
                ProgressView(value: Double(ready), total: Double(included.count))
                    .tint(Theme.action)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: ready)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            if let next = unfinished.first {
                Button {
                    editFeedbackRow(next.id, count: false)
                } label: {
                    let detail = [(next.ordinal + 1).formatted(), next.name].filter { !$0.isEmpty }.joined(separator: " · ")
                    Label(pantryFormat("Check product %@", detail), systemImage: "pencil")
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("productBatch.nextIncomplete")
            }
        }
    }

    private var unplacedPackages: [PantryProductBatch.Candidate] {
        batch.candidates.filter { $0.included && $0.linkedDelivery == nil && $0.place == nil }
    }

    @ViewBuilder private var packageConfirmation: some View {
        let missing = unplacedPackages
        if missing.isEmpty {
            Toggle(confirmationText, isOn: $confirmed)
                .accessibilityIdentifier("productBatch.received")
                .accessibilityFocused($reviewFocus, equals: .confirmation)
                .id("packageConfirmation")
        } else {
            // Resolve the missing fact here. Reopening the full product editor
            // can hide both the explanation and the place picker at large type.
            ForEach(missing) { row in
                let name = row.name.isEmpty ? (row.barcode?.displayValue ?? pantryText("Product photo")) : row.name
                let item = batch.candidates.count > 1 ? "\(row.ordinal + 1). \(name)" : name
                PantryPlacePicker(selection: missingPlace(for: row), lots: model.snapshot?.lots ?? [],
                                  id: "productBatch.missingPlace.\(row.ordinal)", title: pantryFormat("Place for %@", item))
            }
        }
    }

    private func missingPlace(for row: PantryProductBatch.Candidate) -> Binding<PantryPlace?> {
        Binding(get: { batch.candidates.first { $0.id == row.id }?.place }, set: { place in
            guard canCapture, let place, let index = batch.candidates.firstIndex(where: { $0.id == row.id }),
                  batch.candidates[index] == row, row.included, row.linkedDelivery == nil, row.place == nil else { return }
            batch.candidates[index].place = place
        })
    }

    @ViewBuilder private var savedReceiptLinks: some View {
        ForEach(batch.candidates.filter { !$0.included && $0.receiptLinkSaved }) { row in
            if let existing = row.existingReceipt {
                savedRow(id: existing.lotID, code: row.barcode, dateWording: row.reviewedDateWording,
                         ordinal: row.ordinal)
            }
        }
    }

    @ViewBuilder private func savedRow(id: UUID, code: CapturedBarcode?, dateWording: String?, ordinal: Int?) -> some View {
        if let access, access.authorized(), access.scope == initialAccess?.scope,
           access.scope.origin == batch.workspaceID {
            if let lot = model.snapshot?.lots.first(where: { $0.id == id }) {
                let encoded = (code ?? lot.packageCode)?.gs1?.dates.map { "GS1 (" + $0.ai + ") " + $0.literal }.joined(separator: " · ")
                let amount = lot.intakeOrdinal == nil ? pantryCount(lot.count, estimate: lot.countWording) : nil
                let value = [lot.name, pantryPlacePath(lot.location, lot.namedPlace), lot.packageBatchLabel,
                             amount, dateWording, encoded].compactMap { $0 }.joined(separator: " · ")
                Section {
                    PantryBatchHeading(lot: lot)
                    if let amount { Text(amount) }
                    if !createdLotIDs.contains(id) {
                        Text(pantryText("Evidence linked to an existing batch."))
                    }
                    if let encoded, !encoded.isEmpty { LabeledContent(pantryText("Encoded package date"), value: encoded) }
                    if let dateWording { LabeledContent(pantryText("Printed wording to review"), value: dateWording) }
                    PantrySavedLotLink(model: model, lotID: id, scope: access.scope, selection: $selectedSavedLot) {
                        Text(pantryText("Open saved batch"))
                    }
                    .accessibilityLabel(pantryText("Open saved batch") + " · " + value)
                    .accessibilityIdentifier("productBatch.openLot." + (ordinal.map(String.init) ?? id.uuidString))
                    barcodeLookupNote(lot.packageCode)
                    NavigationLink(pantryText("Add a date or reminder")) {
                        PackageDateChoices(model: model, lot: lot, access: access, code: code, reviewedDateWording: dateWording)
                    }.accessibilityLabel(pantryText("Add a date or reminder") + " · " + value)
                    .accessibilityIdentifier("pack.date." + (ordinal.map(String.init) ?? id.uuidString))
                }
            } else { Text(pantryText("This saved batch is no longer available.")) }
        }
    }

    /// Physical stock may already have committed. Reconcile shelf progress
    /// before clearing its protected record, including on a generic scanner retry.
    private func finishJournal(_ entry: ReviewedPackSave, access: PantryDigestAccess) throws -> String? {
        guard authorized, access.authorized(), access.scope == initialAccess?.scope,
              let snapshot = model.snapshot, snapshot.state.workspaceID == entry.batch.workspaceID else {
            throw PantryReceiptError.stale
        }
        let progress = try entry.reconcileShelf(in: PantryDigestStore.shared, lots: snapshot.lots, access: access)
        try memory.clearDraft(for: entry, access: access)
        try memory.clear(entry, scope: access.scope, authorized: access.authorized)
        draftVersion = nil
        createdLotIDs = entry.newLotIDs
        return progress == .changed ? pantryText("The food was saved. Review the shelf count again.") : nil
    }

    private var packageSource: some View {
        Picker(pantryText("Package source"), selection: Binding(get: { atHome }, set: changeSource)) {
            Text(pantryText("Counted at home")).fixedSize(horizontal: false, vertical: true).tag(true)
            Text(pantryText("Received purchase")).fixedSize(horizontal: false, vertical: true).tag(false)
        }
        .accessibilityIdentifier("pack.source")
    }

    private var reviewTitle: String { pantryText(atHome ? "Review pantry count" : "Review received products") }

    private var visibleReviewTitle: String {
        typeSize.isAccessibilitySize ? pantryText(atHome ? "Review count" : "Review delivery") : reviewTitle
    }

    private var showsReviewFooter: Bool {
        let canReviewDraft = inspectedDraft || (lookupAccess == nil && initialAccess == nil && access == nil)
        guard focus == nil, canPresent, canReviewDraft, !draftChangedElsewhere, !recoveryReadFailed,
              recovery == nil, offeredDraft == nil, !saved, !batch.candidates.isEmpty else { return false }
        return review != nil || batch.candidates.contains(where: \.included) ||
            !batch.candidates.contains { $0.receiptLinkSaved && $0.existingReceipt != nil }
    }

    private var needsPackageConfirmation: Bool {
        !confirmed && model.canEdit && batch.candidates.contains(where: \.included) && unplacedPackages.isEmpty
            && (atHome || !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func reviewFooter(showConfirmation: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Divider()
            if review == nil && needsPackageConfirmation {
                Button(pantryText("Go to package confirmation"), action: showConfirmation)
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("productBatch.showConfirmation")
            } else if review == nil {
                Button(visibleReviewTitle, action: prepare)
                    .buttonStyle(PrimaryAction())
                    .disabled(!confirmed || working || !model.canEdit || (!atHome && merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .accessibilityLabel(reviewActionLabel)
                    .accessibilityInputLabels([Text(visibleReviewTitle), Text(reviewActionLabel)])
                    .accessibilityFocused($reviewFocus, equals: .opener)
                    .accessibilityIdentifier("productBatch.review")
                    .task(id: restoreReviewFocus) {
                        guard restoreReviewFocus, authorized, review == nil else { return }
                        restoreReviewFocus = false
                        reviewFocus = .opener
                    }
            } else {
                // Reserve the exact original control footprint outside the scrolling form.
                // A repeated tap here cannot reach either the commit or the cancel control.
                PrimaryActionLabel(label: Text(visibleReviewTitle)).hidden()
                    .overlay { Text(pantryText("Not recorded yet")).font(.headline).foregroundStyle(Theme.ink) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(pantryText("Not recorded yet"))
                    .accessibilityIdentifier("productBatch.reviewPending")
            }
        }
        .padding(.horizontal).padding(.bottom, 4).background(Theme.surface)
    }

    private var reviewActionLabel: String {
        let included = batch.candidates.filter(\.included)
        guard included.count == 1, let row = included.first, !row.name.isEmpty else { return reviewTitle }
        let detail: String?
        if !row.onePackageUnknown, let size = try? ComparisonModel.quantity(row.perPack, row.unit) {
            detail = pantryQuantity(size)
        } else if let barcode = row.barcode {
            detail = barcode.displayValue
        } else if row.onePackageUnknown {
            detail = pantryText("One package, contents unknown")
        } else {
            detail = nil
        }
        let identity = detail.map { pantryFormat("%@, %@", row.name, $0) } ?? row.name
        return pantryFormat("%@, %@", reviewTitle, identity)
    }

    private func cancelReview() {
        guard review != nil, authorized, !working else { return }
        review = nil
        result = nil
        restoreReviewFocus = true
    }

    private func invalidateReview() {
        preparationID = nil
        restoreReviewFocus = false
        review = nil
        confirmed = false
        reviewFocus = nil
    }

    private func finish(with lotID: UUID?) {
        if let draftVersion, let access, authorized {
            do { try memory.updateDraft(nil, replacing: draftVersion, access: access); self.draftVersion = nil }
            catch { draftWriteFailed = true; return }
        }
        if let lotID, let didFinishWithLot {
            didFinishWithLot(lotID)
        } else {
            closeBatch()
        }
    }

    private func closeBatch() {
        if let closeLookup { closeLookup() } else { dismiss() }
    }

    @ViewBuilder private func barcodeLookupNote(_ code: CapturedBarcode?) -> some View {
        if code?.lookupScope == .checkDigitsOrFormat {
            Text(pantryText("These digits are kept as entered. Find this batch by food name."))
                .font(.subheadline).accessibilityIdentifier("productBatch.findByName")
        }
    }

    private func draftAmount(_ row: PantryProductBatch.Candidate) -> String? {
        guard let total = row.total else { return nil }
        guard let usable = try? row.usableQuantity() else { return pantryText("Confirm amount") }
        if usable.amount != total || row.requiresExplicitUsable {
            return pantryFormat("Usable %@", pantryBatchQuantity(usable))
        }
        return pantryPrintedQuantity(total.description, unit: row.unit)
    }

    @ViewBuilder private func productRow(_ row: PantryProductBatch.Candidate) -> some View {
        let label = VStack(alignment: .leading, spacing: 5) {
            if batch.candidates.count > 1 {
                Text(pantryFormat("Product %@", (row.ordinal + 1).formatted()))
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
            }
            if row.name.isEmpty, row.barcode?.catalogGTIN != nil {
                Label(pantryText("Find the package name and size"), systemImage: "barcode.viewfinder")
                if let code = row.barcode { Text(verbatim: code.displayValue).font(.caption) }
            } else {
                Text(row.name.isEmpty ? (row.barcode?.value ?? pantryText("Product photo")) : row.name)
                    .font(.headline).foregroundStyle(Theme.ink)
            }
            if row.existingReceipt != nil { Text(pantryText(row.receiptLinkSaved ? "Linked to a recorded purchase" : "Existing purchase selected · excluded from new stock")).font(.caption) }
            else if !row.included { Text(pantryText("Skipped")).font(.caption) }
            else if row.onePackageUnknown { Text(pantryText("One package, contents unknown")).font(.caption) }
            else if let amount = draftAmount(row) {
                Text(verbatim: amount)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            else if atHome {
                Text(pantryText("Enter an amount or leave the contents unknown.")).font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            } else { Text(pantryText("Choose a package size and count.")).font(.caption) }
            if row.included, row.linkedDelivery == nil {
                Label(row.place?.path ?? pantryText("Choose a place"), systemImage: "mappin")
                    .font(.subheadline)
                    .foregroundStyle(row.place == nil ? Theme.action : Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        if #available(iOS 18, *) {
            NavigationLink {
                candidateEditor(row, current: { authorized })
            } label: { label }
        } else {
            // A link attached to this mutable form row can stall the iOS 17 navigation stack.
            Button {
                focus = nil
                editingCount = false
                selection.row = row
            } label: {
                label.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    private func candidateEditor(_ row: PantryProductBatch.Candidate, focusCount: Bool = false,
                                 finishEditing: (() -> Void)? = nil, cancelLookup: (() -> Void)? = nil, current: @escaping () -> Bool) -> some View {
        PantryProductCandidateEditor(row: captureDraftBinding(row, in: $batch.candidates),
            model: model, access: access, atHome: atHome, deliveries: atHome ? [] : model.productDeliveries,
            scope: catalogScope.id, focusCount: focusCount, finishEditing: finishEditing, cancelLookup: cancelLookup,
            correctBarcode: correctBarcode, authorized: current)
    }

    private func stageLiveScan(_ code: CapturedBarcode) -> LivePackageResult {
        scanned(code)
        if let feedback = inputFeedback, var summary = feedbackSummary(feedback) {
            if case .added(let id) = feedback.result, let row = batch.candidates.last, row.id == id {
                let staged = scanDraft
                summary.rejectNewRead = { rejectLiveRead(row, staged: staged, interaction: feedback.id) }
            }
            return summary
        }
        return LivePackageResult(title: pantryText("Unlock the authorized private workspace to view pantry food."))
    }

    private func rejectLiveRead(_ row: PantryProductBatch.Candidate, staged: PantryScanDraft, interaction: UUID) -> Bool {
        guard canCapture, inspectedDraft, inputFeedback?.id == interaction, scanDraft == staged,
              let access, access.authorized(), access.scope == initialAccess?.scope, let version = draftVersion else { return false }
        do {
            guard let stored = try memory.scanDraft(access.scope), stored.version == version, stored.value == staged
            else { throw PantryDigestFailure.changed }
            var next = batch
            try next.rejectLatestScan(row)
            let value = PantryScanDraft(batch: next, atHome: atHome, merchant: merchant, retailer: retailer,
                                        purchaseDate: date, purchaseZone: purchaseTimeZone)
            let saved = try memory.updateDraft(next.candidates.isEmpty ? nil : value, replacing: version, access: access)
            directlySavedDraft = saved
            draftVersion = saved?.version
            draftWriteFailed = false
            inputFeedback = nil
            batch = next
            confirmed = false
            return true
        } catch PantryDigestFailure.changed {
            draftChangedElsewhere = true
            inputFeedback = nil
        } catch { draftWriteFailed = true }
        return false
    }

    private func feedbackSummary(_ feedback: InputFeedback) -> LivePackageResult? {
        switch feedback.result {
        case .added(let id):
            guard let row = batch.candidates.first(where: { $0.id == id }) else { return nil }
            var details = row.barcode.map { [$0.displayValue] } ?? []
            if let pack = row.remembered, row.confirmedPackID != nil {
                details.append(pantryText("From your saved packages") + " · " + pantryQuantity(pack.size))
            } else if row.name.isEmpty, row.barcode?.catalogGTIN != nil {
                details.append(pantryText("Check the package for its name and size."))
            }
            if !row.included {
                details.append(pantryText(row.receiptLinkSaved ? "Linked to a recorded purchase" : "Skipped"))
            } else if !row.name.isEmpty {
                if row.onePackageUnknown {
                    details.append(pantryText("One package, contents unknown"))
                } else if let amount = draftAmount(row) {
                    details.append(amount)
                } else {
                    details.append(pantryText(atHome ? "Enter an amount or leave the contents unknown." : "Choose a package size and count."))
                }
                if (row.onePackageUnknown || row.total != nil) && row.linkedDelivery == nil {
                    details.append(row.place?.path ?? pantryText("Choose a place"))
                }
            }
            let title = row.name.isEmpty ? pantryText("Package to review") : row.name
            return LivePackageResult(title: title, details: details,
                review: .init(label: pantryText("Review package details"), run: { editFeedbackRow(id, count: false) }))
        case .repeated(let id, let code):
            guard let row = batch.candidates.first(where: { $0.id == id }) else { return nil }
            let title = row.name.isEmpty ? code.displayValue : row.name
            let change = batch.lastIncrement
            let countedHere = change?.interaction == feedback.id
            let editor = LivePackageResult.Action(label: pantryText(row.included ? "Edit package count" : "Review skipped product"),
                                                  run: { editFeedbackRow(id, count: true) })
            let separate = LivePackageResult.Action(label: pantryText("Separate batch or date"), run: {
                guard canCapture, self.inputFeedback?.id == feedback.id else { return }
                self.separate(row, scanned: code, splitExistingCount: batch.lastIncrement?.interaction == feedback.id)
            })
            guard let count = batch.repeatCount(rowID: id, scanned: code, requiresStockChoice: needsStockChoice),
                  let size = try? ComparisonModel.quantity(row.perPack, row.unit) else {
                let differingStamp = row.barcode?.gs1?.lot != code.gs1?.lot || (row.barcode?.gs1?.dates ?? []) != (code.gs1?.dates ?? [])
                let message = differingStamp ? pantryText("The lot or date differs. Review this package separately.")
                    : pantryText("Already in this batch. Change its package count to add another.")
                return LivePackageResult(title: title, details: [message],
                                         review: editor, separate: separate)
            }
            let countText = packageCountLabel(count)
            let revision = model.snapshot?.state.revision
            let alternateCount = countedHere ? count - 1 : min(count + 1, 10_000)
            let controls = LivePackageResult.CountControls(count: countText, alternateCount: packageCountLabel(alternateCount),
                canIncrement: !countedHere && count < 10_000,
                canUndo: countedHere, update: { undo in
                    guard canCapture, inputFeedback?.id == feedback.id, revision == model.snapshot?.state.revision,
                          batch.candidates.first(where: { $0.id == id }) == row else { return nil }
                    saveCountChange(rowID: id) { next in
                        if undo, let change, change.interaction == feedback.id { try next.undoIncrement(change) }
                        else if !undo { try next.countOneMore(rowID: id, scanned: code, interaction: feedback.id,
                                                              expectedCount: count, requiresStockChoice: needsStockChoice) }
                    }
                    return self.feedbackSummary(feedback)
                })
            var details = [pantryFormat("Each package: %@", pantryQuantity(size)), countText]
            if draftWriteFailed { details.append(pantryText("The unfinished scan could not be saved.")) }
            return LivePackageResult(title: title, details: details,
                                     review: editor, counting: controls, separate: separate)
        case .message(let message):
            return LivePackageResult(title: message)
        }
    }

    private var needsStockChoice: Bool { !atHome && !model.productDeliveries.isEmpty }

    private func packageCountLabel(_ count: Int) -> String {
        count == 1 ? pantryText("1 package in this draft") : pantryFormat("%lld packages in this draft", Int64(count))
    }

    /// Publish both the count and Undo only after the protected draft wins its revision check.
    private func saveCountChange(rowID: UUID, _ update: (inout PantryProductBatch) throws -> Void) {
        guard canCapture, inspectedDraft, let access, access.authorized(),
              access.scope == initialAccess?.scope, let version = draftVersion else { return }
        do {
            try verifyMatches()
            var next = batch
            try update(&next)
            guard next != batch else { return }
            let value = PantryScanDraft(batch: next, atHome: atHome, merchant: merchant, retailer: retailer,
                                        purchaseDate: date, purchaseZone: purchaseTimeZone)
            guard let saved = try memory.updateDraft(value, replacing: version, access: access) else { return }
            directlySavedDraft = saved
            draftWriteFailed = false
            draftVersion = saved.version
            batch = next
            confirmed = false
            if UIAccessibility.isVoiceOverRunning, let row = next.candidates.first(where: { $0.id == rowID }),
               let count = Int(row.packages.trimmingCharacters(in: .whitespaces)) {
                UIAccessibility.post(notification: .announcement, argument: packageCountLabel(count))
            }
        } catch PantryDigestFailure.changed {
            draftChangedElsewhere = true
            inputFeedback = nil
            selection.row = nil
            invalidateReview()
        } catch ProductBatchError.invalid {
            // Another activation already applied this interaction or the row now needs full review.
            return
        } catch { draftWriteFailed = true }
    }

    private func editFeedbackRow(_ id: UUID, count: Bool) {
        guard canCapture, let row = batch.candidates.first(where: { $0.id == id }) else { return }
        focus = nil
        editingCount = count && row.included
        selection.row = row
    }

    @ViewBuilder private func feedbackCard(_ feedback: InputFeedback) -> some View {
        if let summary = feedbackSummary(feedback) {
            VStack(alignment: .leading, spacing: 6) {
                switch feedback.result {
                case .added:
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary.title).marketJournalTitle(.title2)
                        ForEach(summary.details.indices, id: \.self) { index in
                            Text(verbatim: summary.details[index])
                                .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityFocused($feedbackFocused)
                    .accessibilityIdentifier("productBatch.latestProduct")
                    if let action = summary.review {
                        feedbackAction(action.label, id: "productBatch.latestReview", action: action.run)
                    }
                case .repeated:
                    Text(summary.title).marketJournalTitle(.title2)
                    Text(verbatim: summary.details.joined(separator: "\n"))
                        .monospacedDigit()
                        .accessibilityFocused($feedbackFocused).accessibilityIdentifier("productBatch.inputStatus")
                    if let counting = summary.counting { PackageCountActions(controls: counting, inCamera: false) { _ in } }
                    if let action = summary.review {
                        feedbackAction(action.label, id: "productBatch.editRepeated", action: action.run)
                    }
                    if let separate = summary.separate {
                        feedbackAction(separate.label, id: "productBatch.separateRepeated", systemImage: "square.split.2x1", action: separate.run)
                    }
                case .message:
                    Text(summary.title).accessibilityFocused($feedbackFocused).accessibilityIdentifier("productBatch.inputStatus")
                }
            }
            .buttonStyle(.borderless)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func feedbackAction(_ title: String, id: String, systemImage: String = "pencil",
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }.accessibilityIdentifier(id)
    }

    private func scanned(_ code: CapturedBarcode) {
        guard canCapture else { return }
        do {
            let start = batch.candidates.count
            _ = try batch.addScan(code)
            showIntake(start: start, barcode: code)
        } catch { showIntakeError() }
    }

    private func showIntake(start: Int, barcode: CapturedBarcode?) {
        batch.locateNewRows(from: start, on: activeShelf)
        recognizeNewRows(start: start)
        let added = batch.candidates.count - start
        let outcome: InputFeedback.Result
        if added == 1 {
            outcome = .added(batch.candidates[start].id)
        } else if added > 1 {
            outcome = .message(pantryFormat("%lld products added to review.", Int64(added)))
        } else if let barcode, let row = batch.candidate(matching: barcode) {
            outcome = .repeated(row.id, barcode)
        } else {
            outcome = .message(pantryText("Already in this batch."))
        }
        inputFeedback = InputFeedback(result: outcome)
        confirmed = false
    }

    private func showIntakeError() {
        inputFeedback = InputFeedback(result: .message(pantryText("Check the product wording and the 12-product batch limit.")))
    }
    private func recognizeNewRows(start: Int) {
        guard let access, access.authorized(), batch.workspaceID == access.scope.origin else { return }
        for index in start..<batch.candidates.count {
            guard let code = batch.candidates[index].barcode else { continue }
            batch.candidates[index].retailer = retailer
            if let pack = try? memory.match(code, retailer: retailer, scope: access.scope) { batch.candidates[index].use(pack) }
        }
    }
    private func verifyMatches() throws {
        for row in batch.candidates where row.included && row.confirmedPackID != nil {
            guard let access, access.authorized(), access.scope.origin == batch.workspaceID, let code = row.barcode,
                  try memory.match(code, retailer: row.retailer, scope: access.scope) == row.remembered else { throw PantryReceiptError.stale }
        }
    }
    private func separate(_ row: PantryProductBatch.Candidate, scanned: CapturedBarcode? = nil, splitExistingCount: Bool = true) {
        do {
            try batch.separate(row.id, scanned: scanned, splitExistingCount: splitExistingCount)
            batch.locateNewRows(from: batch.candidates.count - 1, on: activeShelf)
            editingCount = true; selection.row = batch.candidates.last
            inputFeedback = nil
        } catch { showIntakeError() }
    }

    private func correctBarcode(_ value: String, for id: UUID) throws {
        guard authorized, !working, !saved, review == nil else { throw ProductBatchError.invalid }
        try batch.correctManualBarcode(value, for: id)
        inputFeedback = nil
    }

    private func prepare() {
        guard review == nil, !working, authorized, confirmed, model.canEdit else { return }
        guard unplacedPackages.isEmpty else { confirmed = false; return }
        let request = UUID()
        preparationID = request
        focus = nil
        working = true
        Task {
            defer { working = false }
            do {
                let rows = batch.candidates
                let store = merchant, purchaseDate = date
                try verifyMatches()
                let proposal = try await atHome ? model.reviewHomePacks(batch) : model.reviewProducts(batch, merchant: store, purchaseDate: purchaseDate, confirmed: confirmed, timeZone: purchaseTimeZone)
                guard preparationID == request, authorized, confirmed, batch.candidates == rows, merchant == store, date == purchaseDate else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { review = proposal }
                result = nil
            } catch ProductBatchError.chooseStockAction {
                guard preparationID == request, authorized else { return }
                result = pantryText("Open each included product and choose a delivery or a separate physical batch.")
            } catch ProductBatchError.changedDelivery, PantryReceiptError.stale {
                guard preparationID == request, authorized else { return }
                await model.load()
                guard preparationID == request, authorized else { return }
                confirmed = false
                result = pantryText("Review the delivery and package unit again before saving.")
            } catch {
                guard preparationID == request, authorized else { return }
                result = pantryText("Check the name, amount per package and whole package count for every included product.")
            }
        }
    }

    private func changeSource(_ newValue: Bool) {
        guard atHome != newValue else { return }
        atHome = newValue
        batch.forgetIncrement()
        confirmed = false
        for index in batch.candidates.indices {
            batch.candidates[index].stockAction = nil
            batch.candidates[index].onePackageUnknown = false
        }
    }

    private func persistDraft() {
        guard inspectedDraft, !draftChangedElsewhere, !reviewingLookup, !working, !saved, offeredDraft == nil, recovery == nil, !recoveryReadFailed,
              authorized, let access, initialAccess?.scope == access.scope, access.authorized() else { return }
        if let saved = directlySavedDraft {
            directlySavedDraft = nil
            if saved.version == draftVersion && saved.value == scanDraft { return }
        }
        do {
            let record = try memory.updateDraft(batch.candidates.isEmpty ? nil : scanDraft, replacing: draftVersion, access: access)
            draftVersion = record?.version
            draftWriteFailed = false
        } catch {
            draftWriteFailed = true
            if case PantryDigestFailure.changed = error {
                draftChangedElsewhere = true
                draftWriteFailed = false
                selection.row = nil
                review = nil
            }
        }
    }

    private func resume(_ record: StoredPantryScanDraft) {
        guard authorized, let access, access.authorized(), initialAccess?.scope == access.scope,
              (try? memory.scanDraft(access.scope))?.version == record.version else { draftChangedElsewhere = true; return }
        let value = record.value
        inputFeedback = nil
        reviewingLookup = false; draftWriteFailed = false
        review = nil; confirmed = false
        batch = value.batch; atHome = value.atHome; merchant = value.merchant
        retailer = value.retailer; date = value.purchaseDate; purchaseTimeZone = value.purchaseZone
        offeredDraft = nil; draftVersion = record.version
        if let change = batch.lastIncrement, let row = batch.candidates.first(where: { $0.id == change.rowID }),
           let code = row.barcode {
            inputFeedback = InputFeedback(id: change.interaction, result: .repeated(row.id, code))
        }
    }

    private func discard(_ record: StoredPantryScanDraft) {
        guard authorized, let access, initialAccess?.scope == access.scope else { return }
        do {
            try memory.updateDraft(nil, replacing: record.version, access: access)
            // Discard means an empty intake, including a seed supplied by package lookup.
            // An older editor cannot resurrect the deleted draft because writes compare its version.
            batch = PantryProductBatch(workspaceID: access.scope.origin, sourceShelf: launchShelf)
            review = nil; confirmed = false; reviewingLookup = false; selection.row = nil
            merchant = ""; retailer = ""; atHome = true; date = Calendar.current.startOfDay(for: Date())
            purchaseTimeZone = .current; name = ""; code = ""; photoConsent = false; inputFeedback = nil
            offeredDraft = nil; draftVersion = nil; draftWriteFailed = false
        } catch {
            draftChangedElsewhere = true
        }
    }

    private func inspectPending() {
        recoveryReadFailed = false
        guard let access, access.scope.origin == batch.workspaceID, access.authorized(), !working else { return }
        if initialAccess == nil { initialAccess = access }
        guard initialAccess?.scope == access.scope else { return }
        do {
            recovery = try memory.pending(access.scope)
            if recovery == nil, let current = try memory.scanDraft(access.scope), current.version != draftVersion {
                offeredDraft = current
            } else { offeredDraft = nil }
            inspectedDraft = true
        } catch { recoveryReadFailed = true }
    }

    private func recover(_ entry: ReviewedPackSave, discardIfStale: Bool = false) {
        guard let access, authorized, access.scope.origin == batch.workspaceID, access.authorized(), !working else { return }
        working = true
        Task {
            defer { working = false }
            var physicallySaved = false
            do {
                guard try memory.pending(access.scope) == entry else { throw PantryReceiptError.stale }
                let applied = try await model.packSaveAlreadyApplied(entry)
                if !applied && discardIfStale {
                    await model.load()
                    guard authorized, let state = model.snapshot?.state, state.revision != entry.batch.expectedRevision,
                          try await !model.packSaveAlreadyApplied(entry) else { throw PantryReceiptError.stale }
                    try memory.clear(entry, scope: access.scope, authorized: access.authorized)
                    recovery = nil; review = nil; confirmed = false; result = nil
                    offeredDraft = try memory.scanDraft(access.scope)
                    draftVersion = nil
                    return
                }
                if !applied { try await model.saveReceipt(entry.review) }
                else { await model.load() }
                guard authorized, access.authorized() else { throw PantryReceiptError.stale }
                physicallySaved = true
                result = try finishJournal(entry, access: access)
                restoredRows = entry.rows
                savedLotID = entry.rows.first?.lotID
                savedRows = Dictionary(uniqueKeysWithValues: entry.rows.map { ($0.id, $0.lotID) })
                recovery = nil; saved = true
                UIAccessibility.post(notification: .announcement, argument: result ?? pantryText("Product batch saved."))
            } catch {
                guard authorized, access.authorized() else { return }
                result = pantryText(physicallySaved ? "The food is saved. Retry to finish recording the result." : "Could not confirm the save. Retry the reviewed change.")
                UIAccessibility.post(notification: .announcement, argument: result)
            }
        }
    }

    private func commit(_ proposal: PantryReceiptReview) {
        guard !working, authorized, confirmed, review?.id == proposal.id else { return }
        working = true
        Task {
            defer { working = false }
            guard authorized, confirmed, review?.id == proposal.id else { return }
            var physicallySaved = false
            do {
                try verifyMatches()
                if let access, access.authorized(), try memory.scanDraft(access.scope)?.version != draftVersion {
                    draftChangedElsewhere = true
                    throw PantryDigestFailure.changed
                }
                if let access, access.scope.origin == batch.workspaceID, access.authorized(),
                   let exact = try ReviewedPackSave(review: proposal, intake: batch, scope: access.scope, atHome: atHome) {
                    try memory.stage(exact, scope: access.scope, authorized: access.authorized)
                    recovery = exact
                }
                if atHome { try await model.saveReceipt(proposal) }
                else { try await model.saveProducts(batch, review: proposal) }
                physicallySaved = true
                if authorized {
                    result = nil
                    if let recovery, let access {
                        result = try finishJournal(recovery, access: access)
                        self.recovery = nil
                    } else {
                        createdLotIDs = Set((proposal.batch?.writes ?? []).filter { $0.record.key.kind == .lot && $0.expectedRevision == 0 }.map { $0.record.key.id })
                    }
                    if let draftVersion, let access {
                        try memory.updateDraft(nil, replacing: draftVersion, access: access)
                        self.draftVersion = nil
                    }
                    let physicalIDs = Set(model.snapshot?.lots.map(\.id) ?? [])
                    for row in batch.candidates where row.included {
                        let id = atHome ? row.id : proposal.facts.first(where: { $0.ordinal == row.ordinal })?.lotID
                        if let id {
                            savedRows[row.id] = id
                            if savedLotID == nil, physicalIDs.contains(id) { savedLotID = id }
                        }
                    }
                    UIAccessibility.post(notification: .announcement, argument: result ?? pantryText("Product batch saved."))
                    saved = true; review = nil
                }
            } catch {
                await model.load()
                if authorized {
                    if let access, access.authorized() {
                        do { recovery = try memory.pending(access.scope) }
                        catch { recoveryReadFailed = true }
                    }
                    if recovery != nil { review = nil }
                    if physicallySaved { result = pantryText("The food is saved. Retry to finish recording the result.") }
                    else if recovery != nil || recoveryReadFailed { result = pantryText("Could not confirm the save. Retry the reviewed change.") }
                    else { result = pantryText("The batch could not be saved. Review the current pantry and try again.") }
                    UIAccessibility.post(notification: .announcement, argument: result)
                }
            }
        }
    }
}

private final class BatchCatalogScope: ObservableObject {
    let id = UUID()
    deinit {
        let scope = id
        Task { await PantryProductCatalog.shared.close(scope: scope) }
    }
}

private struct PantryProductCandidateEditor: View {
    @Binding var row: PantryProductBatch.Candidate
    @ObservedObject var model: PantryModel
    let access: PantryDigestAccess?
    let atHome: Bool
    let deliveries: [PantryReceiptDelivery]
    let scope: UUID
    var focusCount = false
    var finishEditing: (() -> Void)? = nil
    var cancelLookup: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    let correctBarcode: (String, UUID) throws -> Void
    let authorized: () -> Bool
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var editingBarcode = false
    @State private var labelPhotoConsent = false
    @State private var labelProposal: PantryProductBatch.LabelReading?
    private struct Lookup: Equatable {
        let id = UUID()
        let code: CapturedBarcode
    }
    @State private var lookupRequest: Lookup?
    @State private var message: String?
    @FocusState private var field: String?

    private var stockChoice: Binding<ReceiptImportDraft.Treatment?> {
        Binding(get: {
            switch row.stockAction {
            case .separate: return .add
            case .link(let saved) where deliveries.contains(saved): return .link(saved.id)
            default: return nil
            }
        }, set: { action in
            switch action {
            case .add: row.stockAction = .separate
            case .link(let id):
                if let chosen = deliveries.first(where: { $0.id == id }) { row.stockAction = .link(chosen) }
            default: row.stockAction = nil
            }
        })
    }

    @ViewBuilder private var measuredPackageFields: some View {
        let sizeTitle = pantryText("Amount in each package")
        WorkingField(sizeTitle, onTitleTap: { field = "size" }) {
            TextField(sizeTitle, text: $row.perPack, prompt: Text(verbatim: "—"))
                .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                .focused($field, equals: "size")
                .submitLabel(.next).onSubmit { field = "count" }
                .accessibilityIdentifier("productBatch.packSize")
        }
        Picker(pantryText("Unit"), selection: $row.unit) {
            ForEach(UnitOfMeasure.allCases, id: \.self) { Text(pantryUnit($0)).tag($0) }
        }
        let countTitle = pantryText(atHome ? "Packages counted" : "Packages received")
        let countField = TextField(text: $row.packages, prompt: Text(verbatim: "—")) { Text(countTitle) }
            .keyboardType(.numberPad)
            .textFieldStyle(WorkingInputStyle()).monospacedDigit()
            .focused($field, equals: "count")
            .accessibilityLabel(countTitle)
            .accessibilityIdentifier("productBatch.packCount")
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text(countTitle).font(.subheadline).foregroundStyle(Theme.secondary).accessibilityHidden(true)
                countField.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture { field = "count" }
        } else {
            LabeledContent(countTitle) { countField.multilineTextAlignment(.trailing) }
        }
        if let total = row.total {
            LabeledContent(pantryText("Amount usable")) {
                TextField(row.requiresExplicitUsable ? pantryText("Confirm amount") : total.description, text: $row.usable)
                    .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                    .multilineTextAlignment(.trailing).focused($field, equals: "usable")
                    .accessibilityIdentifier("productBatch.usable")
                Text(pantryUnit(row.unit, singular: (try? row.usableQuantity())?.amount == .one))
            }
        }
    }

    var body: some View {
        WorkingForm {
            if authorized() {
                Section {
                    Toggle(pantryText("Include this product"), isOn: $row.included)
                        .disabled(row.existingReceipt != nil).accessibilityIdentifier("productBatch.include")
                    if let code = row.barcode {
                        LabeledContent(pantryText("Barcode"), value: code.displayValue)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(pantryText("Barcode")).accessibilityValue(code.displayValue)
                            .accessibilityIdentifier("productBatch.barcodeEvidence")
                        if row.enteredByHand && row.existingReceipt == nil {
                            Button(pantryText("Edit barcode")) {
                                field = nil
                                editingBarcode = true
                            }.accessibilityIdentifier("productBatch.editBarcode")
                        }
                        if code.lookupScope == .checkDigitsOrFormat {
                            Text(pantryText("Check the barcode digits and format. You can still save the food and find it by name."))
                                .font(.subheadline).accessibilityIdentifier("productBatch.codeNeedsReview")
                        }
                    }
                    if !row.original.isEmpty {
                        Text(verbatim: row.original)
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .pantryPaper()
                    }
                }
                if row.included {
                    if let code = row.barcode, code.catalogGTIN != nil {
                        Section {
                            if row.confirmedPackID != nil {
                                Label(pantryText("From your saved packages"), systemImage: "checkmark.circle")
                                DisclosureGroup(pantryText("Find the package name and size")) { lookupControls(code) }
                            } else {
                                lookupControls(code)
                            }
                        }
                    }
                    if !deliveries.isEmpty || row.stockAction != nil {
                        Picker(pantryText("Stock action"), selection: stockChoice) {
                            Text(pantryText("Choose a stock action")).tag(nil as ReceiptImportDraft.Treatment?)
                            Text(pantryText("Add a separate physical batch")).tag(Optional(ReceiptImportDraft.Treatment.add))
                            ForEach(deliveries) { delivery in
                                Text(PantryReceiptDelivery.label(for: delivery.lot, purchase: delivery.purchase))
                                    .tag(Optional(ReceiptImportDraft.Treatment.link(delivery.id)))
                            }
                        }.accessibilityIdentifier("productBatch.stockAction")
                        if let selected = row.linkedDelivery {
                            if deliveries.contains(selected), selected.lot.unit == row.unit {
                                Text(pantryText("Link evidence to the delivered batch. Its pantry count stays the same."))
                            } else { Text(pantryText("Review the delivery and package unit again before saving.")) }
                        }
                    }
                    Section(pantryText("Check the package")) {
                        let title = pantryText("Food name")
                        WorkingField(title, onTitleTap: { field = "name" }) {
                            TextField(title, text: $row.name, prompt: Text(verbatim: "—"))
                                .textFieldStyle(WorkingInputStyle()).focused($field, equals: "name")
                                .accessibilityIdentifier("productBatch.productName")
                        }
                        if atHome && row.allowsOnePackageUnknown {
                            Toggle(pantryText("One package, contents unknown"), isOn: $row.onePackageUnknown)
                                .accessibilityIdentifier("productBatch.oneUnknown")
                        }
                        if row.onePackageUnknown {
                            let title = pantryText("Printed wording to review")
                            VStack(alignment: .leading) {
                                Text(title).font(.caption).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                                TextField(pantryText("Optional"), text: Binding(
                                    get: { row.dateWordingDraft ?? row.reviewedDateWording ?? "" },
                                    set: { row.dateWordingDraft = $0 }
                                ), axis: .vertical)
                                .accessibilityLabel(title).accessibilityIdentifier("productBatch.dateDraft")
                                .focused($field, equals: "dateDraft")
                                Text(pantryText("After saving the food, confirm the package date separately."))
                                    .font(.footnote).foregroundStyle(Theme.secondary)
                            }
                        } else {
                            measuredPackageFields
                        }
                        if row.linkedDelivery == nil {
                            PantryPlacePicker(selection: $row.place, lots: model.snapshot?.lots ?? [], id: "productBatch.location")
                        }
                    }
                    if row.barcode != nil && row.existingReceipt == nil && row.remembered == nil && row.appliedCatalog == nil {
                        DisclosureGroup(pantryText("Read a label for this barcode")) {
                            PantryProductPhotoInput(workspaceID: model.snapshot?.state.workspaceID, consent: $labelPhotoConsent,
                                authorized: { authorized() && row.included }, add: { source in
                                    labelProposal = nil
                                    labelProposal = try row.labelProposal(from: source)
                                }, revoke: { labelProposal = nil })
                                .id(row.barcode?.value)
                            if let proposal = labelProposal {
                                Text(verbatim: proposal.original)
                                if !proposal.name.isEmpty {
                                    Button(pantryFormat("Use label name: %@", proposal.name)) {
                                        row.name = proposal.name
                                    }
                                }
                                if !proposal.perPack.isEmpty {
                                    Button(pantryFormat("Use label size: %@", pantryPrintedQuantity(proposal.perPack, unit: proposal.unit))) {
                                        row.perPack = proposal.perPack
                                        row.unit = proposal.unit
                                        row.onePackageUnknown = false
                                    }
                                }
                            }
                        }
                    }
                }
                if let access, access.authorized(), access.scope.origin == model.snapshot?.state.workspaceID, row.included || row.existingReceipt != nil {
                    PantryPackMatchEditor(row: $row, model: model, access: access, authorized: authorized)
                }
            }
        }
        .navigationTitle(pantryText("Review product")).navigationBarTitleDisplayMode(.inline).privacySensitive()
        .toolbar {
            if let cancelLookup {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pantryText("Cancel"), action: cancelLookup)
                        .accessibilityIdentifier("productBatch.cancelLookupReview")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(pantryText("Keep edits")) {
                    if let finishEditing { finishEditing() } else { dismiss() }
                }.accessibilityIdentifier("productBatch.finishEditing")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: field != nil, title: pantryText("Done"), identifier: "productBatch.editorDone") { field = nil }
        .onAppear { if focusCount && row.included { field = "count" } }
        .sheet(isPresented: $editingBarcode) {
            if authorized(), let code = row.barcode {
                ManualBarcodeCorrectionView(code: code.value) { corrected in
                    guard authorized() else { throw ProductBatchError.invalid }
                    try correctBarcode(corrected, row.id)
                    lookupRequest = nil
                    message = nil
                }
            }
        }
        .task(id: lookupRequest) { [request = lookupRequest] in
            if let request { await lookup(request) }
        }
        .onChange(of: row.barcode) { _, _ in lookupRequest = nil; message = nil; labelPhotoConsent = false; labelProposal = nil }
        .onChange(of: row.included) { _, included in
            if !included { lookupRequest = nil; labelPhotoConsent = false; labelProposal = nil }
        }
        .onChange(of: authorized()) { _, allowed in if !allowed { lookupRequest = nil } }
        .onDisappear { lookupRequest = nil }
    }

    @ViewBuilder private func lookupControls(_ code: CapturedBarcode) -> some View {
        if let proposal = row.catalog {
            Label(pantryText("Suggestion from Open Food Facts"), systemImage: "barcode")
                .font(.headline)
            if let name = proposal.name { Text(verbatim: name) }
            if let quantity = proposal.quantity {
                Text(verbatim: quantity)
                if PantryProductBatch.Candidate.pack(quantity) == nil {
                    Text(pantryText("Enter the size from the package for this wording.")).font(.subheadline)
                }
            }
            if proposal.name != nil || PantryProductBatch.Candidate.pack(proposal.quantity ?? "") != nil {
                Button(pantryText("Use proposed details")) {
                    guard authorized(), row.included, row.barcode == code else { return }
                    row.use(proposal)
                    message = pantryText("Details added for review.")
                }.buttonStyle(.bordered)
                    .accessibilityIdentifier("productBatch.useCatalog")
            }
        } else {
            Button { field = "name" } label: {
                Label(pantryText("Enter package details"), systemImage: "pencil")
                    .font(.body.weight(.semibold)).frame(minHeight: 44)
            }
            .accessibilityIdentifier("productBatch.enterPackageDetails")
            lookupConsent(code)
        }
        if let message { Text(message).accessibilityIdentifier("productBatch.lookupStatus") }
        DisclosureGroup(pantryText("About Open Food Facts")) {
            if let proposal = row.catalog {
                lookupConsent(code)
                Link("Open Food Facts", destination: proposal.source)
                LabeledContent(pantryText("Retrieved"), value: proposal.fetched.formatted(date: .abbreviated, time: .shortened))
                if let modified = proposal.modified {
                    LabeledContent(pantryText("Source updated"), value: modified.formatted(date: .abbreviated, time: .omitted))
                }
            }
            Link(pantryText("Open Food Facts data and reuse terms"), destination: URL(string: "https://world.openfoodfacts.org/terms-of-use")!)
            Text(pantryText("The Open Food Facts database uses ODbL and its individual contents use DbCL. Check the package before using a proposal."))
        }
    }

    @ViewBuilder private func lookupConsent(_ code: CapturedBarcode) -> some View {
        Text(pantryText("Open Food Facts receives the barcode, the app version and your IP address. You can also enter the package details yourself."))
            .font(.subheadline)
        if lookupRequest == nil {
            Button {
                guard authorized(), row.included, row.barcode == code else { return }
                field = nil
                message = nil
                lookupRequest = Lookup(code: code)
            } label: {
                Label(pantryText("Look up name and size online"), systemImage: "magnifyingglass")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("productBatch.lookup")
        } else {
            ProgressView(pantryText("Looking up this barcode"))
            Button(pantryText("Cancel lookup")) { lookupRequest = nil }
                .accessibilityIdentifier("productBatch.cancelLookup")
        }
    }

    private func lookup(_ request: Lookup) async {
        let code = request.code
        let id = row.id
        func current() -> Bool {
            !Task.isCancelled && lookupRequest == request && authorized() && row.included && row.id == id && row.barcode == code
        }
        guard current() else { return }
        defer { if lookupRequest == request { lookupRequest = nil } }
        do {
            let value = try await PantryProductCatalog.shared.lookup(code, scope: scope, spanish: locale.language.languageCode?.identifier == "es")
            guard current() else { return }
            row.catalog = value
            message = value == nil ? pantryText("No catalog match. Enter the details from your package.") : nil
        } catch {
            if current() { message = pantryText("The catalog is unavailable. Enter the details from your package.") }
        }
    }
}

private struct ManualBarcodeCorrectionView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var code: String
    @State private var validationMessage: String?
    let save: (String) throws -> Void

    init(code: String, save: @escaping (String) throws -> Void) {
        _code = State(initialValue: code)
        self.save = save
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section(pantryText("Barcode")) {
                    TextField(pantryText("Barcode"), text: $code)
                        .textFieldStyle(WorkingInputStyle()).monospacedDigit()
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .accessibilityIdentifier("productBatch.correctedBarcode")
                    if let validationMessage { Text(validationMessage).accessibilityIdentifier("productBatch.correctionError") }
                }
            }
            .navigationTitle(pantryText("Edit barcode")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pantryText("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(pantryText("Save barcode")) {
                        do {
                            try save(code)
                            dismiss()
                        } catch ProductBatchError.duplicateBarcode {
                            validationMessage = pantryText("Another product in this batch already has that barcode. Check the code on the package.")
                        } catch {
                            validationMessage = pantryText("Enter a barcode from the package.")
                        }
                    }.disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("productBatch.saveBarcode")
                }
            }
        }
    }
}

struct PantryProductPhotoInput: View {
    let workspaceID: UUID?
    @Binding var consent: Bool
    let authorized: () -> Bool
    let add: (ScannedSource) throws -> Void
    let revoke: () -> Void
    @Environment(\.pantryDigestPermissionPrompt) private var permissionPrompt
    @State private var selection: PhotosPickerItem?
    @State private var camera = false
    @State private var busy = false
    @State private var message: String?
    @State private var request: Task<Void, Never>?
    @State private var generation = UUID()

    var body: some View {
        Toggle(pantryText("Read product photos on this device"), isOn: $consent)
            .accessibilityIdentifier("productBatch.photoConsent")
            .onChange(of: consent) { _, enabled in
                if !enabled { invalidate(); camera = false; selection = nil; revoke() }
            }
            .onChange(of: selection) { _, item in
                guard let item else { return }
                run {
                    guard let photo = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else { throw ScanFailure.invalidImage }
                    return try await OnDeviceScanService().scan(photo.data)
                } then: { source in if let source { try add(source) } }
            }
            .fullScreenCover(isPresented: $camera) {
                CameraCaptureView(authorize: { consent && authorized() }) { outcome in
                    camera = false
                    guard consent, authorized(), let outcome else { return }
                    run { try await OnDeviceScanService().scan(outcome.get()) } then: { if let source = $0 { try add(source) } }
                }.ignoresSafeArea()
            }
            .onDisappear { if !camera { invalidate() } }
        if consent {
            PhotosPicker(selection: $selection, matching: .images, preferredItemEncoding: .current) {
                Label(pantryText("Choose a product photo"), systemImage: "photo")
                    .frame(minHeight: 44)
            }.disabled(busy).accessibilityIdentifier("productBatch.photo")
            Button {
                run {
                    try await CameraCapturePermission.request(presenting: permissionPrompt?.presenter(for: workspaceID))
                    return nil
                } then: { _ in camera = true }
            } label: {
                Label(pantryText("Photograph a package"), systemImage: "camera")
                    .frame(minHeight: 44)
            }
            .disabled(busy)
            if busy { ProgressView(pantryText("Reading product photo…")) }
        }
        if let message { Text(message) }
    }
    private func invalidate() { generation = UUID(); request?.cancel(); request = nil; busy = false }
    private func run(_ prepare: @escaping () async throws -> ScannedSource?, then finish: @escaping (ScannedSource?) throws -> Void) {
        guard consent, authorized(), !busy else { return }
        let token = UUID()
        generation = token; busy = true; message = nil
        request = Task { @MainActor in
            defer { if generation == token { busy = false; selection = nil } }
            do {
                let source = try await prepare()
                guard generation == token, consent, authorized(), !Task.isCancelled else { return }
                try finish(source)
            } catch {
                if generation == token, consent, authorized(), !Task.isCancelled {
                    if case ProductBatchError.differentLabelBarcode = error {
                        message = pantryText("Check that the photo shows only this package. You can also type the name and size.")
                    } else {
                        message = pantryText("The photo could not be added. Try a smaller image or type the product.")
                    }
                }
            }
        }
    }
}
