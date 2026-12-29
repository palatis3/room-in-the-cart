import DeviceSurfaces
import CoreDomain
import LocalStore
import HouseholdClient
import SwiftUI

struct ReceiptSelectionSummary: View {
    let selected: Int
    let total: Int
    let detail: String
    let identifier: String
    var forPutaway = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(pantryFormat(forPutaway ? "On receipt · %@ of %@" : "Lines selected · %@ of %@",
                              selected.formatted(), total.formatted()))
                .marketJournalTitle(.title3).monospacedDigit()
                .accessibilityIdentifier(identifier)
            if forPutaway && selected > ReceiptImportDraft.selectionLimit {
                Text(pantryText("Select up to 50 lines. Skip other lines before previewing."))
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
            }
            Text(verbatim: detail).font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .pantryPaper()
    }
}

struct PantryReceiptEntry: View {
    @ObservedObject var model: PantryModel
    var didFinishWithLot: (UUID) -> Void = { _ in }
    var didSaveReceipt: () -> Void = {}
    var resumeRevision: UUID? = nil
    var initialSource: SourceMediaRecord? = nil
    var verifySource: @MainActor () async throws -> Void = {}
    @StateObject private var draftSession = PrivateReceiptDraftSession()
    @State private var resumedLines: ReceiptLineDraft?
    @State private var discardVersion: UUID?
    @State private var importedPrivateDelivery = false
    @State private var aliases: [InventoryReceiptAlias] = []
    private struct AliasScope: Equatable {
        let merchant: String?
        let language: String?
        let state: InventoryState?
    }
    private var aliasScope: AliasScope {
        .init(merchant: draft?.merchant, language: draft?.language, state: model.snapshot?.state)
    }
    @State private var sharedSource: SharedReceiptItem?
    private struct AssistanceReview: Identifiable {
        let id: UUID
        let state: InventoryState
        let line: ReceiptImportDraft.Line
    }
    @State private var assistance: AssistanceReview?
    @State private var reviewedSourceImage: Data?
    @State private var deliveryPurchases = false
    @State private var fileSource = false
    @State private var selectedSharedFile: SharedReceiptItem?
    @State private var waitingFiles: [SharedReceiptItem] = []
    @State private var waitingScope: PantryDigestScope?
    @Environment(\.scenePhase) private var scene

    private var inboxScope: PantryDigestScope? {
        guard scene == .active, editorVisible, initialSource == nil, draft == nil, savedLots == nil, !fileSource,
              !scan, !deliveryPurchases, let access = digestAccess, access.authorized(), model.supportsReceiptAliases,
              model.permitsReceiptSource, model.snapshot?.state.workspaceID == access.scope.origin else { return nil }
        return access.scope
    }
    @State private var receiptTripReview = ReceiptTripReviewState()
    @State private var scan = false
    @State private var draft: ReceiptImportDraft?
    @State private var editorVisible = false
    @State private var overlap: PutawayOverlap?
    @State private var rescan: ReceiptRescanPrompt?
    @State private var review: PantryReceiptReview?
    @State private var stockReview: ReceiptStockReview?
    @State private var working = false
    @State private var message: String?
    @State private var previewFailureRequest: UUID?
    @State private var historyGeneration: UUID?
    @State private var inspectingHistory = false
    @State private var expandedLines = Set<UUID>()
    @State private var discardDraft = false
    @State private var missingPlace: Int?
    @State private var missingPack: Int?
    @AccessibilityFocusState private var focusedPack: Int?
    @AccessibilityFocusState private var focusedStockLine: UUID?
    @State private var amountCorrection: ReceiptAmountCorrection?
    @State private var correctionRequest: UUID?
    @State private var storeFocusRequest: UUID?
    @State private var dateFocusRequest: UUID?
    @State private var receiptViewport = CGRect.null
    private struct SavedLot: Identifiable {
        let id: UUID
        let ordinal: Int
        let existing: Bool
        let stock: ReceiptAcquisition.Stock
        let namedPlace: InventoryNamedPlace?
    }
    @Environment(\.pantryDigestAccess) private var digestAccess
    @State private var savedScope: PantryDigestScope?
    @State private var savedGeneration: UUID?
    @State private var addedFood: [ReceiptAcquisition] = []
    @State private var savedLots: [SavedLot]?
    @State private var selectedSavedLot: PantrySavedLotRoute?
    @State private var savedCounts: (stock: Int, other: Int, leftOut: Int)?
    private struct CommittedReceiptReference: Identifiable {
        let id: UUID
        let generation: UUID
    }
    @State private var openedReceipt: CommittedReceiptReference?
    @State private var savedHeader: ReviewedReceiptHeader?
    @State private var savedPickupID: UUID?
    @FocusState private var field: String?
    @State private var targetID = UUID()
    @AccessibilityFocusState private var resultFocused: Bool
    @AccessibilityFocusState private var dateConfirmationFocused: Bool
    @Environment(\.dismiss) private var dismiss
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        ScrollViewReader { proxy in
            form(proxy).onChange(of: correctionRequest) { _, request in
                guard request != nil, let issue = amountCorrection else { return }
                proxy.scrollTo(issue.focusKey, anchor: .center)
            }
            .task(id: dateFocusRequest) {
                guard let request = dateFocusRequest else { return }
                await Task.yield()
                guard !Task.isCancelled, request == dateFocusRequest, draft?.dateConfirmed == false else { return }
                proxy.scrollTo(ReceiptPurchaseDateFields.confirmationID, anchor: .center)
                await Task.yield()
                guard !Task.isCancelled, request == dateFocusRequest, draft?.dateConfirmed == false else { return }
                dateConfirmationFocused = true
                dateFocusRequest = nil
            }
            .task(id: previewFailureRequest) {
                guard let request = previewFailureRequest else { return }
                await Task.yield()
                guard !Task.isCancelled, request == previewFailureRequest, message != nil else { return }
                proxy.scrollTo("receipt.status", anchor: .center)
                await Task.yield()
                if !Task.isCancelled, request == previewFailureRequest { resultFocused = true }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { receiptViewport = $0 }
            .environment(\.privateReceiptDraft, initialSource == nil && model.permitsPrivateReceiptDraft
                         ? PrivateReceiptDraftContext(model: model, session: draftSession, closeReceipt: { dismiss() }) : nil)
        }
        .pantrySavedLotNavigation(model: model, selection: $selectedSavedLot)
        .task(id: inboxScope) {
            waitingFiles = []
            waitingScope = nil
            guard let original = inboxScope else { return }
            // Listing staged files never claims a receipt. Only opening the chosen file binds its owner.
            let rows = try? await model.pendingSharedReceipts()
            if !Task.isCancelled, inboxScope == original {
                waitingFiles = rows ?? []
                waitingScope = original
            }
        }
    }

    private var receiptTitle: String {
        if savedLots != nil { return pantryText("Receipt saved") }
        if review != nil { return pantryText("Review receipt changes") }
        if draft != nil { return pantryText("Check receipt items") }
        return pantryText("Add a receipt")
    }

    private var showsFailureAtPreview: Bool {
        previewFailureRequest != nil && draft != nil && overlap == nil && rescan == nil && review == nil && savedLots == nil
    }

    private var canInspectPreviewHistory: Bool {
        showsFailureAtPreview && historyGeneration == model.generation && model.permitsReceiptSource &&
            model.snapshot?.state.workspaceID == draft?.workspaceID
    }

    private func status(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.body.weight(.medium))
            .foregroundStyle(savedLots == nil ? Theme.warning : Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityFocused($resultFocused)
            .accessibilityIdentifier("receipt.status")
            .id("receipt.status")
    }

    private func usesPinnedPreview(_ value: ReceiptImportDraft) -> Bool {
        value.tracksPutaway && value.lines.count > 4
    }

    private func previewButton(_ value: ReceiptImportDraft) -> some View {
        let title = value.tracksPutaway ? putawayText("Preview receipt changes") : pantryText("Review selected food")
        return Button(value.dateConfirmed || value.selectedLines.isEmpty ? title : putawayText("Check purchase date")) {
            guard let current = draft, current.draftID == value.draftID, receiptStoreIssue(current.merchant) == nil else { return }
            guard current.dateConfirmed else {
                revealDate()
                return
            }
            prepare(current)
        }
        .buttonStyle(PrimaryAction())
        .disabled(working || !model.canEdit || receiptStoreIssue(value.merchant) != nil || value.selectedLines.isEmpty)
        .accessibilityIdentifier("receipt.review")
    }

    private func revealDate() {
        field = nil
        dateFocusRequest = UUID()
    }

