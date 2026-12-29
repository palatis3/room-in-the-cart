import SwiftUI
import CoreDomain
import DeviceSurfaces
import LocalStore

struct InvalidImportAmount: Codable, Equatable {
    let text: String
    let unit: UnitOfMeasure?
    var packageKind: GroceryPackageCount.Kind? = nil

    var selection: GroceryEntryUnit { packageKind.map(GroceryEntryUnit.package) ?? .measure(unit ?? .count) }
}

private enum LedgerImportField: Hashable {
    case original, name(UUID), amount(UUID)
}

struct LedgerImportView: View {
    @Environment(\.directListDictation) private var directDictation
    @State private var openedDirectDictation = false
    @Environment(\.reviewedQuickGroceryDraft) private var quickDraft
    @ObservedObject var model: LedgerModel
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    let shopID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.guardianChildCoordinator) private var child
    @State private var reminderPicker: LedgerReminderPresentation?
    @State private var reminderDestination: UUID?
    @State private var original = ""
    @State private var editingOriginal = false
    @State private var sourceRepair: FirstListSourceRepair?
    @State private var appendingRows = false
    @State private var originalExpanded = false
    @State private var skippedRowToShow: UUID?
    @State private var showingReviewTotals = false
    @State private var reviewJump: UUID?
    @State private var softwareKeyboardVisible = false
    @State private var reviewAfterKeyboard: UUID?
    private struct EntryScope: Equatable {
        let actor: CapturePrivateIdentity
        let workspaceID: UUID
        let shopID: UUID
    }
    @State private var openedScope: EntryScope?
    @State private var inputLimit: ImportTextLimit?
    @State private var pastedBlankText = false
    @State private var preview: StagedListImport?
    @State private var choices: [UUID: ImportResolution] = [:]
    @State private var invalidAmounts: [UUID: InvalidImportAmount] = [:]
    @State private var explicitSeparate: Set<UUID> = []
    @State private var matchesAreCurrent = true
    @State private var source: ImportSource = .typed
    @State private var importID = UUID()
    @State private var captured: ReviewedCapture?
    @State private var captureBinding: LedgerCaptureBinding?
    @State private var capturePresentation: LedgerCapturePresentation?
    @ScaledMetric(relativeTo: .body) private var importEditorHeight: CGFloat = 180
    @FocusState private var inputFocus: LedgerImportField?
    private enum Focus: Hashable { case preview, status, inputLimit }
    @AccessibilityFocusState private var focus: Focus?
    let firstDraft: FirstListEditor?
    let onSaved: ((UUID) -> Void)?
    let authorizeEntry: @MainActor () -> Bool
    private let prefill: String
    private var singleGroceryReview: Bool {
        quickDraft != nil && !directDictation && !prefill.isEmpty && !original.isEmpty
            && !original.contains(where: \.isNewline) && incomingWording == nil
    }
    private let opensListAfterSave: Bool
    private let pantryFoodPrefill: Bool
    private let pantrySuggestedAmount: Quantity?
    private let pantryProductLink: UUID?
    @State private var incomingWording: String?
    @State private var appendError: String?
    init(model: LedgerModel, shopID: UUID, firstDraft: FirstListEditor? = nil, prefill: String = "", opensListAfterSave: Bool = false, initialPreview: StagedListImport? = nil, pantryFoodPrefill: Bool = false, pantrySuggestedAmount: Quantity? = nil, pantryProductLink: UUID? = nil, authorizeEntry: @escaping @MainActor () -> Bool = { true }, onSaved: ((UUID) -> Void)? = nil) {
        self.model = model; self.shopID = shopID; self.firstDraft = firstDraft; self.onSaved = onSaved
        self.authorizeEntry = authorizeEntry
        self.prefill = prefill
        self.opensListAfterSave = opensListAfterSave
        self.pantryFoodPrefill = pantryFoodPrefill
        self.pantrySuggestedAmount = pantrySuggestedAmount
        self.pantryProductLink = pantryProductLink
        _original = State(initialValue: prefill)
        if firstDraft == nil, let initialPreview, initialPreview.shopID == shopID,
           initialPreview.originalText == prefill {
            _preview = State(initialValue: initialPreview)
            _importID = State(initialValue: initialPreview.id)
            let starting = LedgerImportReview.manualChoices(initialPreview)
            _choices = State(initialValue: starting.choices)
            _sourceRepair = State(initialValue: starting.repair)
        }
        if let firstDraft { _importID = State(initialValue: firstDraft.content.importID) }
        if let content = firstDraft?.content, firstDraft?.version != nil {
            _original = State(initialValue: content.original); _source = State(initialValue: content.source)
            let alreadyInDraft = pantryFoodPrefill && PantryRestockReview.draftIncludes(food: prefill, text: content.original, preview: content.preview, choices: content.choices)
            _incomingWording = State(initialValue: prefill.isEmpty || alreadyInDraft ? nil : prefill)
            _importID = State(initialValue: content.importID); _preview = State(initialValue: content.preview)
            _editingOriginal = State(initialValue: content.editingOriginal == true)
            _sourceRepair = State(initialValue: content.sourceRepair)
            _choices = State(initialValue: content.choices); _invalidAmounts = State(initialValue: content.invalidAmounts)
            _explicitSeparate = State(initialValue: content.explicitSeparate); _matchesAreCurrent = State(initialValue: content.matchesAreCurrent)
        }
    }
    private var firstContents: FirstListContents {
        .init(shopID: shopID, importID: importID, original: original, source: source,
              preview: preview, choices: choices, invalidAmounts: invalidAmounts, explicitSeparate: explicitSeparate,
              matchesAreCurrent: matchesAreCurrent, editingOriginal: editingOriginal ? true : nil, sourceRepair: sourceRepair)
    }
    /// The first-list editor owns one provisional pickup until its byte-bound draft is committed.
    private var reviewWorkspace: LedgerWorkspace? {
        guard let firstDraft else {
            var workspace = model.workspace
            if pantryFoodPrefill { workspace.shops.removeAll { $0.id != shopID } }
            return workspace
        }
        guard firstDraft.authorize(), firstDraft.content.shopID == shopID else { return nil }
        let proposed = ShoppingLedger(id: shopID, title: ledgerText("Shopping list"))
        return LedgerWorkspace(shops: [proposed], selectedShopID: shopID)
    }
    private var currentShop: ShoppingLedger? { reviewWorkspace?.shops.first { $0.id == shopID } }
    private var shop: ShoppingLedger? {
        reviewWorkspace?.shops.first { $0.id == (preview?.shopID ?? reminderDestination ?? shopID) }
    }

    private var displayedPreview: StagedListImport? { editingOriginal ? nil : preview }

    private func isManualReview(_ preview: StagedListImport) -> Bool {
        (preview.source == .typed || preview.source == .paste) && captureBinding == nil && !pantryFoodPrefill
    }

    private var currentScope: EntryScope? {
        guard UIApplication.shared.isProtectedDataAvailable, !model.hasPendingLedgerDeletion,
              child?.presented != true, household.projection?.grantId == nil,
              let actor = CapturePrivateIdentity.current(access: access, household: household),
              let workspaceID = model.sourceWorkspaceID,
              firstDraft != nil || pantryFoodPrefill || model.shop?.id == shopID else { return nil }
        return EntryScope(actor: actor, workspaceID: workspaceID, shopID: shopID)
    }

    var body: some View {
        Group {
            if let openedScope, openedScope == currentScope {
                reviewContent
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                        softwareKeyboardVisible = true
                    }
                    .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                        softwareKeyboardVisible = false
                        let request = reviewAfterKeyboard
                        reviewAfterKeyboard = nil
                        if request == importID, inputFocus == nil { reviewList() }
                    }
                    .onDisappear {
                        reviewAfterKeyboard = nil
                        softwareKeyboardVisible = false
                    }
            } else if openedScope == nil, let initial = currentScope {
                ProgressView().onAppear { openedScope = initial }
            } else {
                ContentUnavailableView(ledgerText("Draft unavailable"), systemImage: "lock",
                    description: Text(ledgerText("Reopen the private shopping list to check the current workspace.")))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Close")) { dismiss() } } }
            }
        }
    }

    private var reviewContent: some View {
        let contents = firstContents
        let review = displayedPreview.map {
            LedgerImportReview(shop: shop, preview: $0, choices: shop.map { contents.currentChoices(in: $0) } ?? choices)
        }
        return ScrollViewReader { scroll in
            let form = WorkingForm {
                if let incomingWording {
                    Section(SurfaceCopy.text("Shortcut item")) {
                        Text(verbatim: incomingWording)
                        Button(SurfaceCopy.text("Append to saved draft")) {
                            appendToDraft(incomingWording)
                        }.disabled(editingOriginal || model.saving || model.hasPendingSave)
                        if let appendError { Text(appendError).foregroundStyle(Theme.warning) }
                    }
                }
                if let firstDraft, let preview = displayedPreview, !isManualReview(preview) {
                    FirstListDraftStatus(editor: firstDraft, contents: firstContents, blocked: model.saving || model.hasPendingSave)
                }
                if showingImportStatus {
                    Section { importSaveStatus }
                        .id("ledgerImportSaveStatus")
                }
                if let preview = displayedPreview, let review {
                    if !review.similarEarlierLines.isEmpty,
                       let index = preview.lines.firstIndex(where: { review.similarEarlierLines[$0.id] != nil }) {
                        Section {
                            Button {
                                inputFocus = nil
                                scroll.scrollTo(preview.lines[index].id, anchor: .top)
                            } label: {
                                ShopActionLabel(ledgerFormat("Review possible repeat on line %lld", Int64(index + 1)),
                                                systemImage: "text.magnifyingglass")
                            }
                            .accessibilityIdentifier("ledgerReviewRepeat")
                        }
                    }
                    let repairBesideRow = isManualReview(preview) && LedgerImportReview.offersSourceRepair(preview)
                    if !isManualReview(preview) { originalSection(preview) }
                    let summary = review.selectionTotals(for: preview, destination: shop?.title ?? "").summary
                    Section {
                        ForEach(Array(preview.lines.enumerated()), id: \.element.id) { index, row in
                            LedgerImportRowView(number: index + 1,
                                compact: preview.lines.count > 1 && isManualReview(preview) && row.capture == nil,
                                summary: summary, similarLine: review.similarEarlierLines[row.id].map {
                                ledgerFormat("Similar to line %lld: %@", Int64($0 + 1), preview.lines[$0].originalText)
                            }, line: rowBinding(row, at: index, previewID: preview.id),
                                                allowsPackages: row.reviewedPackages != nil || (!pantryFoodPrefill
                                                    && (preview.source == .typed || preview.source == .paste)
                                                    && row.pantryProductLink == nil && row.originalPack == nil && row.capture == nil),
                                                inputFocus: $inputFocus, invalidAmount: Binding(get: { invalidAmounts[row.id] },
                                                    set: { invalidAmounts[row.id] = $0 }),
                                                matches: review.matches[row.id] ?? [],
                                                editOriginal: repairBesideRow ? { editingOriginal = true } : nil,
                                                explicitlySeparate: explicitSeparate.contains(row.id),
                                                restoreChoice: { setChoice($0, for: row, previewID: preview.id, explicitlySeparate: $1) },
                                                choice: Binding(get: { review.choices[row.id] },
                                                                set: { setChoice($0, for: row, previewID: preview.id) }),
                                                onEdited: { refreshMatches() })
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(ledgerText("Review every line"))
                                .marketJournalTitle(.headline)
                                .accessibilityIdentifier("ledgerImportReviewHeading")
                                .accessibilityFocused($focus, equals: .preview)
                            if preview.lines.count == 1, isManualReview(preview), let shop {
                                destinationLabel(shop.title)
                            }
                        }
                        .textCase(nil)
                    } footer: {
                        if !review.matches.isEmpty {
                            Text(ledgerText("Merge confirms the same need. Add amount keeps an additional contribution. Unresolved amounts remain visibly unknown."))
                        }
                    }.disabled(model.saving || model.hasPendingSave)
                    if isManualReview(preview), let shop {
                        groupInclusion(contents.groupOffer(in: shop), previewID: preview.id, destination: shop.title)
                    }
                    // A single unmodified source is already visible beside the editable values.
                    // Keep the full source when whitespace, earlier wording or other lines differ.
                    if isManualReview(preview), !repairBesideRow,
                       preview.lines.count != 1 || preview.lines.first?.originalText != (sourceRepair?.originalText ?? original) {
                        originalSection(preview)
                    }
                    if let firstDraft, isManualReview(preview) {
                        FirstListDraftStatus(editor: firstDraft, contents: firstContents, blocked: model.saving || model.hasPendingSave)
                    }
                    if !repairBesideRow {
                        Section {
                            if captured != nil {
                                Button(captureText("Edit captured fields")) { beginCapture() }
                                    .disabled(model.saving || model.hasPendingSave || liveCaptureBinding != captureBinding)
                            } else {
                                EditOriginalGroceryButton {
                                    if isManualReview(preview) {
                                        editingOriginal = true
                                    } else {
                                        self.preview = nil; choices = [:]; sourceRepair = nil; importID = UUID()
                                    }
                                }
                                    .disabled(model.saving || model.hasPendingSave)
                            }
                        }
                    }
                } else {
                    sourceEditor
                    if let firstDraft {
                        FirstListDraftStatus(editor: firstDraft, contents: firstContents, blocked: model.saving || model.hasPendingSave)
                    }
                    Section {
                        if !pantryFoodPrefill, let binding = reminderCopyBinding {
                            if firstDraft == nil {
                                NavigationLink {
                                    ShoppingCSVImportView(model: model, shopID: shopID)
                                        .environment(\.shoppingListAuthorization, {
                                            scenePhase == .active && UIApplication.shared.applicationState == .active
                                                && reminderCopyBinding == binding
                                        })
                                } label: {
                                    ShopActionLabel(ledgerText("Import shopping CSV"), detail: ledgerText("Choose rows from a spreadsheet."), systemImage: "tablecells")
                                }
                                .accessibilityLabel(ledgerText("Import shopping CSV"))
                                .accessibilityIdentifier("ledger.addSeveralCSV")
                            }
                            Button {
                                inputFocus = nil
                                reminderPicker = LedgerReminderPresentation(binding: binding)
                            } label: {
                                ShopActionLabel(applePlanningText("Copy from Reminders"), systemImage: "list.bullet.circle")
                            }
                            .accessibilityLabel(applePlanningText("Copy from Reminders"))
                            .accessibilityIdentifier("ledger.remindersCopy")
                        }
                        Button { beginCapture() } label: {
                            ShopActionLabel(ledgerText("Add by photo or voice"), systemImage: "camera")
                        }
                        .accessibilityLabel(ledgerText("Add by photo or voice"))
                        .disabled(model.saving || model.hasPendingSave || liveCaptureBinding == nil)
                        .accessibilityIdentifier("ledger.capture")
                    } footer: {
                        Text(captureText("Capture is for this private list. Guest changes use the dinner preview."))
                    }.disabled(model.saving || model.hasPendingSave)
                }
                if firstDraft == nil && !showingImportStatus && !(displayedPreview != nil && model.saving) {
                    Section { importSaveStatus }
                }
            }
            // Never inherit the keyboard's scroll offset from the source editor.
            // Keep the review in place while its choices and amounts change.
            .id(displayedPreview?.id)
            .accessibilityIdentifier("ledgerImportForm")
            .scrollDismissesKeyboard(.interactively)
            .shoppingSaveProgress(displayedPreview != nil && model.saving && model.error == nil)

            VStack(spacing: 0) {
                if displayedPreview == nil {
                    reviewListButton
                        .padding(.horizontal, 16).padding(.vertical, 8)
                    if let inputLimit {
                        Text(ledgerImportLimitMessage(inputLimit))
                            .font(.subheadline).foregroundStyle(Theme.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16).padding(.bottom, 8)
                            .accessibilityFocused($focus, equals: .inputLimit)
                            .accessibilityIdentifier("ledgerImportSizeError")
                            .onAppear { focus = .inputLimit }
                    }
                }
                form
            }
                .background(Theme.canvas)
                .navigationTitle(singleGroceryReview ? quickGroceryText("Review grocery") : ledgerText("Add groceries"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Theme.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let preview = displayedPreview, let review, inputFocus == nil {
                        Group {
                            if preview.lines.count > 1, let shop {
                                let totals = review.selectionTotals(for: preview, destination: shop.title)
                                if typeSize.isAccessibilitySize {
                                    compactConfirmation(preview, review: review, totals: totals)
                                } else {
                                    VStack(spacing: 4) {
                                        HStack {
                                            selectionSummary(totals.summary, label: totals.summary)
                                            if let index = nextReviewLine(in: preview, review: review) {
                                                Button(ledgerFormat("Review line %lld", Int64(index + 1))) {
                                                    scroll.scrollTo(preview.lines[index].id, anchor: .top)
                                                }
                                                .frame(minHeight: 44)
                                                .accessibilityIdentifier("ledgerNextReviewLine")
                                            }
                                        }
                                        importConfirmation(preview, review: review)
                                    }
                                }
                            } else {
                                importConfirmation(preview, review: review)
                            }
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .background(.bar)
                        .overlay(alignment: .top) { Divider().accessibilityHidden(true) }
                    }
                }
                .keyboardDoneAction(visible: showsSourceKeyboardAction, title: ledgerText("Done"), identifier: "ledgerImport.keyboardDone") { inputFocus = nil }
                .onChange(of: inputFocus) { _, field in
                    if let field { scroll.scrollTo(field, anchor: .center) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    if let field = inputFocus { scroll.scrollTo(field, anchor: .center) }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ledgerText(firstDraft == nil ? "Cancel" : "Close")) {
                            if let firstDraft {
                                Task { if await firstDraft.closeSavingEdits(firstContents, prefill: prefill) { dismiss() } }
                            } else { dismiss() }
                        }.disabled(model.saving)
                    }
                    if let preview = displayedPreview, isManualReview(preview), inputFocus == nil {
                        ToolbarItem(placement: .primaryAction) {
                            Button { appendingRows = true } label: {
                                Label(ledgerText("Append groceries"), systemImage: "text.badge.plus")
                            }
                            .disabled(model.saving || model.hasPendingSave || shop?.revision != preview.baseRevision)
                            .accessibilityIdentifier("ledgerImportAppend")
                        }
                    }
                    if let field = inputFocus, field != .original {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(ledgerText("Done")) { inputFocus = nil }
                        }
                    }
                }
                .interactiveDismissDisabled(model.saving || firstDraft != nil)
                .sheet(isPresented: $showingReviewTotals, onDismiss: {
                    if let id = reviewJump { scroll.scrollTo(id, anchor: .top); reviewJump = nil }
                }) {
                    if let preview = displayedPreview, let review, let shop, authorizeEntry() {
                        NavigationStack {
                            WorkingForm {
                                Text(verbatim: review.selectionTotals(for: preview, destination: shop.title).summary)
                                    .font(.headline)
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .shopPaper()
                                    .listRowInsets(EdgeInsets())
                                if let index = nextReviewLine(in: preview, review: review) {
                                    Button(ledgerFormat("Review line %lld", Int64(index + 1))) {
                                        reviewJump = preview.lines[index].id
                                        showingReviewTotals = false
                                    }
                                }
                                selectionGroup(ledgerText("Included"), rows: preview.lines.filter {
                                    review.choices[$0.id] != nil && review.choices[$0.id] != .skip
                                })
                                selectionGroup(ledgerText("Skipped"), rows: preview.lines.filter { review.choices[$0.id] == .skip })
                                selectionGroup(ledgerText("Not yet included"), rows: preview.lines.filter { review.choices[$0.id] == nil })
                            }
                            .navigationTitle(ledgerText("Preview selected list")).navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button(ledgerText("Back to review")) { showingReviewTotals = false }
                                }
                            }
                        }
                    }
                }
                .sheet(isPresented: $appendingRows) {
                    if let preview = displayedPreview, let shop, isManualReview(preview),
                       authorizeEntry(), shop.revision == preview.baseRevision {
                        LedgerAppendGroceries { wording in
                            guard authorizeEntry(), openedScope != nil, openedScope == currentScope, !model.saving, !model.hasPendingSave, self.preview == preview,
                                  self.shop?.id == shop.id, self.shop?.revision == shop.revision else { throw LedgerError.stalePreview }
                            let next = try firstContents.appending(wording, pantryFood: false, shop: shop, checksDraftSize: firstDraft != nil)
                            original = next.original
                            self.preview = next.preview
                            choices = next.choices
                            sourceRepair = next.sourceRepair
                            model.error = nil
                            appendingRows = false
                        }
                    }
                }
                .sheet(item: $reminderPicker, content: reminderSelection)
                .onChange(of: reminderCopyBinding) { _, value in
                    if let picker = reminderPicker, picker.binding != value { reminderPicker = nil }
                    if reminderDestination != nil, let binding = captureBinding, binding != value { invalidateCapture() }
                }
                .task(id: liveCaptureBinding) {
                    guard directDictation, !openedDirectDictation, liveCaptureBinding != nil,
                          preview == nil, incomingWording == nil, captured == nil,
                          !model.saving, !model.hasPendingSave else { return }
                    openedDirectDictation = true
                    beginCapture(startsDictation: true)
                }
                .navigationDestination(item: captureRoute(direct: true)) { presentation in
                    captureEditor(presentation).navigationBarBackButtonHidden()
                }
                .sheet(item: captureRoute(direct: false)) { presentation in
                    NavigationStack { captureEditor(presentation) }
                }
                .onChange(of: firstDraft == nil ? nil : firstContents) { _, next in if let next { firstDraft?.update(next) } }
                .onChange(of: original) { _, _ in inputLimit = nil; pastedBlankText = false }
                .onChange(of: liveCaptureBinding) { _, current in
                    if let binding = capturePresentation?.binding ?? captureBinding, current != binding { invalidateCapture() }
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { reviewAfterKeyboard = nil }
                    if phase == .background { reminderPicker = nil; invalidateCapture() }
                }
                .task(id: skippedRowToShow) {
                    guard let id = skippedRowToShow else { return }
                    // Skipping can collapse this row and remove a repeat shortcut above it.
                    // Scroll once after the form has incorporated both changes.
                    await Task.yield()
                    guard !Task.isCancelled, skippedRowToShow == id else { return }
                    skippedRowToShow = nil
                    if inputFocus == nil, choices[id] == .skip {
                        scroll.scrollTo(id, anchor: .top)
                    }
                }
                .task(id: ImportStatusFocusKey(previewID: preview?.id, error: model.error,
                                               saving: model.saving, pending: model.hasPendingSave)) {
                    guard showingImportStatus else { return }
                    // Let the newly inserted status section mount before scrolling to it.
                    await Task.yield()
                    guard !Task.isCancelled, showingImportStatus else { return }
                    scroll.scrollTo("ledgerImportSaveStatus", anchor: .top)
                    focus = .status
                }
        }
    }

    private func destinationLabel(_ title: String) -> some View {
        Text(ledgerFormat("Adding to %@", title))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("ledger.importDestination")
    }

    private var sourceEditor: some View {
        Section {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(singleGroceryReview ? quickGroceryText("Check the grocery name and amount") : ledgerText("Type or paste your list"))
                        .marketJournalTitle(typeSize.isAccessibilitySize ? .headline : .title2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let shop { destinationLabel(shop.title) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize && !singleGroceryReview && !editingOriginal {
                    ShopPear(pose: .list, size: 52)
                }
            }
            .listRowSeparator(.hidden, edges: .bottom)
            if editingOriginal, let preview {
                Text(ledgerText("Changed or repeated lines need a new choice."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                Button(ledgerText("Back to review")) {
                    original = preview.originalText
                    source = preview.source
                    editingOriginal = false
                    inputFocus = nil
                }
            }

            // Keep Paste in its own row above the bounded editor. A long paste must
            // not resize the text view or move the control needed to replace it.
            sourceEditorHeading
                .listRowSeparator(.hidden, edges: .bottom)
            TextEditor(text: $original)
                .scrollContentBackground(.hidden)
                .overlay(alignment: .topLeading) {
                    if original.isEmpty {
                        Text(ledgerText(typeSize.isAccessibilitySize ? "Type one grocery per line" : "Example list\nEggs\nRolled oats"))
                            .foregroundStyle(Theme.secondary)
                            .padding(.leading, 5).padding(.top, 8)
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
                .frame(height: min(importEditorHeight, 240))
                .focused($inputFocus, equals: .original)
                .accessibilityLabel(ledgerText("List to review")).accessibilityIdentifier("ledgerImportText")
                .shopPaper()
                .overlay {
                    RoundedRectangle(cornerRadius: 23, style: .continuous)
                        .strokeBorder(inputFocus == .original ? Theme.focus : Theme.controlEdge, lineWidth: inputFocus == .original ? 2 : 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 8, trailing: 10))
                .listRowSeparator(.hidden)
                .id(LedgerImportField.original)
            if pastedBlankText {
                Text(ledgerText("The copied text is blank. Copy a grocery list or type one here."))
                    .foregroundStyle(Theme.warning)
                    .accessibilityIdentifier("ledgerImportBlankPaste")
            }
            Text(ledgerText(original.isEmpty
                ? "Type one grocery per line, or copy a list from a message and tap Paste."
                : "Edit one grocery per line. Paste replaces this text."))
                .font(.footnote).foregroundStyle(Theme.secondary)
        }.disabled(model.saving || model.hasPendingSave)
    }

    private func originalSection(_ preview: StagedListImport) -> some View {
        Section(ledgerText("Original wording")) {
            if preview.source == .selectedText, let shop {
                LabeledContent(applePlanningText("Destination pickup"), value: shop.title)
            }
            let wording = sourceRepair?.originalText ?? original
            if captured == nil, wording != original || (preview.lines.count > 1 && wording.contains(where: \.isNewline)) {
                DisclosureGroup(ledgerText("Show original list"), isExpanded: $originalExpanded) {
                    originalWording(wording)
                }
                .disclosureGroupStyle(LabeledFormDisclosureStyle(label: ledgerText("Show original list"),
                                                                identifier: "ledgerOriginalDisclosure"))
            } else {
                originalWording(wording)
            }
            if let pickup = captured?.naturalBatch?.pickup {
                Text(captureText("Pickup for all items") + ": " + pickup.title)
                if !availablePickup(pickup) {
                    Text(captureText("This pickup changed. Edit captured fields to choose a pickup again."))
                }
            }
            if let data = captured?.previewImageData ?? captured?.sourceImageData, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 240)
                    .accessibilityLabel(captureText("Selected source photo"))
            }
        }
    }

    private func originalWording(_ wording: String) -> some View {
        Text(verbatim: wording)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .shopPaper()
            .listRowInsets(EdgeInsets())
    }

    @ViewBuilder private func groupInclusion(_ rows: [StagedImportLine], previewID: UUID, destination: String) -> some View {
        if rows.count >= 2 {
            Section {
                ForEach(rows) { row in
                    GroceryNameAndAmount(name: row.name, amount: row.quantity.map { ledgerQuantity($0) })
                        .id("group-review-" + row.id.uuidString)
                }
                Button(ledgerFormat("Include these %lld groceries", Int64(rows.count))) {
                    guard authorizeEntry(), openedScope != nil, openedScope == currentScope, !model.saving,
                          !model.hasPendingSave, let shop, shop.title == destination else { return }
                    var current = firstContents
                    guard current.includeTogether(rows, previewID: previewID, in: shop) else { return }
                    choices = current.choices
                    sourceRepair = current.sourceRepair
                    if UIAccessibility.isVoiceOverRunning, let preview {
                        let review = LedgerImportReview(shop: shop, preview: preview, choices: choices)
                        UIAccessibility.post(notification: .announcement, argument: review.selectionTotals(for: preview, destination: destination).summary)
                    }
                }
                .buttonStyle(PrimaryAction(journal: true))
                .accessibilityIdentifier("ledgerImportIncludeGroup")
            } header: {
                Text(ledgerFormat("Ready to include in %@", destination))
                    .accessibilityIdentifier("ledgerImportGroupHeading")
            }
            .disabled(model.saving || model.hasPendingSave)
        }
    }

    private func appendToDraft(_ wording: String) {
        guard let firstDraft, firstDraft.authorize(), authorizeEntry(), !model.saving, !model.hasPendingSave,
              let currentShop, incomingWording == wording else { return }
        do {
            let next = try firstContents.appending(wording, pantryFood: pantryFoodPrefill, shop: currentShop, pantrySuggestedAmount: pantrySuggestedAmount, pantryProductLink: pantryProductLink)
            original = next.original
            preview = next.preview
            choices = next.choices
            sourceRepair = next.sourceRepair
            // A single capture editor cannot reopen a combined manual/capture review.
            // The original rows still carry their reviewed capture fields.
            captured = nil
            captureBinding = nil
            inputLimit = nil
            appendError = nil
            incomingWording = nil
            firstDraft.update(next)
            model.error = nil
        } catch let limit as ImportTextLimit {
            appendError = ledgerImportLimitMessage(limit)
        } catch LedgerError.stalePreview {
            appendError = ledgerText("This pickup changed after your preview. Return to the original text and review it again before adding it.")
        } catch {
            appendError = ledgerText("This change is too large to save. Reduce the amount of data and try again.")
        }
    }

    private struct ImportStatusFocusKey: Equatable {
        let previewID: UUID?
        let error: String?
        let saving: Bool
        let pending: Bool
    }

    private var showingImportStatus: Bool {
        displayedPreview != nil && model.needsListSaveRecovery
    }

    private var importSaveStatus: some View {
        LedgerSaveStatus(model: model, onRetried: {
            if let preview,
               model.workspace.shops.first(where: { $0.id == preview.shopID })?.importBatches
                .contains(where: { $0.id == preview.id && $0.undoneAt == nil }) == true {
                onSaved?(preview.shopID)
            }
            dismiss()
        }).accessibilityFocused($focus, equals: .status)
    }

    private func nextReviewLine(in preview: StagedListImport, review: LedgerImportReview) -> Int? {
        preview.lines.firstIndex { row in
            review.choices[row.id] == nil || row.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                (review.choices[row.id] != .skip && invalidAmounts[row.id] != nil)
        }
    }

    private func compactConfirmation(_ preview: StagedListImport, review: LedgerImportReview,
                                     totals: (included: Int, summary: String)) -> some View {
        HStack(spacing: 8) {
            selectionSummary(totals.summary, label: ledgerFormat("%lld included · %lld skipped", Int64(totals.included),
                Int64(review.choices.values.filter { $0 == .skip }.count)))
            importConfirmation(preview, review: review, title: ledgerFormat(opensListAfterSave ? "Add %lld and open list" : "Add %lld", Int64(totals.included)))
                .accessibilityValue(Text(verbatim: totals.summary))
        }
    }

    @ViewBuilder private func selectionGroup(_ title: String, rows: [StagedImportLine]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        GroceryNameAndAmount(name: row.name, amount: row.reviewedPackages?.shoppingLabel ?? row.quantity.map { ledgerQuantity($0) })
                        if choices[row.id] != .skip, let error = invalidAmounts[row.id] {
                            Text(error.selection.invalidAmountMessage).font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                }
            }
        }
    }

    private func selectionSummary(_ summary: String, label: String) -> some View {
        Button { showingReviewTotals = true } label: {
            // Leave room for the confirmation and a usable scroll area at AX sizes.
            // The full breakdown and next undecided line are available in this sheet.
            if typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    Text(verbatim: label)
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .fixedSize().frame(minHeight: 44)
                    Image(systemName: "list.bullet.rectangle")
                        .font(.title3).frame(minWidth: 44, minHeight: 44)
                }
                .contentShape(Rectangle())
            } else {
                Text(verbatim: label)
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
        }
        .accessibilityLabel(ledgerText("Preview selected list"))
        .accessibilityValue(Text(verbatim: summary))
        .accessibilityIdentifier("ledgerImportSummary")
    }

    private var sourceEditorHeading: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                Text(ledgerText("List text")).font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
            }
            PasteButton(payloadType: String.self) { values in
                let pasted = values.joined(separator: "\n")
                guard !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    pastedBlankText = true
                    return
                }
                pastedBlankText = false
                original = pasted
                source = .paste
            }
            .controlSize(.large)
            .accessibilityLabel(ledgerText("Paste list"))
        }
    }

    private var showsSourceKeyboardAction: Bool {
        inputFocus == .original || (displayedPreview == nil && softwareKeyboardVisible)
    }

    private var reviewListButton: some View {
        Button(ledgerText("Review list")) {
            guard reviewAfterKeyboard == nil else { return }
            if inputFocus == .original && softwareKeyboardVisible {
                // Keep the editor mounted until UIKit finishes dismissing its keyboard.
                reviewAfterKeyboard = importID
                inputFocus = nil
            } else {
                inputFocus = nil
                reviewList()
            }
        }.buttonStyle(PrimaryAction(journal: true)).disabled(!original.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) })
            .accessibilityIdentifier("ledgerReviewImport")
    }

    private func reviewList() {
        guard scenePhase == .active, authorizeEntry(), let openedScope, openedScope == currentScope,
              displayedPreview == nil, let shop else { return }
        do {
            if editingOriginal {
                let next = try firstContents.reviewingOriginal(in: shop)
                preview = next.preview
                importID = next.importID
                choices = next.choices
                invalidAmounts = next.invalidAmounts
                explicitSeparate = next.explicitSeparate
                sourceRepair = next.sourceRepair
                matchesAreCurrent = next.matchesAreCurrent
                editingOriginal = false
                focus = .preview
                model.error = nil
                return
            }
            let staged = try pantryFoodPrefill
                ? PantryRestockReview.stage(food: prefill, text: original, source: source, id: importID, shop: shop, suggestedAmount: pantrySuggestedAmount, productLink: pantryProductLink)
                : shop.stageImport(text: original, source: source, importID: importID, reviewPackageCounts: true)
            invalidAmounts = [:]
            preview = staged
            if isManualReview(staged) {
                // A draft explicitly reopened as a new pickup has lost its old row mapping.
                let starting = LedgerImportReview.manualChoices(staged, priorRepair: sourceRepair)
                choices = starting.choices
                sourceRepair = starting.repair
            } else {
                choices = LedgerImportReview.initialChoices(staged)
                sourceRepair = nil
            }
            explicitSeparate = []
            matchesAreCurrent = true
            inputLimit = nil
            originalExpanded = false
            focus = .preview
        } catch let limit as ImportTextLimit {
            inputLimit = limit
            focus = .inputLimit
        } catch {
            model.error = ledgerText("Check the amounts, units and links. This change could not be applied; your saved pickup is unchanged.")
        }
    }

    private func importConfirmation(_ preview: StagedListImport, review: LedgerImportReview, title: String? = nil) -> some View {
        let needsAmountCorrection = invalidAmounts.keys.contains { review.choices[$0] != .skip }
        let reviewedBinding = captureBinding
        let reminderBinding = reminderDestination == nil ? nil : reviewedBinding
        let scope = openedScope
        let authorizeSave: @MainActor () -> Bool = {
            authorizeEntry() && scope != nil && scope == currentScope && (reminderBinding == nil || reminderCopyBinding == reminderBinding)
        }
        let actionLabel = ledgerText(opensListAfterSave ? "Add and open list" : "Add reviewed list")
        return Button(title ?? actionLabel) {
            guard inputFocus == nil else { return }
            Task {
                guard authorizeSave(), self.preview == preview, captureBinding == reviewedBinding,
                      reviewedBinding == nil || captureAuthorized else {
                    model.error = captureText("This capture belongs to an earlier workspace or list revision. Review it again before adding anything.")
                    focus = .status; return
                }
                guard let shop = self.shop, shop.id == preview.shopID, shop.revision == preview.baseRevision,
                      matchesAreCurrent, !editingOriginal else {
                    model.error = ledgerText("This pickup changed after your preview. Return to the original text and review it again before adding it.")
                    focus = .status; return
                }
                let current = firstContents
                let live = LedgerImportReview(shop: shop, preview: preview, choices: current.currentChoices(in: shop))
                guard live.isComplete, live.choices == review.choices,
                      !current.invalidAmounts.keys.contains(where: { live.choices[$0] != .skip }) else { return }
                let decisions = live.choices
                if let firstDraft {
                    guard preview.shopID == shopID, firstDraft.authorize(), let draft = await firstDraft.flush(current),
                          firstContents == current, firstDraft.authorize() else { return }
                    if await model.commitFirstList(preview, decisions: decisions, draft: draft, title: ledgerText("Shopping list"), quickDraft: quickDraft, authorize: firstDraft.authorize) {
                        onSaved?(shopID); dismiss()
                    } else {
                        if !model.hasPendingSave, model.error == nil {
                            model.error = ledgerText("Could not save on this iPhone. Your entries are still here. Retry the same change.")
                        }
                        focus = .status
                    }
                } else if await model.editShop(key: "import-\(preview.id)", shopID: preview.shopID, quickDraft: quickDraft, authorize: authorizeSave, { try $0.commitImport(preview, decisions: decisions) }) {
                    onSaved?(preview.shopID)
                    dismiss()
                } else { focus = .status }
            }
        }.buttonStyle(PrimaryAction(journal: true)).disabled(model.saving || model.hasPendingSave || !matchesAreCurrent || !review.isComplete || needsAmountCorrection || (firstDraft != nil && !review.choices.values.contains(where: { $0 != .skip })))
            .accessibilityLabel(actionLabel)
            .accessibilityIdentifier("ledgerCommitImport")
    }

    @ViewBuilder private func reminderSelection(_ presentation: LedgerReminderPresentation) -> some View {
        if reminderCopyBinding == presentation.binding, let destination = shop {
            let destinations = original.isEmpty ? reviewWorkspace?.shops.map(CapturePickup.init) ?? [] : [CapturePickup(destination)]
            AppleGroceryReminders(original: original, destinations: destinations, destination: destination.id,
                authorize: { reminderCopyBinding == presentation.binding },
                review: { text, target in reviewReminderCopy(text, target: target, binding: presentation.binding) })
        }
    }

    private func reviewReminderCopy(_ text: String, target: CapturePickup, binding: LedgerCaptureBinding) -> Bool {
        guard reminderCopyBinding == binding, !model.saving, !model.hasPendingSave, availablePickup(target),
              let pickedShop = reviewWorkspace?.shops.first(where: { $0.id == target.id }),
              let staged = try? pickedShop.stageImport(text: text, source: .selectedText, importID: importID) else { return false }
        editingOriginal = false
        reminderDestination = target.id
        original = text
        source = .selectedText
        captureBinding = binding
        captured = nil
        sourceRepair = nil
        preview = staged
        choices = LedgerImportReview.initialChoices(staged)
        invalidAmounts = [:]
        explicitSeparate = []
        matchesAreCurrent = true
        inputLimit = nil
        focus = .preview
        model.error = nil
        return true
    }

    private var reminderCopyBinding: LedgerCaptureBinding? {
        guard child?.presented != true, household.projection?.grantId == nil, UIApplication.shared.isProtectedDataAvailable else { return nil }
        return liveCaptureBinding
    }

    private var liveCaptureBinding: LedgerCaptureBinding? {
        guard authorizeEntry(), access.unlocked, !household.locked, model.ready,
              !model.hasPendingLedgerDeletion, let workspaceID = model.sourceWorkspaceID,
              let shop = currentShop, reviewWorkspace?.selectedShopID == shopID else { return nil }
        if let projection = household.projection {
            guard household.identity != nil, projection.enrolled, ["shopper", "organizer"].contains(projection.role) else { return nil }
        } else if household.identity != nil { return nil }
        return LedgerCaptureBinding(workspaceID: workspaceID, shopID: shopID, revision: shop.revision,
            actorID: access.localActorID, subject: household.identity?.subject,
            householdID: household.projection?.household.id, memberID: household.projection?.memberId,
            role: household.projection?.role, localeIdentifier: locale.identifier, captureLanguage: CaptureCorrectionScope.appLanguage())
    }
    private func availablePickup(_ pickup: CapturePickup) -> Bool {
        reviewWorkspace?.shops.first(where: { $0.id == pickup.id }).map(CapturePickup.init) == pickup
    }
    private var captureAuthorized: Bool {
        guard let captureBinding, liveCaptureBinding == captureBinding else { return false }
        guard let batch = captured?.naturalBatch else { return true }
        return batch.pickup.map(availablePickup) == true
    }
    private func captureRoute(direct: Bool) -> Binding<LedgerCapturePresentation?> {
        Binding {
            guard let capturePresentation, capturePresentation.startsDictation == direct else { return nil }
            return capturePresentation
        } set: { next in
            if capturePresentation?.startsDictation == direct { capturePresentation = next }
        }
    }

    private func captureEditor(_ presentation: LedgerCapturePresentation) -> some View {
        let binding = presentation.binding
        let pickups = liveCaptureBinding == binding ? reviewWorkspace?.shops.map(CapturePickup.init) ?? [] : []
        return CaptureReviewView(initialText: presentation.text, initialSource: presentation.source, localeIdentifier: binding.captureLanguage,
            destination: presentation.destination, dismissOnReview: false, startsDictation: presentation.startsDictation,
            existingCapture: presentation.reviewed,
            correctionScope: CaptureCorrectionScope(profileID: "local:" + binding.workspaceID.uuidString, localeIdentifier: binding.captureLanguage),
            currentPickup: pickups.first { $0.id == binding.shopID }, availablePickups: pickups,
            authorizePickup: { liveCaptureBinding == binding && availablePickup($0) },
            authorize: { liveCaptureBinding == binding }, onCancel: {
                if capturePresentation?.id == presentation.id { capturePresentation = nil }
            }, onReviewed: { receiveCapture($0, from: presentation) })
    }

    private func beginCapture(startsDictation: Bool = false) {
        guard let binding = liveCaptureBinding, let shop = currentShop, !model.saving, !model.hasPendingSave else { return }
        inputFocus = nil
        capturePresentation = LedgerCapturePresentation(binding: binding, destination: shop.title,
            text: original, source: source == .paste ? .paste : .typed, reviewed: captured, startsDictation: startsDictation)
    }
    private func receiveCapture(_ capture: ReviewedCapture, from presentation: LedgerCapturePresentation) {
        guard capturePresentation?.id == presentation.id else { return }
        capturePresentation = nil
        let binding = presentation.binding
        guard liveCaptureBinding == binding, !model.saving, !model.hasPendingSave, let reviewWorkspace else { return }
        do {
            let staged = try CaptureLedgerImport.stage(capture, in: reviewWorkspace, currentShopID: shopID)
            if staged.alreadyApplied { dismiss(); return }
            editingOriginal = false
            captureBinding = binding
            reminderDestination = nil
            sourceRepair = nil
            captured = capture; importID = capture.id; original = capture.originalText
            source = staged.preview.source; preview = staged.preview
            invalidAmounts = [:]
            choices = LedgerImportReview.initialChoices(staged.preview)
            explicitSeparate = []
            matchesAreCurrent = true
            focus = .preview; model.error = nil
        } catch StructuredCaptureFailure.destinationMismatch {
            model.error = captureText("Choose an available pickup before continuing.")
            focus = .status
        } catch {
            model.error = captureText("Review each item. Use a positive amount or leave it explicitly unknown; pack counts must be whole numbers.")
            focus = .status
        }
    }
    private func invalidateCapture() {
        guard capturePresentation != nil || captureBinding != nil else { return }
        capturePresentation = nil; captured = nil; captureBinding = nil; reminderDestination = nil
        if firstDraft != nil { return } // Only reviewed text/fields survive; captured media is dropped above.
        editingOriginal = false
        invalidAmounts = [:]
        preview = nil; choices = [:]; sourceRepair = nil; original = ""; importID = UUID()
    }

    private func rowBinding(_ row: StagedImportLine, at index: Int, previewID: UUID) -> Binding<StagedImportLine> {
        Binding(get: {
            guard let preview, preview.id == previewID, preview.lines.indices.contains(index),
                  preview.lines[index].id == row.id else { return row }
            return preview.lines[index]
        }, set: { updated in
            guard authorizeEntry(), openedScope != nil, openedScope == currentScope, updated.id == row.id, preview?.id == previewID,
                  preview?.lines.indices.contains(index) == true, preview?.lines[index].id == row.id else { return }
            if preview?.lines[index] != updated, sourceRepair?.includedTogether.remove(row.id) != nil {
                choices[row.id] = nil
            }
            if preview?.lines[index].name != updated.name { explicitSeparate.remove(row.id) }
            preview?.lines[index] = updated
        })
    }

    private func setChoice(_ value: ImportResolution?, for row: StagedImportLine, previewID: UUID, explicitlySeparate: Bool = true) {
        let id = row.id
        guard authorizeEntry(), openedScope != nil, openedScope == currentScope, !model.saving, !model.hasPendingSave,
              let preview, let shop, preview.shopID == shop.id, shop.revision == preview.baseRevision,
              preview.id == previewID, preview.lines.first(where: { $0.id == id }) == row else { return }
        var next = firstContents.currentChoices(in: shop)
        sourceRepair?.includedTogether.remove(id)
        next[id] = value
        if value == .addNew && explicitlySeparate { explicitSeparate.insert(id) } else { explicitSeparate.remove(id) }
        let review = LedgerImportReview(shop: shop, preview: preview, choices: next)
        choices = review.choices
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: review.selectionTotals(for: preview, destination: shop.title).summary)
        }
        if value == .skip, typeSize.isAccessibilitySize || preview.lines.count == 1 || !isManualReview(preview) {
            skippedRowToShow = id
        }
    }

    private func refreshMatches() {
        guard let shop, let preview else { return }
        matchesAreCurrent = false
        if preview.lines.contains(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { return }
        do {
            let refreshed = try shop.refreshImportMatches(preview)
            choices = LedgerImportReview.afterEdit(from: preview, to: refreshed, shop: shop,
                                                   choices: choices, explicitSeparate: explicitSeparate)
            self.preview = refreshed
            matchesAreCurrent = true
            choices = firstContents.currentChoices(in: shop)
            sourceRepair?.includedTogether.formIntersection(choices.keys)
            model.error = nil
        } catch LedgerError.stalePreview {
            model.error = ledgerText("This pickup changed after your preview. Return to the original text and review it again before adding it.")
        } catch {
            model.error = ledgerText("Check the amounts, units and links. This change could not be applied; your saved pickup is unchanged.")
        }
    }
}

