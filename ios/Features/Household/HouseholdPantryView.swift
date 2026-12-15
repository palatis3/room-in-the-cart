import CoreDomain
import HouseholdClient
import SwiftUI

struct HouseholdPantryLink: View {
    @ObservedObject var household: HouseholdModel
    var body: some View {
        if let scope = household.householdPantryScope, let service = household.service {
            NavigationLink {
                HouseholdPantryView(household: household, scope: scope, service: service)
            } label: {
                HistoryRouteLabel(householdPantryText("Household pantry"), symbol: "cabinet", tint: DinnerTint.sage)
            }.accessibilityIdentifier("household.pantry")
        }
    }
}

struct HouseholdPantryView: View {
    @ObservedObject var household: HouseholdModel
    @StateObject private var model: HouseholdPantryModel
    @State private var sheet: Sheet?
    @State private var clearingRetry = false
    private var destination: String { household.projection?.household.label ?? householdPantryText("Household pantry") }
    private enum Sheet: Identifiable, Equatable {
        case receipt(HouseholdPantryPage), addition(HouseholdPantryPage), correction(HouseholdPantryPage, HouseholdPantryPage.Lot), grants, staples
        var id: Int {
            switch self { case .addition: 0; case .grants: 1; case .correction: 2; case .staples: 3; case .receipt: 4 }
        }
    }
    init(household: HouseholdModel, scope: HouseholdPantryRuntime, service: HouseholdService) {
        self.household = household
        _model = StateObject(wrappedValue: HouseholdPantryModel(scope: scope, service: service, store: household.pantryPendingStore,
            projection: { [weak household] in household?.householdPantryScope == scope ? household?.projection : nil },
            recheckAccess: { [weak household] in await household?.refresh() }))
    }
    var body: some View {
        Group {
            if household.householdPantryScope == model.scope {
                JournalList(sectionSpacing: 12) {
                    if let notice = model.notice {
                        Text(notice).foregroundStyle(Theme.ink).accessibilityIdentifier("householdPantry.notice")
                    }
                    if let page = model.page {
                        Section {
                            HouseholdPantryDestination(name: destination, pose: model.lots.isEmpty ? .welcome : .searching)
                                .dinnerPaper(DinnerTint.sage)
                                .listRowInsets(EdgeInsets())
                                .listRowBackground(Color.clear)
                            if model.pending == nil {
                                Button { sheet = .addition(page) } label: {
                                    Label(ht("Add food to storage"), systemImage: "plus")
                                }
                                .buttonStyle(PrimaryAction())
                                .accessibilityIdentifier("householdPantry.add")
                                Button { sheet = .receipt(page) } label: {
                                    PantryRouteLabel(householdPantryText("Add receipt to household pantry"), systemImage: pantryReceiptSymbol)
                                }
                                .accessibilityIdentifier("householdPantry.receipt")
                            }
                            HouseholdTonightLink(household: household)
                            Button { sheet = .staples } label: {
                                PantryRouteLabel(householdPantryText("Staple reminders"), systemImage: "bell")
                            }
                            .accessibilityIdentifier("householdPantry.staples")
                        }
                        if let pending = model.pending {
                            Section {
                                switch pending.intent.change {
                                case .receipt(let receipt):
                                    HouseholdReceiptFacts(receipt: receipt)
                                case .addition(let addition): PantryAdditionFacts(addition: addition)
                                case .correction(let correction):
                                    if let lot = model.lots.first(where: { $0.id == correction.lotId }) { Text(lot.foodName) }
                                    LabeledContent(householdPantryText("Corrected count"), value: deliveryQuantityText(correction.quantity))
                                }
                                if pending.reviewOnly == true {
                                    Text(HouseholdPantryModel.receiptReviewGuidance).foregroundStyle(Theme.warning)
                                } else {
                                    Text(householdPantryText("Check the stock below. Retrying sends the same change.")).foregroundStyle(Theme.secondary)
                                    if let deadline = serviceDate(pending.intent.expiresAt), deadline > Date() {
                                        Button(householdPantryText("Retry the same change"), systemImage: "arrow.clockwise") { Task { await model.retry() } }
                                            .accessibilityIdentifier("householdPantry.retry")
                                    } else { Text(householdPantryText("The retry period has ended.")) }
                                }
                                Button(householdPantryText("Clear saved retry"), role: .destructive) { clearingRetry = true }
                                    .confirmationDialog(householdPantryText("Clear the saved retry after checking stock?"), isPresented: $clearingRetry, titleVisibility: .visible) {
                                        Button(householdPantryText("I checked the stock. Clear retry."), role: .destructive) { Task { await model.clearReviewedRetry() } }
                                        Button(ht("Cancel"), role: .cancel) {}
                                    }
                            } header: {
                                HistoryHeading(householdPantryText("Saved pantry change"), symbol: "clock.arrow.circlepath")
                            }
                        }
                        Section {
                            if model.lots.isEmpty { HouseholdEmptyStock() }
                            ForEach(model.lots) { lot in
                                VStack(alignment: .leading, spacing: 4) {
                                    HouseholdPantryBatch(lot: lot)
                                    if model.pending == nil, lot.origin == .manual, lot.observation != nil {
                                        Button { sheet = .correction(page, lot) } label: {
                                            Label(householdPantryText("Correct count"), systemImage: "pencil")
                                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel(Text(householdPantryText("Correct count")) + Text(verbatim: " · " + lot.foodName))
                                        .accessibilityIdentifier("householdPantry.correct." + lot.id.uuidString)
                                    }
                                }
                            }
                            if page.nextCursor != nil {
                                Button(householdPantryText("Load more food")) { Task { await model.loadMore() } }
                                    .accessibilityIdentifier("householdPantry.more")
                            }
                        } header: {
                            HistoryHeading(householdPantryText("Stored food"), symbol: "cabinet")
                        } footer: {
                            if model.lots.contains(where: { $0.origin == .delivery }) {
                                Text(householdPantryText("The shopper can correct delivery amounts in What came home for that order."))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if household.projection?.capabilities.contains("my_feedback_withdrawal") == true, let service = household.service {
                            NavigationLink {
                                SharedFeedbackWithdrawalView(household: household, scope: model.scope, service: service)
                            } label: {
                                PantryRouteLabel(cookingText("Review my shared meal feedback"), systemImage: "text.bubble")
                            }
                        }
                    }
                    if model.busy { ProgressView(ht("Checking service…")) }
                    Button(householdPantryText("Reload pantry"), systemImage: "arrow.clockwise") { Task { await model.load() } }
                        .accessibilityIdentifier("householdPantry.refresh")
                }.disabled(model.busy)
            } else { ContentUnavailableView(ht("Household access changed"), systemImage: "lock") }
        }
        .navigationTitle(householdPantryText("Household pantry"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if household.householdPantryScope == model.scope, model.scope.managesGrants, model.page != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { sheet = .grants } label: {
                        Label(householdPantryText("Manage pantry access"), systemImage: "person.badge.key")
                    }
                    .disabled(model.busy)
                    .accessibilityIdentifier("householdPantry.manage")
                }
            }
        }
        .task { await model.load() }
        .onDisappear { model.dismiss() }
        .onChange(of: household.householdPantryScope) { _, updated in
            if updated != model.scope { sheet = nil; model.dismiss() }
        }
        .onChange(of: model.page == nil) { _, empty in if empty { sheet = nil } }
        .sheet(item: $sheet) { item in
            if household.householdPantryScope == model.scope, model.page != nil {
                // Refresh or access loss can already have closed this editor while its command was in flight.
                let closeEditor = { if sheet == item { sheet = nil } }
                NavigationStack {
                    switch item {
                    case .receipt(let reviewed): HouseholdReceiptEntry(model: model, page: reviewed,
                        household: destination, householdModel: household, closeEditor: closeEditor)
                    case .addition(let reviewed): HouseholdPantryEditor(model: model, page: reviewed, destination: destination, closeEditor: closeEditor)
                    case .correction(let page, let lot): HouseholdPantryCountEditor(model: model, page: page, lot: lot, destination: destination, closeEditor: closeEditor)
                    case .staples: HouseholdStaplesView(model: model)
                    case .grants: HouseholdPantryGrantsView(model: model)
                    }
                }.interactiveDismissDisabled(model.busy)
            }
        }
    }
}

private struct HouseholdPantryDestination: View {
    let name: String
    var pose: PantryPear.Pose? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: name).marketJournalTitle(.title2)
                BrandScopeLabel(pantryText("Adults with pantry access can see and update this food."), systemImage: "person.2")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let pose, !typeSize.isAccessibilitySize {
                PantryPear(pose: pose, size: typeSize >= .xxLarge ? 52 : 76)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .privacySensitive()
        .padding(.vertical, 4)
    }
}

private struct HouseholdPantryBatch: View {
    let lot: HouseholdPantryPage.Lot
    private(set) var dates = ReceiptDateDisplay()

