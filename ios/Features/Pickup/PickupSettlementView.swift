import SwiftUI
import CoreDomain

func settlementFact(_ label: String, value: String) -> some View {
    LabeledContent(label) {
        Text(verbatim: value).foregroundStyle(Theme.ink)
    }
}

/// One unsaved charge, hold or credit. The amount always uses the currency that
/// was shown when the editor opened, even if another tab changes the selection.
struct PickupSettlementDraft: Equatable {
    let source: PickupOrderSource?
    var date: Date
    var dateEdited = false
    var entryID = UUID()
    var kind: SettlementKind = .postedCharge
    var amount = ""
    var evidence = ""
    var creditID = ""
    var charge = ""
    var holdKey = ""

    var isCredit: Bool { [.pendingCredit, .postedCredit, .includedCredit].contains(kind) }
    var hasDraft: Bool {
        dateEdited || kind != .postedCharge || !amount.isEmpty || !evidence.isEmpty ||
            !creditID.isEmpty || !charge.isEmpty || !holdKey.isEmpty
    }

    func entry(hold: SettlementEntry? = nil) throws -> SettlementEntry {
        guard let source else { throw PickupError.invalidEvidence }
        let recordedAmount = kind == .holdRelease ? hold?.amount : try ComparisonModel.money(amount, currency: source.currency)
        guard let money = recordedAmount, !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              kind != .holdRelease || hold?.evidenceKey == holdKey,
              !isCredit || (!creditID.isEmpty && !charge.isEmpty) else { throw PickupError.invalidEvidence }
        return SettlementEntry(id: entryID, evidenceKey: evidence, kind: kind, amount: money, occurredAt: date,
                               creditID: isCredit ? creditID : nil, chargeEvidenceKey: isCredit ? charge : nil,
                               holdEvidenceKey: kind == .holdRelease ? hold?.evidenceKey : nil)
    }

    @MainActor func recordedID(in model: PickupModel) -> UUID? {
        guard var ledger = source?.original(in: model)?.settlement,
              ledger.entries.contains(where: { $0.id == entryID }) else { return nil }
        let hold = ledger.entries.first { $0.kind == .paymentHold && $0.evidenceKey == holdKey }
        // Replay on a copy uses the ledger's normalization of typed identifiers.
        // An unrelated retry or an edited draft cannot clear these fields.
        guard let submitted = try? entry(hold: hold),
              (try? ledger.appendReviewed(submitted)) == false else { return nil }
        return entryID
    }

    mutating func finish(_ id: UUID, at instant: Date) -> Bool {
        guard id == entryID else { return false }
        self = Self(source: source, date: instant)
        return true
    }
}

struct PickupSettlementView: View {
    @ObservedObject var model: PickupModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: PickupSettlementDraft
    @State private var submitting = false
    @State private var discardingDraft = false
    private enum EvidenceChange {
        case kind(SettlementKind), charge(String), hold(String), credit(String)
        case outcome(SettlementEntry, SettlementKind)
    }
    @State private var pendingChange: EvidenceChange?
    private enum Field { case amount, evidence, creditID }
    @FocusState private var field: Field?
    @State private var saveError: String?
    private var source: PickupOrderSource? { draft.source }
    private var evidenceLocked: Bool { submitting || model.saving || model.hasPendingSave }
    private var unsettledCredits: [SettlementEntry] {
        let entries = model.journey?.settlement.entries ?? []
        let settled = Set(entries.filter { [.postedCredit, .includedCredit].contains($0.kind) }.compactMap(\.creditID))
        return entries.filter { entry in
            entry.kind == .pendingCredit && entry.occurredAt <= model.stockReviewDate &&
                entry.creditID.map { !settled.contains($0) } == true
        }
    }
    private var pendingCredits: [SettlementEntry] { unsettledCredits.filter { $0.chargeEvidenceKey == draft.charge } }
    private var openHolds: [SettlementEntry] {
        let entries = model.journey?.settlement.entries ?? []
        let released = Set(entries.compactMap(\.holdEvidenceKey))
        return entries.filter { $0.kind == .paymentHold && $0.occurredAt <= model.stockReviewDate && !released.contains($0.evidenceKey) }
    }
    private var availableCharges: [SettlementEntry] {
        model.journey?.settlement.entries.filter {
            [.postedCharge, .postedTopUp].contains($0.kind) && $0.occurredAt <= model.stockReviewDate
        } ?? []
    }
    private var selectedHold: SettlementEntry? { openHolds.first { $0.evidenceKey == draft.holdKey } }
    @State private var nextShopRequested = false
    @AccessibilityFocusState private var nextShopFocused: Bool