private struct LedgerCaptureBinding: Equatable {
    let workspaceID: UUID
    let shopID: UUID
    let revision: Int
    let actorID: UUID
    let subject: String?
    let householdID: String?
    let memberID: String?
    let role: String?
    let localeIdentifier: String
    let captureLanguage: String
}

private struct LedgerReminderPresentation: Identifiable {
    let id = UUID()
    let binding: LedgerCaptureBinding
}

private struct LedgerCapturePresentation: Identifiable, Hashable {
    let id = UUID()
    let binding: LedgerCaptureBinding
    let destination: String
    let text: String
    let source: CaptureSource
    let reviewed: ReviewedCapture?
    var startsDictation = false

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct LedgerImportReview {
    struct Match: Identifiable {
        let option: ImportMatchOption
        let name: String
        var id: UUID { option.lineID }
    }

    var matches: [UUID: [Match]] = [:]
    var choices: [UUID: ImportResolution]
    let isComplete: Bool
    var similarEarlierLines: [UUID: Int] = [:]

    /// Do not suggest combining quantities. Flag only repeated names and literal plural variants in this draft
    /// with the same measured amount and unit, excluding packages, captures and qualified wording.
    private static func similarLines(in preview: StagedListImport, choices: [UUID: ImportResolution]) -> [UUID: Int] {
        guard preview.lines.count > 1 else { return [:] }
        struct Measure: Hashable { let amount: Rational; let unit: UnitOfMeasure }
        var earlier: [Measure: [String: Int]] = [:]
        var result: [UUID: Int] = [:]
        for (index, row) in preview.lines.enumerated() {
            guard choices[row.id] != .skip, let quantity = row.quantity, row.unresolvedReason == nil,
                  row.originalPack == nil, row.capture == nil, row.exclusions.isEmpty, row.pantryProductLink == nil,
                  let plain = QuickGrocery.plainName(row.name) else { continue }
            let words = GroceryNameSpelling.folded(plain).split(separator: " ")
            guard let last = words.last, words.allSatisfy({ $0.allSatisfy(\.isLetter) }) else { continue }
            let name = words.joined(separator: " ")
            let measure = Measure(amount: quantity.amount, unit: quantity.unit)
            var variants = [name]
            if last.count >= 3 {
                variants.append(contentsOf: GroceryNameSpelling.pluralEndings.map { name + $0 })
            }
            for ending in GroceryNameSpelling.pluralEndings where last.hasSuffix(ending) && last.count >= ending.count + 3 {
                variants.append(String(name.dropLast(ending.count)))
            }
            result[row.id] = variants.compactMap { earlier[measure]?[$0] }.min()
            if choices[row.id] != nil && earlier[measure]?[name] == nil {
                earlier[measure, default: [:]][name] = index
            }
        }
        return result
    }

    func selectionTotals(for preview: StagedListImport, destination: String) -> (included: Int, summary: String) {
        let selected = preview.lines.compactMap { choices[$0.id] }
        let skipped = selected.filter { $0 == .skip }.count
        let summary = ledgerFormat("%@ · Selected: %lld · Skipped: %lld", destination, Int64(selected.count - skipped), Int64(skipped))
        let undecided = preview.lines.count - selected.count
        return (selected.count - skipped, undecided == 0 ? summary : summary + " · " + ledgerFormat("To review: %lld", Int64(undecided)))
    }

    static func offersSourceRepair(_ preview: StagedListImport) -> Bool {
        guard preview.lines.count == 1, let line = preview.lines.first, line.capture == nil,
              preview.source == .typed || preview.source == .paste else { return false }
        // A parsed pack can use a comma to introduce its printed size. Its
        // product name keeps any punctuation that could still separate foods.
        let text = line.originalPack == nil ? line.originalText : line.name
        return text.indices.contains { index in
            if text[index] == ";" { return true }
            guard text[index] == "," else { return false }
            let next = text.index(after: index)
            return index == text.startIndex || next == text.endIndex ||
                !text[text.index(before: index)].isNumber || !text[next].isNumber
        }
    }

    static func manualChoices(_ preview: StagedListImport, priorRepair: FirstListSourceRepair? = nil)
        -> (choices: [UUID: ImportResolution], repair: FirstListSourceRepair?) {
        if let priorRepair { return ([:], priorRepair) }
        if offersSourceRepair(preview), let line = preview.lines.first {
            return ([:], FirstListSourceRepair(originalText: preview.originalText, candidateIDs: [line.id]))
        }
        return (initialChoices(preview), nil)
    }

    static func initialChoices(_ preview: StagedListImport) -> [UUID: ImportResolution] {
        Dictionary(uniqueKeysWithValues: preview.lines.filter { $0.duplicateLineIDs.isEmpty }.map { ($0.id, .addNew) })
    }

    static func afterEdit(from previous: StagedListImport, to preview: StagedListImport, shop: ShoppingLedger,
                          choices: [UUID: ImportResolution], explicitSeparate: Set<UUID>) -> [UUID: ImportResolution] {
        var updated = choices
        for (old, row) in zip(previous.lines, preview.lines)
        where old.duplicateLineIDs != row.duplicateLineIDs && !row.duplicateLineIDs.isEmpty && updated[row.id] == .addNew && !explicitSeparate.contains(row.id) {
            updated[row.id] = nil
        }
        return Self(shop: shop, preview: preview, choices: updated).choices
    }

    init(shop: ShoppingLedger?, preview: StagedListImport, choices: [UUID: ImportResolution]) {
        self.choices = choices
        guard let shop, shop.id == preview.shopID, shop.revision == preview.baseRevision else {
            self.choices = choices.filter { $0.value == .skip || $0.value == .addNew }
            isComplete = false
            return
        }
        // An invalidated link stays undecided even if its target was renamed away.
        // It must not supply a new target for a later row before another review.
        var projected = choices
        for row in preview.lines where choices[row.id] == nil && row.duplicateLineIDs.isEmpty {
            projected[row.id] = .skip
        }
        let options = shop.importMatchOptions(for: preview, decisions: projected)
        if !options.isEmpty {
            var targets = Set<UUID>()
            for candidates in options.values { targets.formUnion(candidates.lazy.map(\.lineID)) }
            var labels: [UUID: String] = [:]
            for line in shop.lines where targets.contains(line.id) {
                labels[line.id] = ledgerFormat("Item %lld: %@", Int64(line.originalOrder + 1), line.name)
            }
            for (index, row) in preview.lines.enumerated() where targets.contains(row.proposedLineID) {
                labels[row.proposedLineID] = ledgerFormat("Preview line %lld: %@", Int64(index + 1), row.name)
            }
            matches = options.mapValues { candidates in
                candidates.compactMap { candidate in labels[candidate.lineID].map { Match(option: candidate, name: $0) } }
            }
        }
        for (id, choice) in choices {
            switch choice {
            case .mergeDuplicate(let target) where options[id]?.contains(where: { $0.lineID == target && $0.canMerge }) != true:
                self.choices[id] = nil
            case .addToLine(let target) where options[id]?.contains(where: { $0.lineID == target && $0.canAdd }) != true:
                self.choices[id] = nil
            default: break
            }
        }
        let retained = self.choices
        similarEarlierLines = Self.similarLines(in: preview, choices: retained)
        isComplete = !preview.lines.isEmpty && preview.lines.allSatisfy {
            retained[$0.id] != nil && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

struct LedgerImportResolutionPicker: View {
    let identifier: String
    let matches: [LedgerImportReview.Match]
    @Binding var choice: ImportResolution?
    var offersSkip = true
    var body: some View {
        if !matches.isEmpty && !matches.contains(where: { $0.option.canMerge || $0.option.canAdd }) {
            Text(ledgerText("The matching items cannot take this amount. Choose a separate line or skip it."))
                .font(.subheadline)
        }
        Picker(ledgerText("How to add this line"), selection: $choice) {
            if choice == nil { Text(ledgerText("Choose how to add")).tag(nil as ImportResolution?) }
            Text(ledgerText("Add as a separate line")).tag(ImportResolution.addNew as ImportResolution?)
            ForEach(matches) { match in
                if match.option.canMerge {
                    Text(ledgerFormat("Merge same need: %@", match.name)).tag(ImportResolution.mergeDuplicate(match.id) as ImportResolution?)
                }
                if match.option.canAdd {
                    Text(ledgerFormat("Add amount to: %@", match.name)).tag(ImportResolution.addToLine(match.id) as ImportResolution?)
                }
            }
            if offersSkip {
                Text(ledgerText("Skip this line")).tag(ImportResolution.skip as ImportResolution?)
            }
        }.pickerStyle(.menu).accessibilityIdentifier(identifier)
    }
}

struct LedgerPackLabelFacts: View {
    let pack: ListQuantityParser.PackLabel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let count = pack.count { Text(ledgerFormat("Packs on the original label: %lld", Int64(count))) }
            Text(ledgerFormat("Amount per pack on the original label: %@", ledgerQuantity(pack.amountPerPack)))
        }.font(.footnote)
    }
}

private struct EditOriginalGroceryButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(ledgerText("Edit original text"), systemImage: "square.and.pencil")
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.action)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}