    private func form(_ proxy: ScrollViewProxy) -> some View {
        WorkingForm {
            if let message, !showsFailureAtPreview { status(message) }
            if let savedLots {
                let byID = Dictionary(uniqueKeysWithValues: (model.snapshot?.lots ?? []).map { ($0.id, $0) })
                let lots = savedLots.compactMap { byID[$0.id] }
                if savedGeneration == model.generation, model.permitsReceiptSource, !addedFood.isEmpty {
                    Section(putawayText("Added to Pantry")) {
                        ForEach(addedFood, id: \.lineID) { food in
                            if case .added(let location) = food.stock {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: food.name).font(.headline)
                                    Text(verbatim: pantryQuantity(food.usable) + " · " + pantryPlacePath(location, savedLots.first { $0.id == food.lotID }?.namedPlace))
                                        .monospacedDigit()
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                if let savedHeader, savedGeneration == model.generation, model.permitsReceiptSource {
                    Section {
                        ReviewedReceiptHeading(header: savedHeader)
                        if let savedCounts {
                            LabeledContent(putawayText("Lines adding pantry stock"), value: savedCounts.stock.formatted())
                            LabeledContent(putawayText("Lines keeping stock unchanged"), value: savedCounts.other.formatted())
                            if savedCounts.leftOut > 0 {
                                LabeledContent(putawayText("Review rows left out of this save"), value: savedCounts.leftOut.formatted())
                                    .accessibilityIdentifier("receipt.saved.leftOut")
                            }
                        }
                    }
                    if model.permitsReceiptCopy(savedHeader), let savedGeneration {
                        Button {
                            openedReceipt = CommittedReceiptReference(id: savedHeader.id, generation: savedGeneration)
                        } label: {
                            JournalActionLabel(putawayText("Open saved receipt"), systemImage: pantryReceiptSymbol)
                        }
                        .accessibilityIdentifier("receipt.openCommitted")
                    }
                    let token = model.generation
                    ReceiptCouponReviewLink(source: .purchase(model, savedHeader), pickupID: savedPickupID, authorize: {
                        model.permitsReceiptSource && model.generation == token && self.savedHeader?.id == savedHeader.id
                    })
                }
                Button(pantryText("Done")) {
                    if savedGeneration == model.generation, model.permitsReceiptSource, let lot = lots.first { didFinishWithLot(lot.id) }
                    dismiss()
                }
                .buttonStyle(PrimaryAction())
                if model.permitsReceiptSource, model.generation == savedGeneration,
                   let savedScope, digestAccess?.scope == savedScope, digestAccess?.authorized() == true {
                    ForEach(savedLots) { row in
                        savedLotSection(row, lot: byID[row.id], scope: savedScope)
                    }
                }
                if savedGeneration == model.generation, model.permitsReceiptSource, !lots.isEmpty {
                    Section {
                        if lots.count == 1 {
                            storageGuideLinks(lots)
                        } else {
                            DisclosureGroup(pantryText("Choose a saved food")) { storageGuideLinks(lots) }
                        }
                    } header: {
                        Text(helpText("Food storage guide"))
                    } footer: {
                        Text(pantryText("Choose a matching food and confirm its storage history to estimate a quality date range."))
                    }
                }
            } else if let review {
                Section(pantryText("Confirm receipt lines")) {
                    if let putaway = review.putaway {
                        putawayPreview(putaway, review: review)
                    } else if let first = review.facts.first {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(first.merchant).marketJournalTitle(.title2)
                            Text(dates.purchaseDay(first))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            if let reference = first.transactionReference { Text(reference).font(.subheadline) }
                        }
                        .receiptSlip()
                        .accessibilityElement(children: .combine)
                        ForEach(review.facts) { row in
                            confirmationLine(row, review: review)
                            stockComparison(row, review: review)
                        }
                    }
                    if let state = model.snapshot?.state, state.workspaceID == review.workspaceID,
                       state.revision == review.revision {
                        PackCostChangeLink(model: model, items: review.facts.compactMap { fact in
                            guard fact.paidLineTotal != nil, let row = try? PrivatePriceEvidence(receipt: fact) else { return nil }
                            return PackCostChange.Pack(row)
                        }, expected: state)
                        .disabled(working)
                    }
                    Text(pantryText("Saving receipt evidence does not post a payment."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    if let value = draft { privatePutawaySave(value, atConfirmation: true).disabled(working) }
                    Button(pantryText("Edit receipt lines")) { self.review = nil; stockReview = nil; message = nil }.disabled(working)
                }
            } else if let overlap, let proposed = draft {
                PutawayOverlapReview(prompt: overlap, currencyCode: proposed.currency.rawValue) { choice in
                    var next = proposed
                    next.overlapChoices[overlap.basis] = choice
                    prepare(next)
                } edit: {
                    self.overlap = nil
                }
            } else if let rescan, let proposed = draft {
                PantryReceiptRescanView(model: model, prompt: rescan) { decision in
                    var next = proposed
                    next.rescanDecision = decision
                    prepare(next)
                } edit: {
                    self.rescan = nil; draft?.rescanDecision = nil; message = nil
                }.id(rescan.basis).disabled(working)
            } else if let displayed = draft {
                Section { privatePutawaySave(displayed) }
                // SwiftUI may read a field during removal of its form. Retain the
                // displayed value for that transition and ignore stale setters.
                let value = Binding(get: { draft ?? displayed }, set: { updated in
                    guard !draftSession.busy, draft?.draftID == displayed.draftID else { return }
                    if previewFailureRequest != nil {
                        previewFailureRequest = nil
                        message = nil
                    }
                    draft = updated
                })
                let storeIssue = receiptStoreIssue(displayed.merchant)
                Section(pantryText("Receipt details")) {
                    let storeName = captureText("Store or receipt name (required)")
                    WorkingField(storeName) {
                        TextField(storeName, text: Binding(get: { value.wrappedValue.merchant }, set: {
                            value.wrappedValue.clearAliases()
                            value.wrappedValue.merchant = $0
                        }), prompt: Text(""))
                            .receiptInputChrome()
                            .focused($field, equals: "merchant")
                            .accessibilityIdentifier("receipt.store")
                    }
                    .id("receipt.store")
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { field = "merchant" })
                    .task(id: storeFocusRequest) {
                        guard let request = storeFocusRequest else { return }
                        await Task.yield()
                        guard !Task.isCancelled, storeFocusRequest == request,
                              model.canEdit, draft?.draftID == displayed.draftID else { return }
                        field = "merchant"
                        storeFocusRequest = nil
                    }
                }
                Section(captureText("Purchase date and currency")) {
                    ReceiptPurchaseDateFields(draft: value, scroll: proxy, requestedFocus: $dateConfirmationFocused)
                    ReceiptCurrencyPicker(draft: value, lockedByComparison: receiptTripReview.links.values.contains { $0.printedTotal != nil })
                    if model.supportsReceiptAliases {
                        ReceiptLanguagePicker(language: Binding(get: { value.wrappedValue.language }, set: {
                            value.wrappedValue.clearAliases()
                            value.wrappedValue.language = $0
                        }))
                    }
                }
                Section(captureText("Payment details (optional)")) {
                    let referenceTitle = putawayText("Transaction reference (optional)")
                    WorkingField(referenceTitle) {
                        TextField(referenceTitle, text: value.reference, prompt: Text(""))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .receiptInputChrome()
                            .focused($field, equals: "reference")
                            .accessibilityIdentifier("receipt.transactionReference")
                    }
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { field = "reference" })
                    if displayed.tracksPutaway {
                        let totalTitle = pantryFormat("Paid receipt total in %@, if known", displayed.currency.rawValue)
                        WorkingField(totalTitle) {
                            TextField(totalTitle, text: value.receiptTotal, prompt: Text(""))
                                .keyboardType(.decimalPad)
                                .receiptInputChrome()
                                .focused($field, equals: "receiptTotal")
                                .accessibilityIdentifier("receipt.total")
                                .disabled(!displayed.permitsReceiptTotal)
                        }
                        .contentShape(Rectangle())
                        .simultaneousGesture(TapGesture().onEnded { field = "receiptTotal" })
                        if !displayed.permitsReceiptTotal {
                            Text(pantryText("Check the currency printed beside the final total."))
                        }
                        if let total = displayed.printedPaidTotal, displayed.permitsReceiptTotal,
                           displayed.receiptTotal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button(pantryFormat("I paid the printed total %@ in %@", total.wording, displayed.currency.rawValue)) {
                                guard model.permitsReceiptSource, draft?.draftID == displayed.draftID else { return }
                                field = nil
                                draft?.usePrintedPaidTotal()
                            }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("receipt.usePrintedTotal")
                        }
                    }
                }
                if displayed.tracksPutaway {
                    ReceiptCouponReviewLink(source: .draftTerms, pickupID: displayed.savedPickup?.id, authorize: {
                        model.permitsReceiptSource && model.snapshot?.state.workspaceID == displayed.workspaceID &&
                            draft?.draftID == displayed.draftID
                    })
                }
                if !model.receiptTrips.isEmpty {
                    NavigationLink {
                        ReceiptTripDifferenceReview(trips: model.receiptTrips, purchases: model.recentPurchases, aliases: aliases, draft: displayed, state: $receiptTripReview)
                            .onAppear {
                                if draft?.draftID == displayed.draftID { draft?.hasOpenedComparison = true }
                            }
                    } label: {
                        Text(displayed.hasOpenedComparison && receiptTripReview.trip == nil
                             ? receiptJourneyText("Review receipt comparisons again") : captureText("Compare receipt with a planned shop"))
                    }
                    .accessibilityIdentifier("receipt.tripDifferences")
                }
                if displayed.hasOpenedComparison && receiptTripReview.trip == nil {
                    Text(receiptJourneyText("Your draft remembers that you opened the comparison. Choose the trip and check matches again, or continue reviewing just the receipt."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                selectionSummary(displayed)
                let lots = model.snapshot?.lots ?? []
                // Share this render's authorized delivery options across rows.
                // The comparison destination and save actions still read live evidence.
                let deliveries = displayed.lines.isEmpty ? [] : model.productDeliveries
                let deliveryChoices = deliveries.map { item in
                    (id: item.id, label: PantryReceiptDelivery.label(for: item.lot, purchase: item.purchase))
                }
                let deliveryLots = displayed.tracksPutaway ? deliveries.map(\.lot) : []
                let eligible: Set<UUID> = displayed.tracksPutaway ? Set(displayed.lines.lazy.filter {
                    $0.permitsIntactSelection(deliveries: deliveryLots)
                }.map(\.id)) : []
                let grouped = eligible.count > 1
                ForEach(displayed.lines) { line in
                    if grouped, eligible.contains(line.id) {
                        Section {
                            ReceiptIntactToggle(line: captureDraftBinding(line, in: value.lines), lots: lots)
                            let detailsLabel = putawayText("Edit amount or action") + " · " + line.name
                            DisclosureGroup(isExpanded: Binding(get: { expandedLines.contains(line.id) }, set: { open in
                                correctionRequest = nil
                                if open { expandedLines.insert(line.id) } else { expandedLines.remove(line.id) }
                            })) {
                                receiptEditor(line, value: value, displayed: displayed, lots: lots, deliveryChoices: deliveryChoices, grouped: true)
                            } label: {
                                Text(verbatim: detailsLabel)
                            }
                            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: detailsLabel,
                                identifier: "receipt.details.\(line.ordinal)"))
                        }
                    } else {
                        receiptEditor(line, value: value, displayed: displayed, lots: lots, deliveryChoices: deliveryChoices, grouped: false)
                    }
                }
                if let storeIssue {
                    Button {
                        storeFocusRequest = UUID()
                        proxy.scrollTo("receipt.store", anchor: .center)
                    } label: {
                        JournalActionLabel(storeIssue, systemImage: "arrow.up.circle")
                    }.disabled(working || !model.canEdit)
                        .accessibilityIdentifier("receipt.storeIssue")
                } else if !displayed.dateConfirmed && displayed.selectedLines.isEmpty {
                    Button {
                        revealDate()
                    } label: {
                        JournalActionLabel(putawayText("Check purchase date"), systemImage: "arrow.up.circle")
                    }.disabled(working || !model.canEdit)
                        .accessibilityIdentifier("receipt.purchaseDateIssue")
                } else if displayed.selectedLines.isEmpty {
                    Text(putawayText("Choose what to include from at least one receipt line."))
                        .foregroundStyle(Theme.secondary)
                }
                if let message, showsFailureAtPreview {
                    status(message)
                    if canInspectPreviewHistory {
                        Button(pantryText("Receipt history")) { inspectingHistory = true }
                            .accessibilityIdentifier("receipt.preview.history")
                    }
                }
                if !usesPinnedPreview(displayed) { previewButton(displayed) }
                if allowsPrivatePutawayDraft {
                    ReceiptSaveAndPauseButton(session: draftSession, model: model, id: displayed.draftID,
                                              payload: { currentPausePayload(in: .items) }, leave: { dismiss() })
                    .disabled(working)
                }
            } else {
                captureOptions
            }
            if working { ProgressView() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let review {
                confirmationAction(review, proxy: proxy)
                    .padding(.horizontal).padding(.vertical, 6).background(Theme.canvas)
            } else if let draft, usesPinnedPreview(draft), overlap == nil, rescan == nil, field == nil {
                previewButton(draft)
                    .padding(.horizontal).padding(.vertical, 6).background(Theme.canvas)
            }
        }
        .task(id: missingPack) {
            guard let ordinal = missingPack else { return }
            defer { if missingPack == ordinal { missingPack = nil } }
            await Task.yield()
            guard !Task.isCancelled, model.permitsReceiptSource, draft?.firstUncheckedPack?.ordinal == ordinal else { return }
            proxy.scrollTo("receipt.packCheck.\(ordinal)", anchor: .center)
            await Task.yield()
            guard !Task.isCancelled, model.permitsReceiptSource, draft?.firstUncheckedPack?.ordinal == ordinal else { return }
            focusedPack = ordinal
        }
        .onChange(of: missingPlace) { _, ordinal in
            guard let ordinal else { return }
            proxy.scrollTo("receipt.place.\(ordinal)", anchor: .center)
            missingPlace = nil
        }
        .onChange(of: draft?.lines) { _, rows in
            correctionRequest = nil
            if let issue = amountCorrection, rows?.first(where: { $0.id == issue.lineID })?.amountCorrection != issue {
                amountCorrection = nil
            }
        }
        .disabled(draftSession.busy || (working && review != nil))
        .task(id: model.permitsPrivateReceiptDraft) {
            if initialSource == nil, model.permitsPrivateReceiptDraft {
                await draftSession.load(model)
                if let resumeRevision, !Task.isCancelled { await resume(revision: resumeRevision) }
            }
        }
        .onChange(of: model.generation) { _, _ in
            draftSession.reset()
            resumedLines = nil
            discardVersion = nil
        }
        .confirmationDialog(pantryText("Permanently discard the saved receipt draft?"), isPresented: Binding(
            get: { discardVersion != nil }, set: { if !$0 { discardVersion = nil } }
        ), titleVisibility: .visible, presenting: discardVersion) { version in
            Button(pantryText("Discard saved draft"), role: .destructive) {
                Task { await draftSession.discard(version, model: model) }
            }.accessibilityIdentifier("receipt.draft.confirmDiscard")
            Button(pantryText("Cancel"), role: .cancel) {}
        }
        .onChange(of: field) { _, focused in
            if focused != nil { correctionRequest = nil }
        }
        .onAppear { editorVisible = true }
        .onDisappear { editorVisible = false; correctionRequest = nil; storeFocusRequest = nil }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: field != nil, title: pantryText("Done"), identifier: "receipt.keyboardDone") { field = nil }
        .navigationTitle(receiptTitle)
        .privacySensitive()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(pantryText("Close"), action: closeReview)
                    .disabled(working || draftSession.busy)
            }
        }
        .alert(pantryText("Leave receipt review?"), isPresented: $discardDraft) {
            if let draft, allowsPrivatePutawayDraft,
               draftSession.saved == nil || draftSession.activeRevision(for: draft.draftID) != nil {
                let stage = putawayStage
                PrivateReceiptExitActions(session: draftSession, model: model, id: draft.draftID,
                                          payload: { currentPausePayload(in: stage) }) { dismiss() }
            } else {
                Button(pantryText("Discard unsaved changes"), role: .destructive) { dismiss() }
                Button(pantryText("Keep editing"), role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(working || draft != nil)
        .task {
            if model.snapshot == nil { await model.load() }
            if draft == nil, savedLots == nil, let initialSource {
                do {
                    try await verifySource()
                    accept(initialSource, fromSavedPickup: true)
                } catch { message = receiptError(error) }
            }
        }
        .onChange(of: model.snapshot?.state.workspaceID) { _, origin in
            if origin != draft?.workspaceID || origin == nil { stockReview = nil; reviewedSourceImage = nil; assistance = nil; draft = nil; review = nil; rescan = nil; overlap = nil; scan = false; fileSource = false; sharedSource = nil; savedLots = nil; savedCounts = nil; savedHeader = nil; savedPickupID = nil }
        }
        .onChange(of: draft?.draftID) { _, _ in
            receiptTripReview = .init()
            if previewFailureRequest != nil { previewFailureRequest = nil; message = nil }
        }
        .task(id: aliasScope) {
            let scope = aliasScope
            aliases = []
            guard model.supportsReceiptAliases, let merchant = scope.merchant, !merchant.isEmpty, let language = scope.language else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let matches = try? await model.receiptAliases(merchant: merchant, language: language)
            if !Task.isCancelled, scope == aliasScope { aliases = matches ?? [] }
        }
        .onChange(of: canInspectPreviewHistory) { _, permitted in
            if !permitted { inspectingHistory = false }
        }
        .sheet(item: $openedReceipt) { reference in
            NavigationStack {
                CommittedReceiptDestination(model: model, receiptID: reference.id, generation: reference.generation,
                                            closeReceipt: { openedReceipt = nil })
            }
        }
        .sheet(isPresented: $inspectingHistory) {
            if canInspectPreviewHistory {
                NavigationStack { PantryReceiptHistory(model: model, isReadOnly: true) }
            }
        }
        .sheet(item: $assistance) { basis in
            AssistedCaptureLineReview(line: basis.line, sourceImage: reviewedSourceImage, authorized: { assistanceCurrent(basis) }, checkSource: verifySource) { suggestion, input, received in
                guard assistanceCurrent(basis), var current = draft,
                      let index = current.lines.firstIndex(where: { $0.id == basis.line.id }) else { throw PantryReceiptError.stale }
                try current.lines[index].applyAssisted(suggestion, request: input, reviewedLine: basis.line, useReceived: received)
                draft = current
            }
        }
        .sheet(isPresented: $deliveryPurchases) {
            if let state = model.snapshot?.state {
                NavigationStack {
                    PrivateDeliveryReceiptsView(model: model, target: .init(workspaceID: state.workspaceID, containerID: targetID,
                        objectID: targetID, revision: state.revision, kind: .receiptEvidence)) { source, original, selected in
                            acceptDelivery(source, original: original, selected: selected)
                        }
                }
            }
        }
        .sheet(isPresented: $fileSource, onDismiss: { resumedLines = nil; selectedSharedFile = nil }) {
            if let state = model.snapshot?.state {
                NavigationStack {
                    PantryReceiptDocuments(model: model, target: .init(workspaceID: state.workspaceID, containerID: targetID,
                        objectID: targetID, revision: state.revision, kind: .receiptEvidence), authorize: {
                        model.permitsReceiptSource && model.snapshot?.state.workspaceID == state.workspaceID
                    }, reviewsPrivateReceipt: true, initialSharedFile: selectedSharedFile, resumedDraft: resumedLines, omittedLines: resumedLines?.omittedLines ?? []) { source, share, printedTotal in
                        accept(source, printedPaidTotal: printedTotal)
                        sharedSource = share
                    }
                }
            }
        }
        .sheet(isPresented: $scan) {
            if let state = model.snapshot?.state {
                NavigationStack {
                    ScanReviewView(kind: .receipt, target: .init(workspaceID: state.workspaceID, containerID: targetID,
                        objectID: targetID, revision: state.revision, kind: .receiptEvidence),
                        explainsReceiptDraft: allowsPrivatePutawayDraft && draftSession.ready && draftSession.saved == nil,
                        authorize: {
                            model.canEdit && model.snapshot?.state.workspaceID == state.workspaceID
                        }) { result in
                            if case .evidence(let source) = result { accept(source) }
                        }
                }
            }
        }
    }

    private func selectionSummary(_ displayed: ReceiptImportDraft) -> some View {
        let detail = displayed.tracksPutaway
            ? captureText("Select food to put away. Use each line’s options to keep it only on the receipt or leave it out.")
            : pantryText("Select only food you received. Leave fees, discounts, nonfood and unreadable lines skipped.")
        return ReceiptSelectionSummary(selected: displayed.selectedLines.count, total: displayed.lines.count,
                                       detail: detail, identifier: "receipt.selectedCount", forPutaway: displayed.tracksPutaway)
    }

    @ViewBuilder private var captureOptions: some View {
        if initialSource == nil, model.permitsPrivateReceiptDraft {
            if let saved = draftSession.saved {
                Section(pantryText("Saved draft on this iPhone")) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !saved.payload.merchantName.isEmpty {
                            Text(verbatim: saved.payload.merchantName).marketJournalTitle(.title3)
                        }
                        Text(saved.payload.resumeStage).font(.headline)
                        Text(saved.payload.resumeProgress).font(.subheadline).monospacedDigit()
                        Text(pantryText("Resume to review it. Nothing has been added to the pantry by saving a draft."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                    .pantryPaper()
                    Button {
                        Task { await resume(revision: saved.revision) }
                    } label: {
                        Label(pantryText("Resume saved receipt draft"), systemImage: "lock.doc")
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(!draftSession.ready)
                    .accessibilityIdentifier("receipt.draft.resume")
                    Button(pantryText("Discard saved draft"), role: .destructive) { discardVersion = saved.revision }
                        .accessibilityIdentifier("receipt.draft.discard")
                }
            }
            if let problem = draftSession.problem {
                Text(verbatim: problem).foregroundStyle(Theme.warning)
                Button(pantryText("Try again")) { Task { await draftSession.load(model) } }
            }
        }
        if let inboxScope, waitingScope == inboxScope {
            ForEach(waitingFiles) { item in
                Button {
                    guard self.inboxScope == inboxScope else { return }
                    selectedSharedFile = item
                    fileSource = true
                } label: {
                    PantryRouteLabel(pantryText("Shared receipt waiting for review"),
                                      detail: item.receipt.createdAt.formatted(date: .abbreviated, time: .shortened),
                                      systemImage: "tray.and.arrow.down")
                }.accessibilityIdentifier("receipt.sharedWaiting." + item.id.uuidString)
            }
        }
        Section {
            if let state = model.snapshot?.state {
                ReceiptPhotoShortcuts(target: .init(workspaceID: state.workspaceID, containerID: targetID, objectID: targetID,
                    revision: state.revision, kind: .receiptEvidence), authorize: {
                        model.permitsReceiptSource && model.snapshot?.state.workspaceID == state.workspaceID
                    }, reviewsPrivateReceipt: true) { source, printedTotal in
                        accept(source, printedPaidTotal: printedTotal)
                    }
            }
        } header: {
            Text(captureText("Photo or screenshot")).marketJournalTitle(.title3)
        } footer: {
            Text(putawayText("Check the printed lines, then choose what to record or put away."))
                .foregroundStyle(Theme.secondary)
        }
        Section {
            Button { fileSource = true } label: {
                PantryRouteLabel(pantryText("Read a receipt file"), detail: captureText("Choose a PDF, image or text file from Files."), systemImage: "doc")
            }
            .disabled(model.snapshot == nil || !model.permitsReceiptSource)
            .accessibilityIdentifier("receipt.document")
            Button { scan = true } label: {
                PantryRouteLabel(captureText("Type or paste receipt lines"), detail: captureText("Use the item text you copied from a receipt or store email."), systemImage: "text.cursor")
            }
            .disabled(model.snapshot == nil || !model.canEdit)
            .accessibilityIdentifier("receipt.scan")
        } header: {
            Text(captureText("File or text")).marketJournalTitle(.title3)
        }
        if model.supportsReceiptAliases {
            Section {
                Button { deliveryPurchases = true } label: {
                    PantryRouteLabel(pantryText("My delivery receipts"), detail: pantryText("Open a saved order or import a final Uber Eats PDF."),
                                      systemImage: "bag")
                }
                .accessibilityIdentifier("receipt.deliveryPurchases")
            } header: {
                Text(captureText("Delivery receipts")).marketJournalTitle(.title3)
            }
        }
    }

    private func closeReview() {
        guard !working, !draftSession.busy else { return }
        guard let opened = draft else { dismiss(); return }
        guard receiptTripReview.isEmpty, reviewedSourceImage == nil,
              currentPausePayload(in: .items) != nil else { discardDraft = true; return }
        let generation = model.generation
        Task { @MainActor in
            let unchanged = await draftSession.canCloseUnchangedReview(opened, model: model)
            guard scene == .active, editorVisible, !working, !draftSession.busy,
                  generation == model.generation, draft?.draftID == opened.draftID else { return }
            if unchanged, receiptTripReview.isEmpty, reviewedSourceImage == nil,
               currentPausePayload(in: .items) == .putaway(opened) {
                dismiss()
            } else {
                discardDraft = true
            }
        }
    }

    private enum PutawayStage { case items, overlap, rescan, confirmation }

    private var putawayStage: PutawayStage {
        if review != nil { return .confirmation }
        if overlap != nil { return .overlap }
        if rescan != nil { return .rescan }
        return .items
    }

    private func currentPausePayload(in stage: PutawayStage) -> SavedReceiptDraft.Payload? {
        guard editorVisible, !working, allowsPrivatePutawayDraft, putawayStage == stage,
              savedLots == nil, let draft else { return nil }
        return .putaway(draft)
    }

    private var allowsPrivatePutawayDraft: Bool {
        initialSource == nil && sharedSource == nil && !importedPrivateDelivery && model.permitsPrivateReceiptDraft
    }

    @ViewBuilder private func privatePutawaySave(_ value: ReceiptImportDraft, atConfirmation: Bool = false) -> some View {
        if allowsPrivatePutawayDraft {
            PrivateReceiptDraftSave(session: draftSession, model: model, id: value.draftID,
                                    isLineSelection: false, atConfirmation: atConfirmation) { .putaway(value) }
        } else if value.documentLayoutID != nil {
            UnsavedReceiptReviewNotice()
        }
    }

    private func resume(revision: UUID) async {
        guard initialSource == nil, draft == nil, let saved = await draftSession.resume(revision: revision, model: model),
              model.permitsPrivateReceiptDraft, draft == nil else { return }
        switch saved.payload {
        case .lines(let source):
            guard model.snapshot?.state.workspaceID == source.workspaceID else { return }
            resumedLines = source
            fileSource = true
        case .putaway(let source):
            guard model.snapshot?.state.workspaceID == source.workspaceID else { return }
            draft = source
            if !source.dateConfirmed { dateFocusRequest = UUID() }
            review = nil
            message = nil
        }
    }

    private func receiptEditor(_ line: ReceiptImportDraft.Line, value: Binding<ReceiptImportDraft>,
                               displayed: ReceiptImportDraft, lots: [InventoryLot],
                               deliveryChoices: [(id: UUID, label: String)], grouped: Bool) -> some View {
        PantryReceiptLineEditor(line: captureDraftBinding(line, in: value.lines), lots: lots, deliveryChoices: deliveryChoices, aliases: aliases.filter {
            InventoryReceiptAlias.key($0.merchant) == InventoryReceiptAlias.key(displayed.merchant) && $0.language == displayed.language && ReceiptImportDraft.containsWording($0.wording, in: line.original)
        }, receiptLanguage: displayed.language, destinationTitle: putawayText("Destination in My Pantry"),
           currency: displayed.currency, matchesCurrent: {
            model.permitsReceiptSource && draft?.draftID == displayed.draftID &&
                draft?.merchant == displayed.merchant && draft?.language == displayed.language && draft?.currency == displayed.currency &&
                draft?.lines.first(where: { $0.id == line.id }) == line
        }, verifyAlias: { alias in
            let current = try? await model.receiptAliases(merchant: displayed.merchant, language: displayed.language)
            return current?.contains(alias) == true
        }, assist: {
            if let state = model.snapshot?.state, model.permitsReceiptSource {
                assistance = AssistanceReview(id: displayed.draftID, state: state, line: line)
            }
        }, allowsNamedPlaces: true, permitsPutaway: displayed.tracksPutaway, grouped: grouped,
           packFocus: $focusedPack, correction: amountCorrection?.lineID == line.id ? amountCorrection : nil,
           correctionRequest: correctionRequest, correctionViewport: receiptViewport, focusCorrection: { request in
            guard correctionRequest == request, let issue = amountCorrection, issue.lineID == line.id,
                  field == nil, draft?.draftID == displayed.draftID, model.permitsReceiptSource else { return }
            correctionRequest = nil
            field = issue.focusKey
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: issue.text)
            }
        }, field: $field)
    }

    @ViewBuilder private func putawayPreview(_ putaway: ReviewedPutawayReceipt, review: PantryReceiptReview) -> some View {
        let additions = review.newStockFacts
        let additionIDs = Set(additions.map(\.lineID))
        let facts = Dictionary(uniqueKeysWithValues: review.facts.map { ($0.lineID, $0) })
        let other = putaway.decisions.filter { !additionIDs.contains($0.id) }.sorted { $0.ordinal < $1.ordinal }

        ReviewedReceiptHeading(header: putaway.header)
        if let draft, model.permitsReceiptSource, model.snapshot?.state.workspaceID == draft.workspaceID,
           draft.lines.count > draft.selectedLines.count {
            let omitted = draft.lines.filter { $0.treatment == .skip }
            DisclosureGroup {
                ForEach(omitted) { row in Text(verbatim: row.original) }
            } label: {
                LabeledContent(putawayText("Review rows left out of this save"), value: omitted.count.formatted())
            }
                .accessibilityIdentifier("receipt.preview.leftOut")
        }
        if additions.isEmpty {
            Text(pantryText("Nothing will be added to Pantry."))
                .accessibilityIdentifier("receipt.preview.noStock")
        } else {
            LabeledContent(pantryText("Food going into Pantry"), value: pantryReceiptLineCount(additions.count))
                .font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(additions) { fact in
                confirmationLine(fact, review: review)
                    .accessibilityIdentifier("receipt.preview.stock.\(fact.lineID)")
                stockComparison(fact, review: review)
            }
        }
        if !other.isEmpty {
            let label = pantryFormat("Receipt lines leaving stock unchanged (%@)", other.count.formatted())
            if additions.isEmpty {
                Text(label).font(.headline).accessibilityAddTraits(.isHeader)
                evidencePreview(other, facts: facts, review: review, currency: putaway.header.currencyCode)
            } else {
                DisclosureGroup(label) {
                    evidencePreview(other, facts: facts, review: review, currency: putaway.header.currencyCode)
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: label, identifier: "receipt.preview.otherLines"))
            }
        }
    }

    private func evidencePreview(_ decisions: [ReviewedReceiptDecision], facts: [UUID: ReceiptAcquisition],
                                 review: PantryReceiptReview, currency: String) -> some View {
        ForEach(decisions) { decision in
            if let fact = facts[decision.id] {
                confirmationLine(fact, review: review)
            } else {
                PutawayDecisionLabel(row: decision, currencyCode: currency)
            }
        }
    }

    private func currentStockReview(_ value: PantryReceiptReview) -> ReceiptStockReview? {
        guard model.permitsReceiptSource, review?.id == value.id, let stockReview,
              stockReview.isCurrent(value, draft: draft, state: model.snapshot?.state, generation: model.generation)
        else { return nil }
        return stockReview
    }

    @ViewBuilder private func confirmationAction(_ value: PantryReceiptReview, proxy: ScrollViewProxy) -> some View {
        if let check = currentStockReview(value),
           let next = value.newStockFacts.first(where: { check.pending.contains($0.lineID) }) {
            Button {
                withAnimation {
                    proxy.scrollTo(next.lineID, anchor: .center)
                } completion: {
                    guard currentStockReview(value)?.pending.contains(next.lineID) == true else { return }
                    focusedStockLine = next.lineID
                }
            } label: {
                Text(String(format: putawayText("Review possible matches (%@)"), locale: .current, check.pending.count.formatted()))
            }
            .buttonStyle(PrimaryAction()).disabled(working || draftSession.busy)
            .accessibilityIdentifier("receipt.reviewMatches")
        } else if !working && currentStockReview(value) == nil {
            Button(putawayText("Return to the receipt and preview again")) {
                review = nil
                stockReview = nil
            }.disabled(draftSession.busy)
        } else {
            Button(value.putaway.map { _ in putawayActionTitle(value.newStockLineCount) } ?? pantryText("Confirm pantry changes")) {
                commit(value)
            }
            .buttonStyle(PrimaryAction()).disabled(working || draftSession.busy || !model.canEdit)
            .accessibilityIdentifier("receipt.commit")
        }
    }

    @ViewBuilder private func stockComparison(_ row: ReceiptAcquisition, review: PantryReceiptReview) -> some View {
        if let check = currentStockReview(review), let match = check.matches[row.lineID] {
            VStack(alignment: .leading, spacing: 10) {
                let detail = row.name + " · " + pantryQuantity(row.usable)
                Label(putawayText("Already in your pantry?"), systemImage: "shippingbox")
                    .font(.headline).foregroundStyle(Theme.ink)
                    .accessibilityLabel(Text(verbatim: detail + " · " + putawayText("Already in your pantry?")))
                    .accessibilityFocused($focusedStockLine, equals: row.lineID)
                Text(putawayText("Compare this line with food you checked in the last seven days. The existing amounts won’t change."))
                    .font(.subheadline)
                ForEach(match.recent) { lot in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: lot.name + " · " + pantryCount(lot.count, estimate: lot.countWording))
                            .font(.body.weight(.medium))
                        Text(verbatim: pantryPlacePath(lot.location, lot.namedPlace) + " · " + dates.timestamp(lot.confirmedAt))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }.accessibilityElement(children: .combine)
                }
                if match.total > match.recent.count {
                    Text(String(format: putawayText("Showing the latest three of %@ possible matches."), locale: .current, match.total.formatted()))
                        .font(.footnote)
                }
                Toggle(isOn: Binding(get: { check.kept.contains(row.lineID) }, set: { selected in
                    guard !working, !draftSession.busy, currentStockReview(review) != nil else { return }
                    stockReview?.keep(row.lineID, selected: selected)
                })) {
                    Text(putawayText("Add as a separate batch"))
                    Text(verbatim: row.name + " · " + pantryQuantity(row.usable)).font(.subheadline)
                }
                .accessibilityIdentifier("receipt.keepSeparate.\(row.ordinal)")
                if draft?.tracksPutaway == true {
                    Button(putawayText("Keep on receipt only")) { excludeFromStock(row, in: review, receiptOnly: true) }
                        .accessibilityLabel(Text(verbatim: putawayText("Keep on receipt only") + " · " + detail))
                        .accessibilityIdentifier("receipt.onlyEvidence.\(row.ordinal)")
                }
                Button(putawayText("Leave this line off the receipt")) { excludeFromStock(row, in: review, receiptOnly: false) }
                    .accessibilityLabel(Text(verbatim: putawayText("Leave this line off the receipt") + " · " + detail))
                    .accessibilityIdentifier("receipt.skipMatch.\(row.ordinal)")
            }
            .id(row.lineID)
            .buttonStyle(.borderless)
            .disabled(working || draftSession.busy)
            .padding(.vertical, 5)
        }
    }

