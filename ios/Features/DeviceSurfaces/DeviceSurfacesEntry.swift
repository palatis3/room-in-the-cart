import SwiftUI
import CoreDomain
import DeviceSurfaces

struct DeviceSurfacesEntry: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    @EnvironmentObject private var ledger: LedgerModel
    @State private var selectedShop: UUID?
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
                    Section(SurfaceCopy.text("Shared text")) {
                        if !composition.inboxAvailable {
                            Text(SurfaceCopy.text("Selected text is unavailable on this installation."))
                                .foregroundStyle(Theme.secondary)
                        } else if composition.entries.isEmpty {
                            Text(SurfaceCopy.text("Share text from another app to review it here."))
                                .foregroundStyle(Theme.secondary)
                        } else {
                            Text(SurfaceCopy.text(composition.shops.isEmpty
                                ? "Create a shopping list to review this draft."
                                : "Choose the shopping list for this draft. Adding groceries requires a separate review."))
                                .font(.subheadline).foregroundStyle(Theme.secondary)
                            if composition.shops.isEmpty {
                                Button(dinnerText("Create shopping list")) {
                                    if let id = composition.generation, let expiry = composition.entries.map(\.receipt.expiresAt).max() {
                                        creatingList = ListCreation(id: id, expiresAt: expiry)
                                    }
                                }
                                    .accessibilityIdentifier("sharedText.createList")
                                    .disabled(!ledger.ready || ledger.saving || ledger.hasPendingSave || ledger.hasPendingLedgerDeletion)
                            } else {
                                Picker(SurfaceCopy.text("Shopping list"), selection: $selectedShop) {
                                    Text(SurfaceCopy.text("Choose a shopping list")).tag(Optional<UUID>.none)
                                    ForEach(composition.shops, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                                }
                            }
                        }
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
                            .accessibilityIdentifier("sharedText.discard." + entry.id.uuidString)
                        }
                    }
                    Section {
                        if !sharedTextOnly {
                            NavigationLink {
                                SurfaceReminderList(composition: composition)
                            } label: {
                                Label(SurfaceCopy.text("Local reminders"), systemImage: "bell")
                            }
                        }
                        Button(SurfaceCopy.text("Refresh shared text")) { Task { await composition.sourceDidChange() } }
                    }
                    if let message = composition.message { Text(message) }
                }.disabled(composition.busy)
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

private struct SurfaceImportReview: View {
    @ObservedObject var composition: DeviceSurfacesComposition
    @State private var pendingEdits: [UUID: SurfaceLineFields] = [:]
    var body: some View {
        Group {
            if let draft = composition.draft, composition.privateAuthorized {
                let review = LedgerImportReview(shop: composition.shop(draft.preview.shopID), preview: draft.preview, choices: draft.decisions)
                WorkingForm {
                    if let shop = composition.shop(draft.preview.shopID) {
                        LabeledContent(SurfaceCopy.text("Shopping list"), value: shop.title)
                    }
                    LabeledContent(SurfaceCopy.text("Draft expires"), value: draft.expiresAt.formatted(date: .abbreviated, time: .shortened))
                    Section {
                        SourceTextDisclosure(title: SurfaceCopy.text("Original wording"), text: draft.originalText)
                    }
                    ForEach(draft.preview.lines) { row in
                        Section {
                            Text(verbatim: row.originalText)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                            SurfaceImportedLineEditor(fields: fields(for: row), hasChanges: pendingEdits[row.id] != nil, locked: draft.phase == .committing) {
                                guard let edits = pendingEdits[row.id] else { return }
                                if composition.editDraftLine(row.id, name: edits.name, amount: edits.amount, unit: edits.unit) {
                                    pendingEdits.removeValue(forKey: row.id)
                                }
                            }
                            if let pack = row.originalPack { LedgerPackLabelFacts(pack: pack) }
                            if row.quantity == nil { Text(SurfaceCopy.text("Quantity unresolved")) }
                            if draft.phase == .committing {
                                if let choice = draft.decisions[row.id] { Text(confirmedChoice(choice, row: row)) }
                            } else {
                                LedgerImportResolutionPicker(identifier: "surfaceImportResolution-\(row.id)", matches: review.matches[row.id] ?? [],
                                    choice: Binding(get: { review.choices[row.id] }, set: { composition.chooseImportResolution($0, for: row.id) }))
                            }
                        }
                    }
                    Section {
                        if !pendingEdits.isEmpty {
                            Text(SurfaceCopy.text("Apply your line edits before saving or adding this list."))
                        }
                        Button(SurfaceCopy.text("Save review draft")) { composition.saveReviewDraft() }
                            .disabled(draft.phase == .committing || !pendingEdits.isEmpty)
                        Text(SurfaceCopy.text("Cancel discards unsaved review changes."))
                        Button(SurfaceCopy.text(draft.phase == .committing ? "Retry reviewed import" : "Add reviewed list")) { Task { await composition.addReviewedList() } }
                            .disabled(draft.phase == .review ? !review.isComplete || !pendingEdits.isEmpty :
                                draft.preview.lines.isEmpty || draft.decisions.count != draft.preview.lines.count)
                            .buttonStyle(PrimaryAction())
                        Button(SurfaceCopy.text("Reopen saved list before retry")) { Task { await composition.recoverImport() } }
                            .disabled(!pendingEdits.isEmpty || composition.hasUnsavedReviewChanges)
                        Text(SurfaceCopy.text("An interrupted import reopens the same reviewed operation. It never adds the list again automatically."))
                        if let message = composition.message { Text(message) }
                    }
                }.disabled(composition.busy)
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
    var body: some View {
        WorkingForm {
            let targets = composition.reminderTargets
            if targets.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(SurfaceCopy.text("No items to remind you about"), systemImage: "bell")
                        .marketJournalTitle(.headline)
                    Text(SurfaceCopy.text("Items deferred to your next shop and store offers awaiting a decision appear here."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }.padding(.vertical, 4)
            } else {
                Text(SurfaceCopy.text("Choose a reminder for this item. The notification contains no grocery or budget details."))
                    .foregroundStyle(Theme.secondary)
                ForEach(targets) { target in
                    NavigationLink(target.title) { SurfaceReminderSetup(composition: composition, target: target) }
                }
            }
        }.navigationTitle(SurfaceCopy.text("Local reminders"))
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
                    WorkingForm { Text(need.line.name); Button(SurfaceCopy.text("Review next shop")) { nextShopRequested = true }.accessibilityFocused($nextShopFocused).environment(\.pickupLedger, ledger) }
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
    let hasChanges: Bool
    let locked: Bool
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading) {
            TextField(SurfaceCopy.text("Item name"), text: $fields.name)
            TextField(SurfaceCopy.text("Amount, unknown if blank"), text: $fields.amount).keyboardType(.numbersAndPunctuation)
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