private struct LedgerImportRowView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let compact: Bool
    let summary: String
    let number: Int
    let similarLine: String?
    let allowsPackages: Bool
    @Binding var line: StagedImportLine
    let inputFocus: FocusState<LedgerImportField?>.Binding
    @Binding var invalidAmount: InvalidImportAmount?
    let matches: [LedgerImportReview.Match]
    let editOriginal: (() -> Void)?
    let explicitlySeparate: Bool
    let restoreChoice: (ImportResolution?, Bool) -> Void
    @Binding var choice: ImportResolution?
    @State private var previousChoice: ImportResolution?
    @State private var previousWasExplicit = false
    let onEdited: () -> Void
    @State private var editingLine = false
    @AccessibilityFocusState private var editorFocus: Bool
    init(number: Int, compact: Bool, summary: String, similarLine: String?, line: Binding<StagedImportLine>, allowsPackages: Bool, inputFocus: FocusState<LedgerImportField?>.Binding,
         invalidAmount: Binding<InvalidImportAmount?>, matches: [LedgerImportReview.Match],
         editOriginal: (() -> Void)?, explicitlySeparate: Bool, restoreChoice: @escaping (ImportResolution?, Bool) -> Void,
         choice: Binding<ImportResolution?>, onEdited: @escaping () -> Void) {
        self.summary = summary
        self.compact = compact
        self.number = number
        self.similarLine = similarLine
        self.allowsPackages = allowsPackages
        _line = line
        self.inputFocus = inputFocus
        _invalidAmount = invalidAmount
        self.matches = matches
        self.editOriginal = editOriginal
        self.explicitlySeparate = explicitlySeparate
        self.restoreChoice = restoreChoice
        _choice = choice
        self.onEdited = onEdited
    }
    var body: some View {
        let heading = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        VStack(alignment: .leading, spacing: 8) {
            heading {
                VStack(alignment: .leading, spacing: 2) {
                    if compact {
                        let status = compactStatus
                        Button { editingLine = true } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                GroceryNameAndAmount(name: line.name,
                                    amount: line.reviewedPackages?.shoppingLabel ?? line.quantity.map { ledgerQuantity($0) })
                                Text(verbatim: typeSize.isAccessibilitySize ? status.text :
                                    shopFormat("Line %lld · %@", Int64(number), status.text))
                                    .font(.caption.weight(.medium)).monospacedDigit()
                                    .foregroundStyle(status.color)
                            }
                            .padding(.trailing, typeSize.isAccessibilitySize ? 0 : 22)
                            .foregroundStyle(Theme.ink)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .overlay(alignment: .trailing) {
                                if !typeSize.isAccessibilitySize {
                                    Image(systemName: "pencil").font(.subheadline).foregroundStyle(Theme.action)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(ledgerFormat("Edit %@", line.name))
                        .accessibilityValue([line.reviewedPackages?.shoppingLabel ?? line.quantity.map { ledgerQuantity($0) },
                            status.text].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityIdentifier("ledgerImportEdit-\(number)")
                        .accessibilityFocused($editorFocus)
                    } else {
                        ImportOriginalLine(number: number, wording: line.originalText)
                        if let editOriginal {
                            Text(ledgerText("Several groceries? Put each on its own line."))
                                .font(.footnote)
                            EditOriginalGroceryButton(action: editOriginal)
                                .accessibilityIdentifier("ledgerImportRepairSource")
                        }
                        if choice == .skip {
                            Text(ledgerText("Skipped")).font(.caption).foregroundStyle(Theme.secondary)
                        }
                    }
                }
                if !typeSize.isAccessibilitySize && !compact { Spacer() }
                if choice == .skip {
                    Button(action: includeLine) {
                        Text(ledgerText("Include")).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(ledgerFormat("Include %@", compact ? line.name : line.originalText))
                    .accessibilityIdentifier("ledgerImportInclude-\(number)")
                } else {
                    Button {
                        previousChoice = choice
                        previousWasExplicit = explicitlySeparate
                        inputFocus.wrappedValue = nil
                        choice = .skip
                    } label: {
                        Text(ledgerText("Skip")).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel(ledgerFormat("Skip %@", compact ? line.name : line.originalText))
                    .accessibilityIdentifier("ledgerImportSkip-\(number)")
                }
            }.buttonStyle(.borderless)
            if let similarLine {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "text.magnifyingglass").accessibilityHidden(true)
                    Text(verbatim: similarLine)
                        .accessibilityIdentifier("ledgerImportRepeat-\(number)")
                }.font(.subheadline).foregroundStyle(Theme.warning)
            }
            if choice != .skip || line.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if !compact {
                    LedgerImportFields(number: number, line: $line, allowsPackages: allowsPackages,
                        inputFocus: inputFocus, invalidAmount: $invalidAmount, onEdited: onEdited)
                }
                resolution
            }
        }
        .padding(.vertical, compact ? 0 : 8)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $editingLine, onDismiss: { editorFocus = true }) {
            LedgerImportLineEditor(number: number, summary: summary, line: line, invalidAmount: invalidAmount, allowsPackages: allowsPackages) { edited in
                line = edited
                invalidAmount = nil
                onEdited()
            }
        }
    }
    private var offersDirectInclusion: Bool { matches.isEmpty && line.capture == nil }

    private var compactStatus: (text: String, color: Color) {
        if choice == .skip { return (ledgerText("Skipped"), Theme.secondary) }
        if let invalidAmount { return (invalidAmount.selection.invalidAmountMessage, Theme.warning) }
        if choice == nil {
            return (ledgerText(offersDirectInclusion ? "Not yet included" : "Choose how to add"), Theme.warning)
        }
        if line.unresolvedReason != nil && QuickGrocery.plainName(line.originalText) == nil {
            return (ledgerText("Quantity unresolved"), Theme.warning)
        }
        return (ledgerText("Included"), Theme.action)
    }

    private func includeLine() {
        if let previousChoice, previousChoice != .addNew || previousWasExplicit {
            // setChoice revalidates the target against the current preview.
            restoreChoice(previousChoice, previousWasExplicit)
        } else {
            let hasCandidate = !line.duplicateLineIDs.isEmpty || !matches.isEmpty
            restoreChoice(hasCandidate ? nil : .addNew, false)
        }
    }

    @ViewBuilder private var resolution: some View {
        if matches.contains(where: { $0.option.canMerge }) && matches.contains(where: { $0.option.canAdd }) {
            Text(ledgerText("A matching item is already listed. Is this the same need or an additional amount?"))
                .font(.subheadline)
        }
        if offersDirectInclusion, choice == nil {
            Button(ledgerText("Include")) { restoreChoice(.addNew, false) }
                .frame(minHeight: 44)
                .accessibilityLabel(ledgerFormat("Include %@", line.name))
                .accessibilityIdentifier("ledgerImportInclude-\(number)")
        } else if !matches.isEmpty || choice == nil {
            LedgerImportResolutionPicker(identifier: "ledgerImportResolution-\(number)", matches: matches, choice: $choice, offersSkip: false)
        }
    }

}