    private func excludeFromStock(_ row: ReceiptAcquisition, in value: PantryReceiptReview, receiptOnly: Bool) {
        guard !working, !draftSession.busy, let check = currentStockReview(value),
              let lineID = check.matches[row.lineID]?.draftLineID,
              let revised = try? check.excluding(row.lineID, receiptOnly: receiptOnly) else { return }
        receiptTripReview.links[lineID] = nil
        receiptTripReview.leftUnresolved.remove(lineID)
        draft = revised
        review = nil
        stockReview = nil
        message = putawayText("Draft updated. Preview the receipt again before saving. Your pantry hasn’t changed.")
        previewFailureRequest = UUID()
    }

    private func confirmationLine(_ row: ReceiptAcquisition, review: PantryReceiptReview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: row.name).marketJournalTitle(.title3)
                if let match = row.orderMatch, let trip = receiptTripReview.trip {
                    ForEach(match.portions, id: \.lineID) { part in
                        if let line = trip.lines.first(where: { $0.id == part.lineID }) {
                            Text(captureText("Planned product") + " · " + line.name + " · " + pantryQuantity(part.quantity))
                        }
                    }
                }
                if review.putaway?.decisions.first(where: { $0.id == row.lineID })?.kind == .keptSome {
                    Text(putawayText("Kept some")).font(.subheadline)
                }
                if review.existing.contains(row.lineID) {
                    stockOutcome(pantryText("Previously saved on this receipt."), symbol: "checkmark.circle")
                } else if case .linked = row.stock {
                    stockOutcome(pantryText("Link evidence to the delivered batch. Its pantry count stays the same."), symbol: "link")
                    if let lot = model.snapshot?.lots.first(where: { $0.id == row.lotID }) {
                        Text(pantryFormat("Link delivery: %@ · %@", lot.name, String(lot.id.uuidString.suffix(8))))
                    }
                    Text(pantryFormat("Usable %@", pantryQuantity(row.usable)))
                } else if case .added(let location) = row.stock {
                    stockOutcome(pantryFormat("Add %@ to %@", pantryQuantity(row.usable), pantryPlacePath(location, review.newPlaces[row.lineID])),
                                 symbol: "shippingbox")
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                if row.received != row.usable || review.existing.contains(row.lineID) {
                    Text(pantryFormat("Received %@", pantryQuantity(row.received)))
                }
                if let paid = row.paidLineTotal { Text(pantryFormat("Paid line total %@", receiptMoney(paid))) }
                else { Text(pantryText("Line price unconfirmed")) }
            }
            .font(.subheadline).monospacedDigit()
            ReceiptPaperLine(wording: row.originalLine, provenance: row.documentLine.map(receiptProvenance))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func stockOutcome(_ text: String, symbol: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).foregroundStyle(Theme.action).accessibilityHidden(true)
        }
        .font(.body.weight(.semibold))
    }

    private func storageGuideLinks(_ lots: [InventoryLot]) -> some View {
        ForEach(lots) { lot in
            NavigationLink {
                PantryLotStorageReference(model: model, lotID: lot.id, accessAllowed: model.permitsReceiptSource)
            } label: {
                LabeledContent(lot.name, value: pantryPlacePath(lot.location, lot.namedPlace))
            }
            .accessibilityIdentifier("receipt.storageGuide." + lot.id.uuidString)
        }
    }

    private func assistanceCurrent(_ basis: AssistanceReview) -> Bool {
        model.permitsReceiptSource && model.snapshot?.state == basis.state && draft?.draftID == basis.id &&
            draft?.lines.first(where: { $0.id == basis.line.id }) == basis.line
    }

    private func prepare(_ input: ReceiptImportDraft) {
        var proposed = input
        guard !working else { return }
        let opened = draft
        let generation = model.generation
        field = nil
        if input.selectedLines.count > ReceiptImportDraft.selectionLimit {
            message = pantryText("Select up to 50 lines. Skip other lines before previewing.")
            previewFailureRequest = UUID()
            return
        }
        if input.firstAmountCorrection == nil, let row = input.firstUncheckedPack {
            expandedLines.insert(row.id)
            missingPack = row.ordinal
            return
        }
        if input.firstAmountCorrection == nil,
           let row = input.stockLines.first(where: { ($0.treatment == .add || $0.treatment == .keptSome) && $0.place == nil }) {
            expandedLines.insert(row.id)
            missingPlace = row.ordinal
            return
        }
        resultFocused = false
        historyGeneration = nil
        working = true
        Task {
            defer { working = false }
            do {
                try await verifySource()
                for index in proposed.lines.indices {
                    proposed.lines[index].comparedPickup = nil
                    proposed.lines[index].comparedOrderLine = nil
                }
                if !receiptTripReview.links.isEmpty, let trip = receiptTripReview.trip {
                    guard model.receiptTrips.contains(trip), let revision = trip.orderRevisionID,
                          proposed.savedPickup.map({ $0.id == trip.id }) != false else { throw ReceiptTripMatchError.stale }
                    for index in proposed.lines.indices {
                        let row = proposed.lines[index]
                        guard row.treatment.recordsStock, row.canComparePurchase, let link = receiptTripReview.links[row.id] else { continue }
                        let portions = link.portions.map { ReceiptAcquisition.OrderMatch.Portion(lineID: $0.key, quantity: $0.value) }
                        if let checked = link.printedTotal, row.paid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            proposed.lines[index].paid = NSDecimalNumber(decimal: Decimal(checked.minorUnits) / 100).stringValue
                        }
                        guard let received = try ComparisonModel.quantity(row.received, row.unit),
                              portions.allSatisfy({ portion in trip.lines.contains { $0.id == portion.lineID } }),
                              let total = try? portions.reduce(Rational.zero, { previous, portion in
                                  guard let amount = try portion.quantity.converted(to: received.unit) else { throw ReceiptTripMatchError.stale }
                                  return try previous.adding(amount)
                              }), total == received.amount,
                              link.printedTotal == nil || link.printedTotal == (try? proposed.lines[index].paidTotal(in: proposed.currency))
                        else { throw ReceiptTripMatchError.stale }
                        proposed.lines[index].comparedPickup = .init(originID: proposed.workspaceID, id: trip.id)
                        proposed.lines[index].comparedOrderLine = .init(revisionID: revision, portions: portions)
                    }
                }
                let result = try await model.reviewReceipt(proposed)
                guard model.permitsReceiptSource, draft == opened, draft?.draftID == proposed.draftID,
                      model.generation == generation, let snapshot = model.snapshot else { return }
                stockReview = try ReceiptStockReview(review: result, draft: proposed, snapshot: snapshot,
                                                     generation: generation, now: Date())
                review = result; draft = proposed; rescan = nil; overlap = nil; previewFailureRequest = nil; message = nil
            } catch let issue as ReceiptAmountCorrection {
                guard model.permitsReceiptSource, draft?.draftID == proposed.draftID,
                      draft?.lines.first(where: { $0.id == issue.lineID })?.amountCorrection == issue else { return }
                rescan = nil; overlap = nil; message = nil; field = nil
                expandedLines.insert(issue.lineID)
                amountCorrection = issue
                correctionRequest = UUID()
            } catch let prompt as PutawayOverlap {
                guard model.permitsReceiptSource, draft?.draftID == proposed.draftID else { return }
                draft = proposed; overlap = prompt; rescan = nil; message = nil
            } catch let prompt as ReceiptRescanPrompt {
                guard model.permitsReceiptSource, draft?.draftID == proposed.draftID else { return }
                overlap = nil; rescan = prompt
                message = proposed.rescanDecision == nil ? nil : pantryText("Choose each saved line once. An additional line must be distinct.")
                if message != nil { previewFailureRequest = UUID() }
            } catch {
                if receiptBasisChanged(error) { rescan = nil; draft?.rescanDecision = nil; await model.load() }
                guard model.permitsReceiptSource, draft?.draftID == proposed.draftID else { return }
                if rescan != nil, case PantryReceiptError.changedEvidence = error {
                    message = pantryText("The printed wording, quantity, price or storage differs from the original. Open the original for corrections, edit your selections, or review a separate purchase.")
                } else {
                    message = receiptError(error)
                    if case PantryReceiptError.changedEvidence = error { historyGeneration = model.generation }
                    if (error as? ComparisonStoreError) == .payloadTooLarge { historyGeneration = model.generation }
                }
                previewFailureRequest = UUID()
            }
        }
    }

    private func acceptDelivery(_ source: SourceMediaRecord, original: PrivateDeliveryRevision, selected: Set<Int>) {
        accept(source)
        guard var current = draft, current.draftID == source.id else { return }
        importedPrivateDelivery = true
        current.tracksPutaway = false
        if let currency = Currency(rawValue: original.currencyCode) { current.changeCurrency(currency) }
        current.reference = original.order
        if let date = original.purchaseDate {
            current.purchaseDate = date
            // New delivery receipts retain the zone used to choose this day.
            // Older imports still require the shopper to check the visible calendar.
            if let zone = original.purchaseTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) { current.purchaseTimeZone = zone }
        }
        let reviewed = Dictionary(uniqueKeysWithValues: original.lines.filter { selected.contains($0.id) }.map { ($0.id, $0) })
        for index in current.lines.indices {
            guard let item = reviewed[current.lines[index].ordinal] else { continue }
            current.lines[index].place = item.disposition.storage.map { PantryPlace(location: $0) }
            current.lines[index].treatment = .add
        }
        draft = current
    }

    private func accept(_ source: SourceMediaRecord, fromSavedPickup: Bool = false,
                        printedPaidTotal: ExtractedReceiptDocument.PrintedPaidTotal? = nil) {
        guard model.canEdit, model.snapshot?.state.workspaceID == source.target.workspaceID else { return }
        do {
            var intake = try ReceiptImportDraft(source: source, fromSavedPickup: fromSavedPickup, lots: model.snapshot?.lots ?? [])
            for index in intake.lines.indices where intake.lines[index].printed?.storage == nil {
                intake.lines[index].place = nil
            }
            draft = intake
            draft?.tracksPutaway = !source.receiptLines.contains { $0.documentLine?.stage == .order }
            draft?.printedPaidTotal = printedPaidTotal
            reviewedSourceImage = source.imageJPEG
            message = nil
        }
        catch { message = receiptError(error) }
    }
    @ViewBuilder private func savedLotSection(_ row: SavedLot, lot: InventoryLot?, scope: PantryDigestScope) -> some View {
        Section {
            if let lot {
                PantryBatchHeading(lot: lot)
                let amount = pantryCount(lot.count, estimate: lot.countWording)
                if lot.intakeOrdinal == nil { Text(amount) }
                if row.existing { Text(pantryText("Already in your pantry")) }
                else {
                    switch row.stock {
                    case .added(let location): Text(pantryFormat("Added to %@", pantryPlacePath(location, row.namedPlace)))
                    case .linked: Text(pantryText("Evidence linked to an existing batch."))
                    }
                }
                let label = [lot.name, pantryPlacePath(lot.location, lot.namedPlace), lot.packageBatchLabel].joined(separator: " · ")
                PantrySavedLotLink(model: model, lotID: row.id, scope: scope, selection: $selectedSavedLot) {
                    Text(pantryText("Open saved batch"))
                }
                .accessibilityLabel(pantryText("Open saved batch") + " · " + label)
                .accessibilityIdentifier("receipt.openLot." + String(row.ordinal))
            } else { Text(pantryText("This saved batch is no longer available.")) }
        }
    }

    private func commit(_ value: PantryReceiptReview) {
        guard !working, !draftSession.busy, model.canEdit, currentStockReview(value)?.pending.isEmpty == true else { return }
        let generation = model.generation
        let scope = digestAccess?.scope
        working = true
        Task {
            defer { working = false }
            do {
                try await verifySource()
                guard currentStockReview(value)?.pending.isEmpty == true else { throw PantryReceiptError.stale }
                if let id = draft?.draftID, let revision = draftSession.activeRevision(for: id) {
                    try await model.saveReceipt(value, finishingDraft: revision)
                    draftSession.reset()
                } else {
                    try await model.saveReceipt(value)
                }
                guard model.generation == generation, model.snapshot?.state.workspaceID == value.workspaceID else { return }
                savedGeneration = generation
                savedScope = scope
                addedFood = value.newStockFacts
                didSaveReceipt()
                let leftOut = draft.map { $0.lines.count - $0.selectedLines.count } ?? 0
                savedCounts = value.putaway.map { (value.newStockLineCount, $0.decisions.count - value.newStockLineCount, leftOut) }
                savedHeader = value.putaway?.header
                savedPickupID = draft?.savedPickup?.id
                review = nil; stockReview = nil; draft = nil; reviewedSourceImage = nil
                var seen = Set<UUID>()
                savedLots = value.facts.compactMap { fact in
                    guard seen.insert(fact.lotID).inserted else { return nil }
                    return SavedLot(id: fact.lotID, ordinal: fact.ordinal, existing: value.existing.contains(fact.lineID), stock: fact.stock,
                                    namedPlace: value.newPlaces[fact.lineID])
                }
                message = value.batch == nil ? pantryText("These lines were already saved.") : pantryText("Reviewed receipt lines saved.")
                if let sharedSource {
                    do { try await model.finishSharedReceipt(sharedSource, committed: true) }
                    catch { message = pantryText("Food saved. Reopen shared receipt files to discard the staged copy.") }
                    self.sharedSource = nil
                }
            } catch {
                message = receiptError(error)
                if error is PantryReceiptError || (error as? ComparisonStoreError) == .staleInventory {
                    review = nil
                    stockReview = nil
                    await model.load()
                }
            }
            resultFocused = true
        }
    }
}