    init(model: PickupModel) {
        self.model = model
        _draft = State(initialValue: PickupSettlementDraft(source: PickupOrderSource(model: model), date: model.stockReviewDate))
    }

    private var isCurrent: Bool { source?.matches(model) == true }
    var body: some View {
        ScrollViewReader { proxy in settlementForm(proxy) }
    }

    private func settlementForm(_ proxy: ScrollViewProxy) -> some View {
        WorkingForm {
            if isCurrent {
                currentSections(proxy)
            } else {
                blockedDraft
            }
        }.navigationTitle(pTr("Close the pickup"))
        .scrollDismissesKeyboard(.interactively)
        .navigationBarBackButtonHidden(!isCurrent && draft.hasDraft && !model.hasPendingSave)
        .onChange(of: draft.recordedID(in: model), initial: true) { _, id in
            // A retry can finish on another tab or while this view is offscreen.
            if let id { finish(id) }
        }
        .onChange(of: isCurrent) { _, current in
            if current { discardingDraft = false }
            else {
                field = nil
                saveError = nil
                pendingChange = nil
                nextShopRequested = false
            }
        }
        .keyboardDoneAction(visible: isCurrent && field != nil, title: pTr("Done"), identifier: "pickup.settlement.doneTyping") { field = nil }
        .alert(pTr("Evidence not saved"), isPresented: Binding(
            get: { isCurrent && saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button(pTr("Done"), role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .alert(pTr("Replace this evidence draft?"), isPresented: Binding(
            get: { isCurrent && pendingChange != nil }, set: { if !$0 { pendingChange = nil } }
        ), presenting: pendingChange) { change in
            Button(pTr("Cancel"), role: .cancel) { pendingChange = nil }
            Button(pTr("Start fresh evidence"), role: .destructive) { apply(change) }
        } message: { _ in
            Text(pTr("The entered amount and evidence ID will be cleared. Check the linked record and enter the evidence for the new selection."))
        }
        .alert(shopText("Discard this unsaved evidence?"), isPresented: $discardingDraft) {
            Button(pTr("Cancel"), role: .cancel) {}
            Button(shopText("Discard evidence draft"), role: .destructive) {
                guard !isCurrent, !model.hasPendingSave else { return }
                dismiss()
            }
        }
        // Keep the route mounted when creating the next draft changes selectedID.
        .modifier(PickupNextShopRoute(model: model, requested: Binding(
            get: { isCurrent && nextShopRequested }, set: { nextShopRequested = $0 }
        )) { nextShopFocused = true })
        .disabled(model.saving)
    }

    private var blockedDraft: some View {
        Section {
            Text(shopText("This form can’t save to the current pickup."))
                .font(.headline)
                .accessibilityIdentifier("pickup.settlement.sourceChanged")
            if let source, let original = source.original(in: model) {
                Button {
                    guard source.original(in: model) != nil, !model.saving, !model.hasPendingSave else { return }
                    model.selectedID = source.journeyID
                } label: {
                    ShopActionLabel(shopText("Return to original pickup"), detail: original.pickupHistoryTitle,
                                    systemImage: "arrow.uturn.backward")
                }
                .privacySensitive()
                .disabled(model.hasPendingSave)
                .accessibilityIdentifier("pickup.settlement.returnToPickup")
            } else {
                Text(pTr("The saved pickup changed or was removed. Reopen its current details before trying again."))
            }
            if draft.hasDraft && !model.hasPendingSave {
                Button(shopText("Discard evidence draft"), role: .destructive) { discardingDraft = true }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("pickup.settlement.discardDraft")
            }
        }
    }

    @ViewBuilder private func currentSections(_ proxy: ScrollViewProxy) -> some View {
        PickupSaveStatus(model: model) {
            if let id = draft.recordedID(in: model) { finish(id) }
        }
        if let journey = model.journey, let summary = try? journey.settlement.summary(asOf: model.stockReviewDate, currency: journey.currency) {
            settlementSummary(summary, journey: journey)
        }
        if let journey = model.journey, let workspaceID = model.sourceWorkspaceID {
            NavigationLink {
                PrivateSourceReferenceEntry(target: CaptureTarget(workspaceID: workspaceID,
                    containerID: journey.id, objectID: journey.id, revision: journey.revision, kind: .receiptEvidence),
                    initialLabel: captureText("Receipt source"), sourceCurrent: {
                        model.ready && !model.saving && !model.hasPendingSave && model.sourceWorkspaceID == workspaceID &&
                        model.journey?.id == journey.id && model.journey?.revision == journey.revision
                    }, makePantry: model.pantryRouteAvailable ? model.makePantryModel : nil)
            } label: {
                ShopActionLabel(captureText("Receipt photos and reviewed lines"), systemImage: "doc.viewfinder")
            }
            .accessibilityLabel(captureText("Receipt photos and reviewed lines"))
            .accessibilityIdentifier("pickup.scanReceipt")
        }
        evidenceEditor.disabled(evidenceLocked)
        if let records = model.journey?.settlement.entries, !records.isEmpty {
            Section(pTr("Saved financial records")) {
                ForEach(records) { entry in savedRecord(entry, records: records, proxy: proxy) }
            }
        }
        finishSection.disabled(evidenceLocked)
        if let journey = model.journey {
            PickupFeedbackSection(model: model, journey: journey) {
                proxy.scrollTo(PickupFeedbackSection.stopOfferingRow, anchor: .bottom)
            }
        }
    }

    private func settlementSummary(_ summary: SettlementSummary, journey: PickupJourney) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: journey.pickupHistoryTitle).font(.headline).privacySensitive()
                VStack(alignment: .leading, spacing: 3) {
                    Text(pTr("Paid so far")).font(.subheadline).foregroundStyle(Theme.secondary)
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: pMoney(summary.paidSoFar)).font(.largeTitle.weight(.semibold)).fixedSize()
                        Text(verbatim: pMoney(summary.paidSoFar)).font(.headline)
                    }
                    .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(pTr("Paid so far"))
                .accessibilityValue(pMoney(summary.paidSoFar))
                if availableCharges.isEmpty {
                    Text(shopText("No posted charges recorded.")).font(.subheadline).foregroundStyle(Theme.secondary)
                }
                Divider()
                PickupAmountRow(pTr("Pending credits · not deducted"), pMoney(summary.pendingCredits))
                PickupAmountRow(pTr("Credits already included in charges"), pMoney(summary.includedCredits))
                PickupAmountRow(pTr("Payment holds · not spending"), pMoney(summary.paymentHolds))
            }
            .fixedSize(horizontal: false, vertical: true)
            .shopPaper()
            .privacySensitive()
        } header: {
            Text(pTr("Actual money · separate from food"))
        } footer: {
            Text(pTr("A credit does not add food or repair a meal. A credit already included in a net charge is not subtracted again."))
        }
    }

    private var evidenceEditor: some View {
        Section(pTr("Record evidence")) {
            Picker(pTr("Record type"), selection: Binding(get: { draft.kind }, set: { request(.kind($0)) })) {
                Text(pTr("Posted charge")).tag(SettlementKind.postedCharge)
                Text(pTr("Posted top-up purchase")).tag(SettlementKind.postedTopUp)
                Text(pTr("Payment hold")).tag(SettlementKind.paymentHold)
                Text(pTr("Confirmed full hold release")).tag(SettlementKind.holdRelease)
                Text(pTr("Pending credit")).tag(SettlementKind.pendingCredit)
                Text(pTr("Posted credit")).tag(SettlementKind.postedCredit)
                Text(pTr("Credit already included in net charge")).tag(SettlementKind.includedCredit)
            }.accessibilityIdentifier("pickup.settlement.kind")
            if let recordHint {
                Text(recordHint).font(.subheadline).foregroundStyle(Theme.secondary)
            }
            if draft.isCredit {
                Picker(pTr("Original posted charge"), selection: Binding(get: { draft.charge }, set: { request(.charge($0)) })) {
                    Text(pTr("Choose a charge")).tag("")
                    ForEach(availableCharges) { entry in Text(verbatim: evidenceLabel(entry)).tag(entry.evidenceKey) }
                }
                if availableCharges.isEmpty {
                    Text(shopText("Record the original posted charge first.")).foregroundStyle(Theme.secondary)
                }
            }
            if draft.kind == .holdRelease {
                Picker(pTr("Original payment hold"), selection: Binding(get: { draft.holdKey }, set: { request(.hold($0)) })) {
                    Text(pTr("Choose a hold")).tag("")
                    ForEach(openHolds) { entry in
                        Text(verbatim: evidenceLabel(entry)).tag(entry.evidenceKey)
                    }
                }
                if let selectedHold { settlementFact(pTr("Amount"), value: pMoney(selectedHold.amount)) }
            } else {
                PickupEvidenceField(title: String(format: pTr("Amount (%@)"), source?.currency.rawValue ?? ""), amount: $draft.amount, focus: $field, field: .amount)
            }
            identifierField(pTr("Unique receipt or transaction evidence ID"), text: $draft.evidence, input: .evidence)
            if draft.isCredit {
                if [.postedCredit, .includedCredit].contains(draft.kind), !pendingCredits.isEmpty {
                    Picker(financialText("Credit being settled"), selection: Binding(
                        get: { pendingCredits.contains { $0.creditID == draft.creditID } ? draft.creditID : "" },
                        set: { request(.credit($0)) }
                    )) {
                        Text(financialText("A separate credit")).tag("")
                        ForEach(pendingCredits) { pending in
                            if let id = pending.creditID {
                                Text(verbatim: evidenceLabel(pending) + " · " + id).tag(id)
                            }
                        }
                    }
                }
                if [.postedCredit, .includedCredit].contains(draft.kind),
                   let selected = pendingCredits.first(where: { $0.creditID == draft.creditID }) {
                    settlementFact(financialText("Credit being settled"), value: evidenceLabel(selected))
                } else {
                    identifierField(pTr("Credit identity (same for pending and posted)"), text: $draft.creditID, input: .creditID)
                }
            }
            DatePicker(pTr("Evidence date"), selection: Binding(get: { draft.date }, set: {
                draft.date = $0
                draft.dateEdited = true
            }), in: ...model.stockReviewDate)
            Button(pTr("Save financial evidence")) { save() }
                .buttonStyle(PrimaryAction())
                .disabled(model.hasPendingSave || (draft.kind == .holdRelease && selectedHold == nil))
        }
        .id("pickup.evidenceEditor")
    }

    private var recordHint: String? {
        switch draft.kind {
        case .pendingCredit: return shopText("A pending credit leaves the paid total unchanged.")
        case .postedCredit: return shopText("Use this for a separate refund. It reduces the paid total.")
        case .includedCredit: return shopText("The charge already reflects this credit. The paid total stays the same.")
        case .paymentHold: return pTr("Payment hold · separate from spending")
        case .holdRelease: return openHolds.isEmpty ? shopText("No holds available to release.") : nil
        case .postedCharge, .postedTopUp: return nil
        }
    }

    private func identifierField(_ title: String, text: Binding<String>, input: Field) -> some View {
        WorkingField(title, onTitleTap: { field = input }) {
            TextField("", text: text)
                .textFieldStyle(WorkingInputStyle())
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($field, equals: input)
                .submitLabel(.done)
                .onSubmit { field = nil }
        }
    }

    private func savedRecord(_ entry: SettlementEntry, records: [SettlementEntry], proxy: ScrollViewProxy) -> some View {
        let now = model.stockReviewDate
        let outcome = records.first { record in
            guard record.occurredAt <= now else { return false }
            switch entry.kind {
            case .pendingCredit:
                return entry.creditID != nil && record.creditID == entry.creditID &&
                    [.postedCredit, .includedCredit].contains(record.kind)
            case .paymentHold:
                return record.kind == .holdRelease && record.holdEvidenceKey == entry.evidenceKey
            default: return false
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(pTr(entry.kind.rawValue)) · \(pMoney(entry.amount))").font(.headline).monospacedDigit()
            Text(verbatim: entry.evidenceKey).font(.subheadline).foregroundStyle(Theme.secondary)
            LabeledContent(pTr("Evidence date")) {
                Text(entry.occurredAt, format: .dateTime.month().day().year().hour().minute())
            }
            if entry.occurredAt > now {
                Text(pTr("This entry is dated later and is excluded from these totals.")).foregroundStyle(Theme.warning)
            }
            if let id = entry.creditID { settlementFact(pTr("Credit ID"), value: id) }
            if let original = entry.chargeEvidenceKey {
                settlementFact(pTr("Original posted charge"), value: original)
            } else if let hold = entry.holdEvidenceKey {
                settlementFact(pTr("Original payment hold"), value: hold)
            }
            if let outcome {
                Divider()
                Text(verbatim: pTr(outcome.kind.rawValue) + " · " + evidenceLabel(outcome))
                    .font(.subheadline.weight(.medium)).monospacedDigit()
            }
            if unsettledCredits.contains(where: { $0.id == entry.id }) {
                Menu {
                    Button(pTr("Posted credit")) { request(.outcome(entry, .postedCredit)); proxy.scrollTo("pickup.evidenceEditor", anchor: .top) }
                    Button(pTr("Credit already included in net charge")) { request(.outcome(entry, .includedCredit)); proxy.scrollTo("pickup.evidenceEditor", anchor: .top) }
                } label: {
                    ShopActionLabel(pTr("Record credit outcome"), systemImage: "arrow.turn.down.right")
                }
                .disabled(evidenceLocked)
                .accessibilityLabel(pTr("Record credit outcome"))
                .accessibilityValue(evidenceLabel(entry))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .privacySensitive()
    }

    private var finishSection: some View {
        Section {
            Text(pTr("Closing preserves unresolved meal needs and pending credits for later correction. Feedback is optional."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if let current = model.journey, current.pickup != nil || current.basket == nil, current.closedAt == nil {
                Button(pTr("Close this pickup")) {
                    guard let source, source.matches(model) else { return }
                    Task {
                        guard source.matches(model) else { return }
                        await model.change { value in
                            guard value.id == current.id, value.closedAt == nil else { throw CocoaError(.validationMissingMandatoryProperty) }
                            value.closedAt = Date()
                        }
                    }
                }.buttonStyle(PrimaryAction())
            }
            if let closed = model.journey?.closedAt {
                ShopHeading(pTr("Closed"), detail: closed.formatted(), pose: .checked)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(pTr("Closed")): \(closed.formatted())")
            }
            Button { if isCurrent { nextShopRequested = true } } label: {
                ShopActionLabel(pTr("Review next shop"), systemImage: "list.bullet.clipboard")
            }
            .accessibilityLabel(pTr("Review next shop"))
            .accessibilityFocused($nextShopFocused)
        }
    }

    private func evidenceLabel(_ entry: SettlementEntry) -> String {
        [pMoney(entry.amount), entry.occurredAt.formatted(date: .abbreviated, time: .shortened), entry.evidenceKey]
            .joined(separator: " · ")
    }

    private func request(_ change: EvidenceChange) {
        guard isCurrent, !evidenceLocked else { return }
        // Choosing an initial link adds context. Replacing that link starts a different record.
        let replacesRecord: Bool
        switch change {
        case .kind(let value): guard value != draft.kind else { return }; replacesRecord = true
        case .charge(let value): guard value != draft.charge else { return }; replacesRecord = !draft.charge.isEmpty
        case .hold(let value): guard value != draft.holdKey else { return }; replacesRecord = !draft.holdKey.isEmpty
        case .credit(let value): guard value != draft.creditID else { return }; replacesRecord = !draft.creditID.isEmpty
        case .outcome: replacesRecord = true
        }
        if replacesRecord && (!draft.amount.isEmpty || !draft.evidence.isEmpty || !draft.creditID.isEmpty) {
            pendingChange = change
        } else { apply(change, clearEntry: replacesRecord) }
    }

    private func apply(_ change: EvidenceChange, clearEntry: Bool = true) {
        guard isCurrent, !evidenceLocked else { return }
        if case .outcome(let entry, _) = change, !unsettledCredits.contains(entry) {
            saveError = pTr("This credit changed. Review the current financial records.")
            return
        }
        if clearEntry {
            draft.amount = ""
            draft.evidence = ""
            draft.date = model.stockReviewDate
            draft.dateEdited = false
            draft.entryID = UUID()
        }
        switch change {
        case .kind(let next):
            draft.kind = next
            draft.charge = ""; draft.holdKey = ""; draft.creditID = ""
        case .charge(let next):
            if !draft.charge.isEmpty { draft.creditID = "" }
            draft.charge = next
        case .hold(let next): draft.holdKey = next
        case .credit(let next): draft.creditID = next
        case .outcome(let entry, let outcome):
            guard let original = entry.chargeEvidenceKey, let pending = entry.creditID else { return }
            draft.kind = outcome
            draft.charge = original
            draft.creditID = pending
            draft.holdKey = ""
        }
    }

    private func save() {
        guard let source, source.matches(model), !evidenceLocked else { return }
        do {
            let submitted = draft
            let entry = try submitted.entry(hold: selectedHold)
            submitting = true
            field = nil
            Task {
                defer { submitting = false }
                guard source.matches(model), submitted == draft else { return }
                let saved = await model.settle(entry, source: source)
                guard submitted == draft else { return }
                if saved {
                    finish(entry.id)
                } else if source.matches(model) {
                    saveError = model.error
                }
            }
        } catch {
            saveError = pTr("Enter a valid amount and evidence ID. Credits must link to an original posted charge.")
        }
    }

    private func finish(_ id: UUID) {
        guard draft.finish(id, at: model.stockReviewDate) else { return }
        field = nil
        pendingChange = nil
        saveError = nil
    }
}

/// The shopper can cancel the selection sheet until the new draft has been saved.
/// Subsequent list, dinner and staple work uses the ordinary pushed navigation stack.
struct PickupNextShopRoute: ViewModifier {
    @ObservedObject var model: PickupModel
    @Binding var requested: Bool
    let restoreFocus: () -> Void
    @State private var review: PickupJourney?
    @State private var openedDraft: UUID?
    @State private var savedID: UUID?

    func body(content: Content) -> some View {
        content.onChange(of: requested) { _, launch in
            guard launch else { return }
            requested = false
            guard let source = model.journey else { return }
            if source.isFreshNextShopDraft {
                openedDraft = source.id
            } else if let existing = model.journeys.first(where: { $0.originShopID == source.id }) {
                model.selectedID = existing.id
                openedDraft = existing.id
            } else {
                review = source
            }
        }
        .sheet(item: $review, onDismiss: {
            if let id = savedID { savedID = nil; openedDraft = id }
            else { restoreFocus() }
        }) { source in
            NavigationStack {
                PickupNextShopSelection(model: model, source: source) { id in
                    savedID = id
                    review = nil
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(tr("Cancel")) { review = nil }.disabled(model.saving || model.hasPendingSave)
                    }
                }
            }.presentationDetents([.large]).interactiveDismissDisabled(model.saving || model.hasPendingSave)
        }
        .navigationDestination(item: $openedDraft) { id in
            if let journey = model.journey, journey.id == id {
                if journey.isFreshNextShopDraft { PickupNextShopDraft(model: model, journeyID: id) }
                else if journey.isAtHomeOnlyPlan { LedgerAtHomePlanView(model: model) }
                else { PickupHomeView(model: model) }
            }
        }
    }
}

private struct PickupNextShopSelection: View {
    @ObservedObject var model: PickupModel
    let source: PickupJourney
    let didSave: (UUID) -> Void
    @State private var choices: [UUID: NextShopDisposition] = [:]

    var body: some View {
        let remaining = try? source.nextShopMealNeeds(closing: choices, at: model.stockReviewDate)
        return WorkingForm {
            PickupSaveStatus(model: model)
            Text(pTr("Review each carryover. The new draft clears old prices, quotes, offers and checkout status. Prior history stays intact."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            ForEach(source.deferred.filter { $0.status == "review" }) { need in
                Section(header: Text(need.line.name).foregroundStyle(Theme.secondary)) {
                    Text(pQuantity(need.line.quantity)).font(.headline).monospacedDigit()
                    Picker(pTr("For this trip"), selection: Binding(get: { choices[need.id] ?? .keep }, set: { choices[need.id] = $0 })) {
                        Text(pTr("Keep deferred")).tag(NextShopDisposition.keep)
                        Text(pTr("Accept into the next draft and reprice")).tag(NextShopDisposition.accept)
                        Text(pTr("Already handled · no new purchase")).tag(NextShopDisposition.handled)
                        Text(pTr("Dismiss this need")).tag(NextShopDisposition.dismissed)
                    }
                    if (choices[need.id] ?? .keep) == .keep, let workspaceID = model.sourceWorkspaceID {
                        ContextualReminderLink(request: .init(target: .deferral(workspaceID: workspaceID, journeyID: source.id, needID: need.id),
                            sourceRevision: source.revision, sourceSavedAt: source.savedAt))
                            .disabled(model.saving || model.hasPendingSave)
                    }
                }
            }
            NavigationLink(HistoryCopy.text("Family decision history")) { FamilyDecisionsEntry(localShopID: source.id) }
            Section(header: Text(pTr("Open meal needs")).foregroundStyle(Theme.secondary)) {
                if let remaining {
                    ForEach(remaining.urgent) { need in
                        Text("\(need.meal): \(need.food) · \(pQuantity(need.required))").font(.headline).monospacedDigit()
                        if remaining.unverified.contains(need.id) { Text(pTr("Short or unverified amount. Review.")) }
                        if let due = need.due { LabeledContent(pTr("Needed by"), value: due.formatted()) }
                    }
                    ForEach(remaining.meals) { need in
                        Text("\(need.name) · \(pQuantity(need.amount))").font(.headline).monospacedDigit()
                        if remaining.unverified.contains(need.id) { Text(pTr("Short or unverified amount. Review.")) }
                        if let due = source.savedMealDeadline(for: need.id) { LabeledContent(pTr("Needed by"), value: due.formatted()) }
                    }
                } else {
                    Text(pTr("Could not prepare this change. Your saved pickup has not changed."))
                }
                Text(pTr("Prior receipts and money remain with the previous pickup for review."))
            }
            Button(pTr("Create fresh next-shop draft")) {
                Task {
                    guard let remaining else { return }
                    let accepted = Set(choices.filter { $0.value == .accept }.keys)
                    let closing = choices.filter { $0.value == .handled || $0.value == .dismissed }
                    _ = await model.startNextShop(accept: accepted, closing: closing, sourceID: source.id, sourceRevision: source.revision, reviewedMeals: remaining)
                }
            }.buttonStyle(PrimaryAction()).disabled(remaining == nil || model.saving || model.hasPendingSave)
        }
        .navigationTitle(pTr("Next shop"))
        .onChange(of: model.selectedID) { _, newID in
            // A retried store write can also finish this exact creation.
            if let id = newID, model.journey?.originShopID == source.id { didSave(id) }
        }
    }
}

private struct PickupNextShopDraft: View {
    @ObservedObject var model: PickupModel
    let journeyID: UUID
    @Environment(\.pickupLedger) private var ledger

    var body: some View {
        WorkingForm {
            PickupSaveStatus(model: model)
            Text(pTr("Fresh draft saved. Review its store, slot and prices before checkout."))
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            if let journey = model.journey { PickupSavedStockSection(model: model, journey: journey) }
            if let ledger {
                NavigationLink {
                    PickupListBridgeView(model: model, ledger: ledger, journeyID: journeyID)
                } label: {
                    ShopActionLabel(pTr("Open next shopping list"), systemImage: "cart")
                }
                .accessibilityLabel(pTr("Open next shopping list"))
                .accessibilityIdentifier("pickupOpenCreatedNextList")
                NavigationLink(dinnerText("Accepted dinners and Free reusable dinner")) {
                    NextShopDinnerContextEntry(pickup: model, ledger: ledger, journeyID: journeyID)
                }.accessibilityIdentifier("nextShop.reuseDinner")
                NavigationLink(ledgerText("Review prior staples")) {
                    PickupListBridgeView(model: model, ledger: ledger, journeyID: journeyID, reviewStaples: true)
                }
            } else { Text(pTr("Return to Shop to open the editable list for this saved draft.")) }
            NavigationLink(HistoryCopy.text("Family decision history")) { FamilyDecisionsEntry(localShopID: journeyID) }
        }.navigationTitle(pTr("Next shop"))
    }
}