private struct ImportOriginalLine: View {
    let number: Int
    let wording: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(ledgerText("Original wording"))
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
                .accessibilityHidden(true)
            Text(verbatim: wording)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityLabel(ledgerFormat("Original wording: %@", wording))
                .accessibilityIdentifier("ledgerImportOriginal-\(number)")
        }
    }
}

private struct LedgerImportFields: View {
    let number: Int
    @Binding var line: StagedImportLine
    let allowsPackages: Bool
    let inputFocus: FocusState<LedgerImportField?>.Binding
    @Binding var invalidAmount: InvalidImportAmount?
    let onEdited: () -> Void
    @State private var amount: String
    @State private var unit: GroceryEntryUnit

    init(number: Int, line: Binding<StagedImportLine>, allowsPackages: Bool, inputFocus: FocusState<LedgerImportField?>.Binding,
         invalidAmount: Binding<InvalidImportAmount?>, onEdited: @escaping () -> Void) {
        self.number = number
        _line = line
        self.allowsPackages = allowsPackages
        self.inputFocus = inputFocus
        _invalidAmount = invalidAmount
        self.onEdited = onEdited
        let row = line.wrappedValue
        let amount = row.reviewedPackages.map { String($0.count) } ?? row.quantity.map { ledgerAmountInput($0.amount) } ?? ""
        let unit = row.reviewedPackages.map { GroceryEntryUnit.package($0.kind) } ?? .measure(row.quantity?.unit ?? .count)
        _amount = State(initialValue: invalidAmount.wrappedValue?.text ?? amount)
        _unit = State(initialValue: invalidAmount.wrappedValue?.selection ?? unit)
    }
    var body: some View {
        fields
            .onChange(of: amount) { _, _ in updateQuantity() }
            .onChange(of: unit) { _, _ in updateQuantity() }
            .onChange(of: line.name) { _, _ in onEdited() }
    }

