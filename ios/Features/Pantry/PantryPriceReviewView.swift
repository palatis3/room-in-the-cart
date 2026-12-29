import CoreDomain
import LocalStore
import SwiftUI

private func insight(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "PantryPriceInsights")
}

private func moneyLabel(_ minor: Int64, _ currency: String) -> String {
    (Decimal(minor) / 100).formatted(.currency(code: currency).presentation(.isoCode))
}

/// Spoken and visible removal details use the saved threshold, even if the
/// editor contains an unsaved change. A product name requires current evidence.
struct PriceTargetReviewLabel {
    let reference: String
    let product: String
    let amount: String

    init(target: PantryPriceTarget, evidence: PantryPriceInsights.Observation?) {
        reference = insight("Target reference") + " · " + target.reviewCode
        let verified = evidence.flatMap { (try? $0.basis.identifier()) == target.id ? $0 : nil }
        product = verified.map { productLabel($0.row) } ?? insight("Item unavailable")
        if let currency = target.currencyCode ?? verified?.basis.currency {
            amount = moneyLabel(target.minor, currency)
        } else {
            let number = (Decimal(target.minor) / 100).formatted(.number.precision(.fractionLength(2)))
            amount = number + " · " + insight("Currency not recorded")
        }
    }

    var summary: String { [reference, product, amount].joined(separator: " · ") }
    var removal: String { insight("Remove target") + " · " + summary }
}

private struct PriceSession: Equatable, Identifiable {
    let id: UUID
    let adult: PantryDigestScope
    let access: UUID
    let inventory: InventoryState
    let day: Date
}

/// The individual record stays free. Check the live seat on each read, at
/// presentation, after the read and immediately before committing a target.
struct PantryPriceReviewLink: View {
    @ObservedObject var model: PantryModel
    let expected: InventoryState
    var row: PrivatePriceEvidence?
    @ObservedObject private var store = PantryDigestStore.shared.priceTargets
    @EnvironmentObject private var household: HouseholdModel
    @EnvironmentObject private var membership: MembershipCoordinator
    @EnvironmentObject private var access: WorkspaceAccess
    @EnvironmentObject private var pickup: PickupModel
    @Environment(\.pantryDigestAccess) private var digest
    @Environment(\.guardianChildCoordinator) private var child
    @Environment(\.scenePhase) private var scene
    @State private var opened: PriceSession?
    @State private var checked: Read?
    @State private var matches = 0
    @State private var hasTarget = false

    private struct Read: Equatable {
        let session: PriceSession
        let generation: UUID
    }

    private var scope: PriceSession? {
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable, child?.presented != true,
              household.canOpenMembership, household.projection?.grantId == nil,
              let digest, digest.authorized(), digest.scope.origin == expected.workspaceID,
              let identity = CapturePrivateIdentity.current(access: access, household: household),
              PantryDigestScope(origin: expected.workspaceID, identity: identity) == digest.scope,
              expected.active, model.snapshot?.state == expected, model.permitsReceiptSource,
              pickup.pantryReadIsCurrent, pickup.pantrySnapshot?.state == expected,
              pickup.ready, !pickup.saving, !pickup.hasPendingSave else { return nil }
        return PriceSession(id: model.generation, adult: digest.scope, access: access.generation,
                            inventory: expected, day: Calendar.current.startOfDay(for: Date()))
    }

