import CoreDomain
import LocalStore
import SwiftUI

func putawayText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ReceiptPutaway")
}

func putawayActionTitle(_ count: Int) -> String {
    switch count {
    case 0: return putawayText("Save receipt decisions")
    case 1: return putawayText("Put away food from 1 line")
    default: return String(format: putawayText("Put away food from %lld lines"), locale: .current, Int64(count))
    }
}

/// The same perforation separates the printed evidence from the shopper's notes.
struct ReceiptPerforation: View {
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: 0, y: size.height / 2))
            line.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            context.stroke(line, with: .color(contrast == .increased ? Theme.controlEdge : Theme.divider),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
        .frame(height: 3)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

extension View {
    func receiptSlip() -> some View {
        self.fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .padding(.bottom, 4)
            .background(Theme.canvas, in: ReceiptPaperEdge())
    }
}

/// Printed wording stays selectable and scales with Dynamic Type, including on long receipts.
struct ReceiptPaperLine: View {
    let wording: String
    var provenance: String? = nil
    var title = pantryText("Printed line")
    var sourceKind: JournalSourceKind? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            JournalSourceLabel(kind: sourceKind, title: title)
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.secondary)
            ReceiptPerforation()
            Text(verbatim: wording)
                .font(.system(.body, design: .monospaced, weight: .medium))
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
            if let provenance {
                Text(verbatim: provenance).font(.caption).foregroundStyle(Theme.secondary)
            }
        }
        .receiptSlip()
    }
}

private struct ReceiptPaperEdge: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: rect.origin)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        let edge = rect.maxY - min(4, rect.height)
        path.addLine(to: CGPoint(x: rect.maxX, y: edge))
        let teeth = max(1, Int((rect.width / 10).rounded()))
        let pitch = rect.width / CGFloat(teeth)
        for index in 0..<teeth {
            let start = rect.maxX - CGFloat(index) * pitch
            path.addLine(to: CGPoint(x: start - pitch / 2, y: rect.maxY))
            path.addLine(to: CGPoint(x: start - pitch, y: edge))
        }
        path.closeSubpath()
        return path
    }
}

struct ReceiptIntactToggle: View {
    @Binding var line: ReceiptImportDraft.Line
    let lots: [InventoryLot]

    var body: some View {
        Button {
            if line.treatment == .skip {
                line.selectIntact(deliveries: lots)
            } else if line.selectedIntact {
                line.selectedIntact = false
                line.treatment = .skip
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: line.treatment == .skip ? "circle" : "checkmark.circle.fill")
                    .font(.title3).foregroundStyle(Theme.action).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: line.name).font(.headline).foregroundStyle(Theme.ink)
                    Text(amountAndDestination).font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(line.treatment != .skip && !line.selectedIntact)
        .accessibilityValue(line.selectedIntact ? putawayText("Selected intact") :
                            line.treatment == .skip ? putawayText("Unselected") : putawayText("Reviewed individually"))
        .accessibilityIdentifier("receipt.intact.\(line.ordinal)")
        if line.selectedIntact {
            PantryPlacePicker(selection: $line.place, lots: lots, id: "receipt.storage.\(line.ordinal)",
                              title: putawayText("Destination in My Pantry"))
                .id("receipt.place.\(line.ordinal)")
        }
    }

    private var amountAndDestination: String {
        if line.selectedIntact {
            return pantryPrintedQuantity(line.usable, unit: line.unit) + " · " + (line.place?.path ?? pantryText("Choose a place"))
        }
        switch line.treatment {
        case .skip:
            guard let quantity = line.printed?.quantity, let unit = line.printed?.unit else { return putawayText("Unselected") }
            return pantryText("Printed quantity") + " · " + pantryPrintedQuantity(quantity, unit: unit)
        case .add: return putawayText("Put this food away")
        case .keptSome: return putawayText("Kept some")
        case .receiptOnly: return putawayText("Keep on receipt only")
        case .eaten: return putawayText("Ate this")
        case .missing: return putawayText("Missing or unusable")
        case .chargeOrReturn: return putawayText("Fee, adjustment or return")
        case .link: return putawayText("Linked to prior delivery")
        }
    }
}