    @ViewBuilder private var fields: some View {
        if let pack = line.originalPack { LedgerPackLabelFacts(pack: pack) }
        if let capture = line.capture {
            Text(line.name).font(.headline)
            if let quantity = line.quantity { Text(ledgerAmountInput(quantity.amount) + " " + quantity.unit.displayName) }
            if let count = capture.packCount { Text(captureText("Packs") + ": " + String(count)) }
            if let amount = capture.amountPerPack { Text(captureText("Usable amount per pack") + ": " + ledgerAmountInput(amount.amount) + " " + amount.unit.displayName) }
            Text(captureText("Purpose") + ": " + capture.purpose)
            Text(captureText("Destination") + ": " + capture.destination)
            if !line.exclusions.isEmpty { Text(captureText("Exclusions") + ": " + line.exclusions.joined(separator: "; ")) }
        } else {
            WorkingField(ledgerText("Item name"), onTitleTap: { inputFocus.wrappedValue = .name(line.id) }) {
                TextField(ledgerText("Item name"), text: $line.name, prompt: Text(""), axis: .vertical)
                    .focused(inputFocus, equals: .name(line.id))
                    .accessibilityIdentifier("ledgerImportName-\(number)")
                    .textFieldStyle(WorkingInputStyle())
                    .id(LedgerImportField.name(line.id))
            }
            WorkingField(shoppingText("Quantity (optional)"), onTitleTap: { inputFocus.wrappedValue = .amount(line.id) }) {
                TextField(shoppingText("Quantity (optional)"), text: $amount, prompt: Text(""))
                    .keyboardType(.numbersAndPunctuation)
                    .focused(inputFocus, equals: .amount(line.id))
                    .textFieldStyle(WorkingInputStyle())
                    .accessibilityIdentifier("ledgerImportAmount-\(number)")
                    .id(LedgerImportField.amount(line.id))
            }
            GroceryUnitPicker(unit: $unit, allowsPackages: allowsPackages)
                .accessibilityIdentifier("ledgerImportUnit-\(number)")
        }
        if invalidAmount != nil {
            Text(unit.invalidAmountMessage)
                .foregroundStyle(Theme.warning)
                .accessibilityIdentifier("ledgerImportAmountError-\(number)")
        } else if line.reviewedPackages == nil, line.quantity == nil, line.originalPack == nil, line.capture == nil,
                  QuickGrocery.plainName(line.originalText) != nil, QuickGrocery.plainName(line.name) != nil {
            Text(ledgerText("Quantity optional")).font(.footnote).foregroundStyle(Theme.secondary)
        } else if line.reviewedPackages == nil && line.quantity == nil && line.originalPack?.count == nil {
            Label(ledgerText("Quantity unresolved"), systemImage: "questionmark.circle").foregroundStyle(Theme.warning)
            if let reason = line.unresolvedReason { Text(ledgerContributionNote(reason)).font(.footnote) }
        }
    }
    private func updateQuantity() {
        do {
            let parsed = try unit.parse(amount)
            line.quantity = parsed.quantity
            line.reviewedPackages = parsed.packages
            line.unresolvedReason = parsed.quantity == nil && parsed.packages == nil ? "quantityUnknown" : nil
            invalidAmount = nil
        } catch {
            switch unit {
            case .measure(let measure): invalidAmount = InvalidImportAmount(text: amount, unit: measure)
            case .package(let kind): invalidAmount = InvalidImportAmount(text: amount, unit: nil, packageKind: kind)
            }
            line.quantity = nil
            line.reviewedPackages = nil
            line.unresolvedReason = nil
        }
        onEdited()
    }
}