    private var paid: Bool { membership.model(for: household.membershipSession)?.hasPaidAccess == true }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let active = scope
            let read = paid ? active.map { Read(session: $0, generation: store.generation) } : nil
            Group {
                if let read {
                    Button { opened = read.session } label: {
                        linkLabel(ready: checked == read)
                    }
                    .accessibilityIdentifier(row == nil ? "prices.insights" : "prices.target")
                } else if active != nil, row == nil {
                    HouseholdDiscoveryLink(household: household, accessibilityID: "prices.membership", origin: .packChange)
                }
            }
            .task(id: read) { await checkTargets(read) }
            .onChange(of: read?.session) { _, new in if opened != new { opened = nil } }
        }
        .sheet(item: $opened) { session in
            NavigationStack {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if paid, session == scope {
                        PantryPriceReview(model: model, session: session, selected: row,
                                          authorized: { paid && session == scope })
                    } else {
                        Text(pantryText("Private price history is unavailable."))
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(tr("Done")) { opened = nil } }
                }
            }.privacySensitive()
        }
    }

    @ViewBuilder private func linkLabel(ready: Bool) -> some View {
        if row != nil {
            HistoryRouteLabel(insight(ready && hasTarget ? "Edit target price" : "Set target price"),
                              detail: insight("Saved prices only"), symbol: "scope", tint: DinnerTint.sage)
        } else {
            let detail = ready && matches > 0
                ? insight("Targets met today") + " · " + matches.formatted()
                : insight("Household · Price changes, discards and targets")
            HistoryRouteLabel(insight("Review saved prices"), detail: detail,
                              symbol: ready && matches > 0 ? "checkmark.circle.fill" : "chart.line.uptrend.xyaxis",
                              tint: DinnerTint.sage)
        }
    }

    private func checkTargets(_ read: Read?) async {
        checked = nil
        matches = 0
        hasTarget = false
        guard let read else { return }
        @MainActor func current() -> Bool { !Task.isCancelled && paid && read.session == scope && read.generation == store.generation }
        do {
            guard current() else { return }
            let targets = try store.load(read.session.adult)
            if let row, let key = try PantryPriceBasis(row)?.identifier() {
                hasTarget = targets.contains { $0.id == key }
            } else if !targets.isEmpty {
                let result = try await model.priceInsights(expected: expected, includeDiscards: false, authorized: current)
                guard current() else { return }
                matches = result.matches(for: targets).count
            }
            checked = read
        } catch {
            // Opening the full review offers a retry. Never display an old match count.
            if current() { checked = nil }
        }
    }
}

private struct PantryPriceReview: View {
    @ObservedObject var model: PantryModel
    let session: PriceSession
    let selected: PrivatePriceEvidence?
    let authorized: @MainActor () -> Bool
    @ObservedObject private var store = PantryDigestStore.shared.priceTargets
    @State private var report: PantryPriceInsights?
    @State private var hits: [Data: PantryPriceInsights.Observation] = [:]
    @State private var pausedItems: [Data: PantryPriceInsights.Observation] = [:]
    @State private var targets = [PantryPriceTarget]()
    @State private var failed = false
    @State private var retry = UUID()
    @State private var loaded: UUID?
    @State private var saved: String?
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        JournalList {
            if failed {
                Text(insight("Couldn’t check all records. No results are shown."))
                Button(pantryText("Try again")) { retry = UUID() }
            } else if authorized(), let report, loaded == store.generation {
                if let saved {
                    Label(saved, systemImage: "checkmark.circle.fill").foregroundStyle(Theme.onSelection)
                        .listRowBackground(Theme.selection)
                }
                if let selected, let source = report.byID[selected.id], source.row == selected {
                    let key = try? source.basis.identifier()
                    let target = targets.first { $0.id == key }
                    Section {
                        PriceObservationView(item: source)
                        targetEditor(item: source, previous: target)
                        if let target {
                            if report.source(for: target) == nil {
                                Text(insight("The original price changed or is missing. This target is paused."))
                            } else {
                                hit(target)
                            }
                        }
                    } header: { HistoryHeading(insight("Target price"), symbol: "scope") }
                } else if selected != nil {
                    Text(insight("This price can’t be used for a target. Check the date, product and pack."))
                } else {
                    targetSection(report)
                    changes(report)
                    discards(report)
                }
            } else {
                ProgressView(pantryText("Working…"))
            }
        }
        .navigationTitle(insight(selected == nil ? "Review saved prices" : "Target price"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: retry) { await load() }
        .onChange(of: store.generation) { _, _ in retry = UUID() }
    }

    private func load() async {
        failed = false
        loaded = nil
        targets = []
        hits = [:]
        pausedItems = [:]
        report = nil
        let version = store.generation
        do {
            guard authorized() else { throw PantryDigestFailure.denied }
            let values = try store.load(session.adult)
            let result = try await model.priceInsights(expected: session.inventory, includeDiscards: selected == nil, authorized: authorized)
            guard authorized(), !Task.isCancelled, version == store.generation else { return }
            let identities = try await result.pausedIdentities(for: values)
            guard authorized(), !Task.isCancelled, version == store.generation else { return }
            pausedItems = identities
            report = result
            hits = result.matches(for: values)
            targets = values
            loaded = version
        } catch {
            guard !Task.isCancelled, authorized() else { return }
            failed = true
        }
    }

    private func targetEditor(item: PantryPriceInsights.Observation?, previous: PantryPriceTarget?) -> some View {
        let label = previous.map { PriceTargetReviewLabel(target: $0, evidence: item ?? pausedItems[$0.id]) }
        return PriceTargetEditor(model: model, session: session, item: item, previous: previous, removalLabel: label,
                                 authorized: authorized) {
            saved = $0
        }
    }