    private var source: String {
        if lot.origin == .delivery { return sharedRecoveryText("Delivery") }
        return lot.receiptEvidence == nil ? ht("Food already at home") : pantryText("Purchase receipt")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HouseholdBatchHeading(name: lot.foodName, location: lot.location.rawValue, quantity: lot.observation?.quantity)
            PantryStorageFacts(storedAt: lot.storedAt, useFirstAt: lot.useFirstAt, tags: lot.exclusionTags)
            LabeledContent(ht("Food source"), value: source)
            if let checked = (lot.observation?.confirmedAt).flatMap(serviceDate) {
                LabeledContent(ht("Previously confirmed"), value: checked.formatted())
            }
            if let evidence = lot.receiptEvidence {
                VStack(alignment: .leading, spacing: 6) {
                    JournalSourceLabel(kind: .receipt, title: evidence.merchant).font(.headline)
                    Text(dates.civilDay(evidence.purchaseDay, style: .abbreviated)).foregroundStyle(Theme.secondary)
                    HouseholdReceiptLineFacts(row: evidence.line, currency: evidence.currency)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .pantryPaper()
            }
        }
        .font(.subheadline)
        .monospacedDigit()
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }
}

struct HouseholdPantryConfirmButton: View {
    @ObservedObject var model: HouseholdPantryModel
    let page: HouseholdPantryPage
    let change: HouseholdPantryChange
    let title: String
    let identifier: String
    let closeEditor: () -> Void
    @State private var retryPreparation = false