struct ReviewedReceiptHeading: View {
    let header: ReviewedReceiptHeader
    private(set) var dates = ReceiptDateDisplay()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: header.merchant).marketJournalTitle(.title2)
            Text(dates.storedPurchaseDay(header.purchaseDay, recordedAt: header.date))
                .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
            if let reference = header.reference {
                Text(verbatim: reference).font(.system(.footnote, design: .monospaced)).foregroundStyle(Theme.secondary)
            }
            ReceiptPerforation()
            if let cents = header.totalMinor {
                LabeledContent(putawayText("Paid receipt total")) {
                    Text(verbatim: receiptMoney(cents, currencyCode: header.currencyCode))
                        .font(.headline).monospacedDigit().foregroundStyle(Theme.ink)
                }
            } else {
                Text(putawayText("Paid receipt total unknown")).foregroundStyle(Theme.secondary)
            }
        }
        .receiptSlip()
        .accessibilityElement(children: .combine)
    }
}

struct PutawayDecisionLabel: View {
    let row: ReviewedReceiptDecision
    let currencyCode: String
    private var label: String {
        switch row.kind {
        case .receiptOnly: putawayText("Kept on receipt only")
        case .eaten: putawayText("Ate this")
        case .missing: putawayText("Missing or unusable")
        case .chargeOrReturn: putawayText("Fee, adjustment or return")
        case .stored: putawayText("Put away")
        case .keptSome: putawayText("Kept some")
        case .linked: putawayText("Linked to prior delivery")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: row.name).marketJournalTitle(.title3)
            Text(label).font(.body.weight(.semibold))
            if row.lotID == nil { Text(putawayText("No stock added")).font(.subheadline).foregroundStyle(Theme.secondary) }
            if row.kind == .linked, let lotID = row.lotID {
                Text(pantryFormat("Link delivery: %@ · %@", row.name, String(lotID.uuidString.suffix(8))))
            }
            if let paid = row.paidMinor { Text(pantryFormat("Paid line total %@", receiptMoney(paid, currencyCode: currencyCode))).monospacedDigit() }
            else { Text(pantryText("Paid price unknown")) }
            ReceiptPaperLine(wording: row.original)
        }.padding(.vertical, 4).accessibilityElement(children: .combine)
    }
}

struct PutawayOverlapReview: View {
    let prompt: PutawayOverlap
    let currencyCode: String
    let choose: (PutawayOverlap.Choice) -> Void
    let edit: () -> Void

    var body: some View {
        Section(putawayText("Check a repeated receipt line")) {
            Text(putawayText("This wording appears in an earlier review of this purchase. Check the original lines before adding another."))
            PutawayDecisionLabel(row: prompt.line, currencyCode: currencyCode)
        }
        Section(putawayText("Previously reviewed")) {
            ForEach(prompt.earlier) { old in
                PutawayDecisionLabel(row: old, currencyCode: currencyCode)
                if prompt.canUse(old) {
                    Button(putawayText("Use this saved decision")) { choose(.earlier(old.id)) }
                }
            }
            Button(putawayText("This is an additional printed line")) { choose(.additional) }
            Button(pantryText("Edit receipt lines"), action: edit)
        }
    }
}

struct PutawayHistory: View {
    @ObservedObject var model: PantryModel
    var isReadOnly = false
    private(set) var dates = ReceiptDateDisplay()
    @State private var headers: [ReviewedReceiptHeader] = []
    @State private var query = ""
    @State private var loadedState: InventoryState?
    @State private var more = true
    @State private var busy = false
    @State private var failed = false