struct ReceiptDateDisplay: DynamicProperty {
    @Environment(\.locale) private var regionLocale
    @Environment(\.calendar) private var calendar
    @Environment(\.timeZone) private var timeZone

    var locale: Locale {
        Self.displayLocale(regionLocale: regionLocale, appLanguage: Bundle.main.preferredLocalizations.first)
    }

    func isSameDay(_ first: Date, as second: Date) -> Bool {
        var localCalendar = calendar
        localCalendar.timeZone = timeZone
        return localCalendar.isDate(first, inSameDayAs: second)
    }

    func purchaseDay(_ date: Date, style: Date.FormatStyle.DateStyle = .long) -> String {
        date.formatted(Self.format(date: style, time: .omitted, locale: locale, calendar: calendar, timeZone: timeZone))
    }

    func storedPurchaseDay(_ day: String?, recordedAt date: Date, style: Date.FormatStyle.DateStyle = .long) -> String {
        Self.storedPurchaseDay(day, recordedAt: date, style: style, locale: locale, calendar: calendar)
    }

    static func storedPurchaseDay(_ day: String?, recordedAt date: Date, style: Date.FormatStyle.DateStyle = .long,
                                  locale: Locale, calendar: Calendar) -> String {
        storedPrintedDay(day, recordedAt: date, style: style, locale: locale, calendar: calendar, field: .purchase)
    }