private struct LedgerImportLineEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: LedgerImportField?
    let number: Int
    let summary: String
    let allowsPackages: Bool
    let apply: (StagedImportLine) -> Void
    @State private var line: StagedImportLine
    @State private var invalidAmount: InvalidImportAmount?

    init(number: Int, summary: String, line: StagedImportLine, invalidAmount: InvalidImportAmount?, allowsPackages: Bool,
         apply: @escaping (StagedImportLine) -> Void) {
        self.summary = summary
        self.number = number
        self.allowsPackages = allowsPackages
        self.apply = apply
        _line = State(initialValue: line)
        _invalidAmount = State(initialValue: invalidAmount)
    }

    var body: some View {
        NavigationStack {
            WorkingForm {
                Section {
                    ImportOriginalLine(number: number, wording: line.originalText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .shopPaper()
                        .listRowInsets(EdgeInsets())
                    LedgerImportFields(number: number, line: $line, allowsPackages: allowsPackages,
                        inputFocus: $focus, invalidAmount: $invalidAmount, onEdited: {})
                } footer: {
                    Text(verbatim: summary).monospacedDigit()
                }
            }
            .navigationTitle(ledgerText("Edit item")).navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ledgerText("Apply")) { apply(line); dismiss() }
                        .disabled(invalidAmount != nil || line.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("ledgerImportApplyLine")
                }
            }
            .keyboardDoneAction(visible: focus != nil, title: ledgerText("Done"), identifier: "ledgerImport.lineKeyboardDone") { focus = nil }
        }
    }
}