    // Preserve the ID order for pagination. Only the visible subset is sorted by date.
    private var matches: [ReviewedReceiptHeader] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return headers.filter {
            term.isEmpty || $0.merchant.localizedStandardContains(term) || $0.reference?.localizedStandardContains(term) == true
        }.sorted {
            $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date
        }
    }

    var body: some View {
        JournalList(sectionSpacing: 12) {
            if model.canEdit {
                let visible = matches
                if !headers.isEmpty {
                    if more {
                        Text(pantryFormat("Showing %@ of %@ loaded receipts. Load more to keep looking.",
                                          visible.count.formatted(), headers.count.formatted()))
                            .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("receipt.searchCoverage")
                    }
                    if visible.isEmpty {
                        Text(pantryText(more ? "No matches in the receipts loaded so far." : "No receipts match this search."))
                            .accessibilityIdentifier("receipt.searchEmpty")
                        Button(pantryText("Clear search")) { query = "" }
                            .frame(minHeight: 44).accessibilityIdentifier("receipt.clearSearch")
                    }
                    ForEach(visible) { header in
                        NavigationLink { PutawayHistoryDetail(model: model, header: header, isReadOnly: isReadOnly) } label: {
                            purchase(header)
                        }
                        .accessibilityIdentifier("receipt.purchase." + header.id.uuidString)
                    }
                }
                if failed { Text(putawayText("Could not load receipt decisions.")) }
                if headers.isEmpty && !more {
                    HistoryPanel(putawayText("No reviewed purchases yet."),
                                 detail: pantryText("Save a reviewed receipt to see its total and what you put away."),
                                 pose: .book, tint: DinnerTint.honey)
                }
                if more {
                    if busy {
                        ProgressView(pantryText("Working…"))
                    } else {
                        Button(failed ? pantryText("Try again") : putawayText("Load more purchases")) {
                            Task { await load() }
                        }.frame(minHeight: 44).accessibilityIdentifier("receipt.morePurchases")
                    }
                }
            }
        }
        .privacySensitive()
        .navigationTitle(putawayText("Reviewed purchases"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(pantryText("Store or receipt reference")))
        .task(id: model.snapshot?.state.workspaceID) {
            if let loadedState, loadedState == model.snapshot?.state { return }
            if loadedState?.workspaceID != model.snapshot?.state.workspaceID { query = "" }
            headers = []; more = true; failed = false; loadedState = nil
            await load()
        }
    }

    private func purchase(_ header: ReviewedReceiptHeader) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ShopValuePair {
                Text(verbatim: header.merchant).marketJournalTitle(.headline)
                if let total = header.totalMinor {
                    let amount = receiptMoney(total, currencyCode: header.currencyCode)
                    Text(verbatim: amount).font(.headline).monospacedDigit().foregroundStyle(Theme.action)
                        .accessibilityLabel(putawayText("Paid receipt total") + " · " + amount)
                } else {
                    Text(putawayText("Paid receipt total unknown")).font(.subheadline).foregroundStyle(Theme.secondary)
                }
            }
            Text(dates.storedPurchaseDay(header.purchaseDay, recordedAt: header.date))
                .font(.subheadline).monospacedDigit().foregroundStyle(Theme.secondary)
            if let reference = header.reference {
                Text(verbatim: reference).font(.system(.footnote, design: .monospaced)).foregroundStyle(Theme.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard !busy, more, model.canEdit, let state = model.snapshot?.state else { return }
        busy = true
        defer { busy = false }
        do {
            let next = try await model.reviewedReceiptHeaders(after: headers.last?.id)
            guard !Task.isCancelled, model.snapshot?.state == state else { return }
            loadedState = state
            headers += next
            more = next.count == 30
            failed = false
        } catch { failed = true }
    }
}

/// Reload the committed identity under the currently active owner before showing its details.
struct CommittedReceiptDestination: View {
    @ObservedObject var model: PantryModel
    let receiptID: UUID
    let generation: UUID
    let closeReceipt: () -> Void
    @State private var loaded: (InventoryState, ReviewedReceiptHeader)?
    @State private var failed = false

    private var basis: InventoryState? {
        model.generation == generation && model.permitsReceiptSource ? model.snapshot?.state : nil
    }

    var body: some View {
        Group {
            if let basis, let loaded, loaded.0 == basis, model.permitsReceiptCopy(loaded.1) {
                PutawayHistoryDetail(model: model, header: loaded.1, isReadOnly: true)
            } else if failed || basis == nil {
                Text(putawayText("This receipt is unavailable."))
            } else {
                ProgressView(pantryText("Working…"))
            }
        }
        .privacySensitive()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button(pantryText("Done"), action: closeReceipt) }
        }
        .task(id: basis) {
            loaded = nil
            failed = false
            guard let requested = basis else { return }
            let header = try? await model.savedReceipt(id: receiptID)
            guard !Task.isCancelled, basis == requested else { return }
            if let header { loaded = (requested, header) } else { failed = true }
        }
    }
}