    private var receiptNeedsReview: Bool {
        if case .receipt(let receipt) = change { return model.rejectedReceipt == receipt }
        return false
    }

    var body: some View {
        Button(title) {
            Task {
                switch await model.confirmChange(change, reviewed: page) {
                case .savedForSubmission: closeEditor()
                case .retryPreparation: retryPreparation = true
                case .receiptNeedsReview, .unavailable: break
                }
            }
        }
        .buttonStyle(PrimaryAction())
        .disabled(!model.permitsReceiptReview(page) || receiptNeedsReview)
        .accessibilityIdentifier(identifier)
        if receiptNeedsReview {
            Text(HouseholdPantryModel.receiptReviewGuidance).foregroundStyle(Theme.warning).accessibilityIdentifier("householdReceipt.reviewNotice")
        }
        if retryPreparation {
            Text(householdPantryText("Your change is still open. Try confirming again when the service is available."))
                .foregroundStyle(Theme.warning)
                .accessibilityIdentifier("householdPantry.confirmationNotice")
        }
    }
}

private struct PantryStorageFacts: View {
    let storedAt: String?
    let useFirstAt: String?
    let tags: [String]
    var body: some View {
        if let useFirst = useFirstAt.flatMap(serviceDate) {
            LabeledContent(ht("Use first by"), value: useFirst.formatted()).fontWeight(.semibold)
        }
        if let stored = storedAt.flatMap(serviceDate) { LabeledContent(ht("Stored at"), value: stored.formatted()) }
        if !tags.isEmpty { LabeledContent(householdPantryText("Food exclusions"), value: tags.joined(separator: ", ")) }
    }
}

private struct PantryAdditionFacts: View {
    let addition: HouseholdPantryAddition
    var body: some View {
        HouseholdBatchHeading(name: addition.foodName, location: addition.location.rawValue, quantity: addition.quantity)
            .accessibilityElement(children: .combine)
        if let checked = serviceDate(addition.confirmedAt) { LabeledContent(ht("Previously confirmed"), value: checked.formatted()) }
        PantryStorageFacts(storedAt: addition.storedAt, useFirstAt: addition.useFirstAt, tags: addition.exclusionTags)
    }
}

struct HouseholdPantryDraft {
    var name = ""
    var location = HouseholdPantryLocation.pantry
    var literal = ""
    var unit = UnitOfMeasure.count
    var exclusions = ""
    var storedAt = Date()
    var useFirstAt = Date()
    var knownStored = false
    var knownUseFirst = false

