import CoreDomain
import LocalStore
import Observation
import SwiftUI

func quickGroceryText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "QuickGrocery")
}

func quickGroceryFormat(_ key: String, _ values: CVarArg...) -> String {
    String(format: quickGroceryText(key), locale: .current, arguments: values)
}

func groceryBuyingCount(_ count: Int, pending: Int) -> Text {
    let toBuy = quickGroceryFormat("%lld to buy", Int64(count))
    let summary = pending == 0 ? toBuy : toBuy + " · " + quickGroceryFormat("%lld to review", Int64(pending))
    return Text(verbatim: summary)
}

private struct ReviewedQuickGroceryDraftKey: EnvironmentKey {
    static let defaultValue: FirstListDraftVersion? = nil
}

private struct DirectListDictationKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var directListDictation: Bool {
        get { self[DirectListDictationKey.self] }
        set { self[DirectListDictationKey.self] = newValue }
    }

    var reviewedQuickGroceryDraft: FirstListDraftVersion? {
        get { self[ReviewedQuickGroceryDraftKey.self] }
        set { self[ReviewedQuickGroceryDraftKey.self] = newValue }
    }
}

/// One field writes to one immutable destination. Coalesce typing while a SQLite
/// write is in flight; version checks protect edits made in another window.
@MainActor @Observable final class QuickGroceryDraft {
    let shopID: UUID?
    let store: LedgerStore
    let owner: Data
    private(set) var text: String
    // A single Return freezes the word being saved. Further keystrokes
    // belong to this draft's next grocery, even before SQLite has a token.
    private(set) var nextEntry: String?
    var editorText: String { nextEntry ?? text }
    // A focused native editor accepts only deliberate replacements. Keep
    // this with the draft so completing a retried write also clears the field.
    private(set) var editorReplacement = 0

    func beginNextEntry() {
        if nextEntry == nil { nextEntry = "" }
    }

    func type(_ value: String, revision: Int64, originalSpelling: String? = nil, replacing: Bool = false) {
        if nextEntry != nil {
            nextEntry = value
        } else {
            update(value, revision: revision, originalSpelling: originalSpelling)
        }
        if replacing { editorReplacement &+= 1 }
    }

    // A second Return can arrive before the first transaction finishes.
    // Preserve the separator for batch review instead of joining the names.
    func retainLineBreakWhileSaving(busy: Bool, revision: Int64) -> Bool {
        guard (nextEntry != nil || busy), !editorText.isEmpty else { return false }
        type(editorText + "\n", revision: revision)
        return true
    }

    private enum InterruptedReturn { case unsubmitted, queuedForRetry }
    private var interruptedReturn: InterruptedReturn?

    /// A separate list draft needs review. Never present it with a stale
    /// single name while the shopper has already started a second one.
    var canHandOffToBulkReview: Bool { nextEntry?.isEmpty != false }

    func markInterruptedReturn(queuedForRetry: Bool) {
        guard nextEntry != nil else { return }
        interruptedReturn = queuedForRetry ? .queuedForRetry : .unsubmitted
    }

    func resumeInterruptedReturn(persona: Data, store: LedgerStore, revision: Int64) {
        guard self.store === store, owner == LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: shopID),
              let interruption = interruptedReturn, let following = nextEntry else { return }
        defer { if following != editorText { editorReplacement &+= 1 } }
        interruptedReturn = nil
        nextEntry = nil
        guard !following.isEmpty else { return }
        // A queued retry already owns the first grocery. Otherwise keep
        // both lines for review instead of concatenating two names.
        update(interruption == .queuedForRetry ? following : text + "\n" + following, revision: revision)
    }

    private(set) var isRestored = false
    private(set) var originalSpelling: String?
    private(set) var version: FirstListDraftVersion?
    private var saved: String
    private var writer: Task<Void, Never>?
    private(set) var failure: LedgerStoreError?

    init(shopID: UUID?, store: LedgerStore, owner: Data, record: StoredFirstListDraft?) throws {
        self.shopID = shopID
        self.store = store
        self.owner = owner
        version = record?.version
        if let record {
            guard record.version.workspaceID == store.workspaceID, record.version.owner == owner,
                  let wording = String(data: record.payload, encoding: .utf8) else { throw LedgerStoreError.corruptRecord }
            isRestored = !wording.isEmpty
            text = wording
            saved = wording
        } else {
            text = ""
            saved = ""
        }
    }

    var hasLocalEdits: Bool { nextEntry != nil || writer != nil || text != saved }

    func update(_ wording: String, revision: Int64, originalSpelling: String? = nil) {
        if text != wording {
            isRestored = false
            self.originalSpelling = originalSpelling
        }
        text = wording
        guard writer == nil else { return }
        failure = nil
        guard text != saved else { return }
        write(revision: revision)
    }

    /// The user may already be typing the next grocery when the first Add
    /// finishes. Adopt the text without interrupting focus or submitting it.
    func continueAfterFirstAdd(from previous: QuickGroceryDraft, persona: Data,
                               consumed: FirstListDraftVersion?, wording: String, revision: Int64) {
        guard let shopID, previous.shopID == nil, previous.store === store,
              owner == LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: shopID),
              previous.owner == LedgerStore.quickGroceryDraftOwner(persona: persona, shopID: nil),
              !hasLocalEdits, version == nil, text.isEmpty else { return }
        defer { if !editorText.isEmpty { editorReplacement &+= 1 } }
        if let following = previous.nextEntry, previous.text == wording, previous.version == consumed {
            previous.interruptedReturn = nil
            previous.nextEntry = nil
            update(following, revision: revision)
            return
        }
        guard previous.text != wording || previous.version != consumed else { return }
        text = previous.text
        originalSpelling = previous.originalSpelling
        write(revision: revision, previous: previous, consumed: consumed)
    }

    private func write(revision: Int64, previous: QuickGroceryDraft? = nil, consumed: FirstListDraftVersion? = nil) {
        writer = Task {
            defer { writer = nil }
            do {
                if let previous {
                    await previous.writer?.value
                    // SQLite moved any newer saved token in the same transaction
                    // as the first list. Keep even newer local keystrokes, but
                    // never replace a token written by a different editor.
                    if let moved = try await store.firstListDraft(owner: owner) {
                        guard moved.version.token == previous.version?.token,
                              let value = String(data: moved.payload, encoding: .utf8)
                        else { throw LedgerStoreError.operationConflict }
                        version = moved.version
                        saved = value
                    } else if previous.version != nil && previous.version != consumed {
                        throw LedgerStoreError.operationConflict
                    }
                }
                while text != saved {
                    let value = text
                    if value.isEmpty {
                        if let version { try await store.discardFirstListDraft(version) }
                        version = nil
                    } else {
                        guard value.utf8.count <= StagedListImport.maximumTextBytes else { throw LedgerStoreError.payloadTooLarge }
                        version = try await store.replaceFirstListDraft(owner: owner, expected: version,
                            baseRevision: revision, payload: Data(value.utf8))
                    }
                    saved = value
                }
            } catch {
                failure = (error as? LedgerStoreError) ?? .invalidInput
            }
        }
    }

    func prepareToSubmit(_ wording: String, revision: Int64) async -> Bool {
        guard wording == text else { return false }
        update(wording, revision: revision)
        await writer?.value
        guard wording == text else { return false }
        // A full draft table or an oversized paste can still use the normal Add
        // and review paths. SQLite clears only the last version actually saved.
        return (failure == nil && saved == wording) || failure == .payloadTooLarge
    }

    func committed(_ consumed: FirstListDraftVersion?, wording: String, revision: Int64) async {
        await writer?.value
        guard version == consumed else { return }
        version = nil
        let before = editorText
        if text == wording {
            text = nextEntry ?? ""
            interruptedReturn = nil
            nextEntry = nil
            isRestored = false
            originalSpelling = nil
        }
        saved = ""
        update(text, revision: revision)
        if before != editorText { editorReplacement &+= 1 }
    }
}