struct PutawayHistoryDetail: View {
    @ObservedObject var model: PantryModel
    let header: ReviewedReceiptHeader
    var isReadOnly = false
    @State private var rows: [ReviewedReceiptDecision] = []
    @State private var more = true
    @State private var activeLoad: UUID?
    @State private var pageState: InventoryState?
    private var busy: Bool { activeLoad != nil }
    @State private var failed = false
    @State private var copyScope: ReceiptCopyScope?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        JournalList {
            if model.canEdit, let state = model.snapshot?.state {
                ReviewedReceiptHeading(header: header).listRowBackground(Theme.surface)
                if !isReadOnly, pageState == state, header.purchaseDay != nil,
                   rows.contains(where: { ReceiptRestockPreview.foodName($0) != nil }) {
                    ReceiptRestockLink(model: model, header: header)
                }
                if !isReadOnly, pageState == state, model.permitsReceiptCopy(header), !rows.isEmpty {
                    Button {
                        copyScope = ReceiptCopyScope(id: model.generation, inventory: state)
                    } label: {
                        HistoryRouteLabel(putawayText("Choose receipt details to share"), symbol: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("receipt.copy.choose")
                }
                if !isReadOnly {
                    let token = model.generation
                    ReceiptCouponReviewLink(source: .purchase(model, header), pickupID: nil, authorize: {
                        model.permitsReceiptSource && model.generation == token
                    })
                }
                if pageState == state, !rows.isEmpty {
                    if rows.contains(where: { $0.lotID != nil }) {
                        NavigationLink {
                            PantryReceiptHistory(model: model, receiptID: header.id, showsDone: false, isReadOnly: isReadOnly)
                        } label: {
                            HistoryRouteLabel(putawayText("Pantry quantities and price revisions"),
                                              symbol: "shippingbox", tint: DinnerTint.honey)
                        }
                    }
                    Section {
                        ForEach(rows.sorted { $0.ordinal < $1.ordinal }) { row in
                            PutawayDecisionLabel(row: row, currencyCode: header.currencyCode)
                        }
                    } header: {
                        HistoryHeading(putawayText("Reviewed receipt lines"), symbol: pantryReceiptSymbol)
                    }
                }
                if failed { Text(putawayText("Could not load receipt decisions.")) }
                if more {
                    if busy {
                        ProgressView(pantryText("Working…"))
                    } else {
                        Button(pantryText("Load receipt lines")) { Task { await load() } }.frame(minHeight: 44)
                    }
                }
            }
        }
        .privacySensitive()
        .navigationTitle(putawayText("Receipt decisions"))
        .sheet(item: $copyScope) { scope in
            NavigationStack {
                ReviewedReceiptCopyView(model: model, scope: scope, header: header, rows: rows,
                    more: more, loading: busy, failed: failed, loadMore: load)
            }
        }
        .task(id: model.snapshot?.state) {
            activeLoad = nil
            more = true
            failed = false
            pageState = nil
            await load()
        }
        .onChange(of: model.snapshot?.state.workspaceID) { _, _ in rows = []; dismiss() }
    }

    private func load() async {
        guard !busy, more, model.canEdit, let state = model.snapshot?.state else { return }
        let firstPage = pageState != state
        let request = UUID()
        activeLoad = request
        defer { if activeLoad == request { activeLoad = nil } }
        do {
            let page = try await model.currentPurchaseDecisions(header, after: firstPage ? nil : rows.last?.id, expected: state)
            guard activeLoad == request, model.snapshot?.state == state, !Task.isCancelled else { return }
            if firstPage { rows = page } else { rows += page }
            pageState = state
            more = page.count == 50
            failed = false
        } catch {
            if activeLoad == request, !Task.isCancelled { failed = true }
        }
    }
}

private struct ReceiptCopyScope: Identifiable {
    let id: UUID
    let inventory: InventoryState
}

struct ReviewedReceiptCopySelection {
    var store = false
    var date = false
    var total = false
    var names: Set<UUID> = []
    var amounts: Set<UUID> = []