    @ViewBuilder private func hit(_ target: PantryPriceTarget) -> some View {
        if let observation = hits[target.id] {
            Label(insight("Met today"), systemImage: "checkmark.circle.fill").font(.headline)
            PriceObservationView(item: observation)
        } else {
            Text(insight("No match in today’s saved prices")).foregroundStyle(Theme.secondary)
        }
    }

    private func targetSection(_ report: PantryPriceInsights) -> some View {
        Section {
            Text(insight("Today’s saved prices only. This iPhone doesn’t check stores or send notifications."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if targets.isEmpty {
                Text(insight("To set a target, open a price with a saved food or variant and a pack size."))
            }
            ForEach(targets) { target in
                if let item = report.source(for: target) {
                    DisclosureGroup {
                        PriceObservationView(item: item)
                        targetEditor(item: item, previous: target)
                        hit(target)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: productLabel(item.row)).font(.headline)
                            Text(verbatim: insight("Target price") + " · " + moneyLabel(target.minor, item.basis.currency))
                            if hits[target.id] != nil {
                                Label(insight("Met today"), systemImage: "checkmark.circle.fill")
                            }
                        }
                    }
                } else {
                    let label = PriceTargetReviewLabel(target: target, evidence: pausedItems[target.id])
                    DisclosureGroup {
                        Text(insight("The original price changed or is missing. This target is paused."))
                        targetEditor(item: nil, previous: target)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(insight("Paused target"), systemImage: "pause.circle").font(.headline)
                            Text(verbatim: label.product)
                            Text(verbatim: label.amount).monospacedDigit()
                            Text(verbatim: label.reference).font(.footnote).foregroundStyle(Theme.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        } header: { HistoryHeading(insight("Price targets"), symbol: "scope") }
    }

    private func datesLabel(_ report: PantryPriceInsights) -> Text {
        Text(verbatim: dates.purchaseDay(report.start, style: .abbreviated) + " – " +
             dates.purchaseDay(report.through, style: .abbreviated))
    }

    private func changes(_ report: PantryPriceInsights) -> some View {
        Section {
            datesLabel(report)
            Text(insight("First and last paid prices on different days for the same pack, after recorded refunds and discounts. A lower price doesn’t show how much you saved."))
                .font(.subheadline).foregroundStyle(Theme.secondary)
            if report.changes.isEmpty { Text(insight("No records")) }
            ForEach(report.changes) { change in
                DisclosureGroup {
                    PriceObservationView(item: change.first)
                    PriceObservationView(item: change.last)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: productLabel(change.last.row)).font(.headline)
                        let amount = moneyLabel(abs(change.difference), change.last.basis.currency)
                        if change.difference == 0 {
                            Text(insight("No change"))
                        } else {
                            Text(verbatim: insight(change.difference < 0 ? "Paid less" : "Paid more") + " · " + amount)
                                .monospacedDigit()
                        }
                    }
                }
            }
        } header: { HistoryHeading(insight("Price changes"), symbol: "chart.line.uptrend.xyaxis") }
    }

    private func discards(_ report: PantryPriceInsights) -> some View {
        let names = Dictionary(uniqueKeysWithValues: (model.snapshot?.lots ?? []).map { ($0.id, $0.name) })
        let unmeasured = report.discards.filter { $0.amount == nil }.count
        return Section {
            datesLabel(report)
            if report.discards.isEmpty {
                Text(insight("No records"))
            } else {
                LabeledContent(insight("With an amount"), value: (report.discards.count - unmeasured).formatted())
                LabeledContent(insight("Without an amount"), value: unmeasured.formatted())
                ForEach(report.discards) { event in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: names[event.lotID] ?? pantryText("Unknown")).font(.headline)
                        Text(verbatim: event.amount.map { pantryQuantity($0) } ?? insight("Amount not recorded"))
                        Text(verbatim: [dates.timestamp(event.date), event.reason].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(Theme.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: { HistoryHeading(insight("Recorded discards"), symbol: "trash") }
    }
}

private func productLabel(_ row: PrivatePriceEvidence) -> String {
    [row.name, row.variant, row.pack.map(packageLabel)].compactMap { $0 }.joined(separator: " · ")
}

private struct PriceObservationView: View {
    let item: PantryPriceInsights.Observation
    private(set) var dates = ReceiptDateDisplay()
    var body: some View {
        let row = item.row
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: productLabel(row)).font(.headline)
            Text(verbatim: priceSource(row) + " · " + priceAmount(row)).monospacedDigit()
            Text(verbatim: [row.store, row.branch, dates.purchaseDay(row)].compactMap { $0 }.joined(separator: " · "))
            Text(verbatim: [row.mode?.ledgerLabel, row.eligibility, shelfTaxLabel(row.taxTreatment)]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(Theme.secondary)
            if !item.credits.isEmpty {
                ForEach(item.credits) { credit in
                    if case .adjustment(_, _, let kind) = credit.source {
                        Text(verbatim: [pantryText(kind == .refund ? "Refund for this item" : "Discount for this item"),
                                        priceAmount(credit), dates.purchaseDay(credit)].joined(separator: " · "))
                    }
                }
                LabeledContent(insight("Net paid"), value: moneyLabel(item.net, row.currencyCode)).font(.headline)
            }
        }.padding(.vertical, 4)
    }
}

private struct PriceTargetEditor: View {
    @ObservedObject var model: PantryModel
    let session: PriceSession
    let item: PantryPriceInsights.Observation?
    let previous: PantryPriceTarget?
    let removalLabel: PriceTargetReviewLabel?
    let authorized: @MainActor () -> Bool
    let didSave: (String) -> Void
    @State private var text = ""
    @State private var saving = false
    @State private var confirmingRemoval = false
    @State private var pending: Task<Void, Never>?
    @State private var notice: String?
    @FocusState private var editing: Bool

    private var minor: Int64? {
        guard let parsed = try? HistoryMoney.minor(text) else { return nil }
        return Int64(parsed)
    }

    var body: some View {
        Group {
            if let item {
                let label = insight("At or below") + " · " + item.basis.currency
                VStack(alignment: .leading, spacing: 6) {
                    Text(label).font(.headline)
                    TextField(label, text: $text).textFieldStyle(WorkingInputStyle())
                        .keyboardType(.decimalPad).focused($editing)
                        .accessibilityIdentifier("prices.target.amount")
                    Text(insight("Checks today’s saved prices for this exact pack and offer terms, at any store."))
                        .font(.footnote).foregroundStyle(Theme.secondary)
                    if !text.isEmpty && minor == nil {
                        Text(insight("Enter a price with up to two decimal places.")).foregroundStyle(Theme.error)
                    }
                }
                Button(insight("Save target price")) { save(removing: false) }
                    .buttonStyle(PrimaryAction())
                    .disabled(minor == nil || saving || (minor == previous?.minor && previous?.sourceID == item.id &&
                                                        previous?.sourceRevision == item.row.revision))
                    .accessibilityIdentifier("prices.target.save")
            }
            if let removalLabel {
                Button(insight("Remove target"), role: .destructive) { confirmingRemoval = true }
                    .frame(minHeight: 44).disabled(saving)
                    .accessibilityLabel(Text(verbatim: removalLabel.removal))
                    .accessibilityIdentifier("prices.target.remove")
                    .confirmationDialog(insight("Remove this target?"), isPresented: $confirmingRemoval,
                                        titleVisibility: .visible) {
                        Button(insight("Remove target"), role: .destructive) { save(removing: true) }
                            .accessibilityLabel(Text(verbatim: removalLabel.removal))
                        Button(pantryText("Cancel"), role: .cancel) {}
                    } message: {
                        Text(verbatim: removalLabel.summary)
                    }
            }
            if let notice { Text(notice).foregroundStyle(Theme.error) }
        }
        .onAppear { text = HistoryMoney.text(previous.map { Int($0.minor) }) }
        .onDisappear { pending?.cancel() }
        .keyboardDoneAction(visible: editing, title: pantryText("Done")) { editing = false }
    }

    private func save(removing: Bool) {
        guard authorized(), !saving else { return }
        saving = true
        editing = false
        let amount = minor
        pending = Task {
            defer { saving = false }
            do {
                guard authorized() else { throw PantryDigestFailure.denied }
                let next: PantryPriceTarget?
                if removing {
                    next = nil
                } else {
                    guard let item, let amount else { throw PantryDigestFailure.invalid }
                    try await model.verifyPriceSource(item.row, expected: session.inventory)
                    next = try PantryPriceTarget(row: item.row, minor: amount)
                }
                try Task.checkCancellation()
                try PantryDigestStore.shared.priceTargets.replace(previous, with: next, scope: session.adult,
                                                                  authorized: authorized)
                didSave(insight(removing ? "Target removed" : "Target price saved"))
            } catch PantryDigestFailure.capacity {
                notice = insight("Remove a target before saving another.")
            } catch {
                notice = insight("Couldn’t save this change. Reopen the price and try again.")
            }
        }
    }
}
