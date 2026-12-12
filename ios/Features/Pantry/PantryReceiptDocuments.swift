import DeviceSurfaces
import CoreDomain
import LocalStore
import PhotosUI
import SwiftUI

func receiptProvenance(_ place: ReceiptAcquisition.DocumentLine) -> String {
    let method: String
    switch place.method {
    case .textFile: method = pantryText("Plain text")
    case .pdfText: method = pantryText("PDF text")
    case .pdfOCR: method = pantryText("Scanned PDF page")
    case .imageOCR: method = pantryText("Receipt photo")
    }
    return receiptStage(place.stage) + " · " + pantryFormat("%@ · page %@, line %@", method, place.page.formatted(), place.line.formatted())
}

private func receiptStage(_ stage: ReceiptAcquisition.DocumentLine.Stage) -> String {
    switch stage {
    case .order: return pantryText("Order confirmation")
    case .receipt: return pantryText("Purchase receipt")
    case .finalInvoice: return pantryText("Final invoice")
    }
}

struct UnsavedReceiptReviewNotice: View {
    var body: some View {
        Text(pantryText("Leaving the app clears this unsaved review. Reopen or rescan the receipt to start again."))
            .font(.subheadline)
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("receipt.unsavedReviewNotice")
    }
}

struct PantryReceiptDocuments: View {
    var model: PantryModel? = nil
    let target: CaptureTarget
    let authorize: @MainActor () -> Bool
    var reviewsPrivateReceipt = false
    var initialInput: ReceiptDocumentBytes? = nil
    var initialDocument: ExtractedReceiptDocument? = nil
    var initialSharedFile: SharedReceiptItem? = nil
    @State private var attemptedInitialShare = false
    var resumedDraft: ReceiptLineDraft? = nil
    @Environment(\.privateReceiptDraft) private var draftContext
    var sectionPreviews: [Data?] = []
    var omittedLines: Set<ExtractedReceiptDocument.Selection> = []
    var backToSections: (() -> Void)? = nil
    struct PhotoChange {
        let busy: Bool
        let status: String?
        let retake: () -> Void
        let choose: () -> Void
    }
    var changePhoto: PhotoChange? = nil
    let onReview: (SourceMediaRecord, SharedReceiptItem?, ExtractedReceiptDocument.PrintedPaidTotal?) -> Void
    @State private var inbox: [SharedReceiptItem] = []
    @State private var inboxUnavailable = false
    @State private var openedShare: SharedReceiptItem?
    @State private var discard: SharedReceiptItem?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var merchantFocused: Bool
    @State private var picking = false
    @State private var checkingOriginal = false
    @State private var photo: PhotosPickerItem?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var document: ExtractedReceiptDocument?
    @State private var editorVisible = false
    @State private var purchaseDateEvidence: ExtractedReceiptDocument.PurchaseDateEvidence?
    @State private var reviewedWording: [ExtractedReceiptDocument.Selection: String] = [:]
    @State private var inspectedLine: ExtractedReceiptDocument.Selection?
    @State private var unclearQueue: ReceiptUnclearLineQueue?
    @State private var confirmExit = false
    @State private var savedFileReceipt: ReviewedReceiptHeader?
    @State private var savedFileGeneration: UUID?
    @State private var openedSavedReceipt: ReviewedReceiptHeader?
    @State private var fileBytes: ReceiptDocumentBytes?
    @State private var expandedDetailPages = Set<Int>()
    @State private var selection = Set<ExtractedReceiptDocument.Selection>()
    @State private var linkedAmountItems = Set<ExtractedReceiptDocument.Selection>()
    @State private var storeFocusRequest: UUID?
    @State private var stage: ReceiptAcquisition.DocumentLine.Stage = .receipt
    @State private var restoringStage: ReceiptAcquisition.DocumentLine.Stage?
    @State private var merchant = ""
    @State private var confirmed = false
    @State private var error: String?
    @AccessibilityFocusState private var statusFocused: Bool

    private var reviewsEvidenceOnly: Bool { reviewsPrivateReceipt && stage != .order }

    private var title: String {
        pantryText(document == nil ? "Read a receipt file" : (reviewsPrivateReceipt && stage == .receipt ? "Check receipt items" : "Select receipt lines"))
    }

    private var showsContentTitle: Bool { document != nil && typeSize.isAccessibilitySize }

    var body: some View {
        ScrollViewReader { scroll in form(scroll) }
            .lockReceiptEditing(during: draftContext?.session)
            .onAppear { editorVisible = true }
            .onDisappear { editorVisible = false }
    }

