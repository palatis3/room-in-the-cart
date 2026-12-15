import SwiftUI
import PhotosUI
import CoreDomain

/// Retain the scoped source editor beneath the privacy cover while iOS asks about the camera.
@MainActor private struct SourceCameraPermission: DynamicProperty {
    let recipeScope: RecipeCameraPromptScope?
    @Environment(\.pantryDigestPermissionPrompt) private var pantryPrompt
    @Environment(\.pantryVoicePrompt) private var pantryWindow
    @Environment(\.recipeCameraPermissionPrompt) private var recipePrompt

    init(recipeScope: RecipeCameraPromptScope? = nil) { self.recipeScope = recipeScope }

    func retains(_ target: CaptureTarget) -> Bool {
        if let recipeScope, let recipePrompt, recipePrompt.scope == recipeScope {
            return recipePrompt.holdsPresentation()
        }
        return target.kind == .receiptEvidence && pantryPrompt?.scope.origin == target.workspaceID && pantryWindow?.holdsPresentation() == true
    }

    func request(for target: CaptureTarget) async throws {
        if let recipeScope {
            guard let recipePrompt, recipePrompt.scope == recipeScope else { throw ScanFailure.stale }
            try await CameraCapturePermission.request(presenting: recipePrompt.present)
            return
        }
        let pantryOrigin = target.kind == .receiptEvidence ? target.workspaceID : nil
        try await CameraCapturePermission.request(presenting: pantryPrompt?.presenter(for: pantryOrigin))
    }
}

@MainActor struct ScanReviewView: View {
    private enum InputField: Hashable {
        case sourceText, manualCode, sourceLabel
        case recipeTitle, servings, sourceURL, instructions, ingredients
        case receiptWording(UUID), receiptQuantity(UUID), receiptPrice(UUID)
    }

    let kind: ScanKind
    let target: CaptureTarget
    let authorize: () -> Bool
    let onReviewed: (ReviewedScan) -> Void
    let correctionScope: CaptureCorrectionScope?
    private let initialLabel: String
    private let focusReceiptText: Bool
    private let explainsReceiptDraft: Bool
    private var cameraPermission: SourceCameraPermission
    @StateObject private var model: ScanModel
    @StateObject private var corrections = CaptureCorrectionsModel()
    @State private var label: String
    @State private var photo: PhotosPickerItem?
    @State private var photoTask: Task<Void, Never>?
    @State private var loadingPhoto = false
    @State private var showCamera = false
    @State private var localPhotoConsent = false
    @State private var requestingCamera = false
    @State private var permissionGeneration = UUID()
    @State private var barcodeID: String?
    @State private var manualCode = ""
    @State private var matchedProduct = false
    @State private var inspectedLineID: UUID?
    @State private var receiptLines: [ScanReceiptLine]?
    @State private var confirmingReceiptDiscard = false
    @State private var needsPrintedReviewAgain = false
    @State private var replacingReceiptText: UUID?
    private struct ReceiptTextEdit: Identifiable {
        let id: UUID
        let target: CaptureTarget
        let original: String
    }
    @State private var editingReceiptText: ReceiptTextEdit?
    @State private var pasteNotice: String?
    @State private var showingReceiptPhotoOptions = false
    @State private var recipe: RecipeCaptureDraft?
    @State private var ingredients: [CaptureLineDraft] = []
    @State private var reviewingIngredients = false
    @State private var error: String?
    @State private var storeFocusRequest: UUID?
    @FocusState private var focusedField: InputField?
    @AccessibilityFocusState private var capturedWordingFocused: Bool
    @AccessibilityFocusState private var printedReviewFocused: Bool
    @AccessibilityFocusState private var printedCheckFocused: Bool
    @FocusState private var structuredFieldFocus: StructuredCaptureField?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize

    private var largeReceiptText: Bool { kind == .receipt && typeSize.isAccessibilitySize }