private struct LedgerAppendGroceries: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    @State private var wording = ""
    @State private var error: String?
    let append: (String) throws -> Void

    var body: some View {
        NavigationStack {
            WorkingForm {
                WorkingField(ledgerText("Type one grocery per line"), onTitleTap: { editing = true }) {
                    TextField(ledgerText("List text"), text: $wording, axis: .vertical)
                        .lineLimit(2...8).focused($editing)
                        .textFieldStyle(WorkingInputStyle())
                        .accessibilityIdentifier("ledgerImportAppendText")
                }
                if let error { Text(verbatim: error).foregroundStyle(Theme.warning) }
            }
            .navigationTitle(ledgerText("Append groceries")).navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ledgerText("Add to review")) {
                        do { try append(wording) }
                        catch let limit as ImportTextLimit { error = ledgerImportLimitMessage(limit) }
                        catch { self.error = ledgerText("Could not append these groceries. Check the wording and current list.") }
                    }
                    .disabled(wording.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("ledgerImportAppendConfirm")
                }
            }
            .keyboardDoneAction(visible: editing, title: ledgerText("Done"), identifier: "ledgerImport.appendKeyboardDone") { editing = false }
        }
    }
}

/// The sheet can render once more after its write is published and before dismissal.
struct LedgerFactsReview {
    enum Status { case editing, saved, stale }
    let original: ShoppingLedger
    let workspaceID: UUID?
    private(set) var submittedRevision: UUID?

    func status(for shop: ShoppingLedger?, in currentWorkspace: UUID?) -> Status {
        guard let workspaceID, workspaceID == currentWorkspace, let shop, shop.id == original.id else { return .stale }
        if shop.revisionID == submittedRevision { return .saved }
        return shop.revisionID == original.revisionID ? .editing : .stale
    }

    func renewed(for shop: ShoppingLedger?, in currentWorkspace: UUID?) -> Self? {
        guard let workspaceID, workspaceID == currentWorkspace, let shop, shop.id == original.id else { return nil }
        return Self(original: shop, workspaceID: workspaceID)
    }

    mutating func apply(_ proposed: ShopBasis, evidenceFor terms: ShopBasis.RetailerTerms, to shop: inout ShoppingLedger) throws {
        guard shop.id == original.id else { throw LedgerError.stalePreview }
        try shop.updateBasis(proposed, evidenceFor: terms, reviewing: original.revisionID)
        submittedRevision = shop.revisionID
    }
}