    func storedDeliveryDay(_ day: String?, recordedAt date: Date) -> String {
        Self.storedPrintedDay(day, recordedAt: date, style: .long, locale: locale, calendar: calendar, field: .delivery)
    }

    enum PrintedField { case purchase, delivery }

    static func storedPrintedDay(_ day: String?, recordedAt date: Date, style: Date.FormatStyle.DateStyle,
                                 locale: Locale, calendar: Calendar, field: PrintedField) -> String {
        if let day { return civilDay(day, style: style, locale: locale, calendar: calendar, zone: .gmt) }
        let utc = date.formatted(format(date: style, time: .omitted, locale: locale, calendar: calendar, timeZone: .gmt))
        return pantryFormat(field == .purchase ? "Original purchase day unknown · recorded %@ (UTC)" :
                            "Original delivery day unknown · recorded %@ (UTC)", utc)
    }

    func purchaseDay(_ receipt: ReceiptAcquisition, style: Date.FormatStyle.DateStyle = .long) -> String {
        storedPurchaseDay(receipt.purchaseDay?.iso8601, recordedAt: receipt.purchaseDate, style: style)
    }

    func purchaseDay(_ price: PrivatePriceEvidence) -> String {
        if case .paidReceipt(let source) = price.source {
            return storedPurchaseDay(source.purchaseDay?.iso8601, recordedAt: price.date)
        }
        return purchaseDay(price.date)
    }

    func civilDay(_ day: String, zone: TimeZone = .gmt, style: Date.FormatStyle.DateStyle = .long) -> String {
        Self.civilDay(day, style: style, locale: locale, calendar: calendar, zone: zone)
    }

    func timestamp(_ date: Date) -> String {
        date.formatted(Self.format(date: .abbreviated, time: .shortened, locale: locale, calendar: calendar, timeZone: timeZone))
    }

    static func displayLocale(regionLocale: Locale, appLanguage: String?) -> Locale {
        guard let appLanguage,
              let language = Locale(identifier: appLanguage).language.languageCode,
              language != regionLocale.language.languageCode else { return regionLocale }
        var components = Locale.Components(locale: regionLocale)
        components.languageComponents.languageCode = language
        components.languageComponents.script = Locale(identifier: appLanguage).language.script
        return Locale(components: components)
    }

    static func format(date: Date.FormatStyle.DateStyle, time: Date.FormatStyle.TimeStyle,
                       locale: Locale, calendar: Calendar, timeZone: TimeZone) -> Date.FormatStyle {
        Date.FormatStyle(date: date, time: time, locale: locale, calendar: calendar, timeZone: timeZone)
    }

    static func civilDay(_ day: String, style: Date.FormatStyle.DateStyle = .long, locale: Locale,
                         calendar: Calendar, zone: TimeZone) -> String {
        guard let date = MealDay(iso8601: day, timeZoneIdentifier: zone.identifier)?.date else { return day }
        return date.formatted(format(date: style, time: .omitted, locale: locale, calendar: calendar, timeZone: zone))
    }
}

struct ReceiptDatePicker: View {
    let title: String
    let identifier: String
    @Binding var date: Date
    var onDatePicked: (() -> Void)? = nil
    private(set) var dates = ReceiptDateDisplay()
    @Environment(\.scenePhase) private var scenePhase
    @State private var latestSelectableDate = Date()
    @State private var selectedDate = Date()
    @State private var choosingDate = false
    @State private var pickedDate = false