/// The parent keeps a secondary route for workspaces without an active quick-entry field.
struct ShopListLinkProvided: PreferenceKey {
    static let defaultValue: UUID? = nil
    static func reduce(value: inout UUID?, nextValue: () -> UUID?) {
        if let shop = nextValue() { value = shop }
    }
}

private struct QuickGroceryKeyboardAvailability: Equatable {
    let canAdd: Bool
    let canPaste: Bool?
}

private struct QuickGroceryKeyboardActions {
    let fieldID: UUID
    let availability: QuickGroceryKeyboardAvailability
    let add: () -> Void
    let paste: (() -> Void)?
    let done: () -> Void
}

@Observable private final class QuickGroceryKeyboard {
    var actions: QuickGroceryKeyboardActions?

    func clear(fieldID: UUID) {
        if actions?.fieldID == fieldID { actions = nil }
    }
}

/// The scroll container reserves room for these actions as the keyboard moves.
struct QuickGroceryKeyboardInset: ViewModifier {
    @State private var keyboard = QuickGroceryKeyboard()

    func body(content: Content) -> some View {
        content.environment(keyboard).safeAreaInset(edge: .bottom, spacing: 0) {
            if let actions = keyboard.actions {
                HStack {
                    if let paste = actions.paste {
                        Button(action: paste) {
                            Image(systemName: "text.badge.plus")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(ledgerText("Type or paste a list"))
                        .accessibilityIdentifier("quickGrocery.keyboardPaste")
                        .disabled(actions.availability.canPaste != true)
                    }
                    Button(action: actions.done) {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(ledgerText("Done"))
                    .accessibilityIdentifier("quickGrocery.keyboardDone")
                    Spacer()
                    Button(action: actions.add) {
                        // Keep the keyboard row to one line. At very large
                        // sizes a wrapped “Agregar” can cover the editor.
                        ViewThatFits(in: .horizontal) {
                            Label(quickGroceryText("Add"), systemImage: "plus").fixedSize()
                            Text(quickGroceryText("Add")).fixedSize()
                            Image(systemName: "plus.circle.fill")
                        }
                        .font(.body.weight(.semibold))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(quickGroceryText("Add grocery"))
                    .accessibilityIdentifier("quickGrocery.keyboardAdd")
                    .accessibilityShowsLargeContentViewer()
                    .disabled(!actions.availability.canAdd)
                }
                .padding(.horizontal)
                .background(.bar)
            }
        }
    }
}

/// This entry exists only on the adult's local Shop and private ledger surfaces.
/// Household requests continue through the household inbox and approval flow.
struct LedgerQuickGroceryEntry: View {
    private var dinnerPantry = ShoppingDinnerPantry()
    @ObservedObject var model: LedgerModel
    let prominent: Bool
    let compactList: Bool
    let openBatch: (() -> Void)?
    let onReuse: (() -> Void)?
    let openInStore: ((UUID) -> Void)?

    init(model: LedgerModel, prominent: Bool = false, compactList: Bool = false,
         openBatch: (() -> Void)? = nil, onReuse: (() -> Void)? = nil, openInStore: ((UUID) -> Void)? = nil) {
        self.model = model
        self.prominent = prominent
        self.compactList = compactList
        self.openBatch = openBatch
        self.onReuse = onReuse
        self.openInStore = openInStore
    }

    static func destinationTitle(list: String?, householdMember: Bool) -> String {
        if let list {
            return householdMember ? ledgerFormat("Private list · %@", list) : list
        }
        return householdMember ? quickGroceryText("Add to my private list") : ledgerText("Shopping list")
    }

    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var household: HouseholdModel
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene

    var body: some View {
        if !model.hasPendingLedgerDeletion, UIApplication.shared.isProtectedDataAvailable,
           child?.presented != true, household.projection?.grantId == nil,
           let identity = CapturePrivateIdentity.current(access: access, household: household) {
            if let owner = try? firstListOwner(identity), let workspaceID = model.sourceWorkspaceID {
                let available = scene == .active && model.firstListStore != nil
                let shop = prominent && available ? model.shop : nil
                let dinner = shop.map { dinnerPantry.status(in: $0, ledger: model) }
                let activeRows = shop.map {
                    model.workspace.listLayout.groups(shop: $0, excluding: dinner?.excludedFromBuying ?? []).flatMap(\.lines)
                } ?? []
                QuickGroceryField(model: model, workspaceID: workspaceID, owner: owner, prominent: prominent,
                    compactList: compactList, openBatch: openBatch, onReuse: onReuse, openInStore: openInStore,
                    available: available,
                    householdMember: household.projection != nil, dinner: dinner, activeRows: activeRows,
                    progress: shop.map { ShopPickingProgress(remaining: activeRows.count, picked: $0.inStorePickedLines) },
                    authorize: {
                    UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active &&
                    child?.presented != true && household.projection?.grantId == nil &&
                    CapturePrivateIdentity.current(access: access, household: household) == identity &&
                    model.sourceWorkspaceID == workspaceID && model.firstListStore != nil && !model.hasPendingLedgerDeletion
                }).id(EntryOwner(persona: owner, workspace: workspaceID))
                    .opacity(available ? 1 : 0)
                    .frame(height: available ? nil : 0)
                    .accessibilityHidden(!available)
                    .allowsHitTesting(available)
            }
            if prominent, scene == .active, model.shop == nil || model.firstListStore == nil || model.sourceWorkspaceID == nil,
               model.needsListSaveRecovery {
                LedgerSaveStatus(model: model)
            }
        }
    }

    private struct EntryOwner: Hashable { let persona: Data; let workspace: UUID }
}

/// On iOS 17, SwiftUI's vertical TextField can reapply an earlier value
/// between fast keystrokes while the list is refreshing. Keep the native
/// text view in charge of editing and send each change to the same draft.
private struct GroceryEditor17: UIViewRepresentable {
    // Read from the live draft inside the delegate. A SwiftUI binding's
    // render-time value can predate the last keystroke or Return.
    let value: () -> String
    let change: (String) -> Void
    let destination: QuickGroceryDraft?
    let replacement: Int
    @Binding var focus: Bool
    let maximumLines: Int
    let spokenName: String
    let submit: () -> Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    final class Coordinator: NSObject, UITextViewDelegate {
        var editor: GroceryEditor17
        init(_ editor: GroceryEditor17) { self.editor = editor }

        func textViewDidBeginEditing(_ view: UITextView) { editor.focus = true }
        func textViewDidEndEditing(_ view: UITextView) { editor.focus = false }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText string: String) -> Bool {
            guard string == "\n", view.markedTextRange == nil, range.length == 0,
                  range.location == view.text.utf16.count else { return true }
            if editor.submit() {
                view.text = editor.value()
                view.invalidateIntrinsicContentSize()
            }
            return false
        }
        func textViewDidChange(_ view: UITextView) {
            editor.change(view.text)
            view.invalidateIntrinsicContentSize()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.accessibilityIdentifier = "quickGrocery.name"
        view.isAccessibilityElement = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.backgroundColor = .clear
        view.textColor = UIColor(Theme.ink)
        view.autocorrectionType = .no
        view.returnKeyType = .done
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        let previous = context.coordinator.editor
        let replaced = previous.destination !== destination || previous.replacement != replacement
        if replaced && view.markedTextRange != nil {
            // End composition on the old text before installing a new
            // destination. Its final input must not be sent to the next list.
            view.delegate = nil
            view.unmarkText()
            view.delegate = context.coordinator
        }
        context.coordinator.editor = self
        view.accessibilityLabel = spokenName
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        if view.font != font { view.font = font }
        if view.isEditable != isEnabled { view.isEditable = isEnabled }
        // A refresh from an earlier draft write can arrive between native
        // key events. The active text view owns typing until a deliberate
        // replacement (a suggestion, another list or a restored entry).
        if replaced || (!view.isFirstResponder && view.markedTextRange == nil) {
            let current = value()
            if view.text != current { view.text = current }
        }
        if !focus && view.isFirstResponder { view.resignFirstResponder() }
        if focus && !view.isFirstResponder && view.window != nil && view.isEditable {
            view.becomeFirstResponder()
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, let font = uiView.font else { return nil }
        let line = ceil(font.lineHeight)
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(line * CGFloat(maximumLines), max(line, height)))
    }
}

private struct QuickGroceryField: View {
    @ObservedObject var model: LedgerModel
    let workspaceID: UUID
    let owner: Data
    let prominent: Bool
    let compactList: Bool
    let openBatch: (() -> Void)?
    let onReuse: (() -> Void)?
    let openInStore: ((UUID) -> Void)?
    let available: Bool
    let householdMember: Bool
    let dinner: ShoppingDinnerPantry.Status?
    let activeRows: [ShoppingLine]
    let progress: ShopPickingProgress?
    let authorize: @MainActor () -> Bool
    @Environment(\.grocerySpeechPermission) private var speechPermission
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(QuickGroceryKeyboard.self) private var keyboard: QuickGroceryKeyboard?
    @State private var feedbackTick = 0
    @State private var keyboardFieldID = UUID()
    @State private var draft: QuickGroceryDraft?
    @State private var loadFailed = false
    @State private var loadAttempt = 0
    private var currentDraft: QuickGroceryDraft? {
        if let draft, draft.shopID == model.shop?.id, draft.store === model.firstListStore { return draft }
        // Publishing the first grocery also publishes the new list ID. Never
        // disable a focused text field for the frame between those two updates.
        guard let next = submitted?.newListDraft, next.shopID == model.shop?.id,
              next.store === model.firstListStore else { return nil }
        return next
    }
    private var text: String { currentDraft?.editorText ?? "" }
    private struct DraftQuery: Hashable {
        let shopID: UUID?
        let store: ObjectIdentifier?
        let attempt: Int
    }
    @State private var recent: [String] = []
    @State private var visible = false
    @State private var submitting = false
    private struct Submission {
        let preview: StagedListImport
        let workspaceRevision: Int64
        let wording: String
        let draft: QuickGroceryDraft
        let version: FirstListDraftVersion?
        let newListDraft: QuickGroceryDraft?
    }
    @State private var submitted: Submission?
    @State private var receipt: GroceryImportUndo?
    @State private var continueTyping = false
    @State private var review: Review?
    @FocusState private var fieldFocused: Bool
    // A FocusState with no SwiftUI .focused field resets on iOS 17.
    // The text view delegate supplies actual keyboard focus on that OS.
    @State private var editorFocused: Bool = false
    private var editing: Bool {
        get {
            if #available(iOS 18, *) { return fieldFocused }
            return editorFocused
        }
        nonmutating set {
            if #available(iOS 18, *) { fieldFocused = newValue }
            else { editorFocused = newValue }
        }
    }
    private enum EntryKeyboard { case hidden, visible, dismissing }
    @State private var entryKeyboard = EntryKeyboard.hidden

    // Keep the field, receipt and trip action in their current positions while
    // the keyboard slides away. A hardware keyboard has no transition to wait for.
    private var entryLayoutActive: Bool { editing || entryKeyboard == .dismissing }

    private func dismissKeyboard() {
        continueTyping = false
        if entryKeyboard == .visible { entryKeyboard = .dismissing }
        editing = false
    }

    private struct Review: Identifiable {
        let id = UUID()
        let shopID: UUID?
        let text: String
        let preview: StagedListImport?
        let draft: QuickGroceryDraft
        let version: FirstListDraftVersion?
        var startsDictation = false
    }
    private var confirmedBatch: LedgerImportBatch? {
        guard let receipt, let shop = model.shop,
              receipt.isCurrent(in: shop, workspaceID: model.sourceWorkspaceID, workspaceRevision: model.revision)
        else { return nil }
        return shop.importBatches.last { $0.id == receipt.batchID && $0.undoneAt == nil }
    }
    private var populated: Bool { model.shop?.lines.contains(where: { !$0.isTrashed && !$0.isHandled }) == true }

    private var listTitle: String {
        let title = model.shop.map { privateListLabel($0, among: model.workspace.shops) }
        return LedgerQuickGroceryEntry.destinationTitle(list: title, householdMember: householdMember)
    }
    private var busy: Bool { submitting || model.saving || model.hasPendingSave }
    private var suggestions: [String] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Array(recent.lazy.filter { query.isEmpty || $0.lowercased().hasPrefix(query) }.prefix(4))
    }
    private var emptyLineHeight: CGFloat? {
        guard text.isEmpty else { return nil }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        return ceil(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight)
    }

    private func groceryReturn() -> Bool {
        guard authorize(), let draft = currentDraft else { return false }
        if draft.retainLineBreakWhileSaving(busy: busy, revision: model.revision) { return true }
        submit(keepKeyboard: true)
        return draft.nextEntry != nil
    }

    private var groceryInput: Binding<String> {
        Binding(get: { text }, set: { updated in
            // Only a trailing Return can add a grocery. A paste that
            // separates two names in the middle stays available for review.
            if updated.utf8.count == text.utf8.count + 1, updated == text + "\n" {
                _ = groceryReturn()
                return
            }
            edit(updated, fromKeyboard: true)
        })
    }

    private func edit(_ updated: String, originalSpelling: String? = nil, fromKeyboard: Bool = false) {
        guard authorize(), let draft = currentDraft, draft.editorText != updated else { return }
        receipt = nil
        draft.type(updated, revision: model.revision, originalSpelling: originalSpelling, replacing: !fromKeyboard)
    }

    private var showsBrandedLink: Bool {
        prominent && !typeSize.isAccessibilitySize && model.shop != nil && !entryLayoutActive
    }

    private var compactEntry: Bool { compactList && !typeSize.isAccessibilitySize }
    private var largeListEntry: Bool { compactList && typeSize.isAccessibilitySize }

    private var entryLabel: String {
        quickGroceryText(currentDraft?.isRestored == true ? "Add a grocery · Restored draft" : "Add a grocery")
    }

    var body: some View {
        let shop = prominent ? model.shop : nil
        VStack(alignment: .leading, spacing: 8) {
            if prominent {
                // On a small phone the generic two-line heading can hide the
                // insertion point behind the keyboard. Keep custom list names.
                if !entryLayoutActive || typeSize < .accessibility4 ||
                    (model.shop != nil && listTitle != ledgerText("Shopping list")) {
                    listHeading
                }
                if let shop, let openInStore, !entryLayoutActive {
                    ShopTripAction(shop: shop, progress: progress) { id in
                        guard authorize(), model.shop?.id == id else { return }
                        openInStore(id)
                    }
                }
            } else if householdMember {
                Text(listTitle)
                    .font(.headline).accessibilityAddTraits(.isHeader)
            }
            if prominent || compactEntry {
                VStack(alignment: .leading, spacing: compactEntry ? 0 : 5) {
                    groceryEntry
                    if compactEntry {
                        compactOptions
                    } else if !entryLayoutActive || typeSize.isAccessibilitySize {
                        entryOptions
                    }
                }
                .shopPaper(verticalInset: compactEntry ? 6 : 14)
            } else {
                groceryEntry.fixedSize(horizontal: false, vertical: largeListEntry)
            }
            if editing && !busy, let draft = currentDraft {
                let original = draft.originalSpelling
                let wording = draft.text
                if let replacement = original ?? QuickGrocery.suggestedSpelling(for: wording, recentNames: recent) {
                    Button {
                        guard currentDraft === draft, text == wording else { return }
                        edit(replacement, originalSpelling: original == nil ? wording : nil)
                    } label: {
                        Text(quickGroceryFormat(original == nil ? "Did you mean “%@”?" : "Restore “%@”", replacement))
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier(original == nil ? "quickGrocery.suggestSpelling" : "quickGrocery.restoreSpelling")
                }
            }
            // Keep the latest addition and Undo beside the field while the keyboard is open.
            if entryLayoutActive || !prominent { addReceipt }
            if prominent && typeSize.isAccessibilitySize && !entryLayoutActive { privacyLabel }
            if prominent, model.shop == nil, entryLayoutActive || typeSize.isAccessibilitySize { offlineLabel }
            if loadFailed || currentDraft?.failure != nil {
                let reopen = loadFailed || currentDraft?.failure == .operationConflict
                Text(ledgerText(loadFailed ? "Draft unavailable" : reopen ? "This draft changed or expired. Reopen it to review the saved version." :
                        "Draft could not be saved. Keep this screen open or reopen the saved version."))
                    .foregroundStyle(Theme.warning)
                Button(ledgerText(reopen ? "Reopen" : "Retry saving draft")) {
                    guard authorize() else { return }
                    if reopen { draft = nil; loadAttempt += 1 }
                    else { currentDraft?.update(text, revision: model.revision) }
                }.buttonStyle(.borderless).frame(minHeight: 44)
            }
            if entryLayoutActive {
                Button(action: dismissKeyboard) {
                    Label(quickGroceryText("Dismiss keyboard"), systemImage: "keyboard.chevron.compact.down")
                        .font(.subheadline).frame(minHeight: 44)
                }.buttonStyle(.borderless).accessibilityIdentifier("quickGrocery.dismissKeyboard")
            }
            if editing && !suggestions.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(suggestions, id: \.self) { name in
                            Button(name) { edit(name) }
                                .buttonStyle(.bordered)
                                .accessibilityLabel(quickGroceryFormat("Use recent grocery %@", name))
                        }
                    }
                }
            }
            if let name = QuickGrocery.plainName(text) {
                QuickGroceryAtHome(name: name, branch: model.shop?.basis.branch ?? "", ledgerWorkspaceID: workspaceID,
                                   authorize: authorize, addingDisabled: busy, keepOnList: { submit() })
            }
            if prominent && entryLayoutActive && !typeSize.isAccessibilitySize { entryOptions }
            if prominent, !entryLayoutActive, text.isEmpty || submitting, !model.isRecoveredCopy {
                GroceryStarterButtons(recent: recent, listed: model.shop?.lines.filter { !$0.isTrashed }.map(\.name) ?? []) { name in
                    guard authorize(), !busy, text.isEmpty, currentDraft != nil else { return }
                    edit(name)
                    submit()
                }
                .disabled(busy || currentDraft == nil || loadFailed || currentDraft?.failure != nil)
            }
            if let shop, let dinner {
                ShopGroceryPreview(model: model, shop: shop, dinner: dinner, activeRows: activeRows,
                    showsListLink: confirmedBatch == nil && !showsBrandedLink, authorize: authorize,
                    didCheck: { feedbackTick += 1 })
                    .id(shop.id)
                    .discardReminders(model: model, shopID: shop.id)
                    .preference(key: ShopListLinkProvided.self, value: available ? shop.id : nil)
                // Checking a grocery advances the revision and dismisses an earlier
                // add receipt. While shopping, keep it below the preview's tap targets.
                if !entryLayoutActive { addReceipt }
            }
            if let shop, !entryLayoutActive {
                ListCostLink(model: model, shop: shop)
            }
            if !prominent && !compactList { dictateButton }
        }
        .task(id: DraftQuery(shopID: model.shop?.id, store: available ? model.firstListStore.map(ObjectIdentifier.init) : nil, attempt: loadAttempt)) {
            await restoreDraft()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            reconcileReturn()
            if currentDraft == nil { loadAttempt += 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            if editing { entryKeyboard = .visible }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            entryKeyboard = .hidden
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            entryKeyboard = .hidden
        }
        .task(id: entryKeyboard) {
            guard entryKeyboard == .dismissing else { return }
            // UIKit can omit didHide during an interrupted presentation.
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            if !Task.isCancelled && entryKeyboard == .dismissing { entryKeyboard = .hidden }
        }
        .onAppear { visible = true }
        .onDisappear {
            entryKeyboard = .hidden
            visible = false
            keyboard?.clear(fieldID: keyboardFieldID)
        }
        .onChange(of: keyboardAvailability, initial: true) { _, availability in
            // Publishing fresh closures through focused values made the field and inset
            // invalidate each other during focus. Only update this screen's controls on transitions.
            if let availability {
                keyboard?.actions = QuickGroceryKeyboardActions(fieldID: keyboardFieldID, availability: availability,
                    add: { submit() }, paste: openBatch == nil ? nil : prepareBatch, done: dismissKeyboard)
            } else {
                keyboard?.clear(fieldID: keyboardFieldID)
            }
        }
        .onChange(of: available) { _, ready in
            if ready { reconcileReturn() }
        }
        .onChange(of: available && (editing || prominent) ? model.revision : nil, initial: true) { _, revision in
            recent = revision == nil ? [] : QuickGrocery.recentNames(in: model.workspace)
        }
        .onChange(of: model.revision, initial: true) { _, _ in finishCommittedEntry() }
        .onChange(of: model.workspace.selectedShopID) { old, next in
            guard old != nil || next != submitted?.preview.shopID else { return }
            if let receipt, model.shop?.importBatches.contains(where: { $0.id == receipt.batchID }) == true { return }
            receipt = nil; submitted = nil; review = nil
        }
        .sheet(item: $review) { original in
            NavigationStack {
                if authorize(), model.shop?.id == original.shopID {
                    if let id = original.shopID {
                        LedgerImportView(model: model, shopID: id, prefill: original.text, initialPreview: original.preview,
                            authorizeEntry: { authorize() && model.shop?.id == id },
                            onSaved: { _ in finishReview(original) })
                    } else {
                        FirstListEntry(model: model, prefill: original.text,
                            authorizeEntry: { authorize() && model.shop == nil }) { _ in finishReview(original) }
                    }
                }
            }
            .environment(\.directListDictation, original.startsDictation)
            .environment(\.reviewedQuickGroceryDraft, original.version)
        }
    }

    private var compactOptions: some View {
        HStack(spacing: 8) {
            if openBatch != nil {
                Button(action: prepareBatch) {
                    Label(shopText("Paste"), systemImage: "text.badge.plus")
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(ledgerText("Type or paste a list"))
                .accessibilityHint(ledgerText("Review several groceries before adding them."))
                .accessibilityIdentifier("ledgerImport")
                .disabled(currentDraft == nil || busy)
                Spacer(minLength: 0)
            }
            dictateButton
            if let onReuse {
                Spacer(minLength: 0)
                Button {
                    guard authorize(), !busy else { return }
                    editing = false
                    onReuse()
                } label: {
                    Label(shopText("Reuse"), systemImage: "list.bullet.rectangle")
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(ledgerText("Reuse a list"))
                .accessibilityHint(ledgerText("Choose from saved kits, standing items or past trips."))
                .accessibilityIdentifier("ledger.reuseList")
                .disabled(busy)
            }
        }
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.leading)
        .buttonStyle(.borderless)
    }

    private var entryOptions: some View {
        let stacked = typeSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if openBatch != nil { batchEntry(compact: !stacked) }
            if !stacked { Spacer(minLength: 0) }
            dictateButton
        }
        .font(.subheadline.weight(.medium))
        .multilineTextAlignment(.leading)
    }

    private var dictateButton: some View {
        Button {
            guard authorize(), let draft = currentDraft, !busy else { return }
            let selected = model.shop?.id, wording = draft.text
            editing = false
            submitting = true
            Task {
                defer { submitting = false }
                do {
                    if let speechPermission { try await OnDeviceSpeechCapture.prepareGroceryPermissions(speechPermission) }
                } catch { return } // A changed or locked workspace cancelled the route.
                guard visible, authorize(), selected == model.shop?.id, await draft.prepareToSubmit(wording, revision: model.revision), authorize(),
                      currentDraft === draft, selected == model.shop?.id else { return }
                review = Review(shopID: selected, text: wording, preview: nil, draft: draft,
                    version: draft.version, startsDictation: true)
            }
        } label: {
            Label((prominent && typeSize < .xxLarge) || compactEntry ? shopText("Dictate") : captureText("Dictate on this iPhone"), systemImage: "mic")
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(busy || currentDraft == nil)
        .accessibilityLabel(captureText("Dictate on this iPhone"))
        .accessibilityIdentifier("quickGrocery.dictate")
    }

    @ViewBuilder private func groceryName(maximumLines: Int) -> some View {
        let prompt = Text(quickGroceryText(compactEntry ? "Add a grocery" : "Grocery")).foregroundStyle(Theme.secondary)
        let spokenName = currentDraft?.isRestored == true ? entryLabel : quickGroceryText("Grocery name")
        if #available(iOS 18, *) {
            TextField(quickGroceryText("Grocery name"), text: groceryInput, prompt: prompt, axis: .vertical)
                .textFieldStyle(.plain).font(.body)
                .autocorrectionDisabled()
                .lineLimit(1...maximumLines)
                .fixedSize(horizontal: false, vertical: !text.isEmpty)
                .frame(height: emptyLineHeight)
                .focused($fieldFocused)
                .submitLabel(.done).onSubmit { submit(keepKeyboard: true) }
                .accessibilityLabel(spokenName)
                .accessibilityIdentifier("quickGrocery.name")
        } else {
            // UIKit reports Return separately. A pasted block which differs
            // by one newline must stay text and never submit the old name.
            let target = currentDraft
            GroceryEditor17(value: { target?.editorText ?? "" }, change: { value in
                                guard currentDraft === target else { return }
                                edit(value, fromKeyboard: true)
                            },
                            destination: target, replacement: target?.editorReplacement ?? 0,
                            focus: $editorFocused, maximumLines: maximumLines, spokenName: spokenName,
                            submit: { currentDraft === target && groceryReturn() })
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        prompt.font(.body).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
    }

    private var groceryEntry: some View {
        // The field supplies its own spoken name. Leave space for two
        // editable lines above a small phone's keyboard at the largest sizes.
        let needsSpace = entryLayoutActive && typeSize >= .accessibility4
        return VStack(alignment: .leading, spacing: 3) {
            if (!compactList && !needsSpace) || currentDraft?.isRestored == true {
                Text(verbatim: entryLabel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    // The native editor below provides the spoken name and restored-draft status.
                    .accessibilityRepresentation { EmptyView() }
            }
            let stackEntry = largeListEntry || typeSize >= .accessibility3 || (typeSize.isAccessibilitySize && model.shop == nil)
            let layout = stackEntry ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                groceryName(maximumLines: needsSpace ? 2 : 3)
                    .onChange(of: editing) { _, focused in
                        if focused && entryKeyboard == .dismissing { entryKeyboard = .visible }
                        if focused && !continueTyping { receipt = nil }
                    }
                    .disabled(currentDraft == nil)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .background {
                        let border = RoundedRectangle(cornerRadius: 12)
                        border.fill(Theme.surface)
                            .overlay {
                                border.strokeBorder(editing ? Theme.focus : Theme.controlEdge,
                                                    lineWidth: editing || contrast == .increased ? 2 : 1)
                            }
                            // Paint behind the native control; no decoration should own its accessibility hit.
                            .onTapGesture { editing = true }
                            .accessibilityRepresentation { EmptyView() }
                    }
                HStack(spacing: 8) {
                    Button(quickGroceryText("Add")) { submit() }
                        .buttonStyle(PrimaryAction(journal: true)).fixedSize(horizontal: true, vertical: largeListEntry)
                        .accessibilityLabel(quickGroceryText("Add grocery"))
                        .accessibilityHint(quickGroceryFormat("For the list “%@”.", model.shop.map { privateListLabel($0, among: model.workspace.shops) } ?? ledgerText("Shopping list")))
                        .accessibilityIdentifier("quickGrocery.add")
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
                    if largeListEntry {
                        // Keep dictation beside Add, leaving room for the first grocery.
                        Spacer(minLength: 0)
                        dictateButton.labelStyle(.iconOnly)
                            .accessibilityShowsLargeContentViewer()
                    } else if stackEntry && prominent {
                        Spacer(minLength: 0)
                        ShopPear(pose: pearPose, size: 50, acknowledgement: feedbackTick)
                    }
                }
            }
        }
    }

    private var listHeading: some View {
        Group {
            if showsBrandedLink {
                RestorableShoppingListLink { headingContent.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            } else {
                // The empty list has no whole-card action. Keep the heading,
                // privacy and offline messages on their own text bounds.
                headingContent
                    .accessibilityElement(children: .contain)
            }
        }
        // Remain mounted when the first add converts the title into a list link.
        .overlay(alignment: .trailing) {
            if !typeSize.isAccessibilitySize {
                ShopPear(pose: pearPose, size: pearSize, acknowledgement: feedbackTick)
                    .padding(.trailing, showsBrandedLink ? 34 : 10)
            }
        }
        .sensoryFeedback(.selection, trigger: feedbackTick)
    }

    private var pearSize: CGFloat {
        if entryLayoutActive { return 44 }
        return model.shop == nil ? 94 : 80
    }

    private var pearPose: ShopPear.Pose {
        if progress?.nextStep == .basket && dinner?.pending.isEmpty != false { return .checked }
        return populated ? .list : .cart
    }

    private var privacyLabel: some View {
        Label(quickGroceryText("Private on this iPhone"), systemImage: "lock")
            .font(.footnote.weight(.medium)).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var offlineLabel: some View {
        Text(quickGroceryText("Works offline without an account."))
            .font(.footnote).foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("quickGrocery.firstDestination")
    }

    private var headingContent: some View {
        let compact = entryLayoutActive || typeSize.isAccessibilitySize
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                let genericList = showsBrandedLink && listTitle == ledgerText("Shopping list")
                if showsBrandedLink && !genericList {
                    Text(ledgerText("Open shopping list"))
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.action)
                }
                Text(verbatim: genericList ? ledgerText("Open shopping list") : listTitle)
                    .marketJournalTitle(model.shop == nil && !entryLayoutActive ? .largeTitle : .title2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("quickGrocery.destinationTitle")
                if !compact {
                    privacyLabel
                    if model.shop == nil { offlineLabel }
                }
                if let progress {
                    let total = progress.remaining + progress.checked
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        groceryBuyingCount(progress.remaining, pending: dinner?.pendingIDs.count ?? 0)
                            .accessibilityIdentifier("shop.outstandingCount")
                        if !compact && total > 0 {
                            Text(verbatim: "·").accessibilityHidden(true)
                            Text(verbatim: progress.checked == 1 ? shopText("1 checked") : shopFormat("%lld checked", Int64(progress.checked)))
                        }
                    }
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    if !compact && total > 0 {
                        ProgressView(value: Double(progress.checked), total: Double(total))
                            .tint(Theme.action).accessibilityHidden(true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0).frame(width: pearSize, height: pearSize)
            }
            if showsBrandedLink {
                Image(systemName: "chevron.forward").font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.action).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, compact ? 0 : 14).padding(.vertical, compact ? 0 : 9)
        .background {
            if !compact {
                LinearGradient(colors: [Theme.surface, Theme.selection],
                               startPoint: model.shop == nil ? .center : .leading, endPoint: .trailing)
                    .clipShape(RoundedRectangle(cornerRadius: 23, style: .continuous))
            }
        }
    }

    private var keyboardAvailability: QuickGroceryKeyboardAvailability? {
        guard visible, editing, available, typeSize.isAccessibilitySize else { return nil }
        return QuickGroceryKeyboardAvailability(canAdd: !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            canPaste: openBatch == nil ? nil : currentDraft != nil && !busy)
    }

    private func batchEntry(compact: Bool) -> some View {
        Button(action: prepareBatch) {
            Label(ledgerText("Type or paste a list"), systemImage: "text.badge.plus")
                .font(compact ? .subheadline : .body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: compact ? nil : .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless).disabled(currentDraft == nil || busy)
        .accessibilityLabel(ledgerText("Type or paste a list"))
        .accessibilityIdentifier("shop.addFirstList")
    }

    private func prepareBatch() {
        guard let openBatch, let draft = currentDraft, authorize(), !busy else { return }
        editing = false
        Task {
            guard await draft.prepareToSubmit(draft.text, revision: model.revision), draft.failure == nil,
                  currentDraft === draft, authorize(), !busy else { return }
            openBatch()
        }
    }

    private func reconcileReturn() {
        guard authorize(), let store = model.firstListStore else { return }
        finishCommittedEntry(announce: false)
        currentDraft?.resumeInterruptedReturn(persona: owner, store: store, revision: model.revision)
    }

    private func restoreDraft() async {
        guard available, authorize(), let store = model.firstListStore else { return }
        reconcileReturn()
        let id = model.shop?.id
        if currentDraft?.hasLocalEdits == true { return }
        let previous = currentDraft
        let priorVersion = previous?.version
        let key = LedgerStore.quickGroceryDraftOwner(persona: owner, shopID: id)
        do {
            let record = try await store.firstListDraft(owner: key)
            guard !Task.isCancelled, authorize(), model.shop?.id == id, model.firstListStore === store,
                  currentDraft === previous, currentDraft?.version == priorVersion, currentDraft?.hasLocalEdits != true else { return }
            loadFailed = false
            if let previous, previous.version == record?.version { return }
            draft = try QuickGroceryDraft(shopID: id, store: store, owner: key, record: record)
        } catch {
            if !Task.isCancelled, authorize(), model.shop?.id == id { loadFailed = true }
        }
    }

    private func finishReview(_ original: Review) {
        review = nil
        Task { await original.draft.committed(original.version, wording: original.text, revision: model.revision) }
    }

    private func addedMessage(_ item: String, to shop: ShoppingLedger) -> String {
        let title = privateListLabel(shop, among: model.workspace.shops)
        if title == ledgerText("Shopping list") {
            return quickGroceryFormat("Added %@ to your shopping list.", item)
        }
        return quickGroceryFormat("Added %@ to the list “%@”.", item, title)
    }

    @ViewBuilder private var addReceipt: some View {
        if let receipt, let shop = model.shop, let batch = confirmedBatch {
            let compact = !typeSize.isAccessibilitySize && (!prominent || showsBrandedLink)
            let layout = compact ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            layout {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                    Text(verbatim: addedMessage(batch.originalText, to: shop))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("quickGrocery.added")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.onSelection)
                .frame(maxWidth: .infinity, alignment: .leading)
                let actions = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 16))
                actions {
                    Button {
                        Task {
                            if await model.editShop(key: "undo-quick-\(batch.id)", shopID: shop.id,
                                authorize: {
                                    guard authorize(), let selected = model.shop else { return false }
                                    return receipt.isCurrent(in: selected, workspaceID: model.sourceWorkspaceID,
                                                             workspaceRevision: model.revision)
                                }, { current in
                                    try receipt.apply(to: &current, workspaceID: model.sourceWorkspaceID,
                                                      workspaceRevision: model.revision)
                                }) { self.receipt = nil }
                        }
                    } label: {
                        Text(quickGroceryText("Undo")).underline()
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(Theme.onSelection)
                    .accessibilityLabel(quickGroceryFormat("Undo adding %@", batch.originalText))
                    .disabled(busy).accessibilityIdentifier("quickGrocery.undo")
                    .preference(key: QuickGroceryReceiptBatch.self, value: batch.id)
                    if prominent && !showsBrandedLink {
                        RestorableShoppingListLink {
                            Text(quickGroceryText("View shopping list")).underline()
                                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(Theme.onSelection)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, compact ? 5 : 3)
            .background(Theme.selection, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func submit(keepKeyboard: Bool = false) {
        guard authorize(), !busy, let draft = currentDraft, draft.nextEntry == nil,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let selectedID = model.shop?.id
        let shop = model.shop ?? ShoppingLedger(title: ledgerText("Shopping list"))
        let original = text
        let staged = try? QuickGrocery.stage(original, in: shop)
        if keepKeyboard, staged != nil { draft.beginNextEntry() }
        submitting = true
        continueTyping = keepKeyboard
        if !keepKeyboard {
            editing = false
            // UIKit can restore the text view as first responder after returning to Shop.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        Task {
            var committed = false
            defer {
                if !committed {
                    // Mark the original draft even when the app is inactive.
                    // Only the same authorized editor may write it again.
                    draft.markInterruptedReturn(queuedForRetry: submitted?.draft === draft && model.hasPendingSave)
                    if currentDraft === draft { reconcileReturn() }
                }
                submitting = false
            }
            guard await draft.prepareToSubmit(original, revision: model.revision),
                  authorize(), currentDraft === draft, model.shop?.id == selectedID else { return }
            let version = draft.version
            guard let preview = staged else {
                editing = false
                review = Review(shopID: selectedID, text: original,
                    preview: selectedID == nil ? nil : try? shop.stageImport(text: original, reviewPackageCounts: true), draft: draft, version: version)
                return
            }
            if selectedID == nil {
                do {
                    let bulk = try await draft.store.firstListDraft(owner: owner)
                    guard authorize(), currentDraft === draft, model.shop == nil else { return }
                    if bulk != nil {
                        editing = false
                        guard draft.canHandOffToBulkReview else { return }
                        review = Review(shopID: nil, text: original, preview: nil, draft: draft, version: version)
                        return
                    }
                } catch {
                    model.error = ledgerText("Could not save on this iPhone. Your entries are still here. Retry the same change.")
                    return
                }
            }
            let next: QuickGroceryDraft?
            if selectedID == nil {
                let key = LedgerStore.quickGroceryDraftOwner(persona: owner, shopID: preview.shopID)
                next = try? QuickGroceryDraft(shopID: preview.shopID, store: draft.store, owner: key, record: nil)
            } else {
                next = nil
            }
            submitted = Submission(preview: preview, workspaceRevision: model.revision,
                                   wording: original, draft: draft, version: version, newListDraft: next)
            committed = await model.addQuickGrocery(preview, selectedShopID: selectedID, workspaceID: workspaceID, quickDraft: version, persona: owner,
                authorize: { authorize() && model.shop?.id == selectedID })
            if committed { finishCommittedEntry() }
        }
    }

    private func finishCommittedEntry(announce: Bool = true) {
        guard authorize(), let submission = submitted, let shop = model.shop, shop.id == submission.preview.shopID,
              let batch = shop.importBatches.last(where: { $0.id == submission.preview.id && $0.undoneAt == nil }) else { return }
        if let next = submission.newListDraft {
            if currentDraft === next {
                next.continueAfterFirstAdd(from: submission.draft, persona: owner, consumed: submission.version,
                                           wording: submission.wording, revision: model.revision)
                draft = next
            }
        } else {
            Task { await submission.draft.committed(submission.version, wording: submission.wording, revision: model.revision) }
        }
        submitted = nil
        let preview = submission.preview
        if submission.draft.version == submission.version && submission.draft.text == submission.wording,
           model.revision - 1 == submission.workspaceRevision {
            receipt = GroceryImportUndo(batch: batch, shop: shop, layout: model.workspace.listLayout,
                                        workspaceID: workspaceID, workspaceRevision: model.revision)
        }
        if announce && visible {
            if prominent { feedbackTick += 1 }
            editing = continueTyping
            UIAccessibility.post(notification: .announcement, argument: addedMessage(preview.originalText, to: shop))
        }
    }
}

struct LedgerDepartmentPicker: View {
    @ObservedObject var model: LedgerModel
    let shop: ShoppingLedger
    let line: ShoppingLine
    let labels: [String]
    var compact = false
    var authorize: @MainActor () -> Bool = { true }
    @State private var showingDepartments = false
    private var department: String { model.workspace.listLayout.department(for: line, in: shop) }
    private var title: String { quickGroceryFormat("Department for %@", line.name) }

    var body: some View {
        Button { showingDepartments = true } label: {
            if compact {
                Image(systemName: department.isEmpty ? "square.grid.2x2" : "square.grid.2x2.fill")
                    .font(.body).foregroundStyle(Theme.action)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        .accessibilityHidden(true)
                    Text(verbatim: department.isEmpty ? quickGroceryText("Set department") : department)
                        .multilineTextAlignment(.leading).lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
        .accessibilityHint(shop.currentStop.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?
            quickGroceryText("Applies to this list.") : quickGroceryText("Remembers this department for this product at this branch."))
        .accessibilityValue(department.isEmpty ? ledgerText("No aisle assigned") : department)
        .disabled(model.saving || model.hasPendingSave)
        .confirmationDialog(title, isPresented: $showingDepartments, titleVisibility: .visible) {
            ForEach([""] + labels, id: \.self) { label in
                Button {
                    Task {
                        _ = await model.change(key: "department-\(line.id)", reviewedPantryBasis: nil, authorize: authorize) { candidate in
                            guard candidate.selectedShopID == shop.id, let current = candidate.shops.first(where: { $0.id == shop.id }),
                                  current.revisionID == shop.revisionID, let source = current.lines.first(where: { $0.id == line.id }),
                                  candidate.listLayout.department(for: source, in: current) == department else { throw LedgerError.stalePreview }
                            try candidate.listLayout.setDepartment(label, for: source, in: current,
                                remember: !current.currentStop.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } label: {
                    let value = label.isEmpty ? ledgerText("No aisle assigned") : label
                    if label == department { Label(value, systemImage: "checkmark") } else { Text(value) }
                }
            }
            Button(ledgerText("Cancel"), role: .cancel) {}
        }
    }
}