    private func form(_ scroll: ScrollViewProxy) -> some View {
        WorkingForm {
            if showsContentTitle {
                Text(title)
                    .marketJournalTitle(.title2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("receipt.document.heading")
            }
            if let error {
                Text(error).foregroundStyle(Theme.warning)
                    .accessibilityFocused($statusFocused).accessibilityIdentifier("receipt.document.status")
            }
            if job != nil {
                ProgressView(pantryText("Reading receipt on this device"))
                Button(pantryText("Cancel reading")) {
                    if checkingOriginal {
                        generation = UUID()
                        job?.cancel()
                        job = nil
                        checkingOriginal = false
                        photo = nil
                    } else { cancel() }
                }
            } else if let document {
                let suggested = document.amountAssociations
                let sizes = document.sizeAssociations
                let pairs = availableAmounts(suggested, sizes: sizes)
                let splitAmounts = availableAmounts(document.splitAmountAssociations(excluding: suggested), sizes: sizes)
                let splitItems = Dictionary(uniqueKeysWithValues: splitAmounts.map { ($0.value, $0.key) })
                let suggestedAmountLines = Set(pairs.values)
                let linkedAmounts = Set(linkedAmountItems.compactMap { pairs[$0] ?? splitAmounts[$0] })
                let included = selection.union(linkedAmounts)
                let storeIssue = receiptStoreIssue(merchant)
                if reviewsEvidenceOnly, let model, let savedFileReceipt, let savedFileGeneration {
                    SavedFileReceiptLink(model: model, header: savedFileReceipt, session: savedFileGeneration,
                                         digest: document.digest, opened: $openedSavedReceipt, authorize: {
                        authorize() && self.document?.digest == document.digest && reviewsEvidenceOnly
                    })
                }
                Section(pantryText("Receipt source")) {
                    if let context = draftContext, reviewsPrivateReceipt, openedShare == nil,
                       context.model.permitsPrivateReceiptDraft {
                        let snapshot = sourceDraft(document)
                        PrivateReceiptDraftSave(session: context.session, model: context.model, id: snapshot.receiptID,
                                                isLineSelection: true, originalUnavailable: resumedDraft != nil && fileBytes == nil) { .lines(snapshot) }
                    } else {
                        UnsavedReceiptReviewNotice()
                        if resumedDraft != nil && fileBytes == nil { ReceiptDraftOriginalUnavailable() }
                    }
                    if resumedDraft != nil, document.firstSectionDigest == nil {
                        if fileBytes != nil {
                            Text(putawayText("Original verified for this review."))
                                .accessibilityIdentifier("receipt.original.verified")
                        } else {
                            if document.pages.first?.method == .imageOCR {
                                PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                                    Label(putawayText("Choose original photo"), systemImage: "photo")
                                }
                                .accessibilityIdentifier("receipt.original.choosePhoto")
                            }
                            Button(putawayText("Choose original file")) { picking = true }
                                .accessibilityIdentifier("receipt.original.chooseFile")
                        }
                    }
                    let name = captureText("Store or receipt name (required)")
                    WorkingField(name) {
                        TextField(name, text: $merchant, prompt: Text(""))
                            .receiptInputChrome()
                            .focused($merchantFocused)
                            .accessibilityIdentifier("receipt.document.store")
                    }
                    .id("receipt.document.store")
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { merchantFocused = true })
                    .task(id: storeFocusRequest) {
                        guard let request = storeFocusRequest else { return }
                        await Task.yield()
                        guard !Task.isCancelled, storeFocusRequest == request, authorize() else { return }
                        merchantFocused = true
                        storeFocusRequest = nil
                    }
                    if merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let candidate = document.possiblePrintedStore {
                        Button(String(format: captureText("Use %@ as the receipt name"), candidate)) {
                            guard authorize() else { return }
                            merchantFocused = false
                            merchant = candidate
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("receipt.document.usePrintedName")
                    }
                    if let purchaseDateEvidence, stage != .order {
                        LabeledContent(pantryText("Date wording on the receipt")) {
                            Text(verbatim: purchaseDateEvidence.wording).font(.system(.subheadline, design: .monospaced))
                        }
                        if let position = purchaseDateEvidence.position, !omittedLines.contains(position), reviewedWording[position] == nil {
                            Toggle(putawayText("Use this printed date for the purchase"), isOn: Binding(
                                get: { selection.contains(position) },
                                set: { include in
                                    guard authorize(), !include || included.contains(position) || included.count < 200 else { return }
                                    if include { selection.insert(position) } else { selection.remove(position) }
                                    confirmed = false
                                }
                            ))
                            .disabled(!authorize() || !selection.contains(position) && included.count >= 200)
                            .accessibilityIdentifier("receipt.document.usePrintedDate")
                        }
                    }
                    if let changePhoto {
                        Menu {
                            Button(putawayText("Retake receipt photo"), action: changePhoto.retake)
                            Button(captureText("Choose photo or screenshot"), action: changePhoto.choose)
                        } label: { Label(putawayText("Change receipt photo"), systemImage: "camera.rotate") }
                        .disabled(changePhoto.busy)
                        .accessibilityIdentifier("receipt.document.changePhoto")
                        if changePhoto.busy { ProgressView(pantryText("Reading receipt on this device")) }
                        if let status = changePhoto.status { Text(status).foregroundStyle(Theme.warning) }
                    }
                    if reviewsPrivateReceipt {
                        DisclosureGroup {
                            documentKindPicker
                        } label: {
                            Label(receiptStage(stage), systemImage: "doc.text")
                        }
                        .disclosureGroupStyle(LabeledFormDisclosureStyle(label: pantryText("Document type") + ", " + receiptStage(stage),
                            identifier: "receipt.document.kindOptions"))
                    } else { documentKindPicker }
                    Text(reviewsEvidenceOnly ? putawayText("Choose the printed lines to keep as evidence. Next you’ll decide what happened to each item.")
                         : pantryText("Select food lines and the printed purchase date to review. You will confirm received and usable quantities separately."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                let unclear = ReceiptUnclearLineQueue(document: document, omitting: omittedLines)
                if reviewsPrivateReceipt, let unclear {
                    Button {
                        merchantFocused = false
                        unclearQueue = unclear
                        inspectedLine = unclear.current
                    } label: {
                        JournalActionLabel(pantryFormat("Review unclear lines (%@)", unclear.positions.count.formatted()),
                                           systemImage: "text.magnifyingglass")
                    }.accessibilityIdentifier("receipt.unclear.start")
                }
                ForEach(document.pages) { page in
                    Section {
                        if page.skipped == .pixels { Text(pantryText("This page exceeds 25 megapixels. Choose a smaller image to review it.")) }
                        else if page.skipped == .lineLimit { Text(putawayText("This page exceeds the line limit. You can type the receipt lines instead.")) }
                        else if page.lines.isEmpty { Text(pantryText("No readable lines on this page. You can type them in the receipt scanner.")) }
                        if !page.lines.isEmpty, page.method == .imageOCR || page.method == .pdfOCR {
                            Text(putawayText("Check the text read from this image against your receipt before selecting lines."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                                .accessibilityIdentifier("receipt.document.ocrGuidance.\(page.id)")
                        }
                        let visible = page.lines.filter { !omittedLines.contains(.init(page: page.id, line: $0.id)) }
                        let details = reviewsPrivateReceipt && stage == .receipt ? visible.filter { line in
                            let text = reviewedWording[.init(page: page.id, line: line.id)] ?? line.text
                            return isDetail(text)
                        } : []
                        let detailIDs = Set(details.map(\.id))
                        let row = { (line: ReceiptDocumentPage.Line) in
                            let position = ExtractedReceiptDocument.Selection(page: page.id, line: line.id)
                            let price = pairs[position] ?? (linkedAmountItems.contains(position) ? splitAmounts[position] : nil)
                            let priceLine = price.flatMap { price in page.lines.first { $0.id == price.line } }
                            let splitItem = splitItems[position].flatMap { item in
                                selection.contains(item) ? page.lines.first { $0.id == item.line } : nil
                            }
                            let size = sizes[position].flatMap { location in
                                guard !omittedLines.contains(location), reviewedWording[location] == nil,
                                      reviewedWording[position] == nil else { return nil as String? }
                                return page.lines.first { $0.id == location.line }?.text
                            }
                            return documentLine(line, at: position, attached: linkedAmounts.contains(position),
                                         canInclude: included.contains(position) || included.count < 200,
                                         canSelectAmountSeparately: suggestedAmountLines.contains(position),
                                         suggestedAmount: priceLine, packageSize: size,
                                         canLink: price.map { included.union([position, $0]).count <= 200 } == true,
                                         splitItem: splitItem)
                        }
                        ForEach(visible.filter { !detailIDs.contains($0.id) }, content: row)
                        if !details.isEmpty {
                            let title = pantryFormat("Prices and other printed lines (%@)", details.count.formatted())
                            DisclosureGroup(isExpanded: Binding(get: { expandedDetailPages.contains(page.id) }, set: { open in
                                if open { expandedDetailPages.insert(page.id) } else { expandedDetailPages.remove(page.id) }
                            })) {
                                ForEach(details, content: row)
                            } label: { Text(title) }
                            .disclosureGroupStyle(LabeledFormDisclosureStyle(label: title, identifier: "receipt.document.details.\(page.id)"))
                        }
                    } header: {
                        Text(pantryFormat("Page %@", page.id.formatted())).marketJournalTitle(.title3)
                    }
                }
                Section {
                    if reviewsEvidenceOnly {
                        // Count the shopper's selections just as the draft does. Linked amounts accompany their items.
                        let available = document.pages.reduce(0) { $0 + $1.lines.count } - omittedLines.count
                        ReceiptSelectionSummary(selected: selection.count, total: available,
                            detail: putawayText("Only the printed lines you choose are brought into the next review. Choose there which items to keep on the receipt or add to Pantry."),
                            identifier: "receipt.document.selectedCount")
                    }
                    if openedShare != nil {
                        Text(reviewsEvidenceOnly ? putawayText("Saving the reviewed receipt removes this staged file. Keep the original for any other lines.")
                             : pantryText("Saving selected food removes this staged file. Keep the original for any other lines."))
                    }
                    if !reviewsEvidenceOnly {
                        Toggle(pantryText("I checked these printed lines and physically received food from this purchase."), isOn: $confirmed)
                    }
                    if let storeIssue {
                        Button {
                            storeFocusRequest = UUID()
                            scroll.scrollTo("receipt.document.store", anchor: .center)
                        } label: {
                            JournalActionLabel(storeIssue, systemImage: "arrow.up.circle")
                        }
                        .disabled(!authorize())
                        .accessibilityIdentifier("receipt.document.storeIssue")
                    } else if selection.isEmpty {
                        Text(captureText("Select at least one printed line to continue.")).foregroundStyle(Theme.secondary)
                    } else if !reviewsEvidenceOnly && !confirmed {
                        Text(captureText("Confirm which printed lines you physically received to continue.")).foregroundStyle(Theme.secondary)
                    }
                    Button(reviewsEvidenceOnly ? putawayText("Use selected receipt lines") : pantryText("Review received food")) {
                        guard draftContext?.session.busy != true, authorize(), storeIssue == nil, reviewsEvidenceOnly || confirmed else { return }
                        do {
                            let source = try document.source(target: target, merchant: merchant.trimmingCharacters(in: .whitespacesAndNewlines),
                                stage: stage, selection: selection, linkedAmountItems: linkedAmountItems, reviewedWording: reviewedWording, at: Date())
                            let printedTotal = reviewsEvidenceOnly && stage == .receipt
                                ? document.printedPaidTotal(selected: selection, revised: Set(reviewedWording.keys)) : nil
                            onReview(source, openedShare, printedTotal)
                            fileBytes = nil
                            dismiss()
                        } catch { show(error) }
                    }.buttonStyle(PrimaryAction()).disabled(!authorize() || changePhoto?.busy == true || (!reviewsEvidenceOnly && !confirmed) || selection.isEmpty || storeIssue != nil)
                        .accessibilityIdentifier("receipt.document.accept")
                    if let context = draftContext, reviewsPrivateReceipt, openedShare == nil {
                        let snapshot = sourceDraft(document)
                        ReceiptSaveAndPauseButton(session: context.session, model: context.model, id: snapshot.receiptID,
                            payload: currentPausePayload, leave: { cancel(); context.closeReceipt() })
                    }
                    if let backToSections { Button(captureText("Back to receipt sections"), action: backToSections) }
                    if initialDocument == nil && resumedDraft == nil { Button(pantryText("Choose another document")) { cancel() } }
                }
            } else {
                if let model, !inbox.isEmpty {
                    Section(pantryText("Shared receipt files")) {
                        ForEach(inbox) { item in
                            VStack(alignment: .leading) {
                                Text(item.receipt.createdAt, format: .dateTime.year().month().day().hour().minute())
                                Text(ByteCountFormatter.string(fromByteCount: Int64(item.descriptor.size), countStyle: .file))
                                Button(pantryText("Open shared receipt")) {
                                    start(shared: item) { try await model.openSharedReceipt(item) }
                                }.buttonStyle(.borderless)
                                Button(pantryText("Discard shared receipt"), role: .destructive) { discard = item }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                Button { picking = true } label: {
                    Label(pantryText("Choose a receipt from Files"), systemImage: "folder")
                }
                .buttonStyle(PrimaryAction())
                PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
                    JournalActionLabel(pantryText("Choose a receipt from Photos"), systemImage: "photo")
                }
                if inboxUnavailable {
                    Text(pantryText("Shared files are unavailable. You can still choose a receipt from Files or Photos."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Text(pantryText("Use a PDF, JPEG, PNG, HEIC photo or UTF-8 or UTF-16 text file up to 10 MB. PDFs can have up to 20 pages."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .privacySensitive()
        .navigationTitle(showsContentTitle ? "" : title)
        .navigationBarTitleDisplayMode(showsContentTitle ? .inline : .automatic)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(pantryText("Close")) {
                    guard draftContext?.session.busy != true else { return }
                    if let document, let context = exitContext,
                       !context.session.matchesLastSave(.lines(sourceDraft(document))) {
                        merchantFocused = false
                        confirmExit = true
                    } else {
                        cancel()
                        dismiss()
                    }
                }
                    .accessibilityIdentifier("receipt.document.close")
            }
        }
        .keyboardDoneAction(visible: merchantFocused, title: pantryText("Done"), identifier: "receipt.document.keyboardDone") { merchantFocused = false }
        .interactiveDismissDisabled(document != nil && exitContext != nil)
        .alert(pantryText("Leave receipt review?"), isPresented: $confirmExit) {
            if let context = exitContext, let document {
                let snapshot = sourceDraft(document)
                PrivateReceiptExitActions(session: context.session, model: context.model, id: snapshot.receiptID, payload: currentPausePayload) {
                    cancel()
                    context.closeReceipt()
                }
            }
        }
        .sheet(isPresented: Binding(get: { inspectedLine != nil }, set: { if !$0 { inspectedLine = nil } }),
               onDismiss: { unclearQueue = nil }) {
            if let position = inspectedLine { inspector(at: position) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .jpeg, .png, .heic, .heif, .plainText]) { result in
            switch result {
            case .success(let url): readSelection(pickedFile: true) { try await ReceiptDocumentBytes.picked(url) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { show(error) }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            readSelection {
                guard let input = try await item.loadTransferable(type: ReceiptPhotoSelection.self) else { throw ReceiptDocumentFailure.unavailable }
                return try input.bytes
            }
        }
        .onChange(of: document) { _, newDocument in
            purchaseDateEvidence = newDocument?.purchaseDateEvidence(at: Date())
        }
        .onChange(of: merchant) { _, _ in confirmed = false }
        .onChange(of: stage) { _, newStage in
            confirmed = false
            if restoringStage == newStage { restoringStage = nil }
            else { linkedAmountItems = [] }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancel() } }
        .alert(item: $discard) { item in
            Alert(title: Text(pantryText("Discard this shared receipt?")),
                  message: Text(pantryText("This removes the staged file from this device.")),
                  primaryButton: .destructive(Text(pantryText("Discard"))) {
                    Task {
                        do { guard let model else { return }; try await model.finishSharedReceipt(item, committed: false); await loadInbox() }
                        catch { show(error) }
                    }
                  }, secondaryButton: .cancel(Text(pantryText("Cancel"))))
        }
        .onDisappear {
            // The camera and the saved receipt can cover this form. Returning
            // to it should preserve the shopper's current line selections.
            if changePhoto == nil && openedSavedReceipt == nil && resumedDraft == nil { cancel() }
            inbox = []
        }
        .task {
            guard authorize() else { return }
            if let resumedDraft, resumedDraft.workspaceID == target.workspaceID {
                // A system picker or source inspector may cover this view while edits remain in memory.
                guard document == nil else { return }
                document = resumedDraft.document
                merchant = resumedDraft.merchant
                restoringStage = stage == resumedDraft.stage ? nil : resumedDraft.stage
                stage = resumedDraft.stage
                selection = resumedDraft.selection
                linkedAmountItems = resumedDraft.linkedAmountItems
                reviewedWording = resumedDraft.reviewedWording
                confirmed = false
            } else if let initialDocument {
                document = initialDocument
            } else if let initialSharedFile, let model, !attemptedInitialShare {
                attemptedInitialShare = true
                start(shared: initialSharedFile) { try await model.openSharedReceipt(initialSharedFile) }
            } else { await loadInbox() }
        }
        .task { if let initialInput, document == nil, job == nil { start { initialInput } } }
    }

    private var documentKindPicker: some View {
        Picker(pantryText("Document type"), selection: $stage) {
            ForEach(ReceiptAcquisition.DocumentLine.Stage.allCases, id: \.self) { Text(receiptStage($0)).tag($0) }
        }
    }

    private func isDetail(_ text: String) -> Bool {
        if ReceiptPrintedEvidence.isReceiptDetail(text) { return true }
        let kind = ReceiptPrintedEvidence(.init(originalText: text), knownStorage: [:]).kind
        return kind == .adjustment || kind == .date
    }

    private func availableAmounts(_ pairs: [ExtractedReceiptDocument.Selection: ExtractedReceiptDocument.Selection],
                                  sizes: [ExtractedReceiptDocument.Selection: ExtractedReceiptDocument.Selection])
        -> [ExtractedReceiptDocument.Selection: ExtractedReceiptDocument.Selection] {
        guard stage != .order else { return [:] }
        return pairs.filter { item, amount in
            if let size = sizes[item], omittedLines.contains(size) || reviewedWording[size] != nil { return false }
            return !omittedLines.contains(item) && !omittedLines.contains(amount)
                && reviewedWording[item] == nil && reviewedWording[amount] == nil
        }
    }

    private func sourceDraft(_ document: ExtractedReceiptDocument) -> ReceiptLineDraft {
        ReceiptLineDraft(workspaceID: target.workspaceID, document: document, merchant: merchant, stage: stage,
                         selection: selection, linkedAmountItems: linkedAmountItems, reviewedWording: reviewedWording,
                         omittedLines: omittedLines)
    }

    private func currentPausePayload() -> SavedReceiptDraft.Payload? {
        guard editorVisible, scenePhase != .background, exitContext != nil, let document else { return nil }
        return .lines(sourceDraft(document))
    }

    private var exitContext: PrivateReceiptDraftContext? {
        guard let context = draftContext, let document, reviewsPrivateReceipt, openedShare == nil,
              context.model.permitsPrivateReceiptDraft, authorize() else { return nil }
        let id = sourceDraft(document).receiptID
        return context.session.saved == nil || context.session.activeRevision(for: id) != nil ? context : nil
    }

    @ViewBuilder private func inspector(at position: ExtractedReceiptDocument.Selection) -> some View {
        if authorize(), scenePhase != .background, let document,
           let page = document.pages.first(where: { $0.id == position.page }),
           let index = page.lines.firstIndex(where: { $0.id == position.line }) {
            NavigationStack {
                ReceiptPrintedLineInspector(lines: page.lines, pageNumber: page.id, index: index, originalPage: {
                    guard authorize(), inspectedLine == position, self.document?.digest == document.digest else { return nil }
                    if sectionPreviews.indices.contains(page.id - 1) { return sectionPreviews[page.id - 1] }
                    guard let fileBytes else { return nil }
                    let image = await ReceiptDocumentReader.originalPage(fileBytes, pageNumber: page.id)
                    return authorize() && inspectedLine == position && self.document?.digest == document.digest ? image : nil
                }, reviewed: reviewedWording[position] ?? page.lines[index].text, apply: { wording in
                    guard authorize(), scenePhase != .background, inspectedLine == position,
                          self.document?.digest == document.digest else { return }
                    let original = page.lines[index].text
                    if wording != (reviewedWording[position] ?? original) {
                        let pairs = document.amountAssociations
                        let split = document.splitAmountAssociations(excluding: pairs)
                        let sizes = document.sizeAssociations
                        linkedAmountItems = linkedAmountItems.filter {
                            $0 != position && pairs[$0] != position && split[$0] != position && sizes[$0] != position
                        }
                        reviewedWording[position] = wording == original ? nil : wording
                        confirmed = false
                    }
                    finishInspection(position)
                }, queue: unclearQueue, skip: { finishInspection(position) })
                .id(position)
            }
        }
    }

    private func finishInspection(_ position: ExtractedReceiptDocument.Selection) {
        guard authorize(), scenePhase != .background, inspectedLine == position else { return }
        unclearQueue = unclearQueue?.next
        inspectedLine = unclearQueue?.current
    }

    private func documentLine(_ line: ReceiptDocumentPage.Line, at position: ExtractedReceiptDocument.Selection,
                              attached: Bool, canInclude: Bool, canSelectAmountSeparately: Bool,
                              suggestedAmount: ReceiptDocumentPage.Line?, packageSize: String?, canLink: Bool,
                              splitItem: ReceiptDocumentPage.Line?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Button {
                    merchantFocused = false
                    unclearQueue = nil
                    inspectedLine = position
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: line.text)
                            .font(.system(.body, design: .monospaced, weight: selection.contains(position) || attached ? .semibold : .regular))
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "text.magnifyingglass").foregroundStyle(Theme.action).accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(pantryFormat("Inspect printed line %@", line.id.formatted()) + ", " + line.text)
                .accessibilityIdentifier("receipt.document.inspect.\(position.page).\(line.id)")
                if !attached {
                    Toggle(line.text, isOn: Binding(get: { selection.contains(position) }, set: { include in
                        if include { selection.insert(position) }
                        else { selection.remove(position); linkedAmountItems.remove(position) }
                        confirmed = false
                    }))
                    .labelsHidden()
                    .fixedSize()
                    .frame(minHeight: 44)
                    .accessibilityLabel(putawayText("Include printed line") + ", " + line.text)
                    .accessibilityIdentifier("receipt.document.line.\(position.page).\(line.id)")
                    .accessibilityHint(canSelectAmountSeparately
                        ? captureText("Select to keep this amount separate, or link it from the item.") : "")
                    .disabled(!canInclude)
                }
            }
            if let packageSize {
                LabeledContent(pantryText("Printed package size"), value: packageSize)
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if let reviewed = reviewedWording[position] {
                LabeledContent(captureText("Reviewed line wording"), value: reviewed)
            }
            if line.uncertain {
                Label(pantryText("Unclear printed line. Check the original wording before using it."), systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("receipt.document.uncertain.\(position.page).\(line.id)")
            }
            if attached {
                Text(captureText("Linked as printed amount")).font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if canSelectAmountSeparately, !attached {
                Text(captureText("Select to keep this amount separate, or link it from the item."))
                    .font(.caption).foregroundStyle(Theme.secondary)
                    .accessibilityHidden(true)
            }
            if let suggestedAmount {
                let linked = linkedAmountItems.contains(position)
                let included = selection.contains(position)
                let title = linked ? captureText("Undo amount link") : String(
                    format: captureText(included ? "Link %@ to this item" : "Select item and link %@"), suggestedAmount.text)
                if linked {
                    Text(String(format: captureText("Possible line total linked to %@: %@"), line.text, suggestedAmount.text))
                        .font(.subheadline)
                }
                Button {
                    guard authorize() else { return }
                    if linked { linkedAmountItems.remove(position) }
                    else if canLink {
                        selection.insert(position)
                        linkedAmountItems.insert(position)
                    }
                    confirmed = false
                } label: {
                    Label(title, systemImage: linked ? "arrow.uturn.backward" : "link")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .disabled(!authorize() || (!canLink && !linked))
                .accessibilityIdentifier("receipt.document.amountLink.\(position.page).\(line.id)")
            }
            if let splitItem, !attached {
                Button {
                    let item = ExtractedReceiptDocument.Selection(page: position.page, line: splitItem.id)
                    guard authorize(), selection.contains(item), canInclude else { return }
                    linkedAmountItems.insert(item)
                    confirmed = false
                } label: {
                    Label(String(format: captureText("Link %@ to %@"), line.text, splitItem.text), systemImage: "link")
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .disabled(!authorize() || !canInclude)
                .accessibilityIdentifier("receipt.document.splitAmountLink.\(position.page).\(line.id)")
            }
        }
    }

    private func loadInbox() async {
        guard let model, model.supportsReceiptAliases, authorize() else { inbox = []; inboxUnavailable = false; return }
        do {
            let rows = try await model.pendingSharedReceipts()
            guard !Task.isCancelled, authorize() else { return }
            inbox = rows
            inboxUnavailable = false
        } catch {
            if !Task.isCancelled, authorize() { inboxUnavailable = true }
        }
    }

    private func readSelection(pickedFile: Bool = false, _ read: @escaping () async throws -> ReceiptDocumentBytes) {
        guard let resumedDraft else { start(pickedFile: pickedFile, read); return }
        guard job == nil, let document, document.digest == resumedDraft.document.digest,
              document.firstSectionDigest == nil, scenePhase == .active, authorize() else { return }
        let token = generation, session = model?.generation
        checkingOriginal = true
        error = nil
        job = Task {
            defer { if generation == token { checkingOriginal = false; job = nil; photo = nil } }
            do {
                let bytes = try await read()
                guard !Task.isCancelled, generation == token, model?.generation == session,
                      scenePhase == .active, authorize(), self.document?.digest == document.digest else { return }
                if document.matchesOriginal(bytes) {
                    fileBytes = bytes
                } else {
                    error = putawayText("This file does not match the saved receipt. Your draft is still available.")
                    statusFocused = true
                }
            } catch {
                if !Task.isCancelled, generation == token, authorize() { show(error) }
            }
        }
    }

    private func start(shared: SharedReceiptItem? = nil, pickedFile: Bool = false, _ read: @escaping () async throws -> ReceiptDocumentBytes) {
        cancel()
        guard authorize() else { return }
        let token = generation
        openedShare = shared
        job = Task {
            defer { if generation == token { job = nil } }
            do {
                let bytes = try await read()
                try Task.checkCancellation()
                guard token == generation, authorize() else { return }
                let extracted = try await ReceiptDocumentReader().extract(bytes)
                guard !Task.isCancelled, token == generation, authorize() else { return }
                if pickedFile, reviewsPrivateReceipt, let model {
                    let session = model.generation
                    let saved = try? await model.savedReceipt(fileDigest: extracted.digest)
                    guard !Task.isCancelled, token == generation, authorize() else { return }
                    if model.generation == session {
                        savedFileGeneration = session
                        savedFileReceipt = saved
                    }
                }
                fileBytes = bytes
                document = extracted
            } catch { if !Task.isCancelled, token == generation, authorize() { show(error) } }
        }
    }

    private func cancel() {
        generation = UUID()
        job?.cancel(); job = nil; checkingOriginal = false
        storeFocusRequest = nil
        inspectedLine = nil; unclearQueue = nil; confirmExit = false; fileBytes = nil; reviewedWording = [:]
        savedFileReceipt = nil; savedFileGeneration = nil; openedSavedReceipt = nil
        openedShare = nil; selection = []; linkedAmountItems = []; document = nil; photo = nil; merchant = ""; confirmed = false; error = nil; stage = .receipt
    }

    private func show(_ failure: Error) {
        switch failure as? ReceiptDocumentFailure {
        case .size: error = pantryText("Choose a file up to 10 MB.")
        case .pages: error = pantryText("Choose a PDF with 1 to 20 pages, or export a smaller page range.")
        case .pixels: error = pantryText("Choose a photo or scanned page up to 25 megapixels.")
        case .characters: error = pantryText("Choose fewer pages with up to 100,000 extracted characters.")
        case .lineLimit: error = putawayText("Choose a smaller page with up to 200 lines, or type the receipt lines.")
        case .selection: error = pantryText("Choose fewer or shorter lines for this review.")
        case .locked: error = pantryText("This PDF is locked. Choose an unlocked copy or type the lines in the receipt scanner.")
        case .timeout: error = pantryText("Reading took more than 30 seconds. Choose fewer pages or type the lines.")
        default: error = pantryText("This document could not be read. Try another file or type the lines in the receipt scanner.")
        }
        statusFocused = true
    }
}


/// Wording corrections are independent of the choice to include a receipt line.
struct ReceiptPrintedLineInspector: View {
    let lines: [ReceiptDocumentPage.Line]
    let pageNumber: Int?
    let index: Int
    let originalPage: () async -> Data?
    var uprightPreview: Data? = nil
    var reviewed: String? = nil
    var apply: ((String) -> Void)? = nil
    var queue: ReceiptUnclearLineQueue? = nil
    var skip: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    private typealias SourceOpener = ReceiptInspectionPages.Destination
    @State private var pages: ReceiptInspectionPages?
    @State private var displayedSource: SourceOpener?
    @State private var openedFrom: SourceOpener?
    @State private var returnToSource: SourceOpener?
    @AccessibilityFocusState private var sourceFocus: SourceOpener?
    @State private var edited: String?
    @State private var sourceLoaded = false

    private var showSource: Bool { displayedSource != nil }

    private var selected: ReceiptDocumentPage.Line { lines[index] }
    private var canReviewWording: Bool { reviewed != nil && apply != nil }
    private var pendingWording: String? {
        guard !showSource, let edited, edited != reviewed else { return nil }
        return edited
    }
    private var invalidWording: Bool {
        guard let pendingWording else { return false }
        return pendingWording.trimmingCharacters(in: .whitespaces).isEmpty
            || pendingWording.contains(where: \.isNewline) || pendingWording.utf8.count > 2048
    }
    private var wording: Binding<String> {
        Binding(get: { edited ?? reviewed ?? selected.text }, set: { edited = $0 })
    }

    private var coordinates: String {
        if let pageNumber {
            return String(format: putawayText("Page %@, line %@"), pageNumber.formatted(), selected.id.formatted())
        }
        return String(format: putawayText("Line %@"), selected.id.formatted())
    }

    private var neighbors: ArraySlice<ReceiptDocumentPage.Line> {
        lines[max(0, index - 1)...min(lines.count - 1, index + 1)]
    }

    var body: some View {
        Group {
            if let displayedSource, let pages, let page = pages[displayedSource] {
                ReceiptPageViewer(image: page.image, lineRect: page.region?.pageHighlight,
                                  coordinates: coordinates, wording: selected.text, locateOnOpen: displayedSource == .locator,
                                  openLocator: displayedSource == .original && pages.locator != nil ? { self.displayedSource = .locator } : nil)
                    .id(displayedSource)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    lineDetails.task(id: returnToSource) {
                        guard let opener = returnToSource else { return }
                        proxy.scrollTo(opener, anchor: .center)
                        await Task.yield()
                        guard !Task.isCancelled, !showSource else { return }
                        sourceFocus = opener
                        returnToSource = nil
                    }
                }
            }
        }
        .navigationTitle(showSource ? pantryText("Original page") : pantryText("Printed line"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canReviewWording && !showSource && queue == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button(pantryText("Cancel")) { dismiss() }
                        .disabled(pendingWording == nil)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(pantryText(queue != nil && !showSource ? "All receipt lines" : "Done")) {
                    if showSource {
                        displayedSource = nil
                        returnToSource = openedFrom
                    } else if queue != nil {
                        dismiss()
                    } else if let pendingWording, let apply {
                        apply(pendingWording)
                    } else {
                        dismiss()
                    }
                }
                .accessibilityIdentifier(queue != nil && !showSource ? "receipt.unclear.all" : (canReviewWording && !showSource ? "receipt.reading.apply" : "receipt.reading.done"))
                .accessibilityHint(queue != nil || pendingWording == nil ? "" : captureText("Use reviewed wording"))
                .accessibilityInputLabels(queue != nil && !showSource ? [Text(pantryText("All receipt lines"))]
                    : (pendingWording == nil ? [Text(pantryText("Done"))] : [Text(pantryText("Done")), Text(captureText("Use reviewed wording"))]))
                .disabled(queue == nil && invalidWording)
            }
        }
        .privacySensitive()
        .task {
            let bytes = await originalPage()
            guard !Task.isCancelled else { return }
            sourceLoaded = true
            guard let bytes, let original = UIImage(data: bytes) else { return }
            pages = ReceiptInspectionPages(original: original, reference: uprightPreview, bounds: selected.bounds)
        }
    }

    private func queueProgress(_ queue: ReceiptUnclearLineQueue) -> String {
        pantryFormat("Unclear line %@ of %@", (queue.index + 1).formatted(), queue.positions.count.formatted())
    }

    @ViewBuilder private var locatorButton: some View {
        if pages?.locator != nil {
            Button {
                openedFrom = .locator
                displayedSource = .locator
            } label: {
                JournalActionLabel(captureText("Locate printed line"), systemImage: "viewfinder")
            }
            .accessibilityValue(coordinates)
            .id(SourceOpener.locator)
            .accessibilityFocused($sourceFocus, equals: .locator)
            .accessibilityIdentifier("receipt.original.locate")
        }
    }

    private var lineDetails: some View {
        WorkingForm {
            Section {
                if let queue {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(queueProgress(queue))
                            .marketJournalTitle(.title3).monospacedDigit().accessibilityIdentifier("receipt.unclear.progress")
                        ProgressView(value: Double(queue.index + 1), total: Double(queue.positions.count))
                            .tint(Theme.action).accessibilityHidden(true)
                    }
                }
                ReceiptPaperLine(wording: selected.text, provenance: coordinates, title: pantryText("Selected printed line"))
                if selected.uncertain {
                    Label(pantryText("Unclear printed line. Check the original wording before using it."), systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.warning)
                }
            }
            if canReviewWording {
                ReceiptReadingEditor(line: selected, region: pages?.locator?.region, pageImage: pages?.locator?.image.cgImage, draft: wording)
            }
            if let queue, let apply, let skip {
                Section {
                    if sourceLoaded && pages == nil {
                        Text(captureText("Source image unavailable. You can still review the wording."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: selected.text).font(.headline)
                        Text(verbatim: coordinates + " · " + queueProgress(queue)).font(.subheadline)
                        if wording.wrappedValue != selected.text {
                            Text(String(format: captureText("Use wording “%@”"), wording.wrappedValue))
                                .font(.subheadline)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("receipt.unclear.decisionSource")
                    locatorButton
                    Button(pantryText(queue.isLast ? "Apply wording and finish" : "Apply wording and next")) { apply(wording.wrappedValue) }
                        .buttonStyle(PrimaryAction()).disabled(invalidWording)
                        .accessibilityValue(selected.text + ", " + coordinates + ", " + queueProgress(queue))
                        .accessibilityIdentifier("receipt.unclear.apply")
                    Button(action: skip) {
                        JournalActionLabel(pantryText("Skip without changes"), systemImage: "arrow.forward")
                    }
                    .accessibilityValue(selected.text + ", " + coordinates + ", " + queueProgress(queue))
                    .accessibilityIdentifier("receipt.unclear.skip")
                }
            }
            Section(pantryText("Original lines")) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(neighbors) { line in
                        let isSelected = line.id == selected.id
                        Text(line.text)
                            .font(.system(.body, design: .monospaced, weight: isSelected ? .bold : .regular))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            .overlay {
                                if isSelected { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.action, lineWidth: 2) }
                            }
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.vertical, 4)
            }
            if queue == nil {
                if sourceLoaded && pages == nil {
                    Text(captureText("Source image unavailable. You can still review the wording."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                locatorButton
            }
            if pages != nil {
                Button {
                    openedFrom = .original
                    displayedSource = .original
                } label: {
                    Label(pantryText("Original page"), systemImage: "photo")
                }
                .id(SourceOpener.original)
                .accessibilityFocused($sourceFocus, equals: .original)
                .accessibilityIdentifier("receipt.original.open")
            }
        }
    }
}

private struct ReceiptPageViewer: UIViewRepresentable {
    let image: UIImage
    let lineRect: CGRect?
    let coordinates: String
    let wording: String
    let locateOnOpen: Bool
    let openLocator: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeUIView(context: Context) -> UIStackView {
        let canvas = ReceiptPageCanvas(image: image, lineRect: lineRect, coordinates: coordinates,
                                       wording: wording, locateOnOpen: locateOnOpen)
        let zoomIn = UIButton(configuration: .tinted(), primaryAction: UIAction(title: pantryText("Zoom in"),
            image: UIImage(systemName: "plus.magnifyingglass")) { [weak canvas] _ in
            guard let canvas else { return }
            canvas.setZoomScale(min(canvas.zoomScale * 2, canvas.maximumZoomScale), animated: !UIAccessibility.isReduceMotionEnabled)
        })
        let fit = UIButton(configuration: .tinted(), primaryAction: UIAction(title: pantryText("Fit page"),
            image: UIImage(systemName: "arrow.down.right.and.arrow.up.left")) { [weak canvas] _ in
            guard let canvas else { return }
            canvas.setZoomScale(canvas.minimumZoomScale, animated: !UIAccessibility.isReduceMotionEnabled)
        })
        zoomIn.accessibilityIdentifier = "receipt.original.zoomIn"
        fit.accessibilityIdentifier = "receipt.original.fit"
        var buttons = [zoomIn, fit]
        if lineRect != nil || openLocator != nil {
            let locate = UIButton(configuration: .tinted(), primaryAction: UIAction(title: captureText("Locate printed line"),
                image: UIImage(systemName: "viewfinder")) { [weak canvas, openLocator] _ in
                    if let openLocator { openLocator() }
                    else { canvas?.locate(animated: !UIAccessibility.isReduceMotionEnabled) }
                })
            locate.accessibilityIdentifier = "receipt.original.relocate"
            buttons.insert(locate, at: 0)
        }
        for button in buttons {
            button.configuration?.titleLineBreakMode = .byWordWrapping
            button.titleLabel?.numberOfLines = 0
            button.configuration?.imagePadding = 6
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        canvas.zoomChanged = { [weak zoomIn, weak fit] scale, maximum in
            zoomIn?.isEnabled = scale < maximum - 0.01
            fit?.isEnabled = scale > 1.01
        }
        let controls = UIStackView(arrangedSubviews: buttons)
        controls.distribution = .fillEqually
        controls.spacing = 8
        controls.isLayoutMarginsRelativeArrangement = true
        controls.directionalLayoutMargins = .init(top: 8, leading: 16, bottom: 8, trailing: 16)
        controls.setContentHuggingPriority(.required, for: .vertical)

        var rows: [UIView] = [canvas, controls]
        if lineRect != nil {
            let label = UILabel()
            label.text = coordinates
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
            label.numberOfLines = 0
            label.isAccessibilityElement = false
            rows.insert(label, at: 0)
        }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        return stack
    }

    func updateUIView(_ stack: UIStackView, context: Context) {
        (stack.arrangedSubviews.last as? UIStackView)?.axis = typeSize.isAccessibilitySize ? .vertical : .horizontal
    }
}

private final class ReceiptPageCanvas: UIScrollView, UIScrollViewDelegate {
    private let page: UIImageView
    private var viewport = CGSize.zero
    var zoomChanged: ((CGFloat, CGFloat) -> Void)?

    private let lineRect: CGRect?
    private let coordinates: String
    private let wording: String
    private var locateOnOpen: Bool
    private let halo = CAShapeLayer()
    private let outline = CAShapeLayer()

    init(image: UIImage, lineRect: CGRect?, coordinates: String, wording: String, locateOnOpen: Bool) {
        self.lineRect = lineRect.map { $0.applying(CGAffineTransform(scaleX: image.size.width, y: image.size.height)) }
        self.coordinates = coordinates
        self.wording = wording
        self.locateOnOpen = locateOnOpen
        page = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .secondarySystemBackground
        contentInsetAdjustmentBehavior = .never
        contentSize = image.size
        addSubview(page)
        if let lineRect = self.lineRect {
            for layer in [halo, outline] {
                layer.path = UIBezierPath(rect: lineRect).cgPath
                layer.fillColor = nil
                layer.isHidden = true
                page.layer.addSublayer(layer)
            }
            halo.strokeColor = UIColor.white.cgColor
            outline.strokeColor = UIColor.black.cgColor
        }
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = pantryText("Original page")
        accessibilityIdentifier = "receipt.original.canvas"
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let size = page.image?.size, size.width > 0, size.height > 0,
              bounds.width > 0, bounds.height > 0 else { return }
        if viewport != bounds.size {
            let magnification = viewport == .zero ? 1 : zoomScale / minimumZoomScale
            viewport = bounds.size
            let fit = min(viewport.width / size.width, viewport.height / size.height)
            maximumZoomScale = fit * 8
            minimumZoomScale = fit
            setZoomScale(min(maximumZoomScale, fit * magnification), animated: false)
        }
        centerPage()
        reportZoom()
        if locateOnOpen {
            locateOnOpen = false
            locate(animated: false)
        }
    }

    func locate(animated: Bool) {
        guard let lineRect, let image = page.image else { return }
        let context = lineRect.insetBy(dx: -max(lineRect.width * 0.10, lineRect.height),
                                       dy: -lineRect.height * 2).intersection(CGRect(origin: .zero, size: image.size))
        halo.isHidden = false
        outline.isHidden = false
        accessibilityLabel = coordinates + ", " + wording
        zoom(to: context, animated: animated)
        reportZoom()
        UIAccessibility.post(notification: .layoutChanged, argument: self)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { page }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPage()
        reportZoom()
    }

    private func centerPage() {
        page.center = CGPoint(x: max(bounds.width, contentSize.width) / 2,
                              y: max(bounds.height, contentSize.height) / 2)
    }

    private func reportZoom() {
        halo.lineWidth = 5 / zoomScale
        outline.lineWidth = 2 / zoomScale
        let magnification = zoomScale / minimumZoomScale
        accessibilityValue = Double(magnification).formatted(.percent.precision(.fractionLength(0)))
        zoomChanged?(magnification, maximumZoomScale / minimumZoomScale)
    }
}

private struct SavedFileReceiptLink: View {
    @ObservedObject var model: PantryModel
    let header: ReviewedReceiptHeader
    let session: UUID
    let digest: Data
    @Binding var opened: ReviewedReceiptHeader?
    let authorize: @MainActor () -> Bool

    private var current: Bool {
        model.generation == session && authorize() && model.permitsReceiptCopy(header)
    }

    var body: some View {
        if current {
            Button(putawayText("Open saved receipt")) {
                Task {
                    guard current, let latest = try? await model.savedReceipt(fileDigest: digest),
                          latest.id == header.id, current else { return }
                    opened = latest
                }
            }
            .accessibilityIdentifier("receipt.document.openSaved")
            .sheet(item: $opened) { saved in
                if current {
                    NavigationStack {
                        PutawayHistoryDetail(model: model, header: saved)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) { Button(pantryText("Done")) { opened = nil } }
                            }
                    }
                }
            }
        }
    }
}

/// Original positions distinguish repeated wording and survive navigation without editing the receipt.
struct ReceiptUnclearLineQueue {
    let positions: [ExtractedReceiptDocument.Selection]
    private(set) var index = 0

    init?(document: ExtractedReceiptDocument, omitting omitted: Set<ExtractedReceiptDocument.Selection>) {
        positions = document.pages.flatMap { page in
            page.lines.filter(\.uncertain).map { ExtractedReceiptDocument.Selection(page: page.id, line: $0.id) }
        }.filter { !omitted.contains($0) }
        if positions.isEmpty { return nil }
    }

    var current: ExtractedReceiptDocument.Selection { positions[index] }
    var isLast: Bool { index + 1 == positions.count }
    var next: Self? {
        guard !isLast else { return nil }
        var next = self
        next.index += 1
        return next
    }
}