    var body: some View {
        let wording = dates.purchaseDay(date)
        Button {
            latestSelectableDate = Date()
            selectedDate = date
            choosingDate = true
        } label: {
            HStack {
                LabeledContent(title, value: wording)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.forward")
                    .font(.body.weight(.semibold)).foregroundStyle(.tint).accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title + ", " + wording)
        .accessibilityIdentifier(identifier)
        .sheet(isPresented: $choosingDate, onDismiss: {
            if pickedDate { onDatePicked?() }
            pickedDate = false
        }) {
            NavigationStack {
                ScrollView {
                    // Keep the browsed month independent of the receipt form's lazy rows.
                    DatePicker(title, selection: $selectedDate, in: ...latestSelectableDate, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .environment(\.locale, dates.locale)
                        .accessibilityIdentifier(identifier + ".calendar")
                        .padding(.horizontal)
                }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(pantryText("Cancel")) { choosingDate = false }
                            .accessibilityIdentifier(identifier + ".cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(pantryText("Done")) {
                            if !dates.isSameDay(selectedDate, as: date) {
                                date = selectedDate
                                pickedDate = true
                            }
                            choosingDate = false
                        }
                        .accessibilityIdentifier(identifier + ".done")
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active && !dates.isSameDay(latestSelectableDate, as: Date()) { latestSelectableDate = Date() }
            }
            .onReceive(NotificationCenter.default.pantryClockChanges(for: .NSCalendarDayChanged)) { _ in
                latestSelectableDate = Date()
            }
        }
    }
}

struct ReceiptPurchaseDateFields: View {
    static let confirmationID = "receipt.purchaseDateConfirmation"
    @Binding var draft: ReceiptImportDraft
    let scroll: ScrollViewProxy
    var requestedFocus: AccessibilityFocusState<Bool>.Binding? = nil
    @AccessibilityFocusState private var localFocus: Bool

    var body: some View {
        if let printed = draft.printedDate {
            LabeledContent(pantryText("Date wording on the receipt"), value: printed.wording)
        } else {
            Text(pantryText("Choose the purchase date from your receipt. An unclear date needs your review."))
        }
        ReceiptDatePicker(title: pantryText("Purchase date"), identifier: "receipt.purchaseDate",
                          date: $draft.selectedPurchaseDate) {
            scroll.scrollTo(Self.confirmationID, anchor: .center)
        }
        .environment(\.timeZone, draft.purchaseTimeZone ?? .current)
        Toggle(pantryText("I checked the purchase date."), isOn: $draft.dateConfirmed)
            .id(Self.confirmationID)
            .accessibilityIdentifier(Self.confirmationID)
            .accessibilityFocused(requestedFocus ?? $localFocus)
    }
}

struct ReceiptCurrencyPicker: View {
    @Environment(\.locale) private var locale
    @Binding var draft: ReceiptImportDraft
    var lockedByComparison = false

    var body: some View {
        let locked = !draft.canChangeCurrency || lockedByComparison
        GroceryCurrencyPicker(selection: Binding(get: { draft.currency }, set: { next in
            if !locked { draft.changeCurrency(next) }
        }))
        .disabled(locked)
        .accessibilityIdentifier("receipt.currency")
        if locked {
            Text(pantryText("Clear the entered receipt prices and priced trip links to change currency."))
                .font(.footnote)
        } else if locale.currency.map({ Currency(rawValue: $0.identifier) == nil }) == true
                    || draft.lines.contains(where: { $0.printed?.hasConflictingCurrency == true }) {
            Text(pantryText("For a receipt in another currency, leave prices blank. You can still put the food away."))
                .font(.footnote)
        }
    }
}

struct PantryReceiptLineEditor: View {
    @Binding var line: ReceiptImportDraft.Line
    let lots: [InventoryLot]
    let deliveryChoices: [(id: UUID, label: String)]
    let aliases: [InventoryReceiptAlias]
    let receiptLanguage: String
    let destinationTitle: String
    var locationTitle: (InventoryLocation) -> String = pantryLocationName
    var currency: Currency = .usd
    var supportsPaidPrice = true
    let matchesCurrent: @MainActor () -> Bool
    let verifyAlias: @MainActor (InventoryReceiptAlias) async -> Bool
    var assist: (() -> Void)? = nil
    var householdDeliveries: [HouseholdPantryPage.Lot] = []
    var allowsNamedPlaces = false
    var permitsPutaway = false
    var grouped = false
    var packFocus: AccessibilityFocusState<Int?>.Binding? = nil
    @AccessibilityFocusState private var localPackFocus: Int?
    var correction: ReceiptAmountCorrection? = nil
    var correctionRequest: UUID? = nil
    var correctionViewport: CGRect = .null
    var focusCorrection: ((UUID) -> Void)? = nil
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var field: FocusState<String?>.Binding

    private func labeledField(_ title: String, text: Binding<String>, focusKey: String,
                              identifier: String? = nil, keyboard: UIKeyboardType = .default,
                              stacked: Bool = false, axis: Axis = .horizontal) -> some View {
        let request = correction?.focusKey == focusKey ? correctionRequest : nil
        let viewport = correctionViewport
        return VStack(alignment: .leading, spacing: 4) {
            if let correction, correction.focusKey == focusKey {
                Text(correction.text)
                    .font(.subheadline.weight(.medium)).foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("receipt.error." + correction.field.rawValue + "." + String(correction.ordinal))
            }
            let layout = typeSize.isAccessibilitySize || stacked || axis == .vertical
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            layout {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
                TextField(title, text: text, prompt: Text(""), axis: axis)
                    .fixedSize(horizontal: false, vertical: axis == .vertical)
                    .keyboardType(keyboard)
                    .monospacedDigit()
                    .receiptInputChrome()
                    .focused(field, equals: focusKey)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(identifier ?? title)
                    .onGeometryChange(for: UUID?.self) { geometry in
                        // Form rows are lazy. Wait for the editable field to reach the receipt's visible frame.
                        guard let request else { return nil }
                        let frame = geometry.frame(in: .global)
                        guard !frame.isEmpty, viewport.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
                        return request
                    } action: { request in
                        if let request { focusCorrection?(request) }
                    }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { field.wrappedValue = focusKey })
        }
    }

    var body: some View {
        if grouped { content }
        else { Section { content } }
    }

    @ViewBuilder private var content: some View {
        if ReceiptPrintedEvidence.isStandaloneAmount(line.original) {
            ReceiptPaperLine(wording: line.original, provenance: line.documentLine.map(receiptProvenance))
            Text(putawayText("This amount has no linked item. Check the original receipt before using it."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        } else {
            editableContent
        }
    }

    @ViewBuilder private var editableContent: some View {
        if permitsPutaway {
            if !grouped, line.permitsIntactSelection(deliveries: lots), line.treatment == .skip || line.selectedIntact {
                ReceiptIntactToggle(line: $line, lots: lots)
            } else if !grouped, line.permitsDocumentPutaway(deliveries: lots) {
                Button {
                    guard matchesCurrent() else { return }
                    line.startDocumentPutaway(deliveries: lots)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: line.name).font(Theme.editorialFont(.title3)).foregroundStyle(Theme.ink)
                        Label(putawayText("Put this food away"), systemImage: "shippingbox")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("receipt.putAway.\(line.ordinal)")
            } else if !grouped { Text(verbatim: line.name).marketJournalTitle(.title3) }
        }
        let rateWording = permitsPutaway ? line.printed?.reviewedRateLine : nil
        if let wording = rateWording {
            ReceiptPaperLine(wording: line.original, provenance: line.documentLine.map(receiptProvenance),
                             title: putawayText("Original receipt reading"))
            if wording != line.original {
                ReceiptPaperLine(wording: wording, title: putawayText("Your corrected receipt line"))
                    .accessibilityIdentifier("receipt.correctedRateLine.\(line.ordinal)")
            }
            Text(putawayText("Check these figures against the receipt. Enter what you actually received. If you know what you paid for this line, check the currency and enter that amount."))
                .font(.subheadline)
                .accessibilityIdentifier("receipt.reviewedRateGuidance.\(line.ordinal)")
        } else if permitsPutaway, line.documentLine?.stage == .receipt {
            DisclosureGroup(pantryText("Printed line")) {
                ReceiptPaperLine(wording: line.original, provenance: line.documentLine.map(receiptProvenance))
            }
            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: pantryText("Printed line"),
                identifier: "receipt.printed.\(line.ordinal)"))
        } else {
            ReceiptPaperLine(wording: line.original, provenance: line.documentLine.map(receiptProvenance),
                             title: permitsPutaway ? putawayText("Original wording and price") : pantryText("Printed line"))
        }
        if let printed = line.printed, rateWording == nil {
            switch printed.kind {
            case .adjustment: Text(pantryText("Charge, credit or receipt summary. This line starts skipped.")).font(.caption)
            case .date: Text(pantryText("Receipt date wording. This line starts skipped.")).font(.caption)
            case .unclear: Text(pantryText("Unclear printed line. Check the original wording before using it.")).font(.caption)
            case .item:
                if printed.quantity == nil {
                    Text(pantryText("Printed quantity unknown. If you put this food away, enter how much you received.")).font(.caption)
                }
                if printed.amount == nil {
                    Text(pantryText("Printed line total unknown. Leave the paid total blank unless you know what you paid.")).font(.caption)
                }
            }
        }
        if permitsPutaway, line.documentLine?.stage != .order, CouponReceiptEvidence.isDiscountLine(line.original) {
            if line.treatment == .chargeOrReturn {
                Label(shelfText("Printed coupon line included"), systemImage: "checkmark.circle")
            } else {
                Button {
                    line.clearAlias()
                    line.selectedIntact = false
                    line.treatment = .chargeOrReturn
                } label: {
                    Text(shelfText("Include printed coupon line")).frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityIdentifier("receipt.savePrintedDiscount.\(line.ordinal)")
            }
        }
        if line.needsDeliveryChoice {
            Text(putawayText("Choose the delivery again or leave this line out."))
                .accessibilityIdentifier("receipt.recheckDelivery.\(line.ordinal)")
            Button(putawayText("Leave this line out")) {
                line.needsDeliveryChoice = false
            }
        }
        if permitsPutaway {
            Text(putawayText(line.treatment.receiptEffect))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("receipt.lineEffect.\(line.ordinal)")
        }
        receiptActionPicker
        .onChange(of: line.treatment) { _, next in
            line.clearAlias()
            if next != .add { line.selectedIntact = false }
            if next == .keptSome { line.usable = "" }
        }
        .onChange(of: line.usable) { _, usable in
            if line.selectedIntact && usable != line.received { line.selectedIntact = false }
        }
        .onChange(of: line.received) { _, received in
            if line.selectedIntact && received != line.printed?.quantity { line.selectedIntact = false }
        }
        .onChange(of: line.unit) { _, unit in
            if line.selectedIntact && unit != line.printed?.unit { line.selectedIntact = false }
        }
        if line.treatment != .skip {
            if line.selectedIntact && !grouped {
                Button(putawayText("Edit amount")) { expanded.toggle() }
                    .frame(minHeight: 44).accessibilityIdentifier("receipt.editAmount.\(line.ordinal)")
            }
            if !line.selectedIntact || grouped || expanded || correction != nil { detailFields }
            Button(pantryText("Skip this line")) { line.treatment = .skip; line.clearAlias() }
                .frame(minHeight: 44)
                .accessibilityIdentifier("receipt.skip.\(line.ordinal)")
        }
        if let assist {
            Button(pantryText("Help with this line"), action: assist)
                .accessibilityIdentifier("receipt.assistance.\(line.ordinal)")
        }
    }

    @ViewBuilder private var receiptActionPicker: some View {
        let title = pantryText("Receipt line action")
        let id = "receipt.action.\(line.ordinal)"
        let choices = receiptActions
        let picker = Picker(title, selection: $line.treatment) {
            ForEach(choices.indices, id: \.self) { index in
                Text(verbatim: choices[index].label).tag(choices[index].treatment)
            }
        }
        if typeSize.isAccessibilitySize {
            let selection = choices.first { $0.treatment == line.treatment }?.label ?? ht("Choose an action")
            journalStackedMenu(title, value: selection, id: id) { picker.pickerStyle(.inline) }
        } else {
            picker.accessibilityIdentifier(id)
        }
    }

    private var receiptActions: [(treatment: ReceiptImportDraft.Treatment, label: String)] {
        var choices: [(ReceiptImportDraft.Treatment, String)] = [(.skip, pantryText("Skip this line"))]
        if !permitsPutaway || line.printed?.kind != .adjustment && line.printed?.kind != .date {
            choices.append((.add, putawayText("Put this food away")))
            if permitsPutaway {
                choices.append((.eaten, putawayText("Ate this")))
                choices.append((.keptSome, putawayText("Kept some")))
                choices.append((.missing, putawayText("Missing or unusable")))
            }
        }
        if permitsPutaway { choices.append((.receiptOnly, putawayText("Keep on receipt only"))) }
        if permitsPutaway { choices.append((.chargeOrReturn, putawayText("Fee, adjustment or return"))) }
        for delivery in deliveryChoices {
            choices.append((.link(delivery.id), delivery.label))
        }
        for lot in householdDeliveries {
            let name = pantryFormat("Link delivery: %@ · %@", lot.foodName, String(lot.id.uuidString.suffix(8)))
            choices.append((.link(lot.id), name))
        }
        return choices
    }

    @ViewBuilder private var receivedFields: some View {
        let received = labeledField(pantryText("Amount actually received"), text: $line.received, focusKey: "received-\(line.ordinal)",
                                    identifier: "receipt.received.\(line.ordinal)", keyboard: .numbersAndPunctuation,
                                    stacked: true)
        if let printed = line.printed, let quantity = printed.quantity, let unit = printed.unit {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 6) {
                    Text(pantryText("Printed quantity")).font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                    Text(pantryPrintedQuantity(quantity, unit: unit)).font(.system(.body, design: .monospaced))
                }
                .accessibilityElement(children: .combine)
                .frame(maxWidth: .infinity, alignment: .leading)
                received.frame(maxWidth: .infinity, alignment: .leading)
            }
            .id("received-\(line.ordinal)")
            Button { line.usePrintedQuantity() } label: {
                JournalActionLabel(pantryText("I received the printed quantity"), systemImage: "arrow.right.circle")
            }
            .accessibilityIdentifier("receipt.printedQuantity.\(line.ordinal)")
        } else {
            received.id("received-\(line.ordinal)")
        }
    }

    @ViewBuilder private var detailFields: some View {
        if line.treatment.recordsStock {
            let visible = aliases.filter { alias in
                if case .link(let lotID) = line.treatment { return lots.contains { $0.id == lotID && $0.foodID == alias.foodID } }
                return true
            }
            ForEach(visible) { alias in
                Button(pantryFormat("Use saved product %@ for %@", alias.product, alias.wording)) { line.use(alias) }
            }
            if !visible.isEmpty {
                DuplicateAssistanceView(source: .init(id: line.id, text: line.original),
                    candidates: visible.map { .init(id: $0.id, text: $0.wording + " · " + $0.product) },
                    language: receiptLanguage, authorized: matchesCurrent) { id in
                        guard let alias = visible.first(where: { $0.id == id }), matchesCurrent(),
                              await verifyAlias(alias), matchesCurrent() else { return }
                        line.use(alias)
                    }
            }
            if line.appliedAlias != nil {
                Button(pantryText("Undo saved spelling")) { line.clearAlias() }
            }
            labeledField(pantryText("Food name"), text: Binding(get: { line.name }, set: { line.clearAlias(); line.name = $0 }),
                         focusKey: "name-\(line.ordinal)", identifier: "receipt.name.\(line.ordinal)", axis: .vertical)
            receivedFields
            labeledField(line.treatment == .keptSome ? putawayText("Usable portion taken home") : pantryText("Amount usable"), text: $line.usable, focusKey: "usable-\(line.ordinal)",
                         identifier: "receipt.usable.\(line.ordinal)", keyboard: .numbersAndPunctuation, stacked: true)
                .id("usable-\(line.ordinal)")
                .listRowBackground(Theme.selection)
            Picker(pantryText("Unit"), selection: $line.unit) { ForEach(UnitOfMeasure.allCases, id: \.self) { Text(pantryUnit($0)).tag($0) } }
            if !line.selectedIntact, line.treatment == .add || line.treatment == .keptSome {
                if let storage = line.printed?.storage {
                    LabeledContent(pantryText("Suggested storage to check"), value: locationTitle(storage))
                } else if line.treatment == .keptSome { Text(putawayText("Choose where you stored the portion you kept.")).font(.caption) }
                if allowsNamedPlaces {
                    PantryPlacePicker(selection: $line.place, lots: lots, id: "receipt.storage.\(line.ordinal)", title: destinationTitle)
                        .id("receipt.place.\(line.ordinal)")
                } else {
                    journalStackedMenu(destinationTitle, value: locationTitle(line.location), id: "receipt.storage.\(line.ordinal)") {
                        Picker(destinationTitle, selection: $line.location) {
                            ForEach(InventoryLocation.allCases, id: \.self) { Text(locationTitle($0)).tag($0) }
                        }
                        .pickerStyle(.inline)
                    }
                }
            }
            if permitsPutaway, line.treatment == .add, !line.selectedIntact, line.usable.isEmpty,
               let received = try? ComparisonModel.quantity(line.received, line.unit), received.amount > .zero {
                Button(putawayText("All received food is usable")) {
                    line.usable = line.received
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("receipt.allReceivedUsable.\(line.ordinal)")
            }
            if permitsPutaway && line.needsPackReview {
                if !line.checkedPack {
                    Text(pantryText("Check the pack count and unit before previewing."))
                        .font(.subheadline).foregroundStyle(Theme.warning)
                }
                let title = putawayText("I checked the number of packs and the unit for these amounts.")
                let position = line.documentLine.map(receiptProvenance) ?? pantryFormat("Row %lld", Int64(line.ordinal + 1))
                Toggle(title, isOn: $line.checkedPack)
                    .accessibilityLabel(Text(verbatim: [position, line.name, title].filter { !$0.isEmpty }.joined(separator: ", ")))
                    .accessibilityIdentifier("receipt.packCheck.\(line.ordinal)")
                    .accessibilityFocused(packFocus ?? $localPackFocus, equals: line.ordinal)
                    .id("receipt.packCheck.\(line.ordinal)")
                    .onChange(of: line.received) { _, _ in line.checkedPack = false }
                    .onChange(of: line.unit) { _, _ in line.checkedPack = false }
                    .onChange(of: line.usable) { _, _ in line.checkedPack = false }
            }
        } else if line.treatment == .eaten {
            Text(putawayText("This stays on the receipt. It won’t add food or record a use in My Pantry."))
                .font(.subheadline)
                .accessibilityIdentifier("receipt.eatenExplanation")
        } else {
            Text(putawayText("Saves receipt evidence only. No food goes into Pantry.")).font(.subheadline)
        }
        if supportsPaidPrice { paidPriceFields }
    }

    @ViewBuilder private var paidPriceFields: some View {
        if line.permitsPayment(in: currency), let printed = line.printed, let amount = printed.amount, let wording = printed.priceWording, line.documentLine?.stage != .order {
            LabeledContent(pantryText("Possible printed line total"), value: wording)
            Button { line.paid = amount } label: {
                JournalActionLabel(pantryFormat("I paid this line total in %@", currency.rawValue), systemImage: "arrow.right.circle")
            }
            .accessibilityIdentifier("receipt.printedPrice.\(line.ordinal)")
        }
        if !line.permitsPayment(in: currency) {
            Text(pantryFormat("The printed currency differs from %@. You can still review the food and quantity.", currency.rawValue))
        }
        labeledField(pantryFormat("Confirmed paid line total in %@, optional", currency.rawValue), text: $line.paid,
                     focusKey: "paid-\(line.ordinal)", keyboard: line.treatment == .chargeOrReturn ? .numbersAndPunctuation : .decimalPad)
            .disabled(!line.permitsPayment(in: currency))
    }
}

private func receiptBasisChanged(_ error: Error) -> Bool {
    if case PantryReceiptError.stale = error { return true }
    return (error as? ComparisonStoreError) == .staleInventory
}

private enum ReceiptTripMatchError: Error { case stale }

private func receiptError(_ error: Error) -> String {
    if error is ReceiptTripMatchError { return dinnerText("The receipt or plan changed. Review the product link in Receipt differences or clear it.") }
    if (error as? ComparisonStoreError) == .payloadTooLarge { return pantryText("This receipt exceeds the local comparison limit. Open Receipt history to inspect the saved lines.") }
    if error is ScanFailure { return pantryText("This saved source is unavailable. Reopen the receipt in its private workspace.") }
    if case PantryReceiptError.changedEvidence = error { return pantryText("This receipt line already has different confirmed evidence. Open Receipt history to review it.") }
    if case PantryReceiptError.stale = error { return pantryText("The pantry changed. Refresh and review the receipt again.") }
    if (error as? ComparisonStoreError) == .staleInventory { return pantryText("The pantry changed. Refresh and review the receipt again.") }
    return pantryText("Check the store, purchase date, food, received amount, usable amount and optional paid total.")
}

func receiptMoney(_ price: Money) -> String {
    receiptMoney(price.minorUnits, currencyCode: price.currency.rawValue)
}

func receiptMoney(_ minor: Int64, currencyCode: String) -> String {
    if let currency = Currency(rawValue: currencyCode) { return moneyText(Money(minorUnits: minor, currency: currency)) }
    return (Decimal(minor) / 100).formatted(.currency(code: currencyCode).presentation(.isoCode))
}

/// A save starts a new first page even if a read of the previous cursor is still in flight.
struct ReceiptHistoryPages {
    private(set) var refreshID: UUID?
    private var pendingGeneration: UUID?
    private(set) var request: UUID?
    private(set) var cursor: UUID?
    private(set) var facts: [ReceiptAcquisition] = []
    private(set) var hasPutaway = false
    private(set) var hasMore = true
    var loading: Bool { pendingGeneration != nil || request != nil }

    mutating func reload(generation: UUID) {
        self = Self()
        refreshID = UUID()
        pendingGeneration = generation
    }

    mutating func begin(generation: UUID) -> UUID? {
        guard request == nil, hasMore, pendingGeneration == nil || pendingGeneration == generation else { return nil }
        pendingGeneration = nil
        request = UUID()
        return request
    }

    mutating func append(_ page: [ReceiptAcquisition], for id: UUID, hasReviewedPurchases: Bool, permittedLines: Set<UUID>?) {
        guard request == id else { return }
        hasPutaway = hasReviewedPurchases
        cursor = page.last?.id
        facts.append(contentsOf: page.filter { permittedLines?.contains($0.lineID) ?? true })
        hasMore = page.count == 30
    }

    mutating func finish(_ id: UUID) {
        if request == id { request = nil }
    }
}

struct PantryReceiptHistory: View {
    @ObservedObject var model: PantryModel
    var receiptID: UUID? = nil
    var permittedLines: Set<UUID>? = nil
    var openOnFirstVisit: Binding<PantrySheet?>? = nil
    var showsDone = true
    var isReadOnly = false
    @State private var pages = ReceiptHistoryPages()
    @State private var savingCorrection = false
    private var busy: Bool { savingCorrection || pages.loading }
    @State private var resumeRoute: ReceiptDraftRoute?
    @State private var newReceipt = false
    @State private var message: String?
    @State private var learning: ReceiptAcquisition?
    @State private var correcting: ReceiptAcquisition?
    @State private var reviewedState: InventoryState?
    @State private var price = ""
    @State private var correctionMessage: String?
    @Environment(\.dismiss) private var dismiss
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        JournalList(sectionSpacing: 12) {
            if let message { Text(message) }
            if busy && pages.facts.isEmpty { ProgressView(pantryText("Working…")) }
            if !isReadOnly, receiptID == nil, permittedLines == nil, model.canEdit {
                Section {
                    ReceiptStartButton(model: model, presentingReceipt: newReceipt, identifier: "receipt.history.start",
                                       highlightsDraft: true,
                                       resume: { route in resumeRoute = route; newReceipt = true }) {
                        resumeRoute = nil
                        newReceipt = true
                    }
                } footer: {
                    if model.supportsReceiptAliases, model.permitsReceiptSource {
                        Text(pantryText("For “My delivery receipts”, choose “Add a receipt”."))
                            .accessibilityIdentifier("receipt.history.deliveryGuide")
                    }
                }
            }
            if pages.hasPutaway, receiptID == nil, permittedLines == nil, model.canEdit {
                NavigationLink {
                    PutawayHistory(model: model, isReadOnly: isReadOnly)
                } label: {
                    HistoryRouteLabel(putawayText("Reviewed purchases"),
                                      detail: putawayText("Receipt totals and decisions, including food you ate"),
                                      symbol: pantryReceiptSymbol, tint: DinnerTint.honey)
                }.accessibilityIdentifier("receipt.putawayHistory")
                if !isReadOnly { RecurringShopLink(model: model) }
            }
            if pages.facts.isEmpty && !pages.hasPutaway && !busy && !pages.hasMore && model.phase == .ready {
                Section {
                    if !isReadOnly, receiptID == nil, permittedLines == nil {
                        HistoryPanel(pantryText("No confirmed receipt lines yet."),
                                     detail: pantryText("Save a reviewed receipt to see its total and what you put away."),
                                     pose: .book, tint: DinnerTint.honey)
                    } else {
                        Text(pantryText("No confirmed receipt lines yet.")).marketJournalTitle(.title3)
                    }
                    if !isReadOnly, receiptID == nil, permittedLines == nil, model.permitsPrivateReceiptDraft {
                        ReceiptDraftHelpLink()
                    }
                }
            }
            if !pages.facts.isEmpty {
                Section {
                    ForEach(pages.facts) { row in confirmedLine(row) }
                } header: {
                    HistoryHeading(putawayText("Pantry quantities and price revisions"), symbol: "shippingbox")
                        .accessibilityIdentifier("receipt.history.confirmedLines")
                }
            }
            if pages.hasMore && model.phase == .ready && (!busy || !pages.facts.isEmpty) {
                Button(pantryText("Load receipt lines")) { Task { await loadPage() } }
                    .frame(minHeight: 44).disabled(busy)
            }
        }
        .privacySensitive()
        .onChange(of: model.snapshot?.state.workspaceID) { _, scope in
            if scope == nil {
                newReceipt = false; pages = ReceiptHistoryPages()
                learning = nil; correcting = nil; price = ""
            }
        }
        .navigationTitle(pantryText("Receipt history"))
        .toolbar {
            if showsDone { ToolbarItem(placement: .cancellationAction) { Button(pantryText("Done")) { dismiss() } } }
        }
        .task(id: pages.refreshID) { [refreshID = pages.refreshID] in
            if model.phase == .idle { await model.load() }
            if !Task.isCancelled, refreshID == pages.refreshID, model.phase == .ready {
                if !isReadOnly, receiptID == nil, permittedLines == nil, model.canEdit,
                   let openOnFirstVisit, openOnFirstVisit.wrappedValue?.id == "receipt" {
                    openOnFirstVisit.wrappedValue = nil
                    resumeRoute = nil
                    newReceipt = true
                }
                await loadPage()
            }
        }
        .sheet(isPresented: $newReceipt) {
            if model.phase == .ready, model.snapshot != nil {
                NavigationStack {
                    if let resumeRoute {
                        ResumedReceiptEntry(model: model, route: resumeRoute, didSaveReceipt: refreshAfterSavingReceipt)
                    } else {
                        PantryReceiptEntry(model: model, didSaveReceipt: refreshAfterSavingReceipt)
                    }
                }
            }
        }
        .sheet(item: $learning) { original in
            NavigationStack { PantryReceiptAliasEntry(model: model, source: original) }
        }
        .sheet(item: $correcting) { original in
            NavigationStack {
                ReceiptPriceCorrection(original: original, price: $price, correctionMessage: correctionMessage, busy: busy) {
                    saveCorrection(original, total: $0)
                }
            }.interactiveDismissDisabled(busy)
        }
    }

    private func confirmedLine(_ row: ReceiptAcquisition) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let purchaseDay = dates.purchaseDay(row)
            Text(row.name).marketJournalTitle(.title3)
            Text(row.merchant + " · " + purchaseDay)
                .font(.subheadline).foregroundStyle(Theme.secondary)
            let received = Text(pantryFormat("Received %@", pantryQuantity(row.received)))
            let usable = Text(pantryFormat("Usable %@", pantryQuantity(row.usable))).fontWeight(.semibold)
            ShopValuePair(spread: false) {
                received
                usable
            }
            .monospacedDigit()
            if case .added(let location) = row.stock {
                // The purchase record only carries the physical type. A later move cannot change it.
                LabeledContent(putawayText("Destination in My Pantry"), value: pantryStorageTypeName(location))
            } else {
                Text(putawayText("Linked to prior delivery"))
            }
            if let paid = row.paidLineTotal {
                Text(pantryFormat("Paid line total %@", receiptMoney(paid))).fontWeight(.semibold).monospacedDigit()
            } else { Text(pantryText("Paid price unknown")).foregroundStyle(Theme.secondary) }
            ReceiptPaperLine(wording: row.originalLine, provenance: row.documentLine.map(receiptProvenance),
                             sourceKind: row.documentLine?.stage == .receipt ? .receipt : nil)
            let revision = pantryFormat("Receipt revision %@", String(row.revision))
            Text(revision).font(.caption).foregroundStyle(Theme.secondary)
            if !isReadOnly {
                let actionValue = [row.name, row.merchant, purchaseDay, revision].joined(separator: ", ")
                if model.supportsReceiptAliases {
                    Button { learning = row } label: {
                        receiptLineAction(pantryText("Remember this product spelling"), symbol: "text.book.closed")
                    }.buttonStyle(.borderless).disabled(!model.canEdit || busy)
                        .accessibilityValue(Text(verbatim: actionValue))
                }
                Button {
                    Task {
                        do {
                            correcting = try await model.latestReceiptRevision(row)
                            price = ""; correctionMessage = nil; reviewedState = model.snapshot?.state
                        } catch { message = receiptError(error) }
                    }
                } label: {
                    receiptLineAction(pantryText("Correct this paid total"), symbol: "pencil")
                }.buttonStyle(.borderless).disabled(!model.canEdit || busy)
                    .accessibilityValue(Text(verbatim: actionValue))
            }
        }
    }

    private func receiptLineAction(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.body.weight(.medium))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func refreshAfterSavingReceipt() {
        guard model.canEdit else { return }
        // The saved sheet can reveal history before its dismissal completes.
        pages.reload(generation: model.generation)
    }

    private func saveCorrection(_ original: ReceiptAcquisition, total: Money?) {
        guard !busy, let state = reviewedState, original.paidLineTotal != total,
              total.map({ $0.minorUnits >= 0 }) ?? true else { return }
        savingCorrection = true
        Task {
            do {
                try await model.correctReceiptPrice(original, total: total, reviewedState: state)
                message = pantryText("Price correction saved.")
            } catch {
                await model.load()
                if model.canEdit, let latest = try? await model.latestReceiptRevision(original) {
                    reviewedState = model.snapshot?.state
                    correcting = latest
                    correctionMessage = pantryText("Review the current price and your correction, then confirm again.")
                    savingCorrection = false
                    return
                }
                message = pantryText("The receipt changed or the price is invalid. Reopen the latest revision.")
            }
            correcting = nil; savingCorrection = false
            refreshAfterSavingReceipt()
        }
    }

    private func loadPage() async {
        let token = model.generation
        guard !Task.isCancelled, !savingCorrection, let request = pages.begin(generation: token) else { return }
        defer { pages.finish(request) }
        do {
            var hasReviewedPurchases = pages.hasPutaway
            let cursor = pages.cursor
            if cursor == nil, receiptID == nil, permittedLines == nil {
                hasReviewedPurchases = try await !model.reviewedReceiptHeaders(after: nil).isEmpty
                guard !Task.isCancelled, token == model.generation, pages.request == request else { return }
            }
            let page = try await model.receiptHistory(after: cursor, receiptID: receiptID)
            guard !Task.isCancelled, token == model.generation, model.canEdit else { return }
            pages.append(page, for: request, hasReviewedPurchases: hasReviewedPurchases, permittedLines: permittedLines)
        } catch {
            guard !Task.isCancelled, token == model.generation, pages.request == request else { return }
            message = receiptError(error)
        }
    }
}

