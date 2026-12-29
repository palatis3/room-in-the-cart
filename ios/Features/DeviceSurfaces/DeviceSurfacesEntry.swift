import SwiftUI
import AppIntents
import CoreDomain
import DeviceSurfaces

struct DeviceSurfacesEntry: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    @EnvironmentObject private var ledger: LedgerModel
    @State private var selectedShop: UUID?
    @AccessibilityFocusState private var noticeFocused: Bool
    var sharedTextOnly = false
    @State private var creatingList: ListCreation?
    private struct ListCreation: Identifiable {
        let id: UUID
        let expiresAt: Date
    }
    @State private var discardReview: DeviceSurfacesComposition.SharedTextReference?

    private var discardEntry: SelectedTextEntry? { discardReview.flatMap(composition.pendingEntry) }
    var body: some View {
        Group {
            if composition.privateAuthorized {
                WorkingForm {
                    if !sharedTextOnly {
                        Section {
                            NavigationLink {
                                DeviceShortcutOptions(composition: composition)
                            } label: {
                                HistoryPanel(SurfaceCopy.text("Widgets and Shortcuts"),
                                             detail: SurfaceCopy.text("Open your list with Siri or choose what appears on your Home Screen."),
                                             pose: .book)
                            }
                            .accessibilityIdentifier("surfaces.shortcutOptions")
                            NavigationLink {
                                SurfaceReminderList(composition: composition)
                            } label: {
                                HistoryRouteLabel(SurfaceCopy.text("Local reminders"),
                                                  detail: SurfaceCopy.text("Set an alert for a store offer or a grocery you saved for later."),
                                                  symbol: "bell", tint: DinnerTint.honey)
                            }
                            .accessibilityLabel(SurfaceCopy.text("Local reminders"))
                            .accessibilityValue(SurfaceCopy.text("Set an alert for a store offer or a grocery you saved for later."))
                            .accessibilityIdentifier("surfaces.localReminders")
                        }
                    }
                    Section {
                        if !composition.inboxAvailable {
                            Text(SurfaceCopy.text("Selected text is unavailable on this installation."))
                                .foregroundStyle(Theme.secondary)
                        } else if composition.entries.isEmpty {
                            Text(SurfaceCopy.text("Share text from another app to review it here."))
                                .foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(SurfaceCopy.text(composition.shops.isEmpty
                                ? "Create a shopping list to review this draft."
                                : "Choose the shopping list for this draft. Adding groceries requires a separate review."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            if composition.shops.isEmpty {
                                Button {
                                    if let id = composition.generation, let expiry = composition.entries.map(\.receipt.expiresAt).max() {
                                        creatingList = ListCreation(id: id, expiresAt: expiry)
                                    }
                                } label: {
                                    ShopActionLabel(dinnerText("Create shopping list"), systemImage: "plus")
                                }
                                .accessibilityLabel(dinnerText("Create shopping list"))
                                .accessibilityIdentifier("sharedText.createList")
                                .disabled(!ledger.ready || ledger.saving || ledger.hasPendingSave || ledger.hasPendingLedgerDeletion)
                            } else {
                                Picker(SurfaceCopy.text("Shopping list"), selection: $selectedShop) {
                                    Text(SurfaceCopy.text("Choose a shopping list")).tag(Optional<UUID>.none)
                                    ForEach(composition.shops, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                                }
                                .privacySensitive()
                            }
                        }
                    } header: {
                        HistoryHeading(SurfaceCopy.text(sharedTextOnly ? "Shared text" : "Shared grocery drafts"),
                                       symbol: "tray.and.arrow.down")
                    }
                    ForEach(composition.entries) { entry in
                        Section {
                            SharedTextExcerpt(entry: entry)
                            LabeledContent(SurfaceCopy.text("Expires"), value: entry.receipt.expiresAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            Button(SurfaceCopy.text("Review selected text")) {
                                if let selectedShop { Task { await composition.review(entry, shopID: selectedShop) } }
                            }
                            .buttonStyle(PrimaryAction()).disabled(selectedShop == nil)
                            .accessibilityIdentifier("sharedText.review." + entry.id.uuidString)
                            Button(SurfaceCopy.text("Discard selected text"), role: .destructive) {
                                if let generation = composition.generation { discardReview = .init(id: entry.id, digest: entry.receipt.digest, generation: generation) }
                            }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("sharedText.discard." + entry.id.uuidString)
                        }
                        .privacySensitive()
                    }
                    Section {
                        Button { Task { await composition.sourceDidChange() } } label: {
                            ShopActionLabel(SurfaceCopy.text("Refresh shared text"), systemImage: "arrow.clockwise")
                        }
                        if let message = composition.message {
                            Text(message).fixedSize(horizontal: false, vertical: true)
                                .accessibilityFocused($noticeFocused)
                                .accessibilityAddTraits(.updatesFrequently)
                        }
                    }
                }
                .disabled(composition.busy)
                .onChange(of: composition.message) { _, message in
                    noticeFocused = message != nil && composition.draft == nil
                }
                .confirmationDialog(SurfaceCopy.text("Start a new review for this pickup?"), isPresented: Binding(
                    get: { composition.destinationChange != nil },
                    set: { if !$0 { composition.destinationChange = nil } }
                ), titleVisibility: .visible, presenting: composition.destinationChange) { change in
                    Button(SurfaceCopy.text("Start new review")) {
                        Task { await composition.review(change.entry, shopID: change.shopID, replacing: change.previous) }
                    }
                    Button(ledgerText("Cancel"), role: .cancel) {}
                } message: { _ in
                    Text(SurfaceCopy.text("Your original shared text will be kept. Choices saved for the other pickup will be cleared."))
                }
                .alert(SurfaceCopy.text("Discard this shared text draft?"), isPresented: Binding(
                    get: { discardEntry != nil },
                    set: { if !$0 { discardReview = nil } }
                ), presenting: discardReview) { reference in
                    Button(SurfaceCopy.text("Discard selected text"), role: .destructive) {
                        if let entry = composition.pendingEntry(reference) {
                            Task { await composition.discard(entry, reviewedGeneration: reference.generation) }
                        }
                    }
                    .accessibilityIdentifier("sharedText.confirmDiscard")
                    Button(SurfaceCopy.text("Cancel"), role: .cancel) { }
                } message: { _ in
                    Text(SurfaceCopy.text("The draft and its review choices will be removed from this iPhone. Your shopping lists will stay as they are."))
                }
                .onChange(of: composition.entries.map(\.id)) { _, _ in if discardEntry == nil { discardReview = nil }
                    if composition.entries.isEmpty && !ledger.saving { creatingList = nil } }
                .onChange(of: composition.generation) { _, _ in discardReview = nil; selectedShop = nil; creatingList = nil }
                .sheet(item: $creatingList) { creation in
                    NavigationStack {
                        LedgerNewShopView(model: ledger, namingShoppingList: true, authorize: {
                            composition.generation == creation.id && composition.currentDate < creation.expiresAt
                        }, onShopSelected: { id in
                            if composition.generation == creation.id { selectedShop = id }
                        })
                    }
                }
            } else { SurfaceUnavailableView() }
        }.navigationTitle(SurfaceCopy.text(sharedTextOnly ? "Shared grocery drafts" : "Device shortcuts"))
            .task {
                await composition.sourceDidChange()
                if selectedShop == nil, composition.privateAuthorized { selectedShop = ledger.shop?.id }
            }
            .sheet(item: $composition.draft) { _ in NavigationStack { SurfaceImportReview(composition: composition) } }
    }
}

private struct DeviceShortcutOptions: View {
    @ObservedObject var composition: DeviceSurfacesComposition

    var body: some View {
        Group {
            if composition.privateAuthorized {
                JournalList {
                    Section {
                        SiriTipView(intent: OpenShoppingListIntent())
                        SiriTipView(intent: ShopInStoreIntent())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(SurfaceCopy.text("Add grocery item")).font(.headline)
                            Text(SurfaceCopy.text("Open an editable draft and confirm before adding anything."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        ShortcutsLink()
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .accessibilityIdentifier("surfaces.openShortcuts")
                    } header: {
                        HistoryHeading(SurfaceCopy.text("Siri and Shortcuts"), symbol: "waveform")
                    }
                    Section {
                        WidgetHelpLinks()
                    } header: {
                        HistoryHeading(SurfaceCopy.text("Home Screen widgets"), symbol: "square.grid.2x2")
                    }
                }
            } else { SurfaceUnavailableView() }
        }
        .navigationTitle(SurfaceCopy.text("Widgets and Shortcuts"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SurfaceImportReview: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    @State private var pendingEdits: [UUID: SurfaceLineFields] = [:]
    @AccessibilityFocusState private var focusedLine: UUID?
    @AccessibilityFocusState private var messageFocused: Bool
    @FocusState private var input: Input?
    enum Input: Hashable { case name(UUID), amount(UUID) }

    var body: some View {
        ScrollViewReader { proxy in
            reviewForm(using: proxy)
                .onChange(of: composition.message) { _, message in
                    guard composition.privateAuthorized, composition.draft != nil, message != nil else { return }
                    input = nil
                    proxy.scrollTo("surfaceImportMessage", anchor: .center)
                    messageFocused = true
                }
        }
        .keyboardDoneAction(visible: input != nil, title: SurfaceCopy.text("Done")) { input = nil }
    }

    private func reviewForm(using proxy: ScrollViewProxy) -> some View {
        Group {
            if let draft = composition.draft, composition.privateAuthorized {
                let shop = composition.shop(draft.preview.shopID)
                let review = LedgerImportReview(shop: shop, preview: draft.preview, choices: draft.decisions)
                WorkingForm {
                    Section {
                        if let shop {
                            LabeledContent(SurfaceCopy.text("Shopping list"), value: shop.title).font(.headline)
                        }
                        LabeledContent(SurfaceCopy.text("Draft expires"), value: draft.expiresAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.subheadline).foregroundStyle(Theme.secondary).monospacedDigit()
                        SourceTextDisclosure(title: SurfaceCopy.text("Original wording"), text: draft.originalText)
                        if draft.phase == .review, draft.preview.lines.count > 1,
                           let line = draft.preview.lines.first(where: { pendingEdits[$0.id] != nil || review.choices[$0.id] == nil }) {
                            Button {
                                input = nil
                                proxy.scrollTo(line.id, anchor: .top)
                                focusedLine = line.id
                            } label: {
                                ShopActionLabel(SurfaceCopy.text("Go to the next unfinished line"), systemImage: "arrow.down")
                            }.accessibilityIdentifier("surfaceImportNextLine")
                        }
                    }
                    ForEach(Array(draft.preview.lines.enumerated()), id: \.element.id) { index, row in
                        Section {
                            Text(verbatim: row.originalText)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                                .accessibilityFocused($focusedLine, equals: row.id)
                                .id(row.id)
                            if let earlier = review.similarEarlierLines[row.id] {
                                Text(ledgerFormat("Similar to line %lld: %@", Int64(earlier + 1), draft.preview.lines[earlier].originalText))
                                    .font(.subheadline).foregroundStyle(Theme.warning)
                            }
                            SurfaceImportedLineEditor(fields: fields(for: row), id: row.id, input: $input,
                                                      hasChanges: pendingEdits[row.id] != nil, locked: draft.phase == .committing) {
                                input = nil
                                guard let edits = pendingEdits[row.id] else { return }
                                if composition.editDraftLine(row.id, name: edits.name, amount: edits.amount, unit: edits.unit) {
                                    pendingEdits.removeValue(forKey: row.id)
                                }
                            }
                            if let pack = row.originalPack { LedgerPackLabelFacts(pack: pack) }
                            if row.quantity == nil {
                                Label(SurfaceCopy.text("Quantity unresolved"), systemImage: "questionmark.circle")
                                    .font(.subheadline).foregroundStyle(Theme.warning)
                            }
                            if draft.phase == .committing {
                                if let choice = draft.decisions[row.id] { Text(confirmedChoice(choice, row: row)) }
                            } else {
                                LedgerImportResolutionPicker(identifier: "surfaceImportResolution-\(row.id)", matches: review.matches[row.id] ?? [],
                                    choice: Binding(get: { review.choices[row.id] }, set: { composition.chooseImportResolution($0, for: row.id) }))
                            }
                        } header: {
                            Text(String(format: SurfaceCopy.text("Line %lld"), locale: .current, Int64(index + 1)))
                                .marketJournalTitle(.headline)
                        }
                    }
                    Section {
                        if let shop, draft.phase == .review {
                            Text(review.selectionTotals(for: draft.preview, destination: shop.title).summary)
                                .font(.headline).fixedSize(horizontal: false, vertical: true)
                        }
                        if !pendingEdits.isEmpty {
                            Text(SurfaceCopy.text("Apply your line edits before saving or adding this list."))
                        }
                        Button(SurfaceCopy.text("Save review draft")) { composition.saveReviewDraft() }
                            .disabled(draft.phase == .committing || !pendingEdits.isEmpty)
                        Text(SurfaceCopy.text("Cancel discards unsaved review changes."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        Button(SurfaceCopy.text(draft.phase == .committing ? "Retry reviewed import" : "Add reviewed list")) { Task { await composition.addReviewedList() } }
                            .disabled(draft.phase == .review ? !review.isComplete || !pendingEdits.isEmpty :
                                draft.preview.lines.isEmpty || draft.decisions.count != draft.preview.lines.count)
                            .buttonStyle(PrimaryAction())
                        Button(SurfaceCopy.text("Reopen saved list before retry")) { Task { await composition.recoverImport() } }
                            .disabled(!pendingEdits.isEmpty || composition.hasUnsavedReviewChanges)
                        Text(SurfaceCopy.text("An interrupted import reopens the same reviewed operation. It never adds the list again automatically."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        if let message = composition.message {
                            Text(message).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                .accessibilityFocused($messageFocused)
                                .id("surfaceImportMessage")
                        }
                    } header: {
                        HistoryHeading(SurfaceCopy.text("Review your choices"), symbol: "checklist")
                    }
                }
                .privacySensitive()
                .scrollDismissesKeyboard(.interactively)
                .disabled(composition.busy)
            } else { SurfaceUnavailableView() }
        }.navigationTitle(SurfaceCopy.text("Review selected text"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(SurfaceCopy.text("Cancel")) { composition.cancelReview() }.disabled(composition.busy) } }
            .interactiveDismissDisabled(composition.busy)
    }

    private func fields(for row: StagedImportLine) -> Binding<SurfaceLineFields> {
        let saved = SurfaceLineFields(row)
        return Binding(get: { pendingEdits[row.id] ?? saved }, set: { updated in
            pendingEdits[row.id] = updated == saved ? nil : updated
        })
    }

    private func confirmedChoice(_ choice: ImportResolution, row: StagedImportLine) -> String {
        switch choice {
        case .addNew: return ledgerText("Add as a separate line")
        case .skip: return ledgerText("Skip this line")
        case .mergeDuplicate: return ledgerFormat("Merge same need: %@", row.name)
        case .addToLine: return ledgerFormat("Add amount to: %@", row.name)
        }
    }
}

/// A long shared list still leaves its review and discard actions close to the source.
struct SharedTextExcerpt: View {
    let entry: SelectedTextEntry

    var body: some View {
        SourceTextDisclosure(title: SurfaceCopy.text("Original text"), text: entry.originalText)
        if let edited = entry.editedText {
            SourceTextDisclosure(title: SurfaceCopy.text("Review text"), text: edited)
        }
    }
}

private struct SourceTextDisclosure: View {
    let title: String
    let text: String
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(verbatim: text)
                .font(.body.monospaced())
                .textSelection(.enabled)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                if !expanded {
                    Text(verbatim: String(text.prefix(120)))
                        .font(.body.monospaced()).lineLimit(2).foregroundStyle(Theme.ink)
                }
            }
            .frame(minHeight: 44, alignment: .leading)
        }
        .privacySensitive()
    }
}

private struct SurfaceReminderList: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if composition.privateAuthorized {
                JournalList {
                    let targets = composition.reminderTargets
                    if targets.isEmpty {
                        HistoryPanel(SurfaceCopy.text("No items to remind you about"),
                                     detail: SurfaceCopy.text("Items deferred to your next shop and store offers awaiting a decision appear here."),
                                     pose: .date, tint: DinnerTint.honey)
                    } else {
                        Text(SurfaceCopy.text("Choose a reminder for this item. The notification contains no grocery or budget details."))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                        targetsSection(targets.filter { $0.cutoff != nil }, offers: true)
                        targetsSection(targets.filter { $0.cutoff == nil }, offers: false)
                    }
                }
            } else { SurfaceUnavailableView() }
        }.navigationTitle(SurfaceCopy.text("Local reminders"))
    }

    @ViewBuilder private func targetsSection(_ targets: [SurfaceReminderTarget], offers: Bool) -> some View {
        if !targets.isEmpty {
            Section {
                ForEach(targets) { target in
                    NavigationLink {
                        SurfaceReminderSetup(composition: composition, target: target)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: target.title).font(.headline)
                            if let cutoff = target.cutoff {
                                Text(reminderCutoffText(cutoff, timeZoneID: target.timeZoneID, locale: locale))
                                    .font(.subheadline).foregroundStyle(Theme.secondary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                    .privacySensitive()
                }
            } header: {
                HistoryHeading(SurfaceCopy.text(offers ? "Store offer deadlines" : "Saved for your next shop"),
                               symbol: offers ? "clock" : "basket")
            }
        }
    }
}

struct SurfaceUnavailableView: View {
    var showsClose = false
    var summaryFallback = false
    var freshTitle: String?
    var openFresh: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(SurfaceCopy.text("Shortcut unavailable")).marketJournalTitle(.title2)
            } icon: {
                Image(systemName: "lock").foregroundStyle(Theme.action)
            }
        } description: {
            Text(SurfaceCopy.text(summaryFallback
                ? "This summary may have expired or access may have changed. Open the app to check the current information."
                : "This shortcut may have expired or its workspace may be unavailable. Open the app to check your current access."))
                .foregroundStyle(Theme.secondary)
        } actions: {
            if let freshTitle, let openFresh {
                Button(freshTitle, action: openFresh)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("surfaces.summary.openCurrent")
            }
            if showsClose {
                Button { dismiss() } label: {
                    Text(ledgerText("Close")).frame(minWidth: 44, minHeight: 44)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface)
    }
}

struct DeviceSurfacesDestination: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    let destination: SurfacePresentedDestination
    @ObservedObject var ledger: LedgerModel
    @ObservedObject var pickup: PickupModel
    @ObservedObject var household: HouseholdModel
    @State private var selected = false
    @State private var nextShopRequested = false
    @AccessibilityFocusState private var nextShopFocused: Bool
    var body: some View {
        Group {
            switch destination {
            case .ownRequest:
                if household.projection?.role == "contributor", !household.locked { HouseholdSettingsView(model: household) } else { SurfaceUnavailableView(showsClose: true) }
            case .unavailable: SurfaceUnavailableView(showsClose: true)
            case .adultSummary(_, let kind, let handle):
                AdultHomeSummaryDestination(kind: kind, handle: handle, pickup: pickup, household: household)
            case .shopping(let review):
                if composition.allows(review) {
                    switch review.request.action {
                    case .openList: LedgerHomeView(model: ledger)
                    case .inStore:
                        if let shop = review.binding.shop {
                            InStoreShoppingView(model: ledger, shopID: shop) { _ in composition.destination = nil }
                                .environment(\.shoppingListAuthorization, {
                                    UIApplication.shared.applicationState == .active && composition.allows(review)
                                })
                        }
                    case .addItem(let wording):
                        if let shop = review.binding.shop {
                            LedgerImportView(model: ledger, shopID: shop, prefill: wording,
                                authorizeEntry: { composition.allows(review) })
                        } else {
                            FirstListEntry(model: ledger, prefill: wording, authorizeEntry: { composition.allows(review) },
                                onSaved: { _ in composition.destination = nil })
                        }
                    }
                } else { SurfaceUnavailableView(showsClose: true) }
            case .capture:
                if composition.privateAuthorized, let shop = ledger.shop { LedgerImportView(model: ledger, shopID: shop.id) }
                else if composition.privateAuthorized { LedgerHomeView(model: ledger) }
                else { SurfaceUnavailableView(showsClose: true) }
            case .shop(let id):
                if selected, let generation = composition.generation, ledger.shop?.id == id {
                    LedgerHomeView(model: ledger, onShopSelected: { [weak composition] newID in
                        composition?.followPickerSelection(newID, from: id, generation: generation)
                    })
                } else { SurfaceUnavailableView(showsClose: true) }
            case .offer(let route):
                if selected {
                    SurfaceOfferDestination(composition: composition, pickup: pickup, ledger: ledger, route: route)
                } else { SurfaceUnavailableView(showsClose: true) }
            case .deferral(let journey, let needID):
                if composition.privateAuthorized, selected, pickup.journey?.id == journey, let need = pickup.journey?.deferred.first(where: { $0.id == needID && $0.status == "review" }) {
                    WorkingForm {
                        HistoryPanel(need.line.name, detail: SurfaceCopy.text("Saved for your next shop"), pose: .basket, tint: DinnerTint.sage)
                            .privacySensitive()
                        Button(SurfaceCopy.text("Review next shop")) { nextShopRequested = true }
                            .buttonStyle(PrimaryAction())
                            .accessibilityFocused($nextShopFocused).environment(\.pickupLedger, ledger)
                    }
                } else { SurfaceUnavailableView(showsClose: true) }
            }
        }.modifier(PickupNextShopRoute(model: pickup, requested: $nextShopRequested) { nextShopFocused = true })
        .task(id: destination.id) {
            if case .shopping(let review) = destination {
                let delay = max(0, review.request.expiresAt.timeIntervalSinceNow)
                try? await Task.sleep(for: .seconds(delay))
                if !Task.isCancelled, composition.destination?.id == review.id {
                    composition.destination = .unavailable(UUID())
                }
            }
        }
        .task {
            if await prepareForPresentation() { selected = true }
        }
    }

    func prepareForPresentation() async -> Bool {
        guard composition.privateAuthorized else { return false }
        // A newer pickup selection can arrive after route resolution. The
        // shop view above checks identity; presentation must never reselect.
        switch destination {
        case .offer(let route):
            guard composition.offerJourney(for: route) != nil else { return false }
            pickup.selectedID = route.journeyID
        case .deferral(let id, _): pickup.selectedID = id
        default: break
        }
        return true
    }
}

private struct SurfaceOfferDestination: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    @ObservedObject var pickup: PickupModel
    @ObservedObject var ledger: LedgerModel
    let route: SurfaceOfferRoute
    @State private var edit: PickupOffer?

    private var journey: PickupJourney? {
        guard pickup.selectedID == route.journeyID else { return nil }
        return composition.offerJourney(for: route)
    }

    var body: some View {
        Group {
            if let journey {
                WorkingForm {
                    TimelineView(.explicit(reviewDates(for: journey))) { _ in
                        if let offer = journey.unfilledOffers(at: composition.currentDate).first(where: { $0.id == route.offerID }) {
                            Text(verbatim: offer.replacement).marketJournalTitle(.title2)
                            if let actionable = composition.actionableOffer(for: route) {
                                Text(pTr("Decision pending before cutoff"))
                                Button(SurfaceCopy.text("Review this offer")) { edit = actionable }
                                    .buttonStyle(PrimaryAction()).accessibilityIdentifier("reminder.reviewOffer")
                                    .disabled(pickup.saving || pickup.hasPendingSave)
                            } else if !offer.awaitingRetailerResponse {
                                LabeledContent(pTr("Retailer response"), value: offer.retailerResponse)
                            } else if composition.currentDate >= offer.deadline.cutoff {
                                Text(pTr("Await pickup · fill still unknown"))
                            } else {
                                changedPickupMessage
                            }
                            Text(pickupOfferCutoffText(offer) + " · " + offer.deadline.timeZoneID)
                        } else {
                            changedPickupMessage
                        }
                    }
                    NavigationLink(SurfaceCopy.text("View pickup")) {
                        if self.journey != nil { PickupHomeView(model: pickup).environment(\.pickupLedger, ledger) }
                        else { SurfaceUnavailableView(showsClose: true) }
                    }.accessibilityIdentifier("reminder.viewPickup")
                }
            } else { SurfaceUnavailableView(showsClose: true) }
        }
        .sheet(item: $edit) { original in
            NavigationStack {
                TimelineView(.explicit(reviewDates(for: journey))) { _ in
                    if let journey, composition.actionableOffer(for: route) == original {
                        PickupOfferEditorView(model: pickup, journey: journey, original: original,
                            authorize: { composition.actionableOffer(for: route) == original })
                    } else {
                        SurfaceUnavailableView(showsClose: true).onAppear { edit = nil }
                    }
                }
            }
        }
    }
    private var changedPickupMessage: some View {
        Text(SurfaceCopy.text("This pickup has changed. Open it to review the current details."))
    }

    private func reviewDates(for journey: PickupJourney?) -> [Date] {
        let now = composition.currentDate
        guard let journey, let offer = journey.offers.first(where: { $0.id == route.offerID }) else { return [now] }
        let arrivals = journey.pickup?.receipts.filter { $0.key.orderLineID == offer.lineID }.map(\.receivedAt) ?? []
        return [now] + ([offer.deadline.cutoff] + arrivals).filter { $0 > now }.sorted()
    }

}

private struct SurfaceLineFields: Equatable {
    var name: String
    var amount: String
    var unit: UnitOfMeasure

    init(_ row: StagedImportLine) {
        name = row.name
        amount = row.quantity.map { ledgerAmountInput($0.amount) } ?? ""
        unit = row.quantity?.unit ?? .count
    }
}

private struct SurfaceImportedLineEditor: View {
    @Binding var fields: SurfaceLineFields
    let id: UUID
    var input: FocusState<SurfaceImportReview.Input?>.Binding
    let hasChanges: Bool
    let locked: Bool
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkingField(SurfaceCopy.text("Item name"), onTitleTap: { input.wrappedValue = .name(id) }) {
                TextField(SurfaceCopy.text("Item name"), text: $fields.name, prompt: Text(""), axis: .vertical)
                    .focused(input, equals: .name(id)).textFieldStyle(WorkingInputStyle())
            }
            WorkingField(SurfaceCopy.text("Amount, unknown if blank"), onTitleTap: { input.wrappedValue = .amount(id) }) {
                TextField(SurfaceCopy.text("Amount, unknown if blank"), text: $fields.amount, prompt: Text(""))
                    .keyboardType(.numbersAndPunctuation)
                    .focused(input, equals: .amount(id)).textFieldStyle(WorkingInputStyle())
            }
            Picker(SurfaceCopy.text("Unit"), selection: $fields.unit) {
                ForEach(UnitOfMeasure.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            Button(action: apply) {
                Text(SurfaceCopy.text("Apply line edits")).frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .disabled(!hasChanges)
        }.disabled(locked)
    }
}