    func review(at now: Date = Date()) throws -> HouseholdPantryAddition {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let quantity = try pantryEntryQuantity(literal, unit: unit)
        guard !knownStored || storedAt <= now else { throw ClientError.configuration }
        let value = HouseholdPantryAddition(foodName: name.trimmingCharacters(in: .whitespacesAndNewlines), location: location,
            storedAt: knownStored ? formatter.string(from: storedAt) : nil, useFirstAt: knownUseFirst ? formatter.string(from: useFirstAt) : nil,
            exclusionTags: exclusions.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            confirmedAt: formatter.string(from: now), quantity: quantity)
        try value.validate()
        return value
    }
}

private struct HouseholdPantryEditor: View {
    @ObservedObject var model: HouseholdPantryModel
    let page: HouseholdPantryPage
    let destination: String
    let closeEditor: () -> Void
    @State private var draft = HouseholdPantryDraft()
    @State private var reviewed: HouseholdPantryAddition?
    @State private var invalid = false
    @FocusState private var focus: HouseholdStockField?

    var body: some View {
        WorkingForm {
            HouseholdPantryDestination(name: destination, pose: reviewed?.useFirstAt != nil || reviewed?.storedAt != nil ? .dates : nil)
            if let reviewed {
                Section {
                    PantryAdditionFacts(addition: reviewed)
                    Button(householdPantryText("Edit addition"), systemImage: "pencil") { self.reviewed = nil }
                } header: {
                    HistoryHeading(householdPantryText("Review pantry addition"), symbol: "checklist")
                }
                HouseholdPantryConfirmButton(model: model, page: page, change: .addition(reviewed),
                    title: householdPantryText("Confirm and add food"), identifier: "householdPantry.confirm", closeEditor: closeEditor)
            } else {
                HouseholdStockName(name: $draft.name, identifier: "householdPantry.name", focus: $focus)
                HouseholdStockQuantity(title: ht("Confirmed usable quantity"), identifier: "householdPantry.quantity",
                                       literal: $draft.literal, unit: $draft.unit, focus: $focus)
                Section {
                    Picker(ht("Storage location"), selection: $draft.location) {
                        ForEach(HouseholdPantryLocation.allCases, id: \.self) { Text(pantryLocation($0.rawValue)).tag($0) }
                    }
                    HouseholdStockDates(knownStored: $draft.knownStored, storedAt: $draft.storedAt,
                                        knownUseFirst: $draft.knownUseFirst, useFirstAt: $draft.useFirstAt)
                    HouseholdStockExclusions(exclusions: $draft.exclusions, focus: $focus)
                } header: {
                    HistoryHeading(pantryText("Storage details"), symbol: "calendar")
                }
                if invalid {
                    Text(householdPantryText("Check the food name, amount and exclusions.")).foregroundStyle(Theme.error)
                }
                Button(householdPantryText("Review pantry addition")) {
                    focus = nil
                    do { reviewed = try draft.review(); invalid = false } catch { invalid = true }
                }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier("householdPantry.review")
            }
        }
        .disabled(model.busy)
        .keyboardDoneAction(visible: focus != nil, title: tr("Done")) { focus = nil }
        .navigationTitle(ht("Add food to storage"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel"), action: closeEditor).disabled(model.busy) } }
    }
}

private func pantryEntryQuantity(_ literal: String, unit: UnitOfMeasure) throws -> SharedMealQuantity? {
    try DinnerEntry.quantity(literal, unit: unit).map {
        SharedMealQuantity(amount: .init(numerator: Int($0.amount.numerator), denominator: Int($0.amount.denominator)),
                           unit: unit.rawValue, originalLiteral: $0.originalLiteral)
    }
}

private struct HouseholdPantryCountEditor: View {
    @ObservedObject var model: HouseholdPantryModel
    let page: HouseholdPantryPage
    let lot: HouseholdPantryPage.Lot
    let destination: String
    let closeEditor: () -> Void
    @FocusState private var focus: HouseholdStockField?
    @State private var literal: String
    @State private var unit: UnitOfMeasure
    @State private var reviewed: HouseholdPantryCountCorrection?
    @State private var invalid = false

    init(model: HouseholdPantryModel, page: HouseholdPantryPage, lot: HouseholdPantryPage.Lot,
         destination: String, closeEditor: @escaping () -> Void) {
        self.model = model
        self.page = page
        self.lot = lot
        self.destination = destination
        self.closeEditor = closeEditor
        let count = lot.observation?.quantity
        _literal = State(initialValue: count?.originalLiteral ?? "")
        _unit = State(initialValue: count.flatMap { UnitOfMeasure(rawValue: $0.unit) } ?? .count)
    }

    var body: some View {
        WorkingForm {
            HouseholdPantryDestination(name: destination)
            Section {
                WorkingRecordHeading(lot.foodName, detail: pantryLocation(lot.location.rawValue),
                                     systemImage: householdPantrySymbol(lot.location.rawValue))
                LabeledContent(householdPantryText("Previous count"), value: deliveryQuantityText(lot.observation?.quantity))
                    .monospacedDigit()
                if let reviewed {
                    LabeledContent(householdPantryText("Corrected count"), value: deliveryQuantityText(reviewed.quantity))
                        .font(.headline).monospacedDigit()
                }
            }
            if let reviewed {
                Button(householdPantryText("Edit count"), systemImage: "pencil") { self.reviewed = nil }
                HouseholdPantryConfirmButton(model: model, page: page, change: .correction(reviewed),
                    title: householdPantryText("Confirm corrected count"), identifier: "householdPantry.confirmCount", closeEditor: closeEditor)
            } else {
                HouseholdStockQuantity(title: householdPantryText("Corrected count"), identifier: "householdPantry.correctedQuantity",
                                       literal: $literal, unit: $unit, focus: $focus)
                if invalid { Text(householdPantryText("Check the count and unit.")).foregroundStyle(Theme.error) }
                Button(householdPantryText("Review count")) {
                    focus = nil
                    do {
                        reviewed = try .init(lot: lot, confirmedAt: Date.now.ISO8601Format(),
                                             quantity: pantryEntryQuantity(literal, unit: unit))
                        invalid = false
                    } catch { invalid = true }
                }
                .buttonStyle(PrimaryAction())
                .accessibilityIdentifier("householdPantry.reviewCount")
            }
        }
        .disabled(model.busy)
        .keyboardDoneAction(visible: focus != nil, title: tr("Done")) { focus = nil }
        .navigationTitle(householdPantryText("Correct count"))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(ht("Cancel"), action: closeEditor).disabled(model.busy) } }
    }
}

private struct HouseholdPantryGrantsView: View {
    @ObservedObject var model: HouseholdPantryModel
    @Environment(\.dismiss) private var dismiss
    @State private var target: HouseholdPantryGrants.Adult?
    var body: some View {
        JournalList {
            Section {
                Text(householdPantryText("Adults with pantry access can see stored food, add food and correct counts."))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pantryPaper()
                if let grants = model.grants {
                    if grants.adults.isEmpty { Text(householdPantryText("There are no other active adults to manage.")) }
                    ForEach(grants.adults) { adult in
                        Button { target = adult } label: {
                            PantryRouteLabel(adult.label,
                                             detail: adult.enabled ? householdPantryText("Has pantry access") : householdPantryText("No pantry access"),
                                             systemImage: adult.enabled ? "person.crop.circle.badge.checkmark" : "lock")
                        }
                        .accessibilityHint(adult.enabled ? householdPantryText("Remove access") : householdPantryText("Grant access"))
                        .privacySensitive()
                    }
                }
                if model.busy { ProgressView(ht("Checking service…")) }
            }
            Button(householdPantryText("Reload pantry access"), systemImage: "arrow.clockwise") { Task { await model.loadGrants() } }
        }.navigationTitle(householdPantryText("Manage pantry access"))
            .disabled(model.busy)
            .task { await model.loadGrants() }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
            .alert(target?.enabled == true ? householdPantryText("Remove pantry access?") : householdPantryText("Grant pantry access?"),
                   isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { adult in
                Button(adult.enabled ? householdPantryText("Remove access") : householdPantryText("Grant access"), role: adult.enabled ? .destructive : nil) {
                    Task { await model.changeGrant(adult) }
                }
                Button(ht("Cancel"), role: .cancel) {}
            } message: { adult in Text(verbatim: adult.label) }
    }
}