private struct ReceiptPriceCorrection: View {
    let original: ReceiptAcquisition
    @Binding var price: String
    let correctionMessage: String?
    let busy: Bool
    let save: (Money?) -> Void
    @State private var confirmingUnknown = false
    @FocusState private var priceFocused: Bool
    private(set) var dates = ReceiptDateDisplay()

    private var enteredTotal: Money? {
        guard let total = try? Money(decimal: price.replacingOccurrences(of: ",", with: "."), currency: original.currency), total.minorUnits >= 0 else { return nil }
        return total
    }

    var body: some View {
        WorkingForm {
            if let correctionMessage { Text(correctionMessage) }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: original.name).marketJournalTitle(.title3)
                Text(original.merchant + " · " + dates.purchaseDay(original, style: .abbreviated))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            ReceiptPaperLine(wording: original.originalLine, provenance: original.documentLine.map(receiptProvenance))
            Text(pantryFormat("Receipt revision %@", String(original.revision)))
            if let current = original.paidLineTotal { Text(pantryFormat("Paid line total %@", receiptMoney(current))) }
            else { Text(pantryText("Paid price unknown")) }
            WorkingField(pantryFormat("Corrected paid line total in %@", original.currency.rawValue)) {
                TextField(pantryFormat("Corrected paid line total in %@", original.currency.rawValue), text: $price, prompt: Text(""))
                    .keyboardType(.decimalPad).receiptInputChrome().focused($priceFocused)
            }
            Text(pantryText("A correction adds a price revision. Pantry quantities and posted spending stay the same."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            Button(pantryText("Save price correction")) {
                guard let total = enteredTotal else { return }
                priceFocused = false
                save(total)
            }
            .buttonStyle(PrimaryAction())
            .disabled(busy || enteredTotal == nil || enteredTotal == original.paidLineTotal)
            if original.paidLineTotal != nil {
                Button(pantryText("Mark paid total as unknown")) {
                    priceFocused = false
                    confirmingUnknown = true
                }.disabled(busy)
            }
        }
        .keyboardDoneAction(visible: priceFocused, title: pantryText("Done"), identifier: "receipt.correctionKeyboardDone") {
            priceFocused = false
        }
        .alert(pantryText("Mark paid total as unknown?"), isPresented: $confirmingUnknown) {
            Button(pantryText("Mark as unknown")) { save(nil) }
            Button(pantryText("Cancel"), role: .cancel) {}
        } message: {
            Text(pantryText("The earlier price stays in receipt history. Future price comparisons will omit this amount."))
        }.navigationTitle(pantryText("Correct paid price"))
    }
}

struct ReceiptTripReviewState {
    var trip: ReceiptTripPlan?
    var links: [UUID: ReceiptTripLink] = [:]
    var leftUnresolved = Set<UUID>()

    var isEmpty: Bool { trip == nil && links.isEmpty && leftUnresolved.isEmpty }
}

struct ReceiptTripDifferenceReview: View {
    let trips: [ReceiptTripPlan]
    let purchases: [PantryRecentPurchase]
    var aliases: [InventoryReceiptAlias] = []
    let draft: ReceiptImportDraft
    @Binding var state: ReceiptTripReviewState
    @State private var editing: ReceiptImportDraft.Line?
    private(set) var dates = ReceiptDateDisplay()

    private var selectable: [ReceiptImportDraft.Line] {
        draft.lines.filter(\.canComparePurchase)
    }
    private func candidate(_ row: ReceiptImportDraft.Line, trip: ReceiptTripPlan) -> UUID? {
        let known = Set(aliases.filter { alias in
            InventoryReceiptAlias.key(alias.merchant) == InventoryReceiptAlias.key(draft.merchant) &&
            alias.language == draft.language && row.name == row.sourceName &&
            InventoryReceiptAlias.key(alias.wording) == InventoryReceiptAlias.key(row.printed?.name ?? row.original)
        }.map(\.foodID))
        return trip.suggestedLine(for: row, purchases: purchases, knownFood: known.count == 1 ? known.first : nil)
    }

