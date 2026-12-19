import SwiftUI
import HouseholdClient
import CoreDomain

/// Keep the record list and the basket picker on the same loaded, authorized items.
private func historyItems(_ rows: [HistoryPriceObservation], matching input: String) -> [HistoryPriceObservation] {
    let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return rows }
    return rows.filter { $0.itemName.localizedStandardContains(query) || $0.variant?.localizedStandardContains(query) == true }
}

struct HistoryInput: View {
    let title: String
    @Binding var text: String
    let axis: Axis
    let identifier: String?

    init(_ title: String, text: Binding<String>, axis: Axis = .horizontal, identifier: String? = nil) {
        self.title = title
        _text = text
        self.axis = axis
        self.identifier = identifier
    }

    var body: some View {
        WorkingField(title) {
            let field = TextField(title, text: $text, prompt: Text(""), axis: axis)
            if let identifier { field.accessibilityIdentifier(identifier) }
            else { field }
        }
        .textFieldStyle(WorkingInputStyle())
    }
}

/// Manual, reviewed service records. No local ledger or imported archive is uploaded here.
struct HistoryEntryView: View {
    @ObservedObject var model: HistoryFeatureModel
    var household: HouseholdModel? = nil
    var chooseShop: (() -> Void)? = nil
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var section = "prices"
    @State private var editingObservation = false
    @State private var observationReference = ""
    @State private var selectedShop = ""
    @State private var showingPriceFilters = false
    @State private var itemQuery = ""
    @State private var clearingRetry = false
    @State private var checkedPeriodAccess = false
    @State private var basketGeneration: UUID?
    @AccessibilityFocusState private var sourceButtonFocus: String?
    @AccessibilityFocusState private var evidenceFocus: UUID?
    @AccessibilityFocusState private var sourceHeadingFocused: Bool
    private enum Destination: Hashable {
        case notice, observation, search, period, review, prices, periods, payday, limits
    }
    @State private var destination: Destination?
    @AccessibilityFocusState private var headingFocus: Destination?
    private var permitsPaidResults: Bool {
        membership.model?.hasPaidAccess == true &&
            model.canReadPaidHistory(context: membership.model?.context, snapshot: membership.model?.state.snapshot, at: Date())
    }
    private enum NumericField: Hashable {
        case packNumerator, packDenominator, exactPrice, lowerPrice, upperPrice
        case budget, excludedReserve, reservation(String)
    }
    @FocusState private var focusedAmount: NumericField?