    func text(header: ReviewedReceiptHeader, purchaseDay: String, rows: [ReviewedReceiptDecision]) -> String {
        var lines: [String] = []
        if store { lines.append(header.merchant) }
        if date { lines.append(purchaseDay) }
        if total, let cents = header.totalMinor {
            lines.append(putawayText("Paid receipt total") + " · " + receiptMoney(cents, currencyCode: header.currencyCode))
        }
        for row in rows {
            if names.contains(row.id) { lines.append(row.name) }
            if amounts.contains(row.id), let paid = row.paidMinor {
                lines.append(pantryFormat("Paid line total %@", receiptMoney(paid, currencyCode: header.currencyCode)))
            }
        }
        return lines.joined(separator: "\n")
    }
}

private struct ReviewedReceiptCopyView: View {
    @ObservedObject var model: PantryModel
    let scope: ReceiptCopyScope
    let header: ReviewedReceiptHeader
    let rows: [ReviewedReceiptDecision]
    let more: Bool
    let loading: Bool
    let failed: Bool
    let loadMore: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var selection = ReviewedReceiptCopySelection()
    @State private var preview: String?
    @State private var sharing = false
    private(set) var dates = ReceiptDateDisplay()

    private var authorized: Bool {
        scene == .active && UIApplication.shared.isProtectedDataAvailable &&
            model.generation == scope.id && model.snapshot?.state == scope.inventory && model.permitsReceiptCopy(header)
    }

    private func includes(_ id: UUID, in values: Binding<Set<UUID>>) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(id) }, set: { included in
            if included { values.wrappedValue.insert(id) } else { values.wrappedValue.remove(id) }
        })
    }

    var body: some View {
        WorkingForm {
            if authorized {
                if let preview {
                    Section {
                        Text(verbatim: preview)
                            .font(.system(.body, design: .monospaced))
                            .receiptSlip()
                            .accessibilityIdentifier("receipt.copy.text")
                    }
                    Button {
                        if authorized { sharing = true }
                    } label: {
                        Label(recordsText("Share prepared text…"), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(PrimaryAction())
                    .accessibilityIdentifier("receipt.copy.share")
                    Button(pantryText("Edit")) { self.preview = nil }
                } else {
                    let purchaseDay = dates.storedPurchaseDay(header.purchaseDay, recordedAt: header.date)
                    let ordered = rows.sorted { $0.ordinal < $1.ordinal }
                    Section(pantryText("Purchase details")) {
                        Toggle(header.merchant, isOn: $selection.store)
                            .accessibilityIdentifier("receipt.copy.store")
                        Toggle(purchaseDay, isOn: $selection.date)
                        if let cents = header.totalMinor {
                            Toggle(putawayText("Paid receipt total") + " · " + receiptMoney(cents, currencyCode: header.currencyCode),
                                   isOn: $selection.total)
                        }
                    }
                    Section {
                        ForEach(ordered) { row in
                            Toggle(row.name, isOn: includes(row.id, in: $selection.names))
                                .accessibilityIdentifier("receipt.copy.name." + row.id.uuidString)
                            if let paid = row.paidMinor {
                                Toggle(pantryFormat("Paid line total %@", receiptMoney(paid, currencyCode: header.currencyCode)),
                                       isOn: includes(row.id, in: $selection.amounts))
                                .accessibilityIdentifier("receipt.copy.amount." + row.id.uuidString)
                            }
                        }
                        if failed { Text(putawayText("Could not load receipt decisions.")) }
                        if more {
                            Button(pantryText("Load receipt lines")) { Task { await loadMore() } }
                                .disabled(loading)
                        }
                    } header: {
                        Text(putawayText("Reviewed receipt lines"))
                    } footer: {
                        Text(putawayText("Item names are copied as shown, including any amounts in the name."))
                    }
                    let text = selection.text(header: header, purchaseDay: purchaseDay, rows: ordered)
                    Button(putawayText("Preview receipt copy")) {
                        if authorized { preview = text }
                    }
                    .buttonStyle(PrimaryAction())
                    .disabled(text.isEmpty)
                    .accessibilityIdentifier("receipt.copy.preview")
                }
            }
        }
        .privacySensitive()
        .navigationTitle(putawayText(preview == nil ? "Choose receipt details" : "Receipt copy"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(pantryText("Cancel")) { dismiss() }.accessibilityIdentifier("receipt.copy.cancel")
            }
        }
        .sheet(isPresented: $sharing) {
            if authorized, let preview {
                PickupActivitySheet(text: preview) { _, _ in sharing = false }
            }
        }
        .onChange(of: authorized) { _, allowed in if !allowed { dismiss() } }
    }
}