struct LedgerFactsView: View {
    @ObservedObject var model: LedgerModel
    @State private var factsReview: LedgerFactsReview
    private var original: ShoppingLedger { factsReview.original }
    @Environment(\.dismiss) private var dismiss
    @State private var basis: ShopBasis
    @State private var cap: String
    @State private var reserve: String
    @State private var fees: String
    private struct ScreenshotRequest: Identifiable {
        let id = UUID()
        let terms: ShopBasis.RetailerTerms
    }
    @State private var screenshotRequest: ScreenshotRequest?
    @State private var screenshot: ReviewedCheckoutImage?
    @State private var hasRetailerPreview: Bool
    @State private var retailerTotal: String
    @State private var retailerSource: String
    @State private var retailerDate: Date
    @State private var includedCharges: String
    @State private var hasSlot: Bool
    @State private var slot: Date
    @State private var reviewing = false
    @State private var evidenceTerms: ShopBasis.RetailerTerms
    @State private var validation: String?
    private enum Input: Hashable { case branch, timeZone, cap, reserve, fees, retailerTotal, retailerSource, includedCharges }
    @FocusState private var inputFocus: Input?
    private let capFirst: Bool
    init(model: LedgerModel, shop: ShoppingLedger, capFirst: Bool = false) {
        self.model = model
        self.capFirst = capFirst
        _factsReview = State(initialValue: LedgerFactsReview(original: shop, workspaceID: model.sourceWorkspaceID))
        _evidenceTerms = State(initialValue: shop.basis.retailerTerms)
        _basis = State(initialValue: shop.basis)
        _cap = State(initialValue: shop.basis.cap.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue } ?? "")
        _reserve = State(initialValue: shop.basis.fixedReserve.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue } ?? "")
        _fees = State(initialValue: shop.basis.knownFees.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue } ?? "")
        _screenshot = State(initialValue: shop.basis.retailerPreview?.screenshot)
        _hasRetailerPreview = State(initialValue: shop.basis.retailerPreview != nil)
        _retailerTotal = State(initialValue: shop.basis.retailerPreview?.total.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue } ?? "")
        _retailerSource = State(initialValue: shop.basis.retailerPreview?.source ?? "")
        _retailerDate = State(initialValue: shop.basis.retailerPreview?.capturedAt ?? Date())
        _includedCharges = State(initialValue: shop.basis.retailerPreview?.includedCharges.joined(separator: ", ") ?? "")
        _hasSlot = State(initialValue: shop.basis.slot != nil)
        _slot = State(initialValue: shop.basis.slot ?? Date())
    }
    private var currentTerms: ShopBasis.RetailerTerms {
        var edited = basis
        edited.slot = hasSlot ? slot : nil
        return edited.retailerTerms
    }
    private var status: LedgerFactsReview.Status {
        factsReview.status(for: model.shop, in: model.sourceWorkspaceID)
    }
    private var needsFreshEvidence: Bool {
        currentTerms != evidenceTerms && (hasRetailerPreview || !fees.isEmpty || !retailerSource.isEmpty
            || !retailerTotal.isEmpty || !includedCharges.isEmpty)
    }

    private func input(_ title: String, text: Binding<String>, field: Input, identifier: String? = nil) -> some View {
        let money = field == .cap || field == .reserve || field == .fees || field == .retailerTotal
        return WorkingField(title, onTitleTap: { inputFocus = field }) {
            TextField(title, text: text, prompt: Text(verbatim: ""), axis: money || field == .timeZone ? .horizontal : .vertical)
                .textFieldStyle(WorkingInputStyle())
                .keyboardType(money ? .decimalPad : .default)
                .focused($inputFocus, equals: field)
                .accessibilityIdentifier(identifier ?? title)
        }
    }

    private var spendingCap: some View {
        Section {
            input(ledgerFormat("Spending cap (%@, optional)", basis.currency.rawValue), text: $cap, field: .cap, identifier: "ledgerCap")
            Picker(ledgerText("What the cap covers"), selection: $basis.capScope) {
                Text(BudgetScope.wholeShop.ledgerLabel).tag(BudgetScope.wholeShop)
                Text(BudgetScope.dinnersOnly.ledgerLabel).tag(BudgetScope.dinnersOnly)
                Text(BudgetScope.selectedItems.ledgerLabel).tag(BudgetScope.selectedItems)
            }
            Picker(ledgerText("How firm is this cap?"), selection: $basis.capFirmness) {
                Text(ledgerText("Firm limit")).tag(CapFirmness.firm)
                Text(ledgerText("Flexible limit")).tag(CapFirmness.flexible)
            }
            input(ledgerFormat("Fixed reserve (%@, optional)", basis.currency.rawValue), text: $reserve, field: .reserve)
        } header: { Text(ledgerText("Spending cap")) } footer: {
            Text(ledgerText("A dinner-only cap does not cover the whole pickup. Missing prices and fees remain unknown."))
        }.disabled(model.saving || model.hasPendingSave)
    }

    private var changedDetails: [String] {
        let saved = original.basis
        var changes = [String]()
        if basis.branch != saved.branch || basis.mode != saved.mode || basis.slot != saved.slot ||
            basis.timeZoneIdentifier != saved.timeZoneIdentifier {
            changes.append(ledgerText("Store and timing"))
        }
        if basis.cap != saved.cap || basis.capScope != saved.capScope || basis.capFirmness != saved.capFirmness ||
            basis.fixedReserve != saved.fixedReserve {
            changes.append(ledgerText("Spending cap"))
        }
        if basis.knownFees != saved.knownFees || basis.retailerPreview != saved.retailerPreview {
            changes.append(shopText("Fees and retailer preview"))
        }
        return changes
    }

    var body: some View {
        WorkingForm {
            if status == .editing {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: original.title).marketJournalTitle(.title3)
                        Text(ledgerFormat("Currency: %@", basis.currency.rawValue))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        if reviewing, !changedDetails.isEmpty {
                            Text(shopFormat("Changed · %@", changedDetails.joined(separator: " · ")))
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .shopPaper()
                    .listRowInsets(EdgeInsets())
                }
            }
            if status == .stale {
                if let fresh = factsReview.renewed(for: model.shop, in: model.sourceWorkspaceID) {
                    Text(ledgerText("This pickup changed. Review the current details alongside your edits before saving."))
                    Button(ledgerText("Review pickup details")) {
                        factsReview = fresh
                        reviewing = false
                        review()
                    }.disabled(model.saving || model.hasPendingSave)
                } else {
                    Text(ledgerText("This pickup changed. Close these edits and reopen the current pickup details."))
                }
                Button(ledgerText("Close")) { dismiss() }
            } else if status == .editing && reviewing {
                Section(ledgerText("Previously saved")) { summary(original.basis) }
                Section {
                    summary(basis)
                } header: {
                    Text(ledgerText("Proposed pickup details")).marketJournalTitle(.headline)
                }
                Section {
                    Text(ledgerText("Changing the store, mode, date or costs invalidates earlier pickup quotes. Review them again before relying on a total."))
                        .font(.subheadline).foregroundStyle(Theme.warning)
                    Button(ledgerText("Save pickup details")) {
                        Task { if await model.editShop(key: "basis-\(original.id)", shopID: original.id, {
                            guard status == .editing else { throw LedgerError.stalePreview }
                            try factsReview.apply(basis, evidenceFor: evidenceTerms, to: &$0)
                        }) { dismissIfSaved() } }
                    }.buttonStyle(PrimaryAction(journal: true)).disabled(model.saving || model.hasPendingSave)
                        .accessibilityIdentifier("ledgerCommitFacts")
                    Button(ledgerText("Keep editing")) { reviewing = false }.disabled(model.saving || model.hasPendingSave)
                }
            } else if status == .editing {
                if capFirst { spendingCap }
                Section(ledgerText("Store and timing")) {
                    input(ledgerText("Store branch"), text: $basis.branch, field: .branch, identifier: "ledgerBranch")
                    Picker(ledgerText("How you will shop"), selection: $basis.mode) {
                        Text(FulfillmentMode.pickup.ledgerLabel).tag(FulfillmentMode.pickup)
                        Text(FulfillmentMode.delivery.ledgerLabel).tag(FulfillmentMode.delivery)
                        Text(FulfillmentMode.inStore.ledgerLabel).tag(FulfillmentMode.inStore)
                    }
                    Toggle(ledgerText("Set a pickup date and time"), isOn: $hasSlot)
                    if hasSlot {
                        DatePicker(ledgerText("Pickup date and time"), selection: $slot)
                            .environment(\.timeZone, TimeZone(identifier: basis.timeZoneIdentifier) ?? .current)
                    }
                    input(ledgerText("Time zone, for example America/New_York"), text: $basis.timeZoneIdentifier, field: .timeZone)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }.disabled(model.saving || model.hasPendingSave)
                if !capFirst { spendingCap }
                Section(shopText("Fees and retailer preview")) {
                    if needsFreshEvidence {
                        Text(ledgerText("Earlier fees and retailer evidence belong to different pickup details. The proposed fees and preview are unknown."))
                            .foregroundStyle(Theme.warning)
                        Button(ledgerText("Enter evidence for these pickup details")) {
                            fees = ""; hasRetailerPreview = false; retailerTotal = ""; retailerSource = ""
                            retailerDate = Date(); includedCharges = ""; evidenceTerms = currentTerms; screenshot = nil
                        }
                    } else {
                        input(ledgerFormat("Known fees (%@, unknown if blank)", basis.currency.rawValue), text: $fees, field: .fees)
                        Button {
                            inputFocus = nil
                            screenshotRequest = ScreenshotRequest(terms: currentTerms)
                        } label: {
                            ShopActionLabel(pantryText("Read a checkout screenshot"), systemImage: "doc.viewfinder")
                        }
                        .accessibilityLabel(pantryText("Read a checkout screenshot"))
                        .accessibilityIdentifier("priceImage.readCheckout")
                        Toggle(ledgerText("Record a retailer preview"), isOn: $hasRetailerPreview)
                    }
                    if hasRetailerPreview && !needsFreshEvidence {
                        if let screenshot {
                            imageSummary(screenshot)
                            DatePicker(ledgerText("When this preview was shown"), selection: $retailerDate)
                                .environment(\.timeZone, TimeZone(identifier: basis.timeZoneIdentifier) ?? .current)
                            Button(pantryText("Replace screenshot with manual evidence")) {
                                self.screenshot = nil; retailerTotal = ""; retailerSource = ""; includedCharges = ""
                            }
                        } else {
                            input(ledgerFormat("Retailer total (%@, unknown if blank)", basis.currency.rawValue),
                                  text: $retailerTotal, field: .retailerTotal)
                            input(ledgerText("Source of the retailer preview"), text: $retailerSource,
                                  field: .retailerSource, identifier: "ledgerRetailerPreviewSource")
                            DatePicker(ledgerText("When this preview was shown"), selection: $retailerDate)
                                .environment(\.timeZone, TimeZone(identifier: basis.timeZoneIdentifier) ?? .current)
                            input(ledgerText("Included charges, separated by commas"), text: $includedCharges, field: .includedCharges)
                        }
                        Text(ledgerText("This records what the retailer displayed. It is not a calculated whole-pickup quote."))
                            .font(.footnote).foregroundStyle(Theme.secondary)
                    }
                }.disabled(model.saving || model.hasPendingSave)
                Section {
                    if let validation { Text(validation).foregroundStyle(Theme.warning) }
                    Button(ledgerText("Review pickup details")) { review() }
                        .buttonStyle(PrimaryAction(journal: true)).disabled(model.saving || model.hasPendingSave)
                        .accessibilityIdentifier("ledgerReviewFacts")
                }
            }
            if status == .editing {
                let history = original.revisions.reversed().filter { $0.previousRetailerBasis != nil }
                if !history.isEmpty {
                    DisclosureGroup(ledgerText("Earlier retailer evidence")) {
                        ForEach(history) { revision in
                            if let earlier = revision.previousRetailerBasis { summary(earlier); Divider() }
                        }
                    }
                    .disclosureGroupStyle(LabeledFormDisclosureStyle(label: ledgerText("Earlier retailer evidence"),
                                                                     identifier: "ledger.earlierRetailerEvidence"))
                }
            }
            LedgerSaveStatus(model: model, showsLastSave: false, onRetried: dismissIfSaved)
        }
            .id(reviewing)
            .scrollDismissesKeyboard(.interactively).workingSurface().navigationTitle(ledgerText(capFirst ? "Spending cap" : "Describe this pickup"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $screenshotRequest) { request in
                NavigationStack { checkoutImage(for: request.terms) }
            }
            .onChange(of: currentTerms) { old, new in
                if old == evidenceTerms, !hasRetailerPreview, fees.isEmpty, retailerSource.isEmpty, retailerTotal.isEmpty, includedCharges.isEmpty {
                    evidenceTerms = new; retailerDate = Date()
                }
            }
            .keyboardDoneAction(visible: inputFocus != nil, title: ledgerText("Done"), identifier: "ledgerFactsKeyboardDone") { inputFocus = nil }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ledgerText("Cancel")) { dismiss() }.disabled(model.saving) } }
            .interactiveDismissDisabled(model.saving)
    }
    private func dismissIfSaved() {
        if status == .saved { dismiss() }
    }

    private func checkoutImage(for terms: ShopBasis.RetailerTerms) -> some View {
        PriceImageReview(purpose: .checkout, currency: basis.currency, authorized: { status == .editing && terms == currentTerms }, acceptCheckout: { reviewed in
            guard status == .editing, terms == currentTerms else { return }
            screenshot = reviewed
            hasRetailerPreview = true
            retailerTotal = reviewed.displayedTotal.map { NSDecimalNumber(decimal: Decimal($0.minorUnits) / 100).stringValue } ?? ""
            retailerSource = pantryText("Checkout screenshot")
            includedCharges = reviewed.charges.filter { $0.inclusion == .included }.map { priceImageField($0.field) }.joined(separator: ", ")
            retailerDate = Date()
            evidenceTerms = terms
        })
    }
    private func review() {
        inputFocus = nil
        do {
            guard TimeZone(identifier: basis.timeZoneIdentifier) != nil else {
                validation = ledgerText("Enter a valid time zone, such as America/New_York.")
                return
            }
            basis.cap = try ComparisonModel.money(cap, currency: basis.currency)
            basis.fixedReserve = try ComparisonModel.money(reserve, currency: basis.currency)
            basis.knownFees = needsFreshEvidence ? nil : try ComparisonModel.money(fees, currency: basis.currency)
            if hasRetailerPreview && !needsFreshEvidence {
                guard !retailerSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    validation = shopText("Enter where you saw the retailer preview.")
                    return
                }
                let charges: [String]
                if let saved = original.basis.retailerPreview, currentTerms == original.basis.retailerTerms,
                   includedCharges == saved.includedCharges.joined(separator: ", ") {
                    charges = saved.includedCharges
                } else {
                    charges = includedCharges.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                basis.retailerPreview = LedgerRetailerPreview(total: try ComparisonModel.money(retailerTotal, currency: basis.currency), source: retailerSource,
                                                              capturedAt: retailerDate, includedCharges: charges, screenshot: screenshot)
            } else { basis.retailerPreview = nil }
            basis.slot = hasSlot ? slot : nil
            try basis.validate()
            guard status == .editing else { return }
            validation = nil
            reviewing = true
        } catch { validation = ledgerFormat("Use a nonnegative %@ amount with no more than two decimal places.", basis.currency.rawValue) }
    }
    private func imageSummary(_ screenshot: ReviewedCheckoutImage) -> some View {
        ForEach(screenshot.charges, id: \.field) { charge in
            VStack(alignment: .leading) {
                LabeledContent(priceImageField(charge.field), value: charge.amount.map(moneyText) ?? ledgerText("Unknown"))
                if !charge.line.wording.isEmpty { Text(verbatim: charge.line.wording) }
                if let reading = charge.line.reviewedReading { ReviewedImageWordingLabel(reading: reading) }
                if charge.field != .total { Text(priceImageInclusion(charge.inclusion)).font(.caption) }
            }
        }
    }

    private func summary(_ value: ShopBasis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(value.branch.isEmpty ? ledgerText("Store not set") : value.branch).font(.headline)
            Text(value.mode.ledgerLabel).font(.subheadline.weight(.medium))
            if let date = value.slot { Text(ledgerDate(date, zone: value.timeZoneIdentifier)) }
            else { Text(ledgerText("Date not set")); Text(value.timeZoneIdentifier) }
            Divider()
            if let cap = value.cap { Text("\(moneyText(cap)) · \(value.capScope.ledgerLabel)").font(.headline).monospacedDigit() }
            else { Text(ledgerText("No spending cap entered")); Text(value.capScope.ledgerLabel) }
            Text(ledgerText(value.capFirmness == .firm ? "Firm limit" : "Flexible limit"))
            Text(ledgerFormat("Fixed reserve: %@", value.fixedReserve.map(moneyText) ?? ledgerText("Unknown")))
            Divider()
            Text(ledgerFormat("Fees: %@", value.knownFees.map(moneyText) ?? ledgerText("Unknown")))
            if let preview = value.retailerPreview {
                Text(ledgerFormat("Retailer preview: %@", preview.total.map(moneyText) ?? ledgerText("Unknown")))
                    .font(.headline).monospacedDigit()
                Text(preview.source)
                if let screenshot = preview.screenshot { imageSummary(screenshot) }
                Text(ledgerDate(preview.capturedAt, zone: value.timeZoneIdentifier))
                if !preview.includedCharges.isEmpty {
                    Text(ledgerFormat("Included charges: %@", preview.includedCharges.joined(separator: ", ")))
                }
            } else { Text(ledgerFormat("Retailer preview: %@", ledgerText("Unknown"))) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}