    private func suggestions(_ trip: ReceiptTripPlan) -> [ReceiptTripLink] {
        let rows = selectable.compactMap { row in candidate(row, trip: trip).map { ($0, row) } }
        let byPlan = Dictionary(grouping: rows, by: { $0.0 })
        return trip.lines.compactMap { planned in
            guard let candidates = byPlan[planned.id], candidates.count == 1, let row = candidates.first?.1,
                  !state.leftUnresolved.contains(row.id), state.links[row.id] == nil,
                  !state.links.values.contains(where: { $0.portions[planned.id] != nil }),
                  planned.packages?.isEmpty != false, !trip.countsPacks, row.documentLine?.stage != .order,
                  let printed = row.printed, !printed.uncertain, let amount = printed.quantity, let unit = printed.unit,
                  let quantity = try? ComparisonModel.quantity(amount, unit),
                  row.permitsPayment(in: draft.currency), let value = printed.amount, let money = try? Money(decimal: value, currency: draft.currency),
                  let link = ReceiptTripLink(receiptLineID: row.id, printed: quantity, portions: [planned.id: quantity], printedTotal: money),
                  ReceiptTripLink.compare(planned, with: [row.id: link]) == .matched else { return nil }
            return link
        }
    }
    var body: some View {
        JournalList {
            tripPicker
            if let trip = state.trip, trips.contains(trip) {
                comparisonSections(for: trip)
            } else if state.trip != nil {
                Text(captureText("This shop changed. Choose it again to compare the current plan."))
                Button(captureText("Clear comparison")) { state = .init() }
            }
        }

        .onAppear {
            if state.trip == nil, let source = draft.savedPickup, source.originID == draft.workspaceID,
               let trip = trips.first(where: { $0.id == source.id }) { state.trip = trip }
        }
        .navigationTitle(captureText("Receipt differences"))
        .sheet(item: $editing) { row in assignment(for: row) }
    }

    private var tripPicker: some View {
        let selection = Binding<UUID?>(get: { state.trip?.id }, set: { id in
            state = .init(trip: trips.first { $0.id == id })
        })
        return Picker(captureText("Planned shop"), selection: selection) {
            Text(captureText("Choose explicitly")).tag(nil as UUID?)
            ForEach(trips) { trip in
                let date = dates.timestamp(trip.date)
                let label = [trip.branch, date, String(trip.id.uuidString.suffix(6))].joined(separator: " · ")
                Text(label).tag(Optional(trip.id))
            }
        }
        .accessibilityIdentifier("receipt.tripPicker")
    }

    @ViewBuilder private func comparisonSections(for trip: ReceiptTripPlan) -> some View {
        let suggested = suggestions(trip)
        let suggestedIDs = Set(suggested.map(\.receiptLineID))
        let proposedPlans = Set(suggested.flatMap { $0.portions.keys })
        Section {
            Text(captureText("Compare only the pages you have. Missing evidence does not establish a shortage or overcharge. This review changes neither inventory nor spending."))
        }
        if draft.lines.contains(where: { $0.documentLine?.stage == .order }) {
            Text(captureText("An order confirmation describes the plan. Use a purchase receipt or final invoice to compare what was charged."))
        }
        unmatchedSection(trip, suggestedIDs: suggestedIDs)
        differencesSection(trip, proposedPlans: proposedPlans)
        suggestionsSection(trip, suggestedIDs: suggestedIDs)
        matchedSection(trip)
        reviewedSection
    }

    @ViewBuilder private func unmatchedSection(_ trip: ReceiptTripPlan, suggestedIDs: Set<UUID>) -> some View {
        let unmatched = selectable.filter { state.links[$0.id] == nil && !suggestedIDs.contains($0.id) }
        if !unmatched.isEmpty {
            Section(captureText("Receipt lines to review")) {
                ForEach(unmatched) { row in
                    Button { editing = row } label: {
                        VStack(alignment: .leading) {
                            Text(row.original)
                            if let id = candidate(row, trip: trip), let planned = trip.lines.first(where: { $0.id == id }) {
                                Text(captureText("Previously linked product") + " · " + planned.name).font(.caption)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func differencesSection(_ trip: ReceiptTripPlan, proposedPlans: Set<UUID>) -> some View {
        let differences = trip.lines.filter { !proposedPlans.contains($0.id) && ReceiptTripLink.compare($0, with: state.links) != .matched }
        if !differences.isEmpty {
            Section(captureText("Differences and unknowns")) {
                ForEach(differences) { planned in plannedRow(planned) }
            }
        }
    }

    @ViewBuilder private func suggestionsSection(_ trip: ReceiptTripPlan, suggestedIDs: Set<UUID>) -> some View {
        if !suggestedIDs.isEmpty {
            Section(captureText("Suggested exact matches")) {
                ForEach(selectable.filter { suggestedIDs.contains($0.id) }) { row in
                    Button { editing = row } label: {
                        VStack(alignment: .leading) {
                            Text(row.original)
                            if let id = candidate(row, trip: trip), let line = trip.lines.first(where: { $0.id == id }) {
                                Text(line.name + " · " + pantryQuantity(line.quantity)).font(.caption)
                            }
                        }
                    }
                }
                Button(captureText("Confirm these reviewed matches")) {
                    for link in suggestions(trip) { state.links[link.receiptLineID] = link }
                }
            }
        }
    }

    @ViewBuilder private func matchedSection(_ trip: ReceiptTripPlan) -> some View {
        let matched = trip.lines.filter { ReceiptTripLink.compare($0, with: state.links) == .matched }
        if !matched.isEmpty {
            DisclosureGroup(captureText("Confirmed matches") + " (" + String(matched.count) + ")") {
                ForEach(matched) { planned in plannedRow(planned) }
            }
        }
    }

    @ViewBuilder private var reviewedSection: some View {
        let reviewed = selectable.filter { state.links[$0.id] != nil }
        if !reviewed.isEmpty {
            DisclosureGroup(captureText("Edit reviewed receipt lines")) {
                ForEach(reviewed) { row in Button(row.original) { editing = row } }
            }
        }
    }

    @ViewBuilder private func assignment(for row: ReceiptImportDraft.Line) -> some View {
        if let trip = state.trip, trips.contains(trip) {
            NavigationStack {
                ReceiptTripAssignLine(row: row, trip: trip, currency: draft.currency, existing: state.links[row.id],
                    suggestion: candidate(row, trip: trip)) { match in
                    guard trips.contains(trip), state.trip == trip else { return }
                    state.links[row.id] = match
                    if match == nil { state.leftUnresolved.insert(row.id) } else { state.leftUnresolved.remove(row.id) }
                    editing = nil
                }
            }
        }
    }

    private func tripQuantity(_ quantity: Quantity) -> String {
        if state.trip?.countsPacks == true { return captureText("Planned packs") + " · " + quantity.amount.description }
        return captureText("Planned amount") + " · " + pantryQuantity(quantity)
    }

    @ViewBuilder private func plannedRow(_ line: BasketLine) -> some View {
        let status = ReceiptTripLink.compare(line, with: state.links)
        VStack(alignment: .leading) {
            Text(line.name).font(.headline)
            Text(tripQuantity(line.quantity))
            if case .exact(let price) = line.expectedCost { Text(captureText("Planned line total") + " · " + receiptMoney(price)) }
            ForEach(selectable.filter { state.links[$0.id]?.portions[line.id] != nil }) { row in
                if let link = state.links[row.id], let portion = link.portions[line.id] {
                    Text(row.original + " · " + pantryQuantity(portion))
                    if let paid = link.printedTotal, link.portions.count == 1 {
                        Text(captureText("Receipt line total") + " · " + receiptMoney(paid))
                    }
                }
            }
            switch status {
            case .matched: Text(captureText("Product, quantity and line total match."))
            case .noEvidence: Text(captureText("No confirmed receipt link for this planned item."))
            case .incompatible: Text(captureText("The units are not comparable."))
            case .quantity: Text(captureText("The reviewed quantity differs from the planned quantity."))
            case .price: Text(captureText("The reviewed line total differs from the planned total."))
            case .priceUnknown: Text(captureText("Quantity matches. A comparable price is unknown."))
            }
        }
    }
}

private struct ReceiptTripAssignLine: View {
    let row: ReceiptImportDraft.Line
    let trip: ReceiptTripPlan
    let currency: Currency
    let accept: (ReceiptTripLink?) -> Void
    @State private var primary: UUID?
    @State private var others: [ReceiptAdditionalPortion]
    @State private var unit: UnitOfMeasure
    @State private var amount: String
    @State private var price: String
    @State private var checkedPacks: Bool
    @FocusState private var focus: String?
    @Environment(\.dismiss) private var dismiss

    init(row: ReceiptImportDraft.Line, trip: ReceiptTripPlan, currency: Currency, existing: ReceiptTripLink?, suggestion: UUID?, accept: @escaping (ReceiptTripLink?) -> Void) {
        self.row = row; self.trip = trip; self.currency = currency; self.accept = accept
        _checkedPacks = State(initialValue: existing != nil)
        let parts = trip.lines.compactMap { line in existing?.portions[line.id].map { (line.id, $0) } }
        _primary = State(initialValue: parts.first?.0 ?? suggestion)
        _others = State(initialValue: parts.dropFirst().map { .init(lineID: $0.0, amount: $0.1.amount.description) })
        _unit = State(initialValue: trip.countsPacks ? .count : parts.first?.1.unit ?? row.printed?.unit ?? .count)
        let sum = try? parts.reduce(Rational.zero) { try $0.adding($1.1.amount) }
        _amount = State(initialValue: !parts.isEmpty ? sum?.description ?? "" : trip.countsPacks ? "" : row.printed?.quantity ?? "")
        if let money = existing?.printedTotal {
            _price = State(initialValue: NSDecimalNumber(decimal: Decimal(money.minorUnits) / 100).stringValue)
        } else { _price = State(initialValue: existing == nil && row.permitsPayment(in: currency) ? row.printed?.amount ?? "" : "") }
    }

    private var selectedPacks: [BasketLine] {
        trip.lines.filter { line in (line.id == primary || others.contains { $0.lineID == line.id }) && line.packages?.isEmpty == false }
    }

    private var proposed: ReceiptTripLink? {
        guard row.canComparePurchase, (selectedPacks.isEmpty && !trip.countsPacks) || checkedPacks else { return nil }
        guard let primary, let total = try? ComparisonModel.quantity(amount, unit), total.amount > .zero else { return nil }
        let portions: [UUID: Quantity]
        if others.isEmpty { portions = [primary: total] }
        else {
            guard let split = ReceiptAdditionalPortion.allocations(total: total, primary: primary, others: others, planned: trip.lines) else { return nil }
            portions = split
        }
        let entry = price.trimmingCharacters(in: .whitespacesAndNewlines)
        let money = row.permitsPayment(in: currency) ? try? Money(decimal: entry.replacingOccurrences(of: ",", with: "."), currency: currency) : nil
        guard entry.isEmpty || money != nil else { return nil }
        return .init(receiptLineID: row.id, printed: total, portions: portions, printedTotal: money)
    }
    @ViewBuilder private var quantityAndPrice: some View {
        TextField(captureText("Printed quantity"), text: $amount).focused($focus, equals: "amount")
        if trip.countsPacks {
            Text(captureText("Enter the number of comparable packs shown on the receipt."))
        } else {
            Picker(captureText("Printed unit"), selection: $unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { unit in Text(pantryUnit(unit)).tag(unit) }
            }
        }
        TextField(pantryFormat("Printed line total in %@, if known", currency.rawValue), text: $price).keyboardType(.decimalPad).focused($focus, equals: "price")
    }

    @ViewBuilder private var splitControls: some View {
        ForEach($others) { $part in
            Picker(receiptJourneyText("Another planned line"), selection: $part.lineID) {
                Text(captureText("Choose explicitly")).tag(nil as UUID?)
                ForEach(trip.lines.filter { line in
                    line.id != primary && !others.contains { $0.id != part.id && $0.lineID == line.id }
                }) { line in Text(line.name + " · " + pantryQuantity(line.quantity)).tag(Optional(line.id)) }
            }
            TextField(receiptJourneyText("Amount for this line"), text: $part.amount).focused($focus, equals: part.id.uuidString)
            Button(receiptJourneyText("Remove this portion")) { others.removeAll { $0.id == part.id } }
        }
        if others.count + 1 < min(50, trip.lines.count) {
            Button(receiptJourneyText("Add another planned line")) { others.append(.init(amount: "")) }
                .disabled(primary == nil)
        }
        if !others.isEmpty {
            if let primary, let total = try? ComparisonModel.quantity(amount, unit),
               let part = ReceiptAdditionalPortion.allocations(total: total, primary: primary, others: others, planned: trip.lines)?[primary] {
                LabeledContent(receiptJourneyText("Remaining for the first line"), value: pantryQuantity(part))
            } else {
                Text(receiptJourneyText("Choose distinct lines with compatible units and leave a positive amount for the first line."))
            }
            Text(captureText("The rest goes to the first line. The price stays with the printed line."))
        }
    }

    @ViewBuilder private var packConfirmation: some View {
        if !selectedPacks.isEmpty || trip.countsPacks {
            ForEach(selectedPacks) { line in
                Text(line.name)
                ForEach(Array((line.packages ?? []).enumerated()), id: \.offset) { _, pack in
                    Text(String(pack.count) + " × " + pack.amountPerPack.description + " " + pantryUnit(pack.unit))
                }
            }
            Toggle(captureText("I checked the pack sizes and converted the receipt quantity to the chosen unit."), isOn: $checkedPacks)
        }
    }

    var body: some View {
        WorkingForm {
            Text(row.original).font(.headline)
            Text(captureText("Choose only a planned product you can verify from the receipt. Leave possible substitutions unresolved."))
            Picker(captureText("Planned product"), selection: $primary) {
                Text(captureText("Choose explicitly")).tag(nil as UUID?)
                ForEach(trip.lines) { line in Text(line.name + " · " + pantryQuantity(line.quantity)).tag(Optional(line.id)) }
            }
            quantityAndPrice
            splitControls
            packConfirmation
            Button(captureText("Confirm product and amount")) { if let proposed { accept(proposed) } }.disabled(proposed == nil)
            Button(captureText("Leave line unresolved")) { accept(nil) }
        }
        .onChange(of: primary) { _, _ in checkedPacks = false }
        .onChange(of: others) { _, _ in checkedPacks = false }
        .onChange(of: unit) { _, _ in checkedPacks = false }
        .navigationTitle(captureText("Review product link"))
        .keyboardDoneAction(visible: focus != nil, title: captureText("Done"), identifier: "receipt.differenceDone") { focus = nil }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(captureText("Cancel")) { dismiss() } } }
    }
}