    var body: some View {
        ScrollViewReader { proxy in
            recordsForm
                .onChange(of: destination) { _, target in
                    guard let target else { return }
                    destination = nil
                    proxy.scrollTo(target, anchor: .top)
                    headingFocus = target
                }
                .onChange(of: model.notice) { _, notice in
                    if notice != nil { destination = .notice }
                }
                .onChange(of: model.reviewed) { _, review in
                    if review != nil {
                        focusedAmount = nil
                        destination = .review
                    }
                }
                .onChange(of: model.periodSource?.shopID) { before, after in
                    if after != nil {
                        proxy.scrollTo("history.sourceEvidence", anchor: .top)
                        sourceHeadingFocused = true
                    } else if let before, model.periodAnalysis != nil, !model.busy {
                        let id = before.uuidString.lowercased()
                        proxy.scrollTo("history.source." + id, anchor: .center)
                        sourceButtonFocus = id
                    }
                }
        }
    }
    private var recordsForm: some View {
        WorkingForm {
            if let notice = model.notice {
                Section {
                    Text(verbatim: notice)
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("history.notice")
                        .accessibilityFocused($headingFocus, equals: .notice)
                        .id(Destination.notice)
                }
            }
            if model.authorized {
                if model.reviewed == nil, model.pending == nil {
                    browsingControls
                }
                if model.hasUnresolvedWrite && model.pending == nil {
                    Section(HistoryCopy.text("A reviewed write still needs reconciliation")) {
                        Text(HistoryCopy.text("Refresh current access to reopen the original retry. Its private fields stay hidden until access is confirmed."))
                        Button(HistoryCopy.text("Refresh access for the saved retry")) { Task { await model.load() } }
                            .disabled(model.busy).frame(minHeight: 44)
                    }
                }
                if model.pending != nil { pendingSection }
                else if let reviewed = model.reviewed { reviewSection(reviewed) }
                else if section == "prices" {
                    if editingObservation && !model.hasUnresolvedWrite { observationEditor }
                    else { priceRecords }
                } else {
                    if let draft = model.periodDraft, !model.hasUnresolvedWrite {
                        if draft.isPayday {
                            if permitsPaidResults { paydayEditor(draft) }
                        } else { periodEditor }
                    }
                    else { periodRecords }
                }
            } else {
                Section {
                    Text(HistoryCopy.text("Open your adult household account. For each shop you need to be the shopper or have permission to see its budget."))
                    Button(HistoryCopy.text("Check access again")) { Task { await model.load() } }
                        .frame(minHeight: 44)
                }
            }
            if model.busy { ProgressView(HistoryCopy.text("Checking current access and records…")) }
        }
        .privacySensitive()
        .keyboardDoneAction(visible: focusedAmount != nil, title: tr("Done"), identifier: "history.amount.done") {
            focusedAmount = nil
        }
        .navigationTitle(HistoryCopy.text("Prices and period budgets"))
        .navigationDestination(item: $basketGeneration) { generation in
            HistoryBasketComparisonGate(model: model, generation: generation, itemQuery: $itemQuery)
        }
        .task { if !model.authorized { await model.load() } }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                model.enforceRuntime()
                if !permitsPaidResults { model.discardPaidResults() }
                if !model.authorized { editingObservation = false; observationReference = "" }
            }
        }
        .onDisappear {
            if basketGeneration == nil { model.invalidate() }
            editingObservation = false; observationReference = ""; clearingRetry = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.invalidate(); editingObservation = false; observationReference = "" }
            if phase == .active { Task { await model.load() } }
        }
        .confirmationDialog(HistoryCopy.text("Clear only the local retry record?"), isPresented: $clearingRetry, titleVisibility: .visible) {
            Button(HistoryCopy.text("Refresh status and clear local retry"), role: .destructive) {
                Task { await model.clearPendingAfterStatusReview(); if !model.hasUnresolvedWrite { editingObservation = false } }
            }
        } message: {
            Text(HistoryCopy.text("Current access and saved status will be checked first. Clearing a retry does not undo a write already received. Exact retry is the way to recover the original receipt."))
        }
        .onChange(of: model.currentGeneration) { _, _ in
            showingPriceFilters = false
            checkedPeriodAccess = false
            observationReference = ""
            itemQuery = ""
            selectedShop = ""
            editingObservation = false
        }
        .onChange(of: permitsPaidResults) { _, allowed in
            checkedPeriodAccess = false
            if !allowed {
                showingPriceFilters = false
                itemQuery = ""
                model.discardPaidResults()
            }
        }
        .onChange(of: model.ownedShops) { _, shops in
            if !shops.contains(where: { $0.shopId == selectedShop }) { selectedShop = "" }
        }
    }

    @ViewBuilder private var browsingControls: some View {
        Section {
            if let chooseShop, !editingObservation, model.periodDraft == nil {
                Button(action: chooseShop) {
                    HistoryRouteLabel(HistoryCopy.text("Choose shared shop"),
                                      detail: ht("Changes the selected shop throughout the app."), symbol: "person.2")
                }
                .disabled(model.busy)
                .accessibilityLabel(HistoryCopy.text("Choose shared shop"))
                .accessibilityValue(ht("Changes the selected shop throughout the app."))
            }
            if typeSize.isAccessibilitySize {
                recordsPicker.pickerStyle(.menu)
            } else {
                recordsPicker.pickerStyle(.segmented)
            }
        }
    }

    private var recordsPicker: some View {
        Picker(HistoryCopy.text("Records view"), selection: $section) {
            Text(HistoryCopy.text("Price records")).tag("prices")
            Text(HistoryCopy.text("Period budgets")).tag("periods")
        }
    }

    @ViewBuilder private var priceRecords: some View {
        Section {
            Button {
                model.beginObservation()
                editingObservation = true
            } label: {
                HistoryRouteLabel(HistoryCopy.text("Record an observed price"), symbol: "plus", tint: DinnerTint.sage)
            }
            .accessibilityIdentifier("history.newObservation").disabled(!model.canBeginObservation)
            if model.canEdit, model.ownedShops.isEmpty {
                Text(HistoryCopy.text("Only the assigned shopper can record a price. You can still open saved prices you have access to."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                    .accessibilityIdentifier("history.observationAccess")
            }
            HistoryInput(HistoryCopy.text("Saved observation reference"), text: $observationReference)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                .onSubmit { if !model.busy, UUID(uuidString: observationReference) != nil { openObservation(observationReference) } }
            Button(HistoryCopy.text("Open saved observation")) { openObservation(observationReference) }
                .disabled(model.busy || UUID(uuidString: observationReference) == nil).frame(minHeight: 44)
                .accessibilityIdentifier("history.openSavedObservation")
        } header: {
            HistoryHeading(HistoryCopy.text("Manual price evidence · Free"), symbol: "tag")
                .accessibilityFocused($headingFocus, equals: .prices)
        } footer: {
            Text(HistoryCopy.text("You can open prices and plans from shops you can access. Opening a record keeps your shopping list private."))
        }
        .id(Destination.prices)
        if let observation = model.selectedObservation {
            Section {
                HistoryObservationDetails(observation: observation, featured: true)
                Button(HistoryCopy.text("Find another price")) { destination = .prices }
                    .frame(minHeight: 44)
            } header: {
                HistoryHeading(HistoryCopy.text("Saved observation"), symbol: "tag.fill")
                    .accessibilityFocused($headingFocus, equals: .observation)
            }
            .id(Destination.observation)
        }
        if !model.savedObservationIDs.isEmpty || model.readableShopCursor != nil {
            savedReferences
        }
        priceSearch
    }

    private func openObservation(_ id: String) {
        Task {
            await model.openObservation(id)
            if model.authorized, model.selectedObservation?.id.lowercased() == id.lowercased() {
                destination = .observation
            }
        }
    }

    private var savedReferences: some View {
        Section {
            ForEach(model.savedObservationIDs, id: \.self) { id in
                Button { openObservation(id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let summary = model.openedSummary(for: id) {
                            Text(verbatim: summary.name + " · " + summary.packLabel).marketJournalTitle(.headline)
                            Text(verbatim: summary.store + " · " + HistoryCopy.date(summary.observedAt)).font(.subheadline)
                        } else {
                            Label(HistoryCopy.text("Open saved observation"), systemImage: "lock.doc")
                                .font(.body.weight(.medium))
                        }
                        Text(verbatim: id).font(.caption.monospaced()).foregroundStyle(Theme.secondary).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
                }
                .disabled(model.busy)
                .accessibilityIdentifier("history.savedReference." + id)
            }
            if model.readableShopCursor != nil {
                Button(HistoryCopy.text("Check access for more saved records")) { Task { await model.loadReadableShops(more: true) } }
                    .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.moreSavedRecordAccess")
            }
        } header: {
            HistoryHeading(HistoryCopy.text("Saved references"), symbol: "bookmark")
        } footer: {
            Text(HistoryCopy.text("Open a reference to check access and see the item and store."))
        }
    }

    private var priceSearch: some View {
        Section {
            let matchingPrices = permitsPaidResults ? historyItems(model.filteredObservations, matching: itemQuery) : []
            let filtering = model.filter.isActive || !itemQuery.isEmpty
            Text(HistoryCopy.text(permitsPaidResults
                ? "Search the prices you can see and compare matching packs. Filters use only the records you load."
                : "A planning seat lets you search and compare prices from shops you can access. You can still open individual records above."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("history.priceScope")
            Button(HistoryCopy.text(permitsPaidResults
                ? (model.priceLoad == .failed ? "Retry price history" : "Load price history")
                : "Check price history access")) {
                Task {
                    guard await checkHistoryScope() else { return }
                    await model.loadPriceHistory(permitsResults: { permitsPaidResults })
                    if permitsPaidResults, model.priceLoad == .loaded { destination = .search }
                }
            }
            .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.loadPrices")
            if permitsPaidResults, model.priceLoad == .loaded, !model.observations.isEmpty || filtering || model.observationCursor != nil {
                HistoryInput(HistoryCopy.text("Find an item or brand"), text: $itemQuery, identifier: "history.filterItem")
                    .autocorrectionDisabled()
                DisclosureGroup(HistoryCopy.text("Filter prices"), isExpanded: $showingPriceFilters) {
                    priceFilterFields
                }.disclosureGroupStyle(LabeledFormDisclosureStyle(label: HistoryCopy.text("Filter prices"), identifier: "history.priceFilters"))
                if filtering {
                    Text(verbatim: activeFilterSummary)
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                        .accessibilityIdentifier("history.activeFilters")
                    Button(HistoryCopy.text("Clear price filters")) {
                        model.filter = HistoryPriceFilter()
                        itemQuery = ""
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("history.clearFilters")
                }
            }
            if permitsPaidResults, model.priceLoad == .failed {
                Text(HistoryCopy.text("Price history could not be loaded."))
            } else if permitsPaidResults, model.priceLoad == .loaded, matchingPrices.isEmpty {
                if let from = model.filter.from, let through = model.filter.through, from > through {
                    Text(HistoryCopy.text("The end date is earlier than the start date. Adjust the dates or clear the filters."))
                } else {
                    Text(HistoryCopy.text(model.observations.isEmpty && model.observationCursor == nil
                                          ? "No price records are available for this household."
                                          : "No matches in the loaded price records."))
                }
            }
            if permitsPaidResults, model.priceLoad == .loaded, !matchingPrices.isEmpty {
                Text(String(format: HistoryCopy.text("Matching loaded price records: %lld"), Int64(matchingPrices.count)))
                    .accessibilityIdentifier("history.matchCount")
            }
            if permitsPaidResults, !matchingPrices.isEmpty {
                Button { basketGeneration = model.currentGeneration } label: {
                    HistoryRouteLabel(HistoryCopy.text("Compare the same basket"),
                                      detail: HistoryCopy.text("Match packs at two stores or branches."),
                                      symbol: "basket", tint: DinnerTint.honey)
                }
                .accessibilityIdentifier("history.compareBasket")
                .disabled(model.busy)
            }
            ForEach(matchingPrices, id: \.id) { observation in
                DisclosureGroup {
                    HistoryObservationDetails(observation: observation)
                    Button(HistoryCopy.text("Open this saved observation")) { openObservation(observation.id) }
                        .disabled(model.busy).frame(minHeight: 44)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        let name = Text(verbatim: observation.itemName).font(Theme.editorialFont(.headline)).foregroundStyle(Theme.ink)
                        let amount = Text(verbatim: HistoryCopy.observedAmount(observation.price, currency: observation.currency))
                            .font(.body.weight(.semibold)).monospacedDigit().foregroundStyle(Theme.ink)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline) {
                                name.fixedSize()
                                Spacer(minLength: 12)
                                amount.fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 3) { name; amount }
                        }
                        Text(HistoryCopy.priceKind(observation.evidenceKind) + " · " + HistoryCopy.date(observation.observedAt))
                        Text([observation.variant, observation.packLabel].compactMap { $0 }.joined(separator: " · "))
                        Text(observation.store + " · " + observation.branch)
                        Text(HistoryCopy.channel(observation.channel.rawValue) + " · " + HistoryCopy.mode(observation.mode.rawValue)).font(.caption)
                    }
                    .foregroundStyle(Theme.secondary)
                }
            }
            if permitsPaidResults, model.observationCursor != nil {
                Button(HistoryCopy.text("Load more price records")) { Task { await model.loadPriceHistory(more: true, permitsResults: { permitsPaidResults }) } }
                    .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.morePrices")
            }
        } header: {
            HistoryHeading(HistoryCopy.text("Search and compare prices"), symbol: "magnifyingglass")
                .accessibilityFocused($headingFocus, equals: .search)
        }
        .id(Destination.search)
    }

    @ViewBuilder private var priceFilterFields: some View {
        Toggle(pantryText("Show paid prices only"), isOn: $model.filter.paidOnly)
        HistoryInput(HistoryCopy.text("Filter by store"), text: $model.filter.store, identifier: "history.filterStore")
        HistoryInput(HistoryCopy.text("Filter by branch"), text: $model.filter.branch, identifier: "history.filterBranch")
        Picker(HistoryCopy.text("Filter by channel"), selection: $model.filter.channel) {
            Text(HistoryCopy.text("All channels")).tag("")
            ForEach(HistoryPriceChannel.allCases, id: \.rawValue) { value in Text(HistoryCopy.channel(value.rawValue)).tag(value.rawValue) }
        }
        Picker(HistoryCopy.text("Filter by fulfillment"), selection: $model.filter.mode) {
            Text(HistoryCopy.text("All fulfillment modes")).tag("")
            ForEach(HistoryFulfillmentMode.allCases, id: \.rawValue) { value in Text(HistoryCopy.mode(value.rawValue)).tag(value.rawValue) }
        }
        HistoryDateFilter(toggleTitle: HistoryCopy.text("Filter from an evidence date"), pickerTitle: HistoryCopy.text("Observed on or after"),
                          defaultDate: Date().addingTimeInterval(-30 * 86400), date: $model.filter.from, lastSelection: $model.filter.lastStartDate)
        HistoryDateFilter(toggleTitle: HistoryCopy.text("Filter through an evidence date"), pickerTitle: HistoryCopy.text("Observed on or before"),
                          defaultDate: Date(), date: $model.filter.through, lastSelection: $model.filter.lastEndDate)
        Text(HistoryCopy.text("Filters apply only to loaded, authorized records. Load more to continue searching."))
            .font(.footnote)
    }

    private var activeFilterSummary: String {
        let filter = model.filter
        var parts: [String] = []
        if !itemQuery.isEmpty { parts.append(HistoryCopy.text("Find an item or brand") + " · " + itemQuery) }
        if filter.paidOnly { parts.append(pantryText("Show paid prices only")) }
        if !filter.store.isEmpty { parts.append(HistoryCopy.text("Store") + " · " + filter.store) }
        if !filter.branch.isEmpty { parts.append(HistoryCopy.text("Branch") + " · " + filter.branch) }
        if !filter.channel.isEmpty { parts.append(HistoryCopy.channel(filter.channel)) }
        if !filter.mode.isEmpty { parts.append(HistoryCopy.mode(filter.mode)) }
        if let from = filter.from { parts.append(HistoryCopy.text("Observed on or after") + " · " + from.formatted(date: .abbreviated, time: .shortened)) }
        if let through = filter.through { parts.append(HistoryCopy.text("Observed on or before") + " · " + through.formatted(date: .abbreviated, time: .shortened)) }
        return parts.joined(separator: " · ")
    }

    private func numericInput(_ title: String, text: Binding<String>, keyboard: UIKeyboardType, focus: NumericField) -> some View {
        WorkingField(title) {
            TextField(title, text: text, prompt: Text(""))
                .keyboardType(keyboard)
                .focused($focusedAmount, equals: focus)
                .textFieldStyle(WorkingInputStyle())
        }
    }

    @ViewBuilder private var observationEditor: some View {
        Section {
            Text(HistoryCopy.text("Keep the pack, store branch, channel and fulfillment mode separate. Nothing is matched or converted automatically."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            shopPicker(selection: Binding(get: { model.observationDraft.shopID }, set: { model.selectObservationShop($0) }))
            Picker(pantryText("Price source"), selection: $model.observationDraft.evidenceKind) {
                ForEach([HistoryPriceKind.shelf, .paidManual, .quote], id: \.self) { kind in Text(HistoryCopy.priceKind(kind)).tag(kind) }
            }
            HistoryInput(pantryText("Brand or variant"), text: $model.observationDraft.variant)
            HistoryInput(HistoryCopy.text("Item name as observed"), text: $model.observationDraft.itemName)
            HistoryInput(HistoryCopy.text("Pack label as observed"), text: $model.observationDraft.packLabel)
            Toggle(HistoryCopy.text("Record a usable pack quantity"), isOn: $model.observationDraft.hasUsablePack)
            if model.observationDraft.hasUsablePack {
                numericInput(HistoryCopy.text("Quantity numerator"),
                    text: $model.observationDraft.packNumerator, keyboard: .numberPad, focus: .packNumerator)
                numericInput(HistoryCopy.text("Quantity denominator"),
                    text: $model.observationDraft.packDenominator, keyboard: .numberPad, focus: .packDenominator)
                Picker(HistoryCopy.text("Pack unit"), selection: $model.observationDraft.packUnit) {
                    ForEach(HistoryUnit.allCases, id: \.rawValue) { unit in Text(HistoryCopy.unit(unit.rawValue)).tag(unit) }
                }
                HistoryInput(HistoryCopy.text("Original quantity wording"), text: $model.observationDraft.originalPackLiteral)
                Text(HistoryCopy.text("A mass ounce and a fluid ounce are different units. Enter the quantity shown; no density conversion is inferred."))
                    .font(.footnote)
            }
        } header: {
            HistoryHeading(HistoryCopy.text("Observed item and pack"), symbol: "shippingbox")
        }
        .autocorrectionDisabled().disabled(model.busy)
        Section(HistoryCopy.currencyLabel("Price evidence · %@", currency: model.observationDraft.currency.rawValue)) {
            let paid = model.observationDraft.evidenceKind.isPaid
            if !paid {
                Picker(HistoryCopy.text("Price certainty"), selection: $model.observationDraft.priceKind) {
                    Text(HistoryCopy.text("Exact entered price")).tag("exact")
                    Text(HistoryCopy.text("Entered price range")).tag("bounded")
                    Text(HistoryCopy.text("Unknown price")).tag("unknown")
                }
            }
            if model.observationDraft.priceKind == "exact" {
                numericInput(HistoryCopy.currencyLabel("Price in %@", currency: model.observationDraft.currency.rawValue),
                    text: $model.observationDraft.exactPrice, keyboard: .decimalPad, focus: .exactPrice)
            } else if model.observationDraft.priceKind == "bounded" {
                numericInput(HistoryCopy.currencyLabel("Lower price in %@", currency: model.observationDraft.currency.rawValue),
                    text: $model.observationDraft.lowerPrice, keyboard: .decimalPad, focus: .lowerPrice)
                numericInput(HistoryCopy.currencyLabel("Upper price in %@", currency: model.observationDraft.currency.rawValue),
                    text: $model.observationDraft.upperPrice, keyboard: .decimalPad, focus: .upperPrice)
            }
            if model.observationDraft.priceKind != "exact" {
                HistoryInput(HistoryCopy.text("Why the price is uncertain"), text: $model.observationDraft.priceReason, axis: .vertical)
            }
            Text(HistoryCopy.text(paid
                ? "Enter the exact amount you paid. If the item was free, enter zero."
                : "Unknown is not zero. An exact zero must be entered explicitly."))
                .font(.footnote)
        }.disabled(model.busy)
        Section(HistoryCopy.text("Where and when observed")) {
            HistoryInput(HistoryCopy.text("Store"), text: $model.observationDraft.store)
            HistoryInput(HistoryCopy.text("Branch or location"), text: $model.observationDraft.branch)
            Picker(HistoryCopy.text("Price channel"), selection: $model.observationDraft.channel) {
                ForEach(HistoryPriceChannel.allCases, id: \.rawValue) { value in Text(HistoryCopy.channel(value.rawValue)).tag(value) }
            }
            Picker(HistoryCopy.text("Fulfillment mode"), selection: $model.observationDraft.mode) {
                ForEach(HistoryFulfillmentMode.allCases, id: \.rawValue) { value in Text(HistoryCopy.mode(value.rawValue)).tag(value) }
            }
            HistoryInput(HistoryCopy.text("Eligibility or offer conditions, optional"), text: $model.observationDraft.eligibility, axis: .vertical)
            DatePicker(HistoryCopy.text("Evidence date and time"), selection: $model.observationDraft.observedAt)
            HistoryInput(HistoryCopy.text("Source language or locale"), text: $model.observationDraft.sourceLocale).textInputAutocapitalization(.never)
            HistoryInput(HistoryCopy.text("Original source text"), text: $model.observationDraft.sourceText, axis: .vertical).lineLimit(3...10)
        }.autocorrectionDisabled().disabled(model.busy)
        Section {
            Button(HistoryCopy.text("Review this observation")) { model.reviewObservation() }
                .buttonStyle(PrimaryAction())
                .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.reviewObservation").disabled(!model.canReviewObservation)
            Button(HistoryCopy.text("Cancel editing"), role: .cancel) { model.cancelReview(); editingObservation = false }
                .disabled(model.busy).frame(minHeight: 44)
        }
    }

    /// The price and period endpoints also check source access. A missing local
    /// seat must not prevent a read-only recheck or disclose an unverified result.
    private func checkHistoryScope() async -> Bool {
        guard let generation = model.currentGeneration else { return false }
        if !permitsPaidResults, let member = membership.model, model.matchesMembership(member.context) {
            await member.verifyMembership()
        }
        return generation == model.currentGeneration && scenePhase == .active
    }

    @ViewBuilder private var periodRecords: some View {
        Section {
            Text(HistoryCopy.text(permitsPaidResults
                ? "A period can include shops assigned to you. To plan across shops, select the household overview."
                : "You can read your saved plan while you have access to every shop in it. Creating or editing a plan and calculating totals require a planning seat."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
                .accessibilityIdentifier("history.periodScope")
            Button(HistoryCopy.text("Refresh saved periods")) { Task { await model.loadPeriods() } }
                .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.loadPeriods")
            if permitsPaidResults {
                paydayAction(revising: false)
                Button(HistoryCopy.text("Plan a new period")) {
                    if permitsPaidResults { model.beginPeriod() }
                }
                .frame(minHeight: 44).accessibilityIdentifier("history.newPeriod").disabled(!model.canEdit)
            } else if model.periods.isEmpty, let member = membership.model, model.matchesMembership(member.context) {
                Button(HistoryCopy.text("Check planning access")) {
                    Task { checkedPeriodAccess = await checkHistoryScope() }
                }
                .frame(minHeight: 44).disabled(model.busy || member.isVerifyingMembership)
                if checkedPeriodAccess && !member.isVerifyingMembership {
                    Text(HistoryCopy.text(member.verificationFailed
                        ? "Couldn’t verify planning access. Reconnect and try again."
                        : "Planning access is still unavailable. Ask the person who pays for the plan to check your assignment."))
                        .font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            if model.canEdit, model.notice == nil, model.periods.isEmpty, model.periodCursor == nil {
                Text(HistoryCopy.text("No saved periods are available for this selection."))
                    .foregroundStyle(Theme.secondary)
            }
        }
        if !permitsPaidResults, let household, household.canOpenMembership {
            Section {
                HouseholdDiscoveryLink(household: household, accessibilityID: "history.payday.membership", origin: .payday)
            } header: { HistoryHeading(HistoryCopy.text("Plan to payday"), symbol: "calendar") }
        }
        if permitsPaidResults, let analysis = model.periodAnalysis {
            periodAnalysis(analysis)
        } else if model.periodAnalysis == nil, let selected = model.selectedPeriod {
            Section {
                HistoryPeriodDetails(period: selected.period, shopLabel: model.periodShopLabel, featured: true)
                Text(HistoryCopy.text("This raw record does not calculate a remaining balance. Check the dated amounts before planning another shop."))
                    .font(.footnote)
                periodActions
            } header: {
                HistoryHeading(HistoryCopy.text("Saved raw plan · no calculated balance"), symbol: "doc.text")
                    .accessibilityFocused($headingFocus, equals: .period)
            }
            .id(Destination.period)
        }
        if !model.periods.isEmpty || model.periodCursor != nil { periodIndex }
    }

    private var periodIndex: some View {
        Section {
            ForEach(model.periods, id: \.periodId) { period in
                VStack(alignment: .leading, spacing: 6) {
                    if let heading = period.heading {
                        Text(verbatim: heading.title).marketJournalTitle(.title3)
                        Text(HistoryCopy.periodDates(heading.startsAt, heading.endsAt, timeZoneID: heading.timeZoneId))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    } else {
                        Text(HistoryCopy.text("Saved period")).marketJournalTitle(.title3)
                        LabeledContent(HistoryCopy.text("Last updated"), value: HistoryCopy.date(period.updatedAt))
                    }
                    Button(HistoryCopy.text("Open raw saved plan")) {
                        Task {
                            await model.openPeriod(period.periodId)
                            if model.authorized, model.selectedPeriod != nil { destination = .period }
                        }
                    }
                    .accessibilityIdentifier("history.openRawPeriod")
                    .disabled(model.busy).frame(minHeight: 44)
                    Button(HistoryCopy.text(permitsPaidResults ? "Review period totals" : "Check access to period totals")) {
                        Task {
                            guard await checkHistoryScope() else { return }
                            await model.openPeriod(period.periodId, analyze: true, permitsAnalysis: { permitsPaidResults })
                            if permitsPaidResults, model.periodAnalysis != nil { destination = .period }
                        }
                    }
                    .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.analyzePeriod")
                }.buttonStyle(.borderless)
            }
            if model.periodCursor != nil {
                Button(HistoryCopy.text("Load more periods")) { Task { await model.loadPeriods(more: true) } }
                    .disabled(model.busy).frame(minHeight: 44)
            }
        } header: {
            HistoryHeading(HistoryCopy.text("Your saved period records"), symbol: "calendar")
                .accessibilityFocused($headingFocus, equals: .periods)
        }
        .id(Destination.periods)
    }

    @ViewBuilder private var periodActions: some View {
        if permitsPaidResults, model.canEditSelectedPeriod {
            if model.selectedPeriod?.period.reviewedCompleteAt == nil { paydayAction(revising: true) }
            Button(HistoryCopy.text("Edit this period plan")) { model.editSelectedPeriod() }
                .frame(minHeight: 44)
        }
        if model.periods.count > 1 || model.periodCursor != nil {
            Button(HistoryCopy.text("Find another period")) { destination = .periods }
                .frame(minHeight: 44)
        }
    }

    @ViewBuilder private func periodAnalysis(_ analysis: HistoryPeriodResponse) -> some View {
        switch analysis {
        case .permittedOnly(let subtotal):
            Section {
                if subtotal.shops.isEmpty {
                    Text(HistoryCopy.text("No shop totals are available with current access."))
                } else {
                    postedNet(subtotal)
                    Text(HistoryCopy.text("Only the currently permitted subtotal is shown. It is not a complete period balance."))
                        .font(.footnote)
                    subtotalDetails(subtotal)
                }
            } header: {
                HistoryHeading(HistoryCopy.text("Permitted entered subtotal"), symbol: "lock.doc")
                    .accessibilityFocused($headingFocus, equals: .period)
            }
            .id(Destination.period)
        case .complete(let value):
            Section {
                HistoryPanel(value.period.title,
                             detail: HistoryCopy.periodDates(value.period.startsAt, value.period.endsAt, timeZoneID: value.period.timeZoneId),
                             pose: .math, tint: DinnerTint.honey)
                Text(value.reconciledEnteredPeriod ? HistoryCopy.text("Entered evidence has been reconciled for this period. This is not bank verification.") : HistoryCopy.text("This period is incomplete. Remaining amounts are conditional, not a verified balance."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
                LabeledContent(HistoryCopy.text("Shop budget after excluded reserve"), value: HistoryCopy.money(value.period.shopBudgetMinor, currency: value.period.currency)).monospacedDigit()
                postedNet(value.permitted)
                LabeledContent(HistoryCopy.text("Future plans still reserved"), value: HistoryCopy.money(value.futureReservedMinor, currency: value.period.currency)).monospacedDigit()
                LabeledContent(HistoryCopy.text("Conditional minimum remaining"), value: value.remaining.minimumMinor.map { HistoryCopy.money($0, currency: value.period.currency) } ?? HistoryCopy.text("Unknown")).monospacedDigit()
                LabeledContent(HistoryCopy.text("Conditional maximum remaining"), value: HistoryCopy.money(value.remaining.maximumMinor, currency: value.period.currency)).monospacedDigit()
                subtotalDetails(value.permitted)
                DisclosureGroup(HistoryCopy.text("Saved plan details")) {
                    HistoryPeriodDetails(period: value.period, shopLabel: model.periodShopLabel)
                }
                periodActions
            } header: {
                HistoryHeading(HistoryCopy.text("Period plan and entered evidence"), symbol: "calendar")
                    .accessibilityFocused($headingFocus, equals: .period)
            }
            .id(Destination.period)
        }
        if let record = model.periodSource {
            Section {
                Text(verbatim: model.periodShopLabel(record.shopID.uuidString.lowercased()))
                if record.entries.isEmpty { Text(ht("No financial evidence has been entered for this shop.")) }
                SharedFinancialRecordRows(record: record, focused: $evidenceFocus)
                Button(HistoryCopy.text("Close source records")) {
                    model.closePeriodSource()
                }
            } header: {
                Text(pTr("Saved financial records")).accessibilityFocused($sourceHeadingFocused)
            }
            .id("history.sourceEvidence")
        }
    }

    private func postedNet(_ subtotal: HistoryPermittedSubtotal) -> some View {
        LabeledContent(HistoryCopy.text("Entered posted net spending"), value: HistoryCopy.money(subtotal.postedNetMinor, currency: subtotal.currency)).monospacedDigit()
    }

    private func subtotalDetails(_ subtotal: HistoryPermittedSubtotal) -> some View {
        HistorySubtotalDetails(subtotal: subtotal, shopLabel: model.periodShopLabel, sourceFocus: $sourceButtonFocus) { id in
            Task { await model.openPeriodSource(id, permitsAnalysis: { permitsPaidResults }) }
        }.disabled(model.busy)
    }

    @ViewBuilder private var periodEditor: some View {
        let currency = model.periodDraft?.currency ?? .groceryDefault()
        Section(HistoryCopy.currencyLabel("Period planning envelope · %@", currency: currency.rawValue)) {
            if model.periodDraft?.baseRevision == 0 {
                GroceryCurrencyPicker(selection: Binding(get: { currency }, set: {
                    selectedShop = ""
                    model.periodDraft?.changeCurrency($0)
                }))
                Text(HistoryCopy.text("Changing currency clears the entered budget, assigned shops and reservations."))
            }
            HistoryInput(HistoryCopy.text("Period title"), text: periodField(\.title))
            DatePicker(HistoryCopy.text("Period starts"), selection: periodDate(\.startsAt)).environment(\.timeZone, planningTimeZone)
            DatePicker(HistoryCopy.text("Period ends"), selection: periodDate(\.endsAt)).environment(\.timeZone, planningTimeZone)
            HistoryInput(HistoryCopy.text("Planning time zone"), text: periodField(\.timeZoneID)).textInputAutocapitalization(.never).autocorrectionDisabled()
            numericInput(HistoryCopy.currencyLabel("Shop budget after excluded reserve, %@", currency: currency.rawValue),
                    text: periodField(\.budget), keyboard: .decimalPad, focus: .budget)
            numericInput(HistoryCopy.currencyLabel("Reserve already excluded, optional %@", currency: currency.rawValue),
                    text: periodField(\.excludedReserve), keyboard: .decimalPad, focus: .excludedReserve)
            Text(HistoryCopy.text("Enter what you can spend after setting money aside. The reserve is shown for reference and will not be subtracted again."))
                .font(.footnote)
            Text(HistoryCopy.text("Totals follow the shops you assign, including any later credits recorded for those shops."))
                .font(.footnote)
        }.disabled(model.busy)
        Section(HistoryCopy.text("Assigned shops")) { assignedShops(currency.rawValue) }
        ForEach(model.periodDraft?.reservations ?? [], id: \.id) { reservation in
            Section(HistoryCopy.text("Future shop plan")) {
                if reservation.isFinal {
                    Text(reservation.originalText)
                    Text(reservation.amount)
                    Text(HistoryCopy.reservationState(reservation.state))
                    if !reservation.shopID.isEmpty { Text(verbatim: model.periodShopLabel(reservation.shopID)) }
                    Text(HistoryCopy.text("Applied and released evidence stays unchanged. Add a new reservation for a new plan."))
                        .font(.footnote)
                } else {
                    HistoryInput(HistoryCopy.text("Original plan or deferral wording"), text: reservationField(reservation.id, \.originalText), axis: .vertical)
                    numericInput(HistoryCopy.currencyLabel("Reserved amount in %@", currency: currency.rawValue),
                    text: reservationField(reservation.id, \.amount), keyboard: .decimalPad, focus: .reservation(reservation.id))
                    DatePicker(HistoryCopy.text("Planned date and time"), selection: reservationDate(reservation.id)).environment(\.timeZone, planningTimeZone)
                    Picker(HistoryCopy.text("Reservation state"), selection: reservationField(reservation.id, \.state)) {
                        Text(HistoryCopy.text("Reserved for a future shop")).tag("reserved")
                        Text(HistoryCopy.text("Released from this plan")).tag("released")
                        Text(HistoryCopy.text("Applied to an assigned shop")).tag("applied")
                    }
                    if reservation.state == "applied" {
                        Picker(HistoryCopy.text("Apply to shop"), selection: reservationField(reservation.id, \.shopID)) {
                            Text(HistoryCopy.text("Choose a shop")).tag("")
                            ForEach(model.periodDraft?.shopIDs ?? [], id: \.self) { id in Text(verbatim: model.periodShopLabel(id)).tag(id) }
                        }
                    }
                    Button(HistoryCopy.text("Remove this draft reservation"), role: .destructive) { model.periodDraft?.reservations.removeAll { $0.id == reservation.id } }
                        .frame(minHeight: 44)
                }
            }.disabled(model.busy)
        }
        Section {
            Button(HistoryCopy.text("Add a future reservation")) { model.periodDraft?.reservations.append(.init()) }
                .disabled(model.busy || (model.periodDraft?.reservations.count ?? 1000) >= 1000).frame(minHeight: 44)
            Text(HistoryCopy.text("Deferring a purchase moves expected spending. It does not establish savings. Applying a reservation transfers the plan to its assigned shop instead of counting it twice."))
                .font(.footnote)
            Toggle(HistoryCopy.text("I reviewed this ended period as complete"), isOn: Binding(get: { model.periodDraft?.reviewedComplete ?? false }, set: { model.periodDraft?.reviewedComplete = $0 }))
                .disabled(model.busy)
            if model.periodDraft?.reviewedComplete == true {
                DatePicker(HistoryCopy.text("Completion review date"), selection: periodDate(\.reviewedCompleteAt)).environment(\.timeZone, planningTimeZone).disabled(model.busy)
                Text(HistoryCopy.text("Completion review must follow the period end, with no reserved future plans. Financial reconciliation still depends on every shop's current evidence."))
                    .font(.footnote)
            }
            Button(HistoryCopy.text("Review complete period plan")) { model.reviewPeriod() }
                .buttonStyle(PrimaryAction())
                .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.reviewPeriod").disabled(!model.canEdit)
            Button(HistoryCopy.text("Cancel editing"), role: .cancel) { model.cancelReview(); model.periodDraft = nil }
                .disabled(model.busy).frame(minHeight: 44)
        }
    }

    @ViewBuilder private func assignedShops(_ currency: String) -> some View {
        shopPicker(selection: $selectedShop, currency: currency)
        Button(HistoryCopy.text("Assign selected shop")) {
            model.assignPeriodShop(selectedShop)
        }.disabled(!model.canAssignPeriodShop(selectedShop)).frame(minHeight: 44)
        ForEach(model.periodDraft?.shopIDs ?? [], id: \.self) { id in
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                Text(verbatim: model.periodShopLabel(id)).textSelection(.enabled)
                if !typeSize.isAccessibilitySize { Spacer() }
                Button(HistoryCopy.text("Remove"), role: .destructive) { model.periodDraft?.shopIDs.removeAll { $0 == id } }
                    .disabled(model.busy || (model.periodDraft?.reservations.contains { $0.state == "applied" && $0.shopID == id } ?? false))
                    .frame(minHeight: 44)
            }
        }
        Text(HistoryCopy.text("Every assigned shop is checked again before the reviewed plan can be saved."))
            .font(.footnote)
    }

    @ViewBuilder private func reviewSection(_ reviewed: HistoryReviewedWrite) -> some View {
        Section {
            switch reviewed {
            case .observation(let observation):
                Text(verbatim: model.periodShopLabel(observation.shopId))
                HistoryObservationDetails(observation: observation)
            case .period(let period, let revision):
                LabeledContent(HistoryCopy.text("Base revision"), value: revision.formatted())
                HistoryPeriodDetails(period: period, shopLabel: model.periodShopLabel)
            }
            Toggle(HistoryCopy.text("I reviewed these exact fields and their source"), isOn: $model.approved).disabled(model.busy)
            Button(HistoryCopy.text("Save reviewed record")) {
                Task {
                    let observationID: String?
                    if case .observation(let value) = reviewed { observationID = value.id } else { observationID = nil }
                    await model.applyReviewed(permitsPeriod: { permitsPaidResults })
                    if let observationID, model.selectedObservation?.id == observationID { editingObservation = false }
                }
            }
            .buttonStyle(PrimaryAction())
            .disabled(model.busy || !model.approved).frame(minHeight: 44).accessibilityIdentifier("history.applyReviewed")
            Button(HistoryCopy.text("Continue editing")) { model.cancelReview() }.disabled(model.busy).frame(minHeight: 44)
        } header: {
            HistoryHeading(HistoryCopy.text("Review exactly what will be saved"), symbol: "doc.text.magnifyingglass")
                .accessibilityFocused($headingFocus, equals: .review)
        }
        .id(Destination.review)
    }
    private var pendingSection: some View {
        Section(HistoryCopy.text("Reviewed write awaiting confirmation")) {
            if let pending = model.pending {
                switch pending {
                case .observation(let intent): HistoryObservationDetails(observation: intent.observation)
                case .period(let intent):
                    LabeledContent(HistoryCopy.text("Base revision"), value: intent.baseRevision.formatted())
                    HistoryPeriodDetails(period: intent.period, shopLabel: model.periodShopLabel)
                }
            }
            Text(HistoryCopy.text("The exact reviewed record and action identity are saved for retry. A retry sends those same bytes; it does not create a second record."))
            Text(HistoryCopy.text("Current access is checked again. Do not start a replacement action while this result is uncertain."))
            Button(HistoryCopy.text("Retry and reconcile the same write")) { Task { await model.retry(); if !model.hasUnresolvedWrite { editingObservation = false } } }
                .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.retry")
            Button(HistoryCopy.text("Review status and clear local retry"), role: .destructive) { clearingRetry = true }
                .disabled(model.busy).frame(minHeight: 44).accessibilityIdentifier("history.clearRetry")
        }
    }

    private func shopPicker(selection: Binding<String>, currency: String? = nil) -> some View {
        Group {
            Picker(HistoryCopy.text("Authorized shop"), selection: selection) {
                Text(HistoryCopy.text("Choose a shop")).tag("")
                ForEach(model.ownedShops.filter { currency == nil || $0.currency == currency }, id: \.shopId) { shop in
                    Text(HistoryCopy.shop(shop)).tag(shop.shopId)
                }
            }
            if model.ownedShopCursor != nil {
                Button(HistoryCopy.text("Load more assigned shops")) { Task { await model.loadOwnedShops(more: true) } }
                    .disabled(model.busy).frame(minHeight: 44)
            }
        }
    }
    private var planningTimeZone: TimeZone { TimeZone(identifier: model.periodDraft?.timeZoneID ?? "") ?? .current }
    private func periodField(_ key: WritableKeyPath<HistoryPeriodDraft, String>) -> Binding<String> {
        Binding(get: { model.periodDraft?[keyPath: key] ?? "" }, set: { model.periodDraft?[keyPath: key] = $0 })
    }
    private func periodDate(_ key: WritableKeyPath<HistoryPeriodDraft, Date>) -> Binding<Date> {
        Binding(get: { model.periodDraft?[keyPath: key] ?? Date() }, set: { model.periodDraft?[keyPath: key] = $0 })
    }
    private func reservationField(_ id: String, _ key: WritableKeyPath<HistoryReservationDraft, String>) -> Binding<String> {
        Binding(get: { model.periodDraft?.reservations.first { $0.id == id }?[keyPath: key] ?? "" }, set: { value in
            guard var draft = model.periodDraft, let index = draft.reservations.firstIndex(where: { $0.id == id }), !draft.reservations[index].isFinal else { return }
            draft.reservations[index][keyPath: key] = value; model.periodDraft = draft
        })
    }
    private func reservationDate(_ id: String) -> Binding<Date> {
        Binding(get: { model.periodDraft?.reservations.first { $0.id == id }?.plannedAt ?? Date() }, set: { value in
            guard var draft = model.periodDraft, let index = draft.reservations.firstIndex(where: { $0.id == id }), !draft.reservations[index].isFinal else { return }
            draft.reservations[index].plannedAt = value; model.periodDraft = draft
        })
    }
}

private extension HistoryEntryView {
    func paydayAction(revising: Bool) -> some View {
        Button {
            Task {
                selectedShop = ""
                await model.beginPayday(revising: revising, permits: { permitsPaidResults })
                if model.periodDraft?.isPayday == true, model.notice == nil { destination = .payday }
            }
        } label: {
            HistoryRouteLabel(HistoryCopy.text(revising ? "Revise trip limits" : "Plan to payday"),
                              detail: HistoryCopy.text(revising ? "Check new spending against your saved trips." : "Set money aside for later and split the rest by dinner night."),
                              symbol: "calendar.badge.clock", tint: DinnerTint.sage)
        }
        .disabled(!model.canEdit)
        .accessibilityIdentifier(revising ? "history.payday.revise" : "history.payday.new")
    }

    @ViewBuilder func paydayEditor(_ draft: HistoryPeriodDraft) -> some View {
        let code = draft.currency.rawValue
        let allocation = HistoryPaydayAllocation(draft, evidence: model.paydayEvidence)
        Section {
            DatePicker(HistoryCopy.text("Next payday"), selection: periodDate(\.endsAt), displayedComponents: .date)
                .environment(\.timeZone, planningTimeZone)
            numericInput(HistoryCopy.currencyLabel("Grocery budget before spending · %@", currency: code),
                         text: periodField(\.budget), keyboard: .decimalPad, focus: .budget)
                .accessibilityIdentifier("history.payday.budget")
            Text(HistoryCopy.text("Include money for later trips. Leave out any reserve you already set aside outside this plan."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            DisclosureGroup(HistoryCopy.text("Plan details")) {
                HistoryInput(HistoryCopy.text("Period title"), text: periodField(\.title))
                DatePicker(HistoryCopy.text("Period starts"), selection: periodDate(\.startsAt), displayedComponents: .date)
                    .environment(\.timeZone, planningTimeZone)
                LabeledContent(HistoryCopy.text("Planning time zone"), value: draft.timeZoneID)
                if let excluded = try? HistoryMoney.minor(draft.excludedReserve) {
                    LabeledContent(HistoryCopy.text("Reserve already excluded"), value: HistoryCopy.money(excluded, currency: code))
                }
                if draft.baseRevision == 0 {
                    GroceryCurrencyPicker(selection: Binding(get: { draft.currency }, set: { currency in
                        guard currency != draft.currency else { return }
                        selectedShop = ""
                        model.periodDraft?.changeCurrency(currency)
                        model.periodDraft?.addPaydayTrip()
                    }))
                    Text(HistoryCopy.text("Changing currency clears the entered budget, assigned shops and reservations."))
                        .font(.footnote)
                }
            }
            DisclosureGroup {
                assignedShops(code)
            } label: {
                Text(String(format: HistoryCopy.text("Assigned shops · %lld"), Int64(draft.shopIDs.count)))
            }
            Text(HistoryCopy.text("Only spending recorded against assigned shops counts. After a receipt, apply its saved trip to that shop and refresh."))
                .font(.footnote).foregroundStyle(Theme.secondary)
            Button(HistoryCopy.text("Refresh spending and dinners")) {
                Task {
                    focusedAmount = nil
                    await model.refreshPayday(permits: { permitsPaidResults })
                    if model.paydayEvidence != nil { destination = .limits }
                }
            }
            .frame(minHeight: 44).accessibilityIdentifier("history.payday.refresh")
        } header: {
            HistoryHeading(HistoryCopy.text("Plan to payday"), symbol: "calendar")
                .accessibilityFocused($headingFocus, equals: .payday)
        }
        .disabled(model.busy).id(Destination.payday)
        Section {
            paydaySummary(allocation, code: code)
            if let missing = model.paydayEvidence?.unverifiedDinnerShops, !missing.isEmpty {
                Text(HistoryCopy.text("Check the dinner counts below. These shops count toward spending, but their remaining dinner dates couldn’t be verified and are left out."))
                    .foregroundStyle(Theme.warning)
                ForEach(missing.sorted(), id: \.self) { id in
                    Text(verbatim: model.periodShopLabel(id)).font(.subheadline)
                }
            }
        } header: {
            HistoryHeading(HistoryCopy.text("Trip limits"), symbol: "basket")
                .accessibilityFocused($headingFocus, equals: .limits)
        }
        .id(Destination.limits)
        ForEach(draft.reservations.filter { !$0.isFinal }.sorted { $0.plannedAt < $1.plannedAt }) { row in
            paydayTrip(row, draft: draft, allocation: allocation)
        }
        Section {
            Button(HistoryCopy.text("Add a trip")) { model.periodDraft?.addPaydayTrip() }
                .frame(minHeight: 44).disabled(model.busy || draft.reservations.count >= 1000)
            if model.paydayEvidence?.unverifiedDinnerShops.isEmpty == false {
                Toggle(HistoryCopy.text("I checked the remaining dinner nights for each trip"), isOn: $model.paydayNightsConfirmed)
                    .disabled(model.busy || allocation.issue != nil)
                    .accessibilityIdentifier("history.payday.confirmNights")
            }
            Button(HistoryCopy.text("Review trip limits")) {
                if permitsPaidResults { model.reviewPeriod() }
            }
            .buttonStyle(PrimaryAction())
            .disabled(!model.canEdit || allocation.issue != nil || !model.hasReviewedPaydayNights)
            .accessibilityIdentifier("history.payday.review")
            Button(HistoryCopy.text("Cancel editing"), role: .cancel) {
                model.cancelReview(); model.periodDraft = nil
            }.frame(minHeight: 44).disabled(model.busy)
        }
    }

    @ViewBuilder func paydaySummary(_ allocation: HistoryPaydayAllocation, code: String) -> some View {
        if let amount = allocation.availableMinor {
            let caption = allocation.flexibleTrips == 0
                ? HistoryCopy.text("Unallocated after protected trips")
                : HistoryCopy.text("To split after spending and protected trips")
            HistoryPanel(HistoryCopy.money(abs(amount), currency: code),
                         detail: amount < 0 ? HistoryCopy.text("Over budget before adjustable trips") : caption,
                         pose: .math, tint: amount < 0 ? DinnerTint.honey : DinnerTint.sage)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("history.payday.remaining")
        }
        if let spending = model.paydayEvidence?.spending {
            LabeledContent(HistoryCopy.text("Entered posted net spending"),
                           value: HistoryCopy.money(spending.postedNetMinor, currency: code)).monospacedDigit()
            if let previous = model.previousPostedMinor, previous != spending.postedNetMinor {
                LabeledContent(HistoryCopy.text("Previously posted"), value: HistoryCopy.money(previous, currency: code))
                    .font(.subheadline).foregroundStyle(Theme.secondary).monospacedDigit()
            }
            LabeledContent(HistoryCopy.text("Expected unpaid amount"), value: HistoryCopy.range(spending.expectedUnpaid, currency: code))
                .monospacedDigit()
            if !spending.shops.isEmpty {
                Text(HistoryCopy.text("Limits use the highest expected cost. Holds and pending credits stay separate."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
                ForEach(spending.shops.filter { $0.projectedCommitment.upperMinor == nil }, id: \.shopId) { shop in
                    LabeledContent(HistoryCopy.text("Unknown upper bound"), value: model.periodShopLabel(shop.shopId))
                        .font(.subheadline)
                }
            }
        }
        if let issue = allocation.issue {
            if !model.busy {
                Text(verbatim: issue.message).font(.subheadline).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("history.payday.issue")
            }
        } else if allocation.flexibleTrips > 0 {
            Text(HistoryCopy.text(allocation.flexibleNights == 0
                ? "No dinners on the adjustable trips yet. Limits split evenly until you add nights."
                : "Limits follow dinner nights from each trip until the next, ending the day before payday."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
        }
    }

    @ViewBuilder func paydayTrip(_ row: HistoryReservationDraft, draft: HistoryPeriodDraft, allocation: HistoryPaydayAllocation) -> some View {
        let code = draft.currency.rawValue
        let saved = model.selectedPeriod?.period.reservations.first { $0.id == row.id }
        let previous = model.previousPaydayLimits[row.id] ?? saved?.amountMinor
        let limit = allocation.limits[row.id]
        Section {
            if let saved {
                Picker(HistoryCopy.text("Trip status"), selection: tripDisposition(row, saved: saved)) {
                    Text(HistoryCopy.text("Reserved for a future shop")).tag("reserved")
                    ForEach(draft.shopIDs, id: \.self) { id in
                        Text(HistoryCopy.text("Apply to shop") + " · " + model.periodShopLabel(id)).tag(id)
                    }
                    Text(HistoryCopy.text("Released from this plan")).tag("released")
                }
            }
            if row.state == "reserved" {
                if let limit, allocation.issue == nil {
                    LabeledContent(HistoryCopy.text(row.protectedLimit ? "Protected limit" : "Suggested limit"),
                                   value: HistoryCopy.money(limit, currency: code))
                        .font(.headline).monospacedDigit()
                        .accessibilityIdentifier("history.payday.limit." + row.id)
                }
                if let previous {
                    LabeledContent(HistoryCopy.text("Previous limit"), value: HistoryCopy.money(previous, currency: code))
                        .font(.subheadline).foregroundStyle(Theme.secondary).monospacedDigit()
                }
                DatePicker(HistoryCopy.text("Trip date"), selection: reservationDate(row.id), displayedComponents: .date)
                    .environment(\.timeZone, planningTimeZone)
                if let count = allocation.nights[row.id], let span = allocation.maxNights[row.id] {
                    Stepper(value: Binding(get: { count }, set: { newValue in
                        editPaydayTrip(row.id) { $0.dinnerNights = newValue }
                    }), in: 0...span) {
                        Text(String(format: HistoryCopy.text("Dinner nights · %lld"), Int64(count)))
                    }
                }
                if row.dinnerNights != nil {
                    Button(HistoryCopy.text("Use scheduled dinners")) { editPaydayTrip(row.id) { $0.dinnerNights = nil } }
                        .frame(minHeight: 44)
                }
                Toggle(HistoryCopy.text("Protect this amount"), isOn: Binding(get: { row.protectedLimit }, set: { locked in
                    editPaydayTrip(row.id) {
                        $0.protectLimit(locked, suggestedMinor: allocation.issue == nil ? limit : nil)
                    }
                }))
                if row.protectedLimit {
                    numericInput(HistoryCopy.currencyLabel("Reserved amount in %@", currency: code),
                                 text: reservationField(row.id, \.amount), keyboard: .decimalPad, focus: .reservation(row.id))
                }
                if saved == nil {
                    DisclosureGroup(HistoryCopy.text("Trip details")) {
                        HistoryInput(HistoryCopy.text("Trip name"), text: reservationField(row.id, \.originalText))
                        Button(HistoryCopy.text("Remove"), role: .destructive) {
                            model.periodDraft?.reservations.removeAll { $0.id == row.id }
                        }.frame(minHeight: 44)
                    }
                }
            } else {
                Text(HistoryCopy.text("This trip no longer reserves money. Its saved amount and date will stay in the record."))
                    .font(.footnote).foregroundStyle(Theme.secondary)
            }
        } header: {
            HistoryHeading(row.originalText.isEmpty ? HistoryCopy.text("Trip name") : row.originalText,
                           symbol: row.protectedLimit && row.state == "reserved" ? "lock" : "basket")
        }
        .disabled(model.busy)
    }

    func editPaydayTrip(_ id: String, change: (inout HistoryReservationDraft) -> Void) {
        guard var draft = model.periodDraft, draft.isPayday,
              let index = draft.reservations.firstIndex(where: { $0.id == id && !$0.isFinal }) else { return }
        change(&draft.reservations[index])
        model.periodDraft = draft
    }

    func tripDisposition(_ row: HistoryReservationDraft, saved: HistoryFutureReservation) -> Binding<String> {
        Binding(get: { row.state == "applied" ? row.shopID : row.state }, set: { selection in
            editPaydayTrip(row.id) { trip in
                let wasProtected = trip.protectedLimit
                trip = HistoryReservationDraft(saved)
                trip.protectedLimit = wasProtected
                if selection == "released" { trip.state = "released" }
                else if selection != "reserved" { trip.state = "applied"; trip.shopID = selection }
            }
        })
    }
}

private extension HistoryPaydayAllocation.Issue {
    var message: String {
        switch self {
        case .refresh: HistoryCopy.text("Refresh spending and dinners for the selected shops.")
        case .budget: HistoryCopy.text("Enter your grocery budget to see suggested limits.")
        case .dates: HistoryCopy.text("Check trip dates and dinner counts. Move past trips or mark them as applied or released. Each trip must be before payday.")
        case .trips: HistoryCopy.text("Add a future trip to plan the remaining money.")
        case .unknown: HistoryCopy.text("A shop has no upper cost yet. Review its whole checkout or reconcile its spending before setting limits.")
        case .protectedAmount: HistoryCopy.text("Enter an amount for each protected trip.")
        case .shortfall: HistoryCopy.text("Reduce a protected amount or adjust the budget before reviewing limits.")
        case .limit: HistoryCopy.text("This limit is too large. Split the amount across more trips.")
        }
    }
}

private struct HistoryDateFilter: View {
    let toggleTitle: String
    let pickerTitle: String
    let defaultDate: Date
    @Binding var date: Date?
    @Binding var lastSelection: Date?

    var body: some View {
        Toggle(toggleTitle, isOn: Binding(
            get: { date != nil },
            set: { enabled in
                if enabled {
                    date = lastSelection ?? defaultDate
                } else {
                    lastSelection = date
                    date = nil
                }
            }))
        if let selection = Binding($date) {
            DatePicker(pickerTitle, selection: selection, displayedComponents: [.date, .hourAndMinute])
        }
    }
}

struct HistoryObservationDetails: View {
    let observation: HistoryPriceObservation
    var featured = false
    var body: some View {
        Group {
            if featured {
                HistoryPanel(observation.itemName, detail: HistoryCopy.priceKind(observation.evidenceKind), pose: .search)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: observation.itemName).marketJournalTitle(.title2)
                    Text(HistoryCopy.priceKind(observation.evidenceKind))
                        .font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(HistoryCopy.observedAmount(observation.price, currency: observation.currency))
                .font(.title3.weight(.semibold)).monospacedDigit()
                .accessibilityLabel(priceLabel)
            switch observation.price {
            case .exact: EmptyView()
            case .bounded(_, _, let reason), .unknown(let reason): Text(verbatim: reason)
            }
            if let variant = observation.variant { LabeledContent(pantryText("Brand or variant"), value: variant) }
            if let ref = observation.sourceRevision {
                LabeledContent(HistoryCopy.text("Published evidence revision"), value: String(ref.revision))
            }
            LabeledContent(HistoryCopy.text("Pack label"), value: observation.packLabel)
            if let pack = observation.usablePack {
                LabeledContent(HistoryCopy.text("Original quantity wording"), value: pack.originalLiteral)
                Text("\(pack.amount.numerator)/\(pack.amount.denominator) " + HistoryCopy.unit(pack.unit.rawValue))
            } else { Text(HistoryCopy.text("Usable pack quantity not recorded")) }
            LabeledContent(HistoryCopy.text("Store"), value: observation.store)
            LabeledContent(HistoryCopy.text("Branch or location"), value: observation.branch)
            Text(HistoryCopy.channel(observation.channel.rawValue) + " · " + HistoryCopy.mode(observation.mode.rawValue))
            if !observation.eligibility.isEmpty { LabeledContent(HistoryCopy.text("Eligibility"), value: observation.eligibility) }
            LabeledContent(HistoryCopy.text("Evidence date and time"), value: HistoryCopy.date(observation.observedAt))
            LabeledContent(HistoryCopy.text("Source language or locale"), value: observation.sourceLocale)
            VStack(alignment: .leading, spacing: 4) {
                Text(HistoryCopy.text("Original source text")).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                Text(verbatim: observation.sourceText).textSelection(.enabled)
            }
            LabeledContent(HistoryCopy.text("Observation reference"), value: observation.id).font(.caption).textSelection(.enabled)
        }
    }

    private var priceLabel: String {
        let amount = HistoryCopy.observedAmount(observation.price, currency: observation.currency)
        switch observation.price {
        case .exact: return HistoryCopy.text("Entered price") + " · " + amount
        case .bounded: return HistoryCopy.text("Entered price range") + " · " + amount
        case .unknown: return amount
        }
    }
}

private struct HistoryPeriodDetails: View {
    let period: HistoryBudgetPeriod
    let shopLabel: (String) -> String
    var featured = false
    var body: some View {
        Group {
            if featured {
                HistoryPanel(period.title, detail: HistoryCopy.periodDates(period.startsAt, period.endsAt, timeZoneID: period.timeZoneId),
                             pose: .date, tint: DinnerTint.sage)
            } else {
                Text(verbatim: period.title).marketJournalTitle(.title2)
            }
            LabeledContent(HistoryCopy.text("Shop budget after excluded reserve"), value: HistoryCopy.money(period.shopBudgetMinor, currency: period.currency)).monospacedDigit()
            LabeledContent(HistoryCopy.text("Period starts"), value: HistoryCopy.date(period.startsAt, timeZoneID: period.timeZoneId))
            LabeledContent(HistoryCopy.text("Period ends"), value: HistoryCopy.date(period.endsAt, timeZoneID: period.timeZoneId))
            LabeledContent(HistoryCopy.text("Planning time zone"), value: period.timeZoneId)
            if let reserve = period.alreadyExcludedReserveMinor {
                LabeledContent(HistoryCopy.text("Reserve already excluded"), value: HistoryCopy.money(reserve, currency: period.currency)).monospacedDigit()
            }
            if !period.shopIds.isEmpty {
                HistoryHeading(HistoryCopy.text("Assigned shops"), symbol: "basket")
                ForEach(period.shopIds, id: \.self) { id in Text(verbatim: shopLabel(id)).textSelection(.enabled) }
            }
            ForEach(period.reservations, id: \.id) { reservation in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: reservation.originalText).font(.headline)
                    Text(HistoryCopy.money(reservation.amountMinor, currency: period.currency)).monospacedDigit()
                    Text(HistoryCopy.date(reservation.plannedAt, timeZoneID: period.timeZoneId)).foregroundStyle(Theme.secondary)
                    switch reservation.state {
                    case .reserved: Text(HistoryCopy.text("Reserved for a future shop"))
                    case .released: Text(HistoryCopy.text("Released from this plan"))
                    case .applied(let shopID): Text(HistoryCopy.text("Applied to an assigned shop")); Text(verbatim: shopLabel(shopID))
                    }
                }
            }
            if let reviewed = period.reviewedCompleteAt {
                LabeledContent(HistoryCopy.text("Completion review date"), value: HistoryCopy.date(reviewed, timeZoneID: period.timeZoneId))
            }
            LabeledContent(HistoryCopy.text("Period reference"), value: period.id).font(.caption).textSelection(.enabled)
        }
    }
}

private struct HistorySubtotalDetails: View {
    let subtotal: HistoryPermittedSubtotal
    let shopLabel: (String) -> String
    var sourceFocus: AccessibilityFocusState<String?>.Binding
    let openSource: (String) -> Void
    var body: some View {
        Group {
            LabeledContent(HistoryCopy.text("Expected credits, not yet deducted"), value: HistoryCopy.money(subtotal.pendingCreditsMinor, currency: subtotal.currency)).monospacedDigit()
            LabeledContent(HistoryCopy.text("Credits already included, not deducted again"), value: HistoryCopy.money(subtotal.includedCreditsMinor, currency: subtotal.currency)).monospacedDigit()
            LabeledContent(HistoryCopy.text("Payment holds, not spending"), value: HistoryCopy.money(subtotal.paymentHoldsMinor, currency: subtotal.currency)).monospacedDigit()
            LabeledContent(HistoryCopy.text("Expected unpaid amount"), value: HistoryCopy.range(subtotal.expectedUnpaid, currency: subtotal.currency)).monospacedDigit()
            LabeledContent(HistoryCopy.text("Projected commitment including posted spending"), value: HistoryCopy.range(subtotal.projectedCommitment, currency: subtotal.currency)).monospacedDigit()
            Text(HistoryCopy.text("Pending credits do not reduce posted spending. Holds are separate. A missing upper bound keeps the minimum remaining amount unknown."))
                .font(.footnote)
            ForEach(subtotal.shops, id: \.shopId) { shop in
                DisclosureGroup {
                    LabeledContent(HistoryCopy.text("Entered posted net spending"), value: HistoryCopy.money(shop.postedNetMinor, currency: shop.currency)).monospacedDigit()
                    LabeledContent(HistoryCopy.text("Expected unpaid amount"), value: HistoryCopy.range(shop.expectedUnpaid, currency: shop.currency)).monospacedDigit()
                    Text(shop.reconciledEntered ? HistoryCopy.text("Current entered evidence reconciled") : HistoryCopy.text("Shop evidence remains incomplete"))
                } label: { Text(verbatim: shopLabel(shop.shopId)) }
                if shop.sourceVersion.financialRevision > 0 {
                    Button(String(format: HistoryCopy.text("View source records · %@"), shopLabel(shop.shopId))) {
                        openSource(shop.shopId)
                    }
                    .id("history.source." + shop.shopId.lowercased())
                    .accessibilityFocused(sourceFocus, equals: shop.shopId.lowercased())
                }
            }
        }
    }
}

private struct HistoryBasketComparisonGate: View {
    @ObservedObject var model: HistoryFeatureModel
    let generation: UUID
    @Binding var itemQuery: String
    @EnvironmentObject private var membership: MembershipCoordinator
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            let permitted = membership.model?.hasPaidAccess == true &&
                model.canReadPaidHistory(context: membership.model?.context, snapshot: membership.model?.state.snapshot, at: tick.date)
            Group {
                if scenePhase == .active, model.currentGeneration == generation, permitted {
                    HistoryBasketComparisonView(model: model, itemQuery: $itemQuery)
                }
                else { Text(dinnerText("Planning access changed or expired. Reconnect and review again.")) }
            }
            .onChange(of: permitted, initial: true) { _, current in
                if !current, model.currentGeneration == generation {
                    itemQuery = ""
                    model.discardPaidResults()
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, model.currentGeneration == generation { model.invalidate() }
        }
    }
}

private struct HistoryBasketComparisonView: View {
    @ObservedObject var model: HistoryFeatureModel
    @Binding var itemQuery: String
    @Environment(\.dismiss) private var dismiss
    @State private var first: HistoryBasketComparison.Store?
    @State private var second: HistoryBasketComparison.Store?
    @State private var counts: [String: Int] = [:]
    @State private var matched: [String: String] = [:]
    @State private var confirmed = Set<String>()
    @State private var currency = "USD"

    private var matchingPrices: [HistoryPriceObservation] {
        historyItems(model.filteredObservations, matching: itemQuery)
    }
    private var rows: [HistoryPriceObservation] {
        guard model.authorized else { return [] }
        return matchingPrices.filter { $0.currency == currency && (HistoryDate.date($0.observedAt) ?? .distantFuture) <= Date() }
    }
    private var stores: [HistoryBasketComparison.Store] { Set(rows.map(HistoryBasketComparison.Store.init)).sorted() }
    private var firstRows: [HistoryPriceObservation] { rows.filter { HistoryBasketComparison.Store($0) == first } }
    private var secondRows: [HistoryPriceObservation] { rows.filter { HistoryBasketComparison.Store($0) == second } }
    private var selected: [HistoryPriceObservation] { firstRows.filter { counts[$0.id] != nil } }
    private func comparison(_ row: HistoryPriceObservation) -> HistoryBasketComparison.Cost? {
        guard let count = counts[row.id], let other = secondRows.first(where: { $0.id == matched[row.id] }) else { return nil }
        return HistoryBasketComparison.cost(row, other, count: count)
    }
    private func label(_ row: HistoryPriceObservation) -> String {
        [row.itemName, row.variant, row.packLabel, HistoryCopy.observedAmount(row.price, currency: row.currency),
         HistoryDate.date(row.observedAt)?.formatted(date: .abbreviated, time: .omitted), row.eligibility.isEmpty ? nil : row.eligibility]
            .compactMap { $0 }.joined(separator: " · ")
    }
    var body: some View {
        WorkingForm {
            if model.authorized {
                Section {
                    HistoryPanel(HistoryCopy.text("Choose the first store’s items"),
                                 detail: stores.count < 2 ? nil : HistoryCopy.text("Match each item to a dated price at a second store. Only confirmed pairs count toward the totals."),
                                 pose: .basket, tint: DinnerTint.sage)
                    Picker(HistoryCopy.text("Currency"), selection: $currency) {
                        ForEach(Array(Set(matchingPrices.map(\.currency))).sorted(), id: \.self) { code in Text(verbatim: code).tag(code) }
                    }
                    if stores.count < 2 {
                        Text(HistoryCopy.text("You need prices in the same currency at two stores or branches. Try a different currency, clear filters or load more prices."))
                            .accessibilityIdentifier("history.needsSecondStore")
                        if model.filter.isActive || !itemQuery.isEmpty {
                            Button(HistoryCopy.text("Clear price filters")) {
                                model.filter = HistoryPriceFilter()
                                itemQuery = ""
                            }
                            .frame(minHeight: 44)
                        }
                        Button(HistoryCopy.text("Back to price records")) { dismiss() }
                            .frame(minHeight: 44)
                    } else {
                        storePicker("First store", selection: $first, excluding: second)
                        storePicker("Second store", selection: $second, excluding: first)
                    }
                }
                if first != nil && second != nil {
                    Section(HistoryCopy.text("Selected basket")) {
                        ForEach(firstRows) { row in basketItem(row) }
                    }
                    if !selected.isEmpty { basketTotals }
                }
            }
        }.privacySensitive()
        .navigationTitle(HistoryCopy.text("Compare the same basket"))
        .onAppear {
            if !matchingPrices.contains(where: { $0.currency == currency }), let code = matchingPrices.first?.currency { currency = code }
        }
        .onChange(of: first) { _, _ in counts.removeAll(); matched.removeAll(); confirmed.removeAll() }
        .onChange(of: second) { _, _ in matched.removeAll(); confirmed.removeAll() }
        .onChange(of: currency) { _, _ in first = nil; second = nil }
    }

    @ViewBuilder private func basketItem(_ row: HistoryPriceObservation) -> some View {
        Toggle(isOn: Binding(get: { counts[row.id] != nil }, set: { chosen in
            counts[row.id] = chosen ? 1 : nil
            matched[row.id] = nil
            confirmed.remove(row.id)
        })) { Text(verbatim: label(row)) }
        if counts[row.id] != nil {
            Stepper(value: Binding(get: { counts[row.id] ?? 1 }, set: { counts[row.id] = $0; confirmed.remove(row.id) }), in: 1...100) {
                Text(HistoryCopy.text("First-store packs") + " · " + String(counts[row.id] ?? 1))
            }
            let candidates = secondRows.filter { HistoryBasketComparison.cost(row, $0, count: counts[row.id] ?? 1) != nil }
            if candidates.isEmpty {
                Text(HistoryCopy.text("No compatible price here. Check the item, variant, channel, fulfillment and offer terms. Both prices must be exact and the pack quantities comparable."))
                    .font(.subheadline).foregroundStyle(Theme.secondary)
            } else {
                Picker(HistoryCopy.text("Matching product at the second store"), selection: Binding(get: { matched[row.id] ?? "" }, set: { matched[row.id] = $0; confirmed.remove(row.id) })) {
                    Text(HistoryCopy.text("Unresolved")).tag("")
                    ForEach(candidates) { other in
                        Text(verbatim: label(other)).tag(other.id)
                    }
                }
            }
            if let value = comparison(row) {
                Text(HistoryCopy.text("Second-store packs") + " · " + String(value.packs))
                LabeledContent(first?.label ?? "", value: dinnerMoney(value.first)).monospacedDigit()
                LabeledContent(second?.label ?? "", value: dinnerMoney(value.second)).monospacedDigit()
                Toggle(HistoryCopy.text("I checked both dated prices and offer terms for these pack counts."), isOn: Binding(get: {
                    confirmed.contains(row.id)
                }, set: { checked in
                    if checked { confirmed.insert(row.id) } else { confirmed.remove(row.id) }
                }))
            }
        }
    }

    private var basketTotals: some View {
        let compared = selected.filter { confirmed.contains($0.id) }.compactMap(comparison)
        return Section {
            LabeledContent(HistoryCopy.text("Items compared"), value: "\(compared.count) / \(selected.count)")
            if !compared.isEmpty {
                LabeledContent(first?.label ?? "", value: dinnerMoney(try? WeeklyPurchaseReview.total(compared.map(\.first)))).monospacedDigit()
                LabeledContent(second?.label ?? "", value: dinnerMoney(try? WeeklyPurchaseReview.total(compared.map(\.second)))).monospacedDigit()
            }
            ForEach(selected.filter { !confirmed.contains($0.id) || comparison($0) == nil }) { row in Text(verbatim: row.itemName + " · " + HistoryCopy.text("Unresolved")) }
        } header: {
            HistoryHeading(HistoryCopy.text("Comparable items only"), symbol: "equal.circle")
        }
    }

    private func storePicker(_ title: String, selection: Binding<HistoryBasketComparison.Store?>,
                             excluding: HistoryBasketComparison.Store?) -> some View {
        Picker(HistoryCopy.text(title), selection: selection) {
            Text(HistoryCopy.text("Choose a store")).tag(Optional<HistoryBasketComparison.Store>.none)
            ForEach(stores.filter { $0 != excluding }, id: \.self) { store in Text(verbatim: store.label).tag(Optional(store)) }
        }
    }
}