    init(kind: ScanKind, target: CaptureTarget, initialLabel: String = "",
         correctionScope: CaptureCorrectionScope? = nil, recipeCameraScope: RecipeCameraPromptScope? = nil,
         focusReceiptText: Bool = false, explainsReceiptDraft: Bool = false,
         authorize: @escaping () -> Bool,
         onReviewed: @escaping (ReviewedScan) -> Void) {
        _model = StateObject(wrappedValue: ScanModel(service: OnDeviceScanService(receiptReadings: kind == .receipt)))
        self.kind = kind; self.target = target; self.authorize = authorize; self.onReviewed = onReviewed
        self.correctionScope = correctionScope; _label = State(initialValue: initialLabel)
        self.initialLabel = initialLabel
        self.focusReceiptText = focusReceiptText
        self.explainsReceiptDraft = explainsReceiptDraft
        cameraPermission = SourceCameraPermission(recipeScope: recipeCameraScope)
    }
    var body: some View {
        ScrollViewReader { scroll in
            scanForm(scroll)
                .onChange(of: focusedField) { previous, next in
                    if largeReceiptText, previous != nil, next == .sourceText, canReview, !protectReceiptSource {
                        scroll.scrollTo("scan.sourceEditor", anchor: .bottom)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    guard largeReceiptText, focusedField == .sourceText, canReview, !protectReceiptSource else { return }
                    scroll.scrollTo("scan.sourceEditor", anchor: .bottom)
                }
                .task {
                    guard focusReceiptText, kind == .receipt, authorize() else { return }
                    await Task.yield()
                    guard !Task.isCancelled, authorize() else { return }
                    focusSourceText(scroll)
                }
                .task(id: model.candidate != nil && !model.busy) {
                    guard model.candidate != nil, !model.busy else { return }
                    await Task.yield()
                    guard !Task.isCancelled, authorize(), model.candidate != nil else { return }
                    scroll.scrollTo("scan.capturedWording", anchor: .top)
                    capturedWordingFocused = true
                }
                .task(id: receiptLines != nil) {
                    guard receiptLines != nil, authorize() else { return }
                    await Task.yield()
                    guard !Task.isCancelled, receiptLines != nil, authorize() else { return }
                    scroll.scrollTo("scan.receipt.printedHeading", anchor: .top)
                    printedReviewFocused = true
                }
        }
    }

    private func scanForm(_ scroll: ScrollViewProxy) -> some View {
        WorkingForm {
            if reviewingIngredients {
                StructuredCaptureReviewView(lines: $ingredients, corrections: corrections, correctionScope: correctionScope,
                    fieldFocus: $structuredFieldFocus, scroll: scroll,
                    destination: captureText("This recipe"), source: model.source, context: .recipe, originalText: model.originalText,
                    imageData: model.accepted?.originalImageData, authorize: authorize,
                    onBack: { reviewingIngredients = false }, onContinue: finishRecipe)
            } else if recipe != nil {
                recipeFields
            } else {
                if kind != .receipt { captureControls }
                if let failure = model.failure {
                    Section {
                        Text(failureText(failure))
                        if failure == .permissionDenied || failure == .unavailable {
                            if kind == .receipt {
                                receiptPhotoPicker("Choose photo or screenshot")
                                Button(captureText("Type receipt lines")) { focusSourceText(scroll) }
                                    .accessibilityIdentifier("scan.receipt.recoveryType")
                            } else {
                                Button(captureText("Type item")) { focusSourceText(scroll) }
                                    .accessibilityIdentifier("scan.typeItem")
                            }
                        }
                    }
                }
                if let candidate = model.candidate {
                    Section(captureText("Captured source — review before using")) {
                        sourceImage(candidate.originalImageData)
                        Text(candidate.originalText.isEmpty ? captureText("No readable text. You can type it below.") : candidate.originalText)
                            .textSelection(.enabled)
                            .id("scan.capturedWording")
                            .accessibilityFocused($capturedWordingFocused)
                        if !candidate.barcodes.isEmpty {
                            Text(captureText("A readable barcode is only a code. Match the product yourself."))
                            ForEach(candidate.barcodes) { code in Text(code.value).textSelection(.enabled) }
                        }
                        Button(captureText("Use this source for review")) { model.acceptCandidate(); resetDerived() }
                        Button(captureText("Keep my current draft")) { model.discardCandidate() }
                    }
                }
                let sourceLabel = kind == .receipt ? captureText("Type or paste receipt lines") : captureText("Editable source text")
                Section {
                    if largeReceiptText && !protectReceiptSource {
                        Text(captureText("Enter one printed line per row."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("scan.receipt.sourceHint")
                    }
                    TextEditor(text: Binding(get: { model.text }, set: { updated in
                        guard kind != .receipt || (canReview && !protectReceiptSource) else { return }
                        model.text = updated
                    }))
                        // Keep the native editor in the visible area so it scrolls the insertion
                        // point into view as large text wraps across several receipt lines.
                        .frame(minHeight: 150, maxHeight: largeReceiptText && focusedField == .sourceText ? 150 : nil)
                        .overlay(alignment: .topLeading) {
                            if kind == .receipt, !largeReceiptText, model.text.isEmpty {
                                Text(captureText("Enter one printed line per row."))
                                    .foregroundStyle(Theme.secondary)
                                    .padding(.horizontal, 5).padding(.vertical, 8)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .modifier(ReceiptStationery(enabled: kind == .receipt))
                        .accessibilityLabel(sourceLabel)
                        .accessibilityHint(kind == .receipt && !largeReceiptText ? captureText("Enter one printed line per row.") : "")
                        .id("scan.sourceEditor")
                        .accessibilityIdentifier("scan.sourceEditor")
                        .focused($focusedField, equals: .sourceText)
                        .disabled(model.busy || loadingPhoto || protectReceiptSource)
                    if protectReceiptSource {
                        Button(captureText("Edit source text")) {
                            guard canReview, let id = model.beginReceiptEdit(target: target) else { return }
                            editingReceiptText = ReceiptTextEdit(id: id, target: target, original: model.text)
                        }
                        .accessibilityIdentifier("scan.receipt.editSource")
                    }
                    if kind == .receipt {
                        ViewThatFits(in: .horizontal) {
                            HStack { pasteSourceButton; Spacer(); receiptLineCount.fixedSize() }
                            VStack(alignment: .leading, spacing: 8) { pasteSourceButton; receiptLineCount }
                        }
                    }
                    if kind == .receipt {
                        Text(captureText("Include the currency when shown, as in “Black beans USD 2.40”. Omit your address and payment details."))
                            .accessibilityIdentifier("scan.receipt.currencyExample")
                            .font(.footnote).foregroundStyle(Theme.secondary)
                        if let pasteNotice {
                            Text(pasteNotice).font(.subheadline).accessibilityIdentifier("scan.receipt.pasteNotice")
                        }
                    }
                    if let source = model.accepted {
                        DisclosureGroup(captureText("Compare with the original")) {
                            sourceImage(source.originalImageData)
                            Text(source.originalText).textSelection(.enabled)
                            if !source.uncertainLines.isEmpty { Text(captureText("Some wording was uncertain. Compare it with the source and correct it.")) }
                        }
                    }
                } header: {
                    if kind == .receipt {
                        HistoryHeading(sourceLabel, symbol: "receipt")
                    } else {
                        Text(verbatim: sourceLabel)
                    }
                }
                if kind == .recipe {
                    if let photo = model.accepted, localPhotoConsent {
                        let source = model.text
                        let lines = source.components(separatedBy: "\n")
                        AssistedImageLines(wording: lines, image: photo.referenceJPEG, purpose: .recipe, authorized: {
                            authorize() && localPhotoConsent && model.accepted == photo && model.text == source
                        }) { index, reading in
                            try model.applyRecipeImageReading(reading, line: index, reviewedText: source, source: photo)
                        }
                    }
                    Button(captureText("Review recipe fields")) {
                        do {
                            let parsed = try RecipeOCRParser.draft(model.text)
                            // A screenshot of a caption may have no Ingredients heading.
                            // Use the same bounded suggestions as pasted notes in that case.
                            recipe = parsed.ingredientLines.isEmpty
                                ? try RecipeOCRParser.draft(model.text, familyNote: true) : parsed
                            error = nil
                        }
                        catch { self.error = captureText("Shorten the text or type the source again, then review.") }
                    }.disabled(!canReview || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else if kind == .receipt {
                    receiptFields(scroll)
                    Section {
                        DisclosureGroup(isExpanded: $showingReceiptPhotoOptions) {
                            cameraAndPhotoActions
                        } label: {
                            Label(captureText("Use a photo or screenshot instead"), systemImage: "photo")
                        }
                    }
                } else {
                    packageFields
                }
            }
            if let error { Section { Text(error).accessibilityIdentifier("scan.error") } }
            if (reviewingIngredients || recipe != nil), let failure = model.failure {
                Section { Text(failureText(failure)) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .keyboardDoneAction(visible: focusedField != nil || structuredFieldFocus != nil, title: captureText("Done"), identifier: "scan.sourceDone") {
            focusedField = nil
            structuredFieldFocus = nil
        }
        .navigationTitle(captureText(kind == .receipt
            ? (receiptLines == nil ? "Receipt text" : "Review printed lines") : "Photo and scan review"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(captureText("Cancel")) {
                    if hasUnsavedReceipt && authorize() { confirmingReceiptDiscard = true }
                    else { close(); dismiss() }
                }
                .accessibilityIdentifier("scan.cancel")
            }
        }
        .interactiveDismissDisabled(hasUnsavedReceipt)
        .alert(putawayText("Discard this receipt draft?"), isPresented: $confirmingReceiptDiscard) {
            Button(pantryText("Discard draft"), role: .destructive) { close(); dismiss() }
            Button(putawayText("Keep editing"), role: .cancel) {}
        }
        .alert(captureText("Replace receipt text?"), isPresented: Binding(
            get: { replacingReceiptText != nil }, set: { if !$0 { replacingReceiptText = nil } }
        ), presenting: replacingReceiptText) { id in
            Button(captureText("Replace text"), role: .destructive) {
                guard scenePhase == .active, canReview else { model.cancelReceiptReplacement(); return }
                if model.replaceReceiptText(id, target: target) {
                    resetDerived()
                    needsPrintedReviewAgain = true
                }
            }
            Button(captureText("Keep current text"), role: .cancel) { model.cancelReceiptReplacement() }
        } message: { _ in
            Text(model.accepted == nil
                 ? captureText("The copied lines will replace this text and its line edits. Your store name will stay.")
                 : captureText("The copied lines will replace this photo and its line edits. Your store name will stay."))
        }
        .sheet(item: $editingReceiptText, onDismiss: { model.cancelReceiptReplacement() }) { edit in
            if scenePhase == .active, canReview, target == edit.target {
                EditedReceiptText(edit.original, replacesPhoto: model.accepted != nil) { updated in
                    guard scenePhase == .active, canReview, target == edit.target, editingReceiptText?.id == edit.id else {
                        return false
                    }
                    switch model.finishReceiptEdit(edit.id, target: target, text: updated) {
                    case .applied:
                        resetDerived()
                        needsPrintedReviewAgain = true
                    case .unchanged: break
                    default: return false
                    }
                    editingReceiptText = nil
                    return true
                }
            }
        }
        .sheet(isPresented: Binding(get: { inspectedLineID != nil }, set: { if !$0 { inspectedLineID = nil } })) {
            if authorize(), !model.closed, let rows = receiptLines,
               let index = rows.firstIndex(where: { $0.id == inspectedLineID }) {
                NavigationStack {
                    ReceiptPrintedLineInspector(lines: rows.enumerated().map { offset, row in
                        let source = model.accepted
                        let sameLayout = source != nil && source?.originalText == model.text && source?.lineBounds.count == rows.count
                        return ReceiptDocumentPage.Line(id: offset + 1, text: row.originalText, uncertain: row.uncertainOCR == true,
                            bounds: sameLayout ? source?.lineBounds[offset] : nil,
                            wordReadings: sameLayout && source?.wordReadings.count == rows.count ? source?.wordReadings[offset] ?? [] : [])
                    }, pageNumber: nil, index: index, originalPage: {
                        authorize() ? model.accepted?.originalImageData : nil
                    }, uprightPreview: model.accepted?.referenceJPEG, reviewed: rows[index].reviewedText, apply: { wording in
                        guard authorize(), !model.closed, let current = receiptLines?.firstIndex(where: { $0.id == inspectedLineID }),
                              receiptLines?[current] == rows[index] else { return }
                        receiptLines?[current].reviewedText = wording
                        model.confirmed = false
                        inspectedLineID = nil
                    })
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraCaptureView(authorize: authorize) { result in
                showCamera = false
                guard localPhotoConsent, authorize(), !model.closed else { return }
                switch result {
                case .success(let data): model.stage(data)
                case .failure(let failure): model.inputFailed(failure)
                case nil: break
                }
            }.ignoresSafeArea()
        }
        .onChange(of: photo) { _, value in loadPhoto(value) }
        .onChange(of: localPhotoConsent) { _, allowed in
            if !allowed {
                permissionGeneration = UUID(); requestingCamera = false; showCamera = false
                photoTask?.cancel(); photoTask = nil; photo = nil; loadingPhoto = false
                let acceptedPhoto = model.accepted != nil
                model.revokePhotoConsent()
                if acceptedPhoto { resetDerived() }
            }
        }
        .onChange(of: model.text) { _, _ in
            cancelReceiptReplacement()
            pasteNotice = nil
            if receiptLines != nil { needsPrintedReviewAgain = true }
            inspectedLineID = nil; receiptLines = nil; matchedProduct = false
        }
        .onChange(of: label) { _, _ in cancelReceiptReplacement(); model.confirmed = false; matchedProduct = false }
        .onChange(of: barcodeID) { _, selection in
            if selection != nil { manualCode = "" }
            model.confirmed = false; matchedProduct = false
        }
        .onChange(of: manualCode) { _, _ in
            if !trimmedManualCode.isEmpty { barcodeID = nil }
            model.confirmed = false; matchedProduct = false
        }
        .onChange(of: receiptLines) { _, _ in cancelReceiptReplacement(); model.confirmed = false }
        .onChange(of: target) { _, _ in cancelReceiptReplacement() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { cancelReceiptReplacement() }
            if phase == .background { close(); dismiss() }
        }
        .task(id: correctionScope) { await corrections.bind(correctionScope) }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if !authorize() && !cameraPermission.retains(target) { close(); dismiss(); return }
            }
        }
        .onDisappear { if !showCamera && editingReceiptText == nil { close() } }
    }
    private var hasUnsavedReceipt: Bool {
        kind == .receipt && (!model.text.isEmpty || label != initialLabel || receiptLines != nil ||
            model.candidate != nil || model.accepted != nil)
    }
    private var protectReceiptSource: Bool { kind == .receipt && (receiptLines != nil || model.accepted != nil) }
    private var canReview: Bool { authorize() && !model.closed && !model.busy && !loadingPhoto && !requestingCamera && model.candidate == nil }
    private func focusSourceText(_ scroll: ScrollViewProxy) {
        scroll.scrollTo("scan.sourceEditor", anchor: .center)
        focusedField = .sourceText
    }
    private func receiptPhotoPicker(_ title: String) -> some View {
        PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) {
            Text(captureText(title))
        }.disabled(!canReview || !localPhotoConsent)
    }
    @ViewBuilder private var receiptLineCount: some View {
        let count = model.text.split(whereSeparator: \.isNewline).lazy.filter {
            !$0.allSatisfy(\.isWhitespace)
        }.count
        if count > 0 {
            HStack(spacing: 5) {
                Image(systemName: "list.number").accessibilityHidden(true)
                Text(verbatim: captureText("Lines entered") + " · " + count.formatted())
                    .accessibilityIdentifier("scan.receipt.lineCount")
            }
            .font(.footnote.weight(.medium)).monospacedDigit()
            .foregroundStyle(Theme.secondary)
        }
    }

    private var pasteSourceButton: some View {
        PasteButton(payloadType: String.self) { values in
            Task { @MainActor in
                guard scenePhase == .active, canReview else { return }
                if kind == .receipt {
                    pasteNotice = nil
                    switch model.reviewReceiptPaste(values, target: target, hasReviewedLines: receiptLines != nil) {
                    case .applied: resetDerived()
                    case .unchanged: pasteNotice = captureText("These lines are already here. Your edits are unchanged.")
                    case .blank: pasteNotice = captureText("Copy at least one receipt line or type it above.")
                    case .replace(let id): replacingReceiptText = id
                    case .unavailable: break
                    }
                } else if model.paste(values) { resetDerived() }
            }
        }.disabled(!canReview)
            .accessibilityLabel(captureText(kind == .receipt ? "Paste receipt text" : "Paste source text"))
    }
    private var captureControls: some View {
        Section(captureText("Optional camera or selected photo")) { cameraAndPhotoActions }
    }
    @ViewBuilder private var cameraAndPhotoActions: some View {
        Text(captureText("You can always type. A photo or scan never confirms a price, payment, arrival or safe ingredient."))
        Toggle(captureText("Allow on-device photo processing for this review"), isOn: $localPhotoConsent)
            .accessibilityIdentifier("scan.localConsent")
        Text(captureText("Turning off photo processing discards text from the photo and edits to it. Your earlier typed or pasted text returns."))
            .font(.footnote)
        Text(captureText("This iPhone reads the photo. Choosing an iCloud photo may download it through Apple. If you use online help, you choose which text or image crop to send."))
            .font(.footnote)
        Button(captureText("Take a photo for review")) { requestCamera() }.disabled(!canReview || !localPhotoConsent)
            .accessibilityIdentifier("scan.camera")
        receiptPhotoPicker("Choose one photo for review")
        if kind != .receipt { pasteSourceButton }
        if model.busy || loadingPhoto || requestingCamera { ProgressView(captureText("Preparing source for review…")) }
        Text(captureText("Saved photo references are smaller copies without location metadata. The app keeps them separate from your photo library."))
            .font(.footnote)
    }
    private var packageFields: some View {
        Section(captureText("Manual product match")) {
            TextField(captureText("Product label you checked"), text: $label)
                .focused($focusedField, equals: .sourceLabel)
            if let codes = model.accepted?.barcodes, !codes.isEmpty {
                Picker(captureText("Choose a code to inspect"), selection: $barcodeID) {
                    Text(captureText("Choose explicitly")).tag(nil as String?)
                    ForEach(codes) { Text($0.value).tag(Optional($0.id)) }
                }
            }
            TextField(captureText("Code typed from the package, optional"), text: $manualCode)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .accessibilityIdentifier("scan.manualCode")
                .focused($focusedField, equals: .manualCode)
            if kind == .barcode {
                Text(captureText("Choose a detected code or type the code from the package before saving."))
            }
            Text(captureText("No product catalog is queried. Unknown codes need your manual match. A matching name or code does not verify ingredients, allergens or a price."))
            Toggle(captureText("I matched this source to the displayed product myself."), isOn: $matchedProduct)
            Toggle(captureText("I reviewed the source and want to keep this reference."), isOn: $model.confirmed)
            Button(captureText("Continue with reviewed reference")) { finishEvidence() }
                .disabled(!canReview || !matchedProduct || !model.confirmed ||
                    (kind == .barcode && reviewedBarcode == nil) || label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("scan.reference.review")
        }
    }
    private func receiptFields(_ scroll: ScrollViewProxy) -> some View {
        let storeIssue = receiptStoreIssue(label)
        let storeLabel = captureText("Store or receipt name (required)")
        return Section(captureText("Name this receipt")) {
            Text(captureText("These lines don’t record a purchase yet. Leaving the app clears this text. Leave unclear amounts blank."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            WorkingField(storeLabel) {
                // Preserve the single-line Return key and one editable VoiceOver element.
                // When editing ends, let the same field show the name at its full height.
                let showFullName = largeReceiptText && focusedField != .sourceLabel && !label.isEmpty
                ZStack(alignment: .leading) {
                    TextField(storeLabel, text: $label, prompt: Text(""))
                        .foregroundStyle(showFullName ? Color.clear : Color.primary)
                        .focused($focusedField, equals: .sourceLabel)
                        .accessibilityIdentifier("scan.receipt.store")
                    if showFullName {
                        Text(verbatim: label)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .receiptInputChrome()
            }
            .id("scan.receipt.store")
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { focusedField = .sourceLabel })
            .task(id: storeFocusRequest) {
                guard let request = storeFocusRequest else { return }
                await Task.yield()
                guard !Task.isCancelled, storeFocusRequest == request, canReview else { return }
                focusedField = .sourceLabel
                storeFocusRequest = nil
            }
            if receiptLines == nil {
                if needsPrintedReviewAgain {
                    Text(captureText("The source changed. Review the updated printed lines to continue."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Button(captureText("Review printed lines")) {
                    do {
                        receiptLines = try ScanLimits.receiptLines(model.text, uncertain: Set(model.accepted?.uncertainLines ?? []))
                        focusedField = nil
                        needsPrintedReviewAgain = false
                        error = nil
                    }
                    catch { self.error = captureText("Shorten the text or type the source again, then review.") }
                }
                .buttonStyle(PrimaryAction())
                .disabled(!canReview || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Text(captureText("Printed lines to check"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($printedReviewFocused)
                    .id("scan.receipt.printedHeading")
                    .accessibilityIdentifier("scan.receipt.printedHeading")
                if explainsReceiptDraft {
                    Text(captureText("Check the printed lines, then continue to receipt details to save a draft on this iPhone."))
                        .font(.subheadline).foregroundStyle(Theme.action)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("scan.receipt.draftHelp")
                }
                ForEach(receiptLines ?? []) { snapshot in
                    let row = captureDraftBinding(ScanReceiptLine(id: snapshot.id, originalText: ""), in: receiptBinding)
                    let edited = row.wrappedValue
                    let proposal = edited.quantityNote.isEmpty && edited.priceNote.isEmpty
                        ? nil : ReceiptPrintedEvidence(edited, knownStorage: [:])
                    VStack(alignment: .leading) {
                        ReceiptPaperLine(wording: row.wrappedValue.originalText)
                        Button {
                            focusedField = nil
                            inspectedLineID = snapshot.id
                        } label: {
                            Group {
                                if typeSize.isAccessibilitySize {
                                    Text(pantryText("Original lines")).font(.subheadline.weight(.semibold))
                                } else {
                                    Label(pantryText("Original lines"), systemImage: "text.magnifyingglass")
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .foregroundStyle(Theme.action).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("scan.receipt.inspect.\(snapshot.id)")
                        let wordingLabel = captureText("Reviewed line wording")
                        WorkingField(wordingLabel) {
                            TextField(wordingLabel, text: row.reviewedText, prompt: Text(""), axis: .vertical)
                                .receiptInputChrome()
                                .focused($focusedField, equals: .receiptWording(snapshot.id))
                        }
                        let quantityLabel = captureText("Printed quantity (optional)")
                        WorkingField(quantityLabel) {
                            TextField(quantityLabel, text: row.quantityNote, prompt: Text(""))
                                .receiptInputChrome()
                                .focused($focusedField, equals: .receiptQuantity(snapshot.id))
                        }
                        if let proposal, proposal.acceptsFieldNotes, !edited.quantityNote.isEmpty, proposal.quantity == nil {
                            receiptFormatHint(captureText("Enter individual items as “2 units” or a measure such as “500 g”. Leave blank if you only know the number of packages."),
                                              identifier: "scan.receipt.printedQuantityHint")
                        }
                        let priceLabel = captureText("Printed amount (optional)")
                        WorkingField(priceLabel) {
                            TextField(priceLabel, text: row.priceNote, prompt: Text(""))
                                .receiptInputChrome()
                                .focused($focusedField, equals: .receiptPrice(snapshot.id))
                        }
                        if edited.priceNote.isEmpty {
                            ReceiptAmountHint(line: edited)
                        } else if let proposal, proposal.amount == nil,
                           proposal.acceptsFieldNotes || proposal.hasConflictingCurrency {
                            receiptFormatHint(captureText(proposal.hasConflictingCurrency
                                ? "The printed currencies conflict or are unsupported. Leave the line total blank."
                                : "Enter the printed line total, such as MXN 4.82 or USD 4.82. Leave blank if the currency is unclear."),
                                              identifier: "scan.receipt.printedAmountHint")
                        }
                        if let proposal, !proposal.acceptsFieldNotes,
                           edited.priceNote.isEmpty || !proposal.hasConflictingCurrency {
                            receiptFormatHint(captureText("Check the reviewed line wording. You can enter quantities and payments separately in receipt details."),
                                              identifier: "scan.receipt.printedLineHint")
                        }
                    }
                }
                Toggle(captureText("I checked the printed lines."), isOn: $model.confirmed)
                    .toggleStyle(LabeledRowToggleStyle())
                    .accessibilityFocused($printedCheckFocused)
                    .id("scan.receipt.printedCheck")
                if let storeIssue {
                    Button {
                        storeFocusRequest = UUID()
                        scroll.scrollTo("scan.receipt.store", anchor: .center)
                    } label: {
                        JournalActionLabel(storeIssue, systemImage: "arrow.up.circle")
                    }
                    .accessibilityIdentifier("scan.receipt.storeIssue")
                    .disabled(!canReview)
                }
                Button(captureText(model.confirmed ? "Review receipt details" : "Check printed lines to continue")) {
                    guard canReview, storeIssue == nil else { return }
                    if model.confirmed {
                        finishEvidence()
                    } else {
                        focusedField = nil
                        scroll.scrollTo("scan.receipt.printedCheck", anchor: .center)
                        Task { @MainActor in
                            await Task.yield()
                            if canReview, !model.confirmed, receiptLines != nil { printedCheckFocused = true }
                        }
                    }
                }
                    .buttonStyle(PrimaryAction())
                    .disabled(!canReview || receiptLines?.isEmpty != false || storeIssue != nil)
                    .accessibilityIdentifier("scan.receipt.review")
            }
        }
    }

    private func receiptFormatHint(_ wording: String, identifier: String) -> some View {
        Text(wording)
            .font(.subheadline).foregroundStyle(Theme.secondary)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(identifier)
    }

    private var recipeFields: some View {
        Section(captureText("Editable recipe review")) {
            Text(captureText("Review the title, servings and ingredients. Accepting this draft does not choose a dinner or add groceries."))
            TextField(captureText("Recipe title"), text: recipeField(\.title))
                .focused($focusedField, equals: .recipeTitle)
            TextField(captureText("Reviewed servings"), text: recipeField(\.servings)).keyboardType(.numbersAndPunctuation)
                .focused($focusedField, equals: .servings)
            TextField(captureText("Source URL, attribution only"), text: recipeField(\.sourceURL)).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($focusedField, equals: .sourceURL)
            Text(captureText("The source URL is saved as attribution. It is never fetched, and the recipe stays editable if the page disappears."))
            TextField(captureText("Recipe notes and instructions"), text: recipeField(\.notes), axis: .vertical)
                .focused($focusedField, equals: .instructions)
            Text(captureText("Ingredient wording, one per line"))
            TextEditor(text: recipeField(\.ingredientText)).frame(minHeight: 140).accessibilityLabel(captureText("Ingredient wording, one per line"))
                .focused($focusedField, equals: .ingredients)
            if recipe?.notes.isEmpty == false {
                Toggle(captureText("Use each instruction line as a cooking step"), isOn: Binding(
                    get: { recipe?.useInstructionLines ?? false }, set: { recipe?.useInstructionLines = $0 }
                ))
            }
            if let current = recipe, !current.instructionLines.isEmpty {
                NavigationLink(recordsText("Review ingredients and timers by step")) {
                    RecipeStepReviewView(steps: current.stepEdits.current(instructions: current.instructionLines, ingredients: current.ingredientLines),
                                         ingredients: current.ingredientLines) { index, step in
                        recipe?.stepEdits.apply(step, at: index, instructions: current.instructionLines, ingredients: current.ingredientLines)
                    }
                }
            }
            if let text = recipe?.unclassifiedText, !text.isEmpty {
                Text(captureText("Unclassified source wording — copy only what belongs in the recipe"))
                Text(text).textSelection(.enabled)
            }
            Toggle(captureText("I reviewed the recipe title, servings, source, notes and ingredient wording."), isOn: Binding(get: { recipe?.confirmed ?? false }, set: { recipe?.confirmed = $0 }))
            Button(captureText("Review ingredient quantities and exclusions")) {
                do {
                    ingredients = try StructuredCaptureParser.lines(recipe?.ingredientText ?? "", destination: captureText("This recipe"), explicitlyTreatAsItems: true)
                    guard !ingredients.isEmpty else { throw ScanFailure.needsReview }
                    reviewingIngredients = true; error = nil
                } catch { self.error = captureText("Review every ingredient or type a shorter list. No dinner has been saved.") }
            }.disabled(recipe?.confirmed != true || !canReview)
            Button(captureText("Back to source wording")) { recipe = nil; ingredients = [] }
        }
    }
    private func finishRecipe(_ lines: [CaptureImportLine]) {
        guard authorize(), let recipe else { return }
        do {
            let original = model.originalText.isEmpty ? model.text : model.originalText
            let source: RecipeSourceKind = model.source == .photoOCR && !model.originalText.isEmpty ? .photoOCR : model.source == .paste ? .pasted : .typed
            let template = try recipe.template(captureID: model.id, target: target, originalText: original, kind: source,
                hasImage: model.accepted != nil, reviewedIngredients: lines)
            model.confirmed = true
            let record = try model.reviewed(target: target, label: recipe.title, barcode: nil)
            onReviewed(.recipe(template, record)); dismiss()
        } catch { self.error = captureText("Check the title, positive servings, source URL and every ingredient. No dinner has been saved.") }
    }
    private func finishEvidence() {
        guard authorize() else { return }
        if kind == .receipt, receiptStoreIssue(label) != nil { return }
        do {
            guard (kind == .receipt && target.kind == .receiptEvidence) || ((kind == .packageReference || kind == .barcode) && target.kind == .packageReference) else { throw ScanFailure.stale }
            let barcode = reviewedBarcode
            if kind == .barcode, barcode == nil { throw ScanFailure.needsReview }
            let record = try model.reviewed(target: target, label: label, barcode: barcode, receiptLines: receiptLines ?? [])
            onReviewed(.evidence(record)); dismiss()
        } catch {
            self.error = kind == .receipt
                ? captureText("Check the store name and the printed lines, then try again.")
                : captureText("Check the source, choose or type a code when scanning, and confirm the manual match. Nothing has been saved.")
        }
    }
    private var trimmedManualCode: String { manualCode.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var reviewedBarcode: CapturedBarcode? {
        if !trimmedManualCode.isEmpty { return CapturedBarcode(symbology: "manual", value: trimmedManualCode) }
        return model.accepted?.barcodes.first { $0.id == barcodeID }
    }
    private func recipeField(_ path: WritableKeyPath<RecipeCaptureDraft, String>) -> Binding<String> {
        Binding(get: { recipe?[keyPath: path] ?? "" }, set: { recipe?[keyPath: path] = $0 })
    }
    private var receiptBinding: Binding<[ScanReceiptLine]> {
        Binding(get: { receiptLines ?? [] }, set: { value in
            guard receiptLines != nil else { return }; receiptLines = value
        })
    }
    @ViewBuilder private func sourceImage(_ data: Data) -> some View {
        if let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 280).accessibilityLabel(captureText("Selected source photo")) }
    }
    private func requestCamera() {
        guard localPhotoConsent, canReview else { return }; requestingCamera = true; let attempt = UUID(); permissionGeneration = attempt
        Task { @MainActor in
            defer { if permissionGeneration == attempt { requestingCamera = false } }
            do {
                try await cameraPermission.request(for: target)
                guard localPhotoConsent, permissionGeneration == attempt, authorize(), !model.closed else { return }
                showCamera = true
            }
            catch { guard permissionGeneration == attempt, !model.closed else { return }; model.inputFailed(error as? ScanFailure ?? .unavailable) }
        }
    }
    private func loadPhoto(_ item: PhotosPickerItem?) {
        photoTask?.cancel(); guard localPhotoConsent, let item, !model.closed else { return }; loadingPhoto = true
        photoTask = Task { @MainActor in
            defer {
                if photo == item {
                    loadingPhoto = false
                    // Let the shopper choose this asset again after reviewing or retrying it.
                    photo = nil
                }
            }
            do {
                guard let selected = try await item.loadTransferable(type: SelectedPhotoTransfer.self) else { throw ScanFailure.invalidImage }
                guard localPhotoConsent, !Task.isCancelled, photo == item, authorize(), !model.closed else { return }
                model.stage(try selected.data)
            } catch { if !Task.isCancelled, !model.closed { model.inputFailed(error as? ScanFailure ?? .invalidImage) } }
        }
    }
    private func resetDerived() { barcodeID = nil; manualCode = ""; receiptLines = nil; recipe = nil; ingredients = []; matchedProduct = false; model.confirmed = false }
    private func cancelReceiptReplacement() {
        model.cancelReceiptReplacement()
        replacingReceiptText = nil
        editingReceiptText = nil
    }
    private func close() {
        confirmingReceiptDiscard = false
        permissionGeneration = UUID(); showCamera = false; storeFocusRequest = nil
        photoTask?.cancel(); photoTask = nil; model.close(); corrections.invalidate(); resetDerived()
    }
    private func failureText(_ value: ScanFailure) -> String {
        switch value {
        case .permissionDenied: return captureText("Camera permission was not granted. Type, paste or choose a photo instead.")
        case .tooLarge: return captureText("Choose a photo under 12 MB and 30 megapixels, and keep the text under 20,000 bytes and 200 lines.")
        default: return captureText("This capture is unavailable. Your typed draft is still usable; nothing has been added automatically.")
        }
    }
}

/// Manual corrections and text pasted from the keyboard use a temporary buffer
/// once the current source contains photo evidence or reviewed lines.
private struct EditedReceiptText: View {
    let original: String
    let replacesPhoto: Bool
    let apply: (String) -> Bool
    @State private var wording: String
    @State private var unavailable = false
    @Environment(\.dismiss) private var dismiss

    init(_ original: String, replacesPhoto: Bool, apply: @escaping (String) -> Bool) {
        self.original = original
        self.replacesPhoto = replacesPhoto
        self.apply = apply
        _wording = State(initialValue: original)
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section(captureText("Receipt text")) {
                    TextEditor(text: $wording)
                        .frame(minHeight: 150)
                        .modifier(ReceiptStationery(enabled: true))
                        .accessibilityLabel(captureText("Receipt text"))
                        .accessibilityIdentifier("scan.receipt.replacementText")
                }
                Section {
                    Text(replacesPhoto
                         ? captureText("Replacing the text removes the source photo and previous line edits. Your store name will stay.")
                         : captureText("Replacing the text clears previous line edits. Your store name will stay."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                    if (try? ScanLimits.text(wording)) == nil {
                        Text(captureText("Shorten the text or type the source again, then review."))
                    } else if unavailable {
                        Text(captureText("Close this editor and check the current receipt before trying again."))
                    }
                }
            }
            .navigationTitle(captureText("Edit source text"))
            .navigationBarTitleDisplayMode(.inline)
            .privacySensitive()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(captureText("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(captureText("Replace text")) { unavailable = !apply(wording) }
                        .disabled(wording == original || wording.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  (try? ScanLimits.text(wording)) == nil)
                        .accessibilityIdentifier("scan.receipt.applyEditedSource")
                }
            }
        }
    }
}

func receiptStoreIssue(_ value: String) -> String? {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty { return captureText("Enter store or receipt name") }
    if name.utf8.count > 256 || name.contains("\0") { return captureText("Shorten the store or receipt name") }
    return nil
}

extension View {
    func receiptInputChrome() -> some View {
        padding(.horizontal, 10)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.controlEdge)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

/// The system picker grants access to the single chosen image. No library scan is needed.
private struct ReceiptPhotoLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var typeSize

    func makeBody(configuration: Configuration) -> some View {
        if typeSize.isAccessibilitySize {
            configuration.title.lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}

struct ReceiptPhotoShortcuts: View {
    enum Start: String, Identifiable { case camera, screenshot, sections; var id: Self { self } }
    let target: CaptureTarget
    let authorize: @MainActor () -> Bool
    let reviewsPrivateReceipt: Bool
    let reviewed: (SourceMediaRecord, ExtractedReceiptDocument.PrintedPaidTotal?) -> Void
    @State private var pickingScreenshot = false
    @State private var screenshot: PhotosPickerItem?
    @State private var start: Start?
    @State private var result: SourceMediaRecord?
    @State private var printedTotal: ExtractedReceiptDocument.PrintedPaidTotal?

    init(target: CaptureTarget, authorize: @escaping @MainActor () -> Bool, reviewsPrivateReceipt: Bool = false,
         reviewed: @escaping (SourceMediaRecord, ExtractedReceiptDocument.PrintedPaidTotal?) -> Void) {
        self.target = target
        self.authorize = authorize
        self.reviewsPrivateReceipt = reviewsPrivateReceipt
        self.reviewed = reviewed
    }

    init(target: CaptureTarget, authorize: @escaping @MainActor () -> Bool, reviewsPrivateReceipt: Bool = false,
         reviewed: @escaping (SourceMediaRecord) -> Void) {
        self.init(target: target, authorize: authorize, reviewsPrivateReceipt: reviewsPrivateReceipt) { source, _ in reviewed(source) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if CameraCapturePermission.canOfferCapture {
                photoButton(camera: true, primary: true)
                photoButton(camera: false, primary: false)
            } else {
                photoButton(camera: false, primary: true)
                photoButton(camera: true, primary: false)
            }
            Button { start = .sections } label: {
                JournalActionLabel(captureText("Scan a long receipt in sections"), systemImage: "rectangle.stack")
            }.accessibilityIdentifier("receipt.sections")
            Text(captureText("Only the photo you take or choose is read on this iPhone. Choosing an iCloud photo may download it through Apple."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
        .labelStyle(ReceiptPhotoLabelStyle())
        .buttonStyle(.borderless)
        .disabled(!authorize())
        .photosPicker(isPresented: $pickingScreenshot, selection: $screenshot, matching: .images, preferredItemEncoding: .current)
        .onChange(of: screenshot) { _, _ in openPickedScreenshot() }
        .onChange(of: pickingScreenshot) { _, _ in openPickedScreenshot() }
        .sheet(item: $start, onDismiss: {
            if let result, authorize(), result.target == target { reviewed(result, printedTotal) }
            result = nil; printedTotal = nil; screenshot = nil
        }) { choice in
            NavigationStack {
                ReceiptSectionCapture(start: choice, target: target, authorize: authorize, reviewsPrivateReceipt: reviewsPrivateReceipt, initialPhoto: screenshot) { source, paidTotal in
                    guard authorize(), source.target == target else { return }
                    // The document review dismisses this sheet after handing back its source.
                    result = source
                    printedTotal = paidTotal
                }
            }
        }
    }
    private func openPickedScreenshot() {
        guard !pickingScreenshot, screenshot != nil, start == nil, authorize() else { return }
        start = .screenshot
    }

    @ViewBuilder private func photoButton(camera: Bool, primary: Bool) -> some View {
        let title = captureText(camera ? "Take a photo" : "Choose photo or screenshot")
        let icon = camera ? "camera" : "photo"
        let id = camera ? "receipt.takePhoto" : "receipt.chooseScreenshot"
        let open = {
            if camera { start = .camera } else { pickingScreenshot = true }
        }
        if primary {
            Button(action: open) { Label(title, systemImage: icon) }
                .buttonStyle(PrimaryAction()).accessibilityIdentifier(id)
        } else {
            Button(action: open) { JournalActionLabel(title, systemImage: icon) }
                .accessibilityIdentifier(id)
        }
    }

}

private struct ReceiptSectionCapture: View {
    let start: ReceiptPhotoShortcuts.Start
    let target: CaptureTarget
    let authorize: @MainActor () -> Bool
    var reviewsPrivateReceipt = false
    var initialPhoto: PhotosPickerItem?
    let reviewed: (SourceMediaRecord, ExtractedReceiptDocument.PrintedPaidTotal?) -> Void
    var cameraPermission = SourceCameraPermission()
    @State private var didStart = false
    @State private var draft = ReceiptSectionDraft()
    @State private var review: ExtractedReceiptDocument?
    @State private var omitted = Set<ExtractedReceiptDocument.Selection>()
    @State private var index = 0
    @State private var picker = false
    @State private var item: PhotosPickerItem?
    @State private var camera = false
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var error: String?
    @State private var cameraNeedsAlternative = false
    @State private var typing = false
    @State private var typedSource: SourceMediaRecord?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene

    var body: some View {
        captureContent
            .privacySensitive()
            .photosPicker(isPresented: $picker, selection: $item, matching: .images, preferredItemEncoding: .current)
            .onChange(of: item) { _, selected in
                guard let selected else { return }
                read { guard let photo = try await selected.loadTransferable(type: ReceiptPhotoSelection.self) else { throw ReceiptDocumentFailure.unavailable }; return try photo.bytes }
            }
            .fullScreenCover(isPresented: $camera) {
                CameraCaptureView(authorize: authorize, previousReceiptEdge: previousEdge) { result in
                    camera = false
                    switch result {
                    case .success(let data): read { ReceiptDocumentBytes(data: data, kind: .image) }
                    case .failure: showCameraRecovery()
                    case nil: break
                    }
                }.ignoresSafeArea()
            }
            .sheet(isPresented: $typing, onDismiss: finishTypedSource) {
                NavigationStack {
                    ScanReviewView(kind: .receipt, target: target, focusReceiptText: true, authorize: authorize) { result in
                        if case .evidence(let source) = result, authorize(), source.target == target { typedSource = source }
                    }
                }
            }
            .onChange(of: scene) { _, phase in if phase == .background { clear(); dismiss() } }
            .onDisappear { if !camera && !picker && !typing { clear() } }
            .task {
                if !didStart, authorize() {
                    didStart = true
                    if start == .camera { openCamera(at: 0) }
                    else if start == .screenshot, let initialPhoto { item = initialPhoto }
                }
                while !Task.isCancelled {
                    guard authorize() || cameraPermission.retains(target) else { clear(); dismiss(); return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
    }

    private var captureContent: some View {
        VStack(spacing: 0) {
            if let review {
                PantryReceiptDocuments(target: target, authorize: authorize, reviewsPrivateReceipt: reviewsPrivateReceipt, initialDocument: review,
                    sectionPreviews: draft.sections.map(\.preview), omittedLines: omitted,
                    backToSections: start == .sections ? { self.review = nil; self.omitted = [] } : nil,
                    changePhoto: start == .sections ? nil : replacementControls) { source, _, total in
                    if authorize() { reviewed(source, total) }
                }
                .id(review.digest)
            } else {
                captureForm
            }
        }
    }

    private var replacementControls: PantryReceiptDocuments.PhotoChange {
        .init(busy: job != nil, status: error, retake: { openCamera(at: 0) }, choose: {
            guard authorize(), job == nil else { return }
            index = 0
            picker = true
        })
    }

    private var captureForm: some View {
        WorkingForm {
            nextPhotoControls
            if !draft.sections.isEmpty {
                if start == .sections { captureCoverage }
                Button { beginReview() } label: {
                    JournalActionLabel(captureText("Review receipt lines"), systemImage: "checklist")
                }.disabled(draft.hasUnresolvedOverlap).accessibilityIdentifier("receipt.sections.review")
            }
            if start == .sections {
                Text(captureText("Capture from top to bottom. Include the last printed line again at the top of the next photo. Up to six sections, 10 MB per photo and 30 MB total."))
                ForEach(draft.sections.indices, id: \.self) { position in
                    photoSection(at: position)
                }
            }
            Text(captureText("Only the photo you take or choose is read on this iPhone. Choosing an iCloud photo may download it through Apple."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            if let error {
                Text(error)
                    .foregroundStyle(Theme.warning).accessibilityIdentifier("receipt.sections.error")
                if cameraNeedsAlternative {
                    Button(captureText("Choose photo or screenshot")) { picker = true }
                        .buttonStyle(PrimaryAction()).accessibilityIdentifier("receipt.cameraRecovery.photo")
                }
                Button { typing = true } label: {
                    JournalActionLabel(captureText("Type receipt lines"), systemImage: "text.cursor")
                }
                .accessibilityIdentifier("receipt.cameraRecovery.type")
            }
            if job != nil { ProgressView(captureText("Preparing source for review…")) }
        }
        .disabled(job != nil || !authorize())
        .navigationTitle(captureText(start == .sections ? "Scan receipt sections" : "Receipt photo"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(captureText("Cancel")) { clear(); dismiss() } } }
    }

    private var captureCoverage: some View {
        let pages = draft.sections.map(\.page)
        let document = ExtractedReceiptDocument(digest: Data(), pages: pages)
        return Section(captureText("Before putting the receipt away")) {
            coverageRow(captureText("Store wording"), found: document.possiblePrintedStore != nil)
            coverageRow(captureText("Purchase date wording"), found: document.purchaseDateEvidence(at: Date()) != nil)
            coverageRow(captureText("Final total wording"), found: document.showsPossibleFinalTotal)
            Text(captureText("Add a section or retake one if the print is missing. You can review with unknowns. Only you confirm payment."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }
        .accessibilityIdentifier("receipt.sections.coverage")
    }

    private func coverageRow(_ title: String, found: Bool) -> some View {
        LabeledContent(title, value: captureText(found ? "Possible match" : "Not identified"))
    }

    private func photoSection(at position: Int) -> some View {
        let section = draft.sections[position]
        return Section(captureText("Section") + " " + String(position + 1)) {
            if let preview = section.preview, let image = UIImage(data: preview) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 160)
                    .accessibilityLabel(captureText("Selected source photo"))
            }
            Text(section.page.lines.suffix(3).map(\.text).joined(separator: "\n")).textSelection(.enabled)
            Button(captureText("Retake this section")) { openCamera(at: position) }
            Button(captureText("Replace with a selected photo")) { index = position; picker = true }
            overlapPicker(at: position, section: section)
        }
    }

    @ViewBuilder private func overlapPicker(at position: Int, section: ReceiptSectionDraft.Section) -> some View {
        let overlaps = draft.likelyOverlaps(at: position)
        if !overlaps.isEmpty {
            Text(captureText("These lines may repeat the previous photo. Keep both if they were separate printed purchases."))
            Picker(captureText("Lines repeated from the previous section"), selection: Binding(
                get: { draft.omittedPrefixes[position] ?? -1 },
                set: { draft.resolve(at: position, omitting: $0) })) {
                Text(captureText("Choose explicitly")).tag(-1)
                Text(captureText("Keep all printed lines")).tag(0)
                ForEach(overlaps, id: \.self) { count in
                    Text(captureText("Omit repeated lines") + " (" + String(count) + "): " +
                         String(section.page.lines[count - 1].text.prefix(70))).tag(count)
                }
            }
        }
    }

    @ViewBuilder private var nextPhotoControls: some View {
        if draft.sections.count < ReceiptSectionDraft.maximumSections {
            if start == .sections {
                Button(captureText("Photograph next section")) { openCamera(at: draft.sections.count) }
                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("receipt.sections.camera")
                if !cameraNeedsAlternative {
                    Button { index = draft.sections.count; picker = true } label: {
                        JournalActionLabel(captureText("Choose next section from Photos"), systemImage: "photo")
                    }.accessibilityIdentifier("receipt.openSelectedPhoto")
                }
            } else if start == .camera {
                Button(captureText("Take a photo")) { openCamera(at: draft.sections.count) }
            } else if !cameraNeedsAlternative {
                Button(captureText("Choose photo or screenshot")) { index = draft.sections.count; picker = true }
                    .accessibilityIdentifier("receipt.openSelectedPhoto")
            }
        }
    }

    private var previousEdge: CameraCaptureView.PreviousReceiptEdge? {
        guard start == .sections, index > 0, draft.sections.indices.contains(index - 1) else { return nil }
        let previous = draft.sections[index - 1]
        return .init(image: previous.preview, wording: previous.page.lines.last?.text ?? "")
    }

    private func openCamera(at position: Int) {
        guard authorize(), job == nil else { return }
        index = position
        let token = generation
        job = Task { @MainActor in
            defer { if token == generation { job = nil } }
            do {
                try await cameraPermission.request(for: target)
                guard !Task.isCancelled, token == generation, authorize() else { return }
                error = nil
                cameraNeedsAlternative = false
                camera = true
            } catch { if !Task.isCancelled, token == generation { showCameraRecovery() } }
        }
    }

    private func read(_ load: @escaping () async throws -> ReceiptDocumentBytes) {
        guard job == nil, authorize() else { return }
        let token = generation, position = index
        job = Task { @MainActor in
            defer { if token == generation { job = nil; item = nil } }
            do {
                let bytes = try await load()
                guard !Task.isCancelled, token == generation, authorize() else { return }
                let document = try await ReceiptDocumentReader().extract(bytes)
                guard !Task.isCancelled, token == generation, authorize() else { return }
                try draft.put(document, bytes: bytes.data.count, preview: ReceiptSectionDraft.preview(bytes.data), at: position)
                error = nil
                cameraNeedsAlternative = false
                if start != .sections { beginReview() }
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                self.error = (error as? ReceiptDocumentFailure) == .duplicateSection
                    ? captureText("This photo is already in the receipt. Choose a different section or retake the original one.")
                    : captureText("No section was changed. Choose a readable photo under 10 MB and 25 megapixels, or type the lines.")
            }
        }
    }

    private func beginReview() {
        guard authorize(), let prepared = try? draft.review() else { return }
        omitted = prepared.omitted
        review = prepared.document
    }
    private func showCameraRecovery() {
        error = captureText("The camera is unavailable. Choose a photo or type the lines instead.")
        cameraNeedsAlternative = true
    }
    private func finishTypedSource() {
        guard authorize(), let typedSource, typedSource.target == target else { return }
        self.typedSource = nil
        reviewed(typedSource, nil)
        dismiss()
    }
    private func clear() {
        generation = UUID(); job?.cancel(); job = nil
        draft = ReceiptSectionDraft(); item = nil; omitted = []; review = nil; error = nil; camera = false
        cameraNeedsAlternative = false; typing = false; typedSource = nil
    }
}

/// Keep the system editor and caret, including its full width at accessibility sizes.
private struct ReceiptStationery: ViewModifier {
    let enabled: Bool
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if enabled {
            if size.isAccessibilitySize {
                content.overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.controlEdge)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            } else {
                content
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 12)
                    .background(DinnerTint.honey.opacity(0.72), in: ReceiptPaperEdge())
                    .overlay {
                        ReceiptPaperEdge().stroke(Theme.controlEdge, lineWidth: 1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
            }
        } else {
            content
        }
    }
}

/// Report only a clear reading in the original currency. The shopper still decides what was paid.
private struct ReceiptAmountHint: View {
    let line: ScanReceiptLine

    var body: some View {
        let evidence = ReceiptPrintedEvidence(line, knownStorage: [:])
        Group {
            if evidence.kind == .item, line.uncertainOCR != true, evidence.acceptsFieldNotes,
               evidence.name != nil, evidence.currencyEvidence.currency != nil,
               evidence.amount != nil, let wording = evidence.priceWording {
                Text(verbatim: String(format: captureText("Found %@ on this line. Leave the field blank if that’s correct."), wording))
                    .accessibilityIdentifier("scan.receipt.printedAmountReading")
            } else {
                Text(captureText("Use the printed currency, for example USD 2.40. Leave blank if unsure."))
                    .accessibilityIdentifier("scan.receipt.printedAmountExample")
            }
        }
        .font(.subheadline).foregroundStyle(Theme.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
